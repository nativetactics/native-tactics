import XCTest
@testable import NativeTactics

final class BuildMountTests: XCTestCase {
    let output = URL(fileURLWithPath: "/Volumes/Folder With Spaces/output", isDirectory: true)
    let first = BuildMount.Identity(volume: 15 as NSNumber, uuid: "A")

    func testLocalPathDoesNotProbeVolumes() throws {
        for path in ["/", "/Local/test/Volumes", "/Volume/Work", "/Volumes2/Work", "/System/Volumes/Data/tmp"] {
            let mount = try BuildMount.capture(URL(fileURLWithPath: path, isDirectory: true)) { _ in
                XCTFail("Unrelated directory must not be a mount candidate")
                return nil
            }
            XCTAssertNil(mount)
        }
    }

    func testUnpluggedAndBareMountPathsAreRejected() throws {
        for path in ["/Volumes", "/Volumes/Gone", "/volumes/Gone/future", "/Volumes/Thing/../Missing/1"] {
            XCTAssertThrowsError(try BuildMount.capture(URL(fileURLWithPath: path, isDirectory: true)) { _ in nil })
        }
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let dir = root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertNil(BuildMount.mounted(dir))
        XCTAssertNil(BuildMount.mounted(dir.appendingPathComponent("unavailable")))
    }

    func testCheckFreshDriveIdentityAndRemount() throws {
        var current: BuildMount.Identity? = first
        let mount = try XCTUnwrap(BuildMount.capture(output) { url in
            XCTAssertEqual(url.path, "/Volumes/Folder With Spaces")
            return current
        })
        try mount.recheck()
        current = .init(volume: 15 as NSNumber, uuid: "B")
        XCTAssertThrowsError(try mount.recheck())
        current = .init(volume: 16 as NSNumber, uuid: "A")
        XCTAssertThrowsError(try mount.recheck())
        current = nil
        XCTAssertThrowsError(try mount.recheck())
    }

    func testFailureKeepsBothAppTreesAndDropsOnlyOurCopy() throws {
        for phase in ["direct", "before", "after"] {
            let fm = FileManager.default
            let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".noindex")
            let from = base.appendingPathComponent("staging.app")
            let to = base.appendingPathComponent("previous.app")
            try fm.createDirectory(at: from, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: base) }
            try fm.createDirectory(at: to, withIntermediateDirectories: false)
            try Data("new".utf8).write(to: from.appendingPathComponent("marker"))
            try Data("old".utf8).write(to: to.appendingPathComponent("marker"))
            var now: BuildMount.Identity? = first
            let mount = try XCTUnwrap(BuildMount.capture(output) { _ in now })
            if phase != "after" { now = nil }
            var checks = 0
            let issue = BuildHints.publish(staging: from.path, final: to.path, mount: mount,
                                          volume: { _ in phase == "direct" ? NSNumber(value: 1) : nil }) { _ in
                checks += 1
                now = .init(volume: 53 as NSNumber, uuid: "B")
            }
            XCTAssertNotNil(issue)
            XCTAssertEqual(checks, phase == "after" ? 1 : 0)
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: base.path).sorted(), ["previous.app", "staging.app"])
            XCTAssertEqual(try Data(contentsOf: from.appendingPathComponent("marker")), Data("new".utf8))
            XCTAssertEqual(try Data(contentsOf: to.appendingPathComponent("marker")), Data("old".utf8))
        }
    }
}
