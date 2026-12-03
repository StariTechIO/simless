// SPDX-License-Identifier: Apache-2.0

import Foundation

/// A build that says what it did (SIMLESS_EXPLAIN_BUILD=1): when each stage of the xcodebuild invocation was reached,
/// and why the build system ran what it ran. Both are read from what Xcode itself writes: the stage headings in its
/// log, and the build system's trace (`build.trace` in the build folder, written when Xcode's build debugging is on:
/// the `EnableBuildDebugging` default of `com.apple.dt.XCBuild`, which this turns on for the account that builds).
///
/// Why: on a build machine a build of four files took 56 s with 21 s of build tasks in it, and a task's first build
/// compiled the whole app with no source changed (Nullpoint Work, 3 December 2026). The same steps under another login
/// took 9 s and compiled two files, and nothing in the log said where the time or the rebuild came from.
enum BuildExplain {
    static var on: Bool { ProcessInfo.processInfo.environment["SIMLESS_EXPLAIN_BUILD"] == "1" }

    /// Turns Xcode's build debugging on for this account, once: the build system then writes its trace.
    static func enable() {
        guard on else { return }
        _ = try? Shell.run(["/usr/bin/defaults", "write", "com.apple.dt.XCBuild", "EnableBuildDebugging", "-bool", "YES"], useXcode: false)
    }

    /// The headings xcodebuild prints as it goes, in order, each with the name it is reported under.
    private static let stages: [(marker: String, name: String)] = [
        ("Resolve Package Graph", "resolving packages"), ("Resolved source packages", "packages resolved"),
        ("CreateBuildRequest", "build request"), ("ComputeTargetDependencyGraph", "target graph"),
        ("CreateBuildDescription", "build description"), ("Build description signature", "build description made"),
        ("\nSwiftDriver ", "first Swift driver"), ("\nSwiftCompile ", "first Swift compile"), ("\nLd ", "first link"),
    ]

    /// Runs `body` (one xcodebuild writing to `log`) and reports when each stage first showed in the log.
    static func staged<T>(log: String, _ body: () throws -> T) rethrows -> T {
        guard on else { return try body() }
        // The last build's log holds the same headings: this build's are read from a log that starts empty.
        try? FileManager.default.removeItem(atPath: log)
        let start = now()
        let done = Locked(false)
        let seen = Locked<[(String, Double)]>([])
        let finished = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            var next = 0
            var offset: UInt64 = 0
            var tail = ""
            while next < stages.count {
                if let h = FileHandle(forReadingAtPath: log) {
                    if (try? h.seek(toOffset: offset)) != nil, let d = try? h.readToEnd(), !d.isEmpty {
                        offset += UInt64(d.count)
                        let text = tail + String(decoding: d, as: UTF8.self)
                        while next < stages.count, text.contains(stages[next].marker) {
                            seen.mutate { $0.append((stages[next].name, now() - start)) }
                            next += 1
                        }
                        // A later stage can show without an earlier one (no packages, nothing to compile): look ahead.
                        if next < stages.count, let ahead = stages[(next + 1)...].firstIndex(where: { text.contains($0.marker) }) {
                            seen.mutate { $0.append((stages[ahead].name, now() - start)) }
                            next = ahead + 1
                        }
                        tail = String(text.suffix(64))
                    }
                    try? h.close()
                }
                if done.value { break }
                Thread.sleep(forTimeInterval: 0.25)
            }
            finished.signal()
        }
        defer {
            done.mutate { $0 = true }
            finished.wait()
            let at = seen.value.map { "\($0.0) at \(String(format: "%.1f", $0.1))s" }.joined(separator: ", ")
            Log.step("xcodebuild's stages: \(at.isEmpty ? "none seen" : at); ended at \(secs(start))")
        }
        return try body()
    }

    /// Why the build system ran what it ran in the build that just ended: how many rules ran for each reason, and the
    /// first rules that ran for a reason of their own (not because an input of theirs was rebuilt).
    static func explain(derivedData: String, since: Double) {
        guard on else { return }
        let path = "\(derivedData)/Build/Intermediates.noindex/XCBuildData/build.trace"
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path), let modified = attrs[.modificationDate] as? Date,
              modified.timeIntervalSinceReferenceDate >= since - 1, let text = try? String(contentsOfFile: path, encoding: .utf8) else {
            Log.step("xcode explains: no build trace was written for this build")
            return
        }
        var names: [Substring: Substring] = [:]
        var reasons: [String: Int] = [:]
        var roots: [String] = []
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "\"", omittingEmptySubsequences: false)
            guard parts.count >= 6 else { continue }
            if parts[1] == "new-rule" { names[parts[3]] = parts[5]; continue }
            guard parts[1] == "rule-needs-to-run" else { continue }
            let reason = String(parts[5])
            reasons[reason, default: 0] += 1
            guard reason != "input-rebuilt", roots.count < 10, let name = names[parts[3]] else { continue }
            // Housekeeping every build redoes says nothing about why it compiled.
            if name.contains("stale-file-removal") || name.contains("ClangStatCache") || name == "T" { continue }
            roots.append("\(reason): \(name.prefix(150))")
        }
        let counts = reasons.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        Log.step("xcode explains: rules that ran, by reason: \(counts.isEmpty ? "none" : counts)")
        for r in roots { Log.step("xcode explains: \(r)") }
    }
}
