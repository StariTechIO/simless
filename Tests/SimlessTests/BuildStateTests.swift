// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Abacus.AI, Inc.

import XCTest
@testable import simless

/// A build machine syncs a project by deleting its sources and untarring fresh
/// ones, which keeps modification times. Content decides what changed.
final class BuildStateTests: XCTestCase {
    var dir: String!

    override func setUpWithError() throws {
        dir = NSTemporaryDirectory() + "simless-buildstate-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: "\(dir!)/src", withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: dir) }

    /// rm -rf the sources, then untar them again (modification times kept).
    func sync(_ files: [String: String]) throws {
        try Shell.check(["/usr/bin/tar", "-cf", "\(dir!)/sync.tar", "-C", dir, "src"])
        try FileManager.default.removeItem(atPath: "\(dir!)/src")
        try Shell.check(["/usr/bin/tar", "-xpf", "\(dir!)/sync.tar", "-C", dir])
        for (name, text) in files {
            let path = "\(dir!)/src/\(name)"
            let date = try FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as! Date
            try text.write(toFile: path, atomically: false, encoding: .utf8)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: path)
        }
    }

    func testUnchangedContentAfterASyncIsUnchanged() throws {
        try "struct A {}\n".write(toFile: "\(dir!)/src/A.swift", atomically: true, encoding: .utf8)
        let files = ["\(dir!)/src/A.swift"]
        let built = BuildState.entries(files)
        try sync([:])
        XCTAssertEqual(BuildState.changed(from: built, to: BuildState.entries(files, previous: built)), [])
    }

    func testChangedContentWithTheSameSizeAndTimeIsChanged() throws {
        try "struct A {}\n".write(toFile: "\(dir!)/src/A.swift", atomically: true, encoding: .utf8)
        let files = ["\(dir!)/src/A.swift"]
        let built = BuildState.entries(files)
        try sync(["A.swift": "struct B {}\n"])   // same size, modification time put back
        XCTAssertEqual(BuildState.changed(from: built, to: BuildState.entries(files, previous: built)), files)
    }

    /// The same files built with other settings are another build: a record made without the caller's xcconfig, or with
    /// another one, is not current for a build that is given it.
    func testABuildMadeWithOtherSettingsIsNotCurrent() throws {
        try "struct A {}\n".write(toFile: "\(dir!)/src/A.swift", atomically: true, encoding: .utf8)
        let files = BuildState.entries(["\(dir!)/src/A.swift"])
        let coverage = "\(dir!)/coverage.xcconfig"
        try "OTHER_SWIFT_FLAGS = $(inherited) -profile-generate\n".write(toFile: coverage, atomically: true, encoding: .utf8)
        let with = { (env: [String: String]) -> [String: BuildState.Entry] in
            var out = files
            if let settings = BuildState.settings(env) { out[BuildState.settingsKey] = settings }
            return out
        }
        let plain = with([:]), instrumented = with(["XCODE_XCCONFIG_FILE": coverage])
        XCTAssertNil(BuildState.settings([:]), "no settings of the caller's: nothing is recorded, so earlier records stay current")
        XCTAssertEqual(BuildState.changed(from: instrumented, to: with(["XCODE_XCCONFIG_FILE": coverage])), [])
        XCTAssertEqual(BuildState.changed(from: plain, to: instrumented), [BuildState.settingsKey], "built without the xcconfig")
        XCTAssertEqual(BuildState.changed(from: instrumented, to: plain), [BuildState.settingsKey], "built with an xcconfig this build is not given")
        try "OTHER_SWIFT_FLAGS = $(inherited)\n".write(toFile: coverage, atomically: true, encoding: .utf8)
        XCTAssertEqual(BuildState.changed(from: instrumented, to: with(["XCODE_XCCONFIG_FILE": coverage])), [BuildState.settingsKey], "the xcconfig's content changed")
        XCTAssertEqual(BuildState.changed(from: plain, to: with(["SIMLESS_COMPILATION_CACHE": "off"])), [BuildState.settingsKey])
    }
}
