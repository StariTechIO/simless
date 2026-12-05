// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Abacus.AI, Inc.

import Foundation

/// What the app's last full build was built from. Tests run against that build
/// (the app and its hosted test targets live in the installed slot), so a run
/// must never use it once a file it was built from has changed: the run builds
/// again first, or doesn't run.
enum BuildState {
    struct Entry: Codable {
        var size: Int
        var mtime: Double
        var digest: String
        var ctime: Double?   // status change time, which tar and rsync can't set
        var inode: Int?
    }

    static func path(_ ws: Workspace) -> String { "\(ws.work)/build-inputs.json" }

    /// Folders under the project and the local packages that aren't build inputs.
    private static let skipped: Set<String> = [".git", ".build", ".swiftpm", "DerivedData", "build", "Pods", "node_modules", "xcuserdata"]

    /// Every file the app's build can read: everything under the project's
    /// folder and the local packages, minus build output and the UI test
    /// sources (simless builds those itself, from current sources, every run).
    static func inputs(_ ws: Workspace) -> [String] {
        let uiSources = Set(UITestEngine.targets(ws, includingUnbuilt: true).flatMap(\.sources))
        let roots = [ws.projectDir] + ws.packages.map { URL(fileURLWithPath: "\(ws.root)/\($0)").standardizedFileURL.path }
        var out = Set<String>()
        let fm = FileManager.default
        for root in Set(roots) {
            guard let e = fm.enumerator(atPath: root) else { continue }
            while let rel = e.nextObject() as? String {
                let name = (rel as NSString).lastPathComponent
                if skipped.contains(name) || name.hasSuffix(".simless.xcodeproj") || name.hasSuffix(".simless.xctestplan") || name.hasPrefix(".") {
                    if e.fileAttributes?[.type] as? FileAttributeType == .typeDirectory { e.skipDescendants() }
                    continue
                }
                guard e.fileAttributes?[.type] as? FileAttributeType == .typeRegular else { continue }
                let path = "\(root)/\(rel)"
                if !uiSources.contains(path) { out.insert(path) }
            }
        }
        return out.sorted()
    }

    /// The record's name for the settings a build was made with. Not a path: no file can have it.
    static let settingsKey = "(the build's settings)"

    /// The settings the caller gives every build, beyond the project's own: the xcconfig Xcode is told to apply to every
    /// target (XCODE_XCCONFIG_FILE, by its content) and whether the compilation cache is off. nil when there are none.
    /// A build is the files it was built from and these: the same files built with other flags are another build (an
    /// app built without coverage instrumentation writes no coverage, whatever its sources say).
    static func settings(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> Entry? {
        var parts: [String] = []
        if let file = environment["XCODE_XCCONFIG_FILE"], !file.isEmpty {
            parts.append("xcconfig:" + (Workspace.digest(file) ?? "unreadable:\(file)"))
        }
        if environment["SIMLESS_COMPILATION_CACHE"] == "off" { parts.append("compilation-cache:off") }
        if parts.isEmpty { return nil }
        return Entry(size: 0, mtime: 0, digest: parts.joined(separator: ";"), ctime: nil, inode: nil)
    }

    /// The inputs as they are now: every file the build can read, and the settings it is given.
    static func current(_ ws: Workspace, previous: [String: Entry] = [:]) -> [String: Entry] {
        var out = entries(inputs(ws), previous: previous)
        if let settings = settings() { out[settingsKey] = settings }
        return out
    }

    /// Each file's size, times and content digest. The digest decides whether a
    /// file changed. A previous digest is reused only for a file nothing has
    /// touched since: same size, modification time, status change time and
    /// inode. A build machine that replaces the sources on every sync (rm -rf,
    /// then untar) keeps modification times, so they alone can't say a file is
    /// the same; the new files' status change times say it may not be.
    static func entries(_ files: [String], previous: [String: Entry] = [:]) -> [String: Entry] {
        var out: [String: Entry] = [:]
        for file in files {
            var st = stat()
            guard stat(file, &st) == 0 else { continue }
            let size = Int(st.st_size)
            let time = Double(st.st_mtimespec.tv_sec) - Date.timeIntervalBetween1970AndReferenceDate + Double(st.st_mtimespec.tv_nsec) / 1e9
            let changed = Double(st.st_ctimespec.tv_sec) + Double(st.st_ctimespec.tv_nsec) / 1e9
            let inode = Int(st.st_ino)
            if let p = previous[file], p.size == size, p.mtime == time, p.ctime == changed, p.inode == inode { out[file] = p; continue }
            out[file] = Entry(size: size, mtime: time, digest: Workspace.digest(file) ?? "", ctime: changed, inode: inode)
        }
        return out
    }

    /// Files whose content differs between two records (added and removed ones too).
    static func changed(from built: [String: Entry], to now: [String: Entry]) -> [String] {
        Set(built.keys).union(now.keys).filter { built[$0]?.digest != now[$0]?.digest }.sorted()
    }

    static func load(_ ws: Workspace) -> [String: Entry]? {
        FileManager.default.contents(atPath: path(ws)).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) }
    }

    static func save(_ ws: Workspace, _ state: [String: Entry]) {
        try? JSONEncoder().encode(state).write(to: URL(fileURLWithPath: path(ws)))
    }

    /// Files added, removed or changed since the last full build (all of
    /// them when there's no record of it).
    static func changed(_ ws: Workspace) -> [String] {
        guard let built = load(ws) else { return ["(no record of what the last build was built from)"] }
        return changed(from: built, to: current(ws, previous: built))
    }
}
