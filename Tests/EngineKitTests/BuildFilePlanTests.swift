import XCTest
@testable import NativeTactics

private func trial(_ body: (URL, URL, URL) throws -> Void) throws {
    let fm = FileManager.default
    let base = fm.temporaryDirectory.appendingPathComponent("nt-plan-\(UUID().uuidString).noindex", isDirectory: true)
    try fm.createDirectory(at: base, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: base) }
    let stage = base.appendingPathComponent("new.app")
    let out = base.appendingPathComponent("game.app")
    for (app, value) in [(stage, "stage"), (out, "old")] {
        try fm.createDirectory(at: app, withIntermediateDirectories: false)
        try Data(value.utf8).write(to: app.appendingPathComponent("marker"))
    }
    try body(base, stage, out)
}

private func marker(_ app: URL) throws -> String {
    try String(contentsOf: app.appendingPathComponent("marker"), encoding: .utf8)
}

final class BuildFilePlanTests: XCTestCase {
    func testEqualityAndBothDirectionsBeforeIO() throws {
        try trial { base, stage, final in
            for path in [stage.path, stage.path + "/nested.app", base.path, stage.path + ".partial",
                         stage.path + ".partial/nested.app", stage.path + "/../new.app"] {
                let error = BuildHints.publish(staging: stage.path, final: path,
                    volume: { _ in XCTFail("volume reached"); return nil }) { _ in XCTFail("copy reached") }
                XCTAssertNotNil(error)
                XCTAssertEqual(try marker(stage), "stage")
                XCTAssertEqual(try marker(final), "old")
            }
        }
    }

    func testSiblingWithSimilarPrefixAllowed() throws {
        try trial { base, stage, final in
            XCTAssertNoThrow(try BuildFilePlan.requireSeparate(output: stage.path + "s/One.app",
                                                               inputs: [stage.path, base.path + "/new", ""]))
            XCTAssertNoThrow(try BuildFilePlan.requirePublish(staging: stage.path, final: final.path))
            XCTAssertNoThrow(try BuildFilePlan.requireSeparate(output: final.path, inputs: ["synthetic"]))
        }
    }

    func testAliasesUnexpectedLinksAndParentTraversal() throws {
        try trial { base, stage, final in
            let fm = FileManager.default
            let alias = base.appendingPathComponent("alias")
            let inside = stage.appendingPathComponent("child")
            try fm.createDirectory(at: inside, withIntermediateDirectories: false)
            try fm.createSymbolicLink(at: alias, withDestinationURL: inside)
            for name in [alias.path + "/deep/One.app", alias.path + "/../One.app", alias.path, "/"] {
                XCTAssertThrowsError(try BuildFilePlan.requirePublish(staging: stage.path, final: name))
            }
            try fm.createSymbolicLink(atPath: final.path + "/inside", withDestinationPath: stage.path)
            XCTAssertThrowsError(try BuildFilePlan.requireSeparate(output: final.path, inputs: [final.path + "/inside/marker"]))
            try fm.createSymbolicLink(atPath: base.path + "/unbound", withDestinationPath: "no-such-location")
            XCTAssertThrowsError(try BuildFilePlan.requireSeparate(output: base.path + "/unbound/out.app", inputs: [stage.path]))
            XCTAssertThrowsError(try BuildFilePlan.requirePublish(staging: alias.path, final: final.path))
            XCTAssertEqual(try marker(stage), "stage")
            XCTAssertEqual(try marker(final), "old")
        }
    }

    func testExistingIdentityAndVolumeSpelling() throws {
        try trial { base, stage, _ in
            let link = base.appendingPathComponent("hardlink")
            let original = stage.appendingPathComponent("marker")
            try FileManager.default.linkItem(at: original, to: link)
            XCTAssertThrowsError(try BuildFilePlan.requireSeparate(output: link.path, inputs: [original.path]))
            let sensitive = try base.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames
            let path = base.path + "/MiXeD/target.app"
            let inputs = [base.path + "/mixed"]
            if sensitive == true { XCTAssertNoThrow(try BuildFilePlan.requireSeparate(output: path, inputs: inputs)) }
            else { XCTAssertThrowsError(try BuildFilePlan.requireSeparate(output: path, inputs: inputs)) }
        }
    }

    func testEachOriginalInputChecked() throws {
        try trial { base, stage, final in
            let item = final.path + "/marker"
            let fields: [WritableKeyPath<BuildRequest, String?>] = [\.titleKeys, \.update, \.firmware, \.dataDir, \.work,
                                                                    \.enginePath, \.checkoutOverride]
            let original = BuildRequest(keys: "", base: stage.path, outDir: base.path, appName: "game", compat: .none)
            XCTAssertNoThrow(try BuildFilePlan.requireDestination(original))
            for field in fields {
                var other = original
                other[keyPath: field] = item
                XCTAssertThrowsError(try BuildFilePlan.requireDestination(other))
            }
            var other = original
            other.keys = item
            XCTAssertThrowsError(try BuildFilePlan.requireDestination(other))
            other = original
            other.dlc = [stage.path + "/marker", item]
            XCTAssertThrowsError(try BuildFilePlan.requireDestination(other))
            other = original
            other.base = final.path
            XCTAssertThrowsError(try BuildFilePlan.requireDestination(other))
            other.base = ""
            XCTAssertThrowsError(try BuildFilePlan.requireDestination(other))
        }
    }

    func testOneNUPDoesNotReserveAnEntireFolder() throws {
        try trial { base, _, _ in
            let request = BuildRequest(keys: "", base: base.path, outDir: base.path, appName: "game", compat: .none)
            XCTAssertThrowsError(try BuildFilePlan.requireDestination(request))
            try Data([1]).write(to: base.appendingPathComponent("one.nup"))
            XCTAssertNoThrow(try BuildFilePlan.requireDestination(request))
            let mixed = base.appendingPathComponent("another.nsp")
            try Data([1]).write(to: mixed)
            XCTAssertThrowsError(try BuildFilePlan.requireDestination(request))
            try FileManager.default.removeItem(at: mixed)
            try Data([2]).write(to: base.appendingPathComponent("two.nup"))
            XCTAssertThrowsError(try BuildFilePlan.requireDestination(request))
        }
    }

    func testImportedSourcesProtectedEvenWhenStoredCopiesAreElsewhere() throws {
        try trial { base, stage, final in
            let stored = stage.path + "/marker"
            var request = BuildRequest(keys: stored, base: "synthetic", outDir: base.path,
                                       appName: "game", compat: .none)
            XCTAssertNoThrow(try BuildFilePlan.requireDestination(request))
            request.originalInputs = [stored, final.path + "/marker"]
            XCTAssertThrowsError(try BuildFilePlan.requireDestination(request))
            XCTAssertEqual(try marker(final), "old")
        }
    }

    func testOnlyLeafNamesAndAppDirectories() throws {
        try trial { base, stage, _ in
            var request = BuildRequest(keys: "", base: "synthetic", outDir: base.path, appName: "game", compat: .none)
            for name in ["", ".", "..", "../game", "sub/child"] {
                request.appName = name
                XCTAssertThrowsError(try BuildFilePlan.requireDestination(request))
            }
            let target = base.appendingPathComponent("file.app")
            try Data([5]).write(to: target)
            XCTAssertThrowsError(try BuildFilePlan.requirePublish(staging: stage.path, final: target.path))
            XCTAssertEqual(try Data(contentsOf: target), Data([5]))
        }
    }

    func testBuilderRefusesBeforeTouchingLogOrKeys() throws {
        try trial { base, _, final in
            let builder = Builder()
            var lines = [String]()
            let request = BuildRequest(keys: final.path + "/sensitive", base: "synthetic",
                                       outDir: base.path, appName: "game.app", compat: .none)
            XCTAssertEqual(builder.run(request) { line, _ in lines.append(line) }, 2)
            XCTAssertNil(builder.lastLogURL)
            XCTAssertEqual(lines.count, 1)
            XCTAssertFalse(lines.joined().contains("sensitive"))
            XCTAssertEqual(try marker(final), "old")
        }
    }
}

final class BuildCapacityTests: XCTestCase {
    func testSecondReadingFromSameVolume() {
        let v = URL(fileURLWithPath: "/sample/external")
        for value: Int64? in [0, nil, -1] {
            var queries = [String]()
            let capacity = BuildCapacity.available(v, important: { _ in value },
                                                  filesystem: { queries.append($0); return 4096 })
            XCTAssertEqual(capacity, 4096)
            XCTAssertEqual(queries, [v.path])
        }
        XCTAssertEqual(BuildCapacity.available(v, important: { _ in 55 }, filesystem: { _ in XCTFail(); return nil }), 55)
        XCTAssertEqual(BuildCapacity.available(v, important: { _ in 0 }, filesystem: { _ in 0 }), 0)
        XCTAssertNil(BuildCapacity.available(v, important: { _ in 0 }, filesystem: { _ in nil }))
        XCTAssertNil(BuildCapacity.available(v, important: { _ in nil }, filesystem: { _ in nil }))
    }

    func testPeakAndOverflow() {
        XCTAssertEqual(BuildCapacity.firmwarePeak([["size": 6], ["size": 18]]), 48)
        XCTAssertNil(BuildCapacity.firmwarePeak([[:]]))
        XCTAssertNil(BuildCapacity.firmwarePeak([["size": -1]]))
        XCTAssertNil(BuildCapacity.firmwarePeak([["size": Int.max], ["size": 2]]))
        XCTAssertNil(BuildCapacity.firmwarePeak([["size": Int.max], ["size": Int.max], ["size": 2]]))
    }

    func testEstimateIncludesNestedHiddenAndSkipsLinks() throws {
        try trial { base, stage, final in
            let fm = FileManager.default
            let nested = stage.appendingPathComponent(".hidden/Plugin.bundle")
            try fm.createDirectory(at: nested, withIntermediateDirectories: true)
            try Data(count: 27).write(to: nested.appendingPathComponent("nested"))
            try fm.createSymbolicLink(at: stage.appendingPathComponent("link"), withDestinationURL: final)
            try fm.createSymbolicLink(at: stage.appendingPathComponent("cycle"), withDestinationURL: base)
            XCTAssertEqual(BuildCapacity.exceeds(stage, free: 32), false)
            XCTAssertEqual(BuildCapacity.exceeds(stage, free: 31), true)
        }
    }

    func testConfirmedZeroStopsBeforeCopy() throws {
        try trial { base, stage, final in
            let error = BuildHints.publish(staging: stage.path, final: final.path, volume: { _ in nil },
                space: { path in XCTAssertEqual(path.path, base.path); return 0 }) { _ in XCTFail() }
            XCTAssertNotNil(error)
            XCTAssertEqual(try marker(stage), "stage")
            XCTAssertEqual(try marker(final), "old")
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: base.path).sorted(), ["game.app", "new.app"])
        }
    }

    func testEstimatedShortageIsAdvisoryAndOldCopySurvivesVerification() throws {
        try trial { _, stage, final in
            var warnings = [String]()
            var verified = false
            let error = BuildHints.publish(staging: stage.path, final: final.path, volume: { _ in nil },
                space: { _ in 1 }, warning: { warnings.append($0) }) { copy in
                    XCTAssertEqual(warnings.count, 1)
                    XCTAssertEqual(try marker(final), "old")
                    XCTAssertEqual(try marker(URL(fileURLWithPath: copy)), "stage")
                    verified = true
                }
            XCTAssertNil(error)
            XCTAssertTrue(verified)
            XCTAssertEqual(warnings.count, 1)
            XCTAssertEqual(try marker(final), "stage")
        }
    }

    func testSameVolumeDoesNotBudgetASecondCopy() throws {
        try trial { _, stage, final in
            let error = BuildHints.publish(staging: stage.path, final: final.path, volume: { _ in 44 as NSNumber },
                space: { _ in XCTFail("probe on rename"); return 0 }) { _ in XCTFail("copy on rename") }
            XCTAssertNil(error)
            XCTAssertEqual(try marker(final), "stage")
        }
    }

    func testMissingReadingDoesNotRunBlindEstimate() throws {
        let u = URL(fileURLWithPath: "/unknown")
        XCTAssertNoThrow(try BuildCapacity.checkCopy(u, target: u, space: { _ in nil },
                 estimate: { _, _ in XCTFail(); return true }, warning: { _ in XCTFail() }))
    }
}
