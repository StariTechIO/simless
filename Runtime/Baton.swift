import Foundation

/// What an app holds after a step, so a test can capture it from a real run and put it back exactly in a fresh app (a journey
/// tree's baton): the keychain's items, the app's own preferences, and the files in its home. Values travel as JSON: data as
/// {"$data": base64}, dates as {"$date": seconds since 1970}; everything else as JSON has it.
enum Baton {
    /// Folders of the home a baton leaves out: what the system rebuilds (caches, temporary files), and what is captured by
    /// other means (preferences through UserDefaults, the keychain through Keychain).
    static let skipped = ["Library/Caches", "Library/Preferences", "Library/Keychains", "Library/Saved Application State", "tmp",
                          "Library/SplashBoard", "Library/HTTPStorages", "Library/WebKit"]
    /// Larger files are named with their size only: a baton describes them, and cannot restore them.
    static let largest = 256 * 1024

    static func encode(_ value: Any) -> Any {
        switch value {
        case let d as Data: return ["$data": d.base64EncodedString()]
        case let d as Date: return ["$date": d.timeIntervalSince1970]
        case let a as [Any]: return a.map(encode)
        case let m as [String: Any]: return m.mapValues(encode)
        default: return value
        }
    }

    static func decode(_ value: Any) -> Any {
        if let m = value as? [String: Any] {
            if m.count == 1, let b = m["$data"] as? String { return Data(base64Encoded: b) ?? Data() }
            if m.count == 1, let t = m["$date"] as? Double { return Date(timeIntervalSince1970: t) }
            return m.mapValues(decode)
        }
        if let a = value as? [Any] { return a.map(decode) }
        return value
    }

    static func capture() -> [String: Any] {
        let home = NSHomeDirectory()
        var files: [[String: Any]] = []
        let fm = FileManager.default
        if let e = fm.enumerator(atPath: home) {
            for case let rel as String in e {
                if skipped.contains(where: { rel == $0 || rel.hasPrefix($0 + "/") }) { continue }
                let path = (home as NSString).appendingPathComponent(rel)
                var dir: ObjCBool = false
                guard fm.fileExists(atPath: path, isDirectory: &dir), !dir.boolValue,
                      let size = (try? fm.attributesOfItem(atPath: path))?[.size] as? Int else { continue }
                var file: [String: Any] = ["path": rel, "size": size]
                if size <= largest, let data = fm.contents(atPath: path) { file["data"] = data.base64EncodedString() }
                files.append(file)
            }
        }
        let domain = Bundle.main.bundleIdentifier.flatMap { UserDefaults.standard.persistentDomain(forName: $0) } ?? [:]
        return [
            "keychain": Keychain.shared.all().map { encode($0) },
            "defaults": encode(domain),
            "files": files.sorted { ($0["path"] as? String ?? "") < ($1["path"] as? String ?? "") },
        ]
    }

    /// Puts a captured baton into the app after a reset: its keychain items, its preferences (except `keep`, the keys the
    /// reset itself just wrote: the test's own binding), and its files that carry their contents. Returns 0, or 1 when the
    /// baton cannot be read.
    static func restore(_ json: String, keep: Set<String>) -> Int32 {
        guard let data = json.data(using: .utf8), let baton = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return 1 }
        if let items = baton["keychain"] as? [Any] { Keychain.shared.put(items.compactMap { decode($0) as? [String: Any] }) }
        if let defaults = decode(baton["defaults"] ?? [:]) as? [String: Any] {
            for (key, value) in defaults where !keep.contains(key) { UserDefaults.standard.set(value, forKey: key) }
            UserDefaults.standard.synchronize()
        }
        let home = NSHomeDirectory(), fm = FileManager.default
        for case let file as [String: Any] in (baton["files"] as? [Any] ?? []) {
            guard let rel = file["path"] as? String, !rel.contains(".."), let b = file["data"] as? String, let bytes = Data(base64Encoded: b) else { continue }
            let path = (home as NSString).appendingPathComponent(rel)
            try? fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            fm.createFile(atPath: path, contents: bytes)
        }
        return 0
    }
}

/// `app.reset` with a baton (SimlessKit): after `simless_runtime_reset` wiped the app and wrote `defaults`, the baton's state
/// goes back in, before the app is mounted again. `keep` is the JSON object of the defaults the reset wrote.
@_cdecl("simless_runtime_restore")
public func simlessRuntimeRestore(_ baton: UnsafePointer<CChar>, _ keep: UnsafePointer<CChar>) -> Int32 {
    let kept = (try? JSONSerialization.jsonObject(with: Data(String(cString: keep).utf8)) as? [String: Any]).map { Set($0.keys) } ?? []
    return Baton.restore(String(cString: baton), keep: kept)
}
