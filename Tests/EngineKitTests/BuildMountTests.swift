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

    private func withCopyFixture(previous: Bool = true, _ body: (URL, URL, URL) throws -> Void) throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".noindex")
        try fm.createDirectory(at: base, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: base) }
        let source = base.appendingPathComponent("stage.app")
        let final = base.appendingPathComponent("game.app")
        for app in previous ? [source, final] : [source] {
            try fm.createDirectory(at: app, withIntermediateDirectories: false)
            try Data((app == source ? "new" : "old").utf8).write(to: app.appendingPathComponent("marker"))
        }
        try body(base, source, final)
    }

    private func marker(_ app: URL) -> String? {
        try? String(contentsOf: app.appendingPathComponent("marker"), encoding: .utf8)
    }

    func testReplacedCopyDirectoryIsPreservedEvenWithOriginalChild() throws {
        try withCopyFixture { base, source, final in
            let fm = FileManager.default
            var warnings = [String]()
            var foreign: URL?
            let issue = BuildHints.publish(staging: source.path, final: final.path,
                                           volume: { _ in nil }, warning: { warnings.append($0) }) { path in
                let child = URL(fileURLWithPath: path), temp = child.deletingLastPathComponent()
                let moved = base.appendingPathComponent("moved")
                try fm.moveItem(at: temp, to: moved)
                try fm.createDirectory(at: temp, withIntermediateDirectories: false)
                // A check of the child inode alone would still pass.
                try fm.moveItem(at: moved.appendingPathComponent(child.lastPathComponent), to: child)
                try Data("foreign".utf8).write(to: temp.appendingPathComponent("marker"))
                foreign = temp
            }
            let folder = try XCTUnwrap(foreign)
            XCTAssertNotNil(issue)
            XCTAssertEqual(marker(folder), "foreign")
            XCTAssertEqual(marker(folder.appendingPathComponent(final.lastPathComponent)), "new")
            XCTAssertEqual(marker(source), "new")
            XCTAssertEqual(marker(final), "old")
            XCTAssertEqual(warnings.count, 1)
            XCTAssertTrue(warnings.first?.contains(folder.path) == true)
        }
    }

    func testReplacedCopyIsNotRemovedOnFailure() throws {
        try withCopyFixture { base, source, final in
            let fm = FileManager.default
            var warnings = [String]()
            var foreign: URL?
            let issue = BuildHints.publish(staging: source.path, final: final.path,
                                           volume: { _ in nil }, warning: { warnings.append($0) }) { path in
                let child = URL(fileURLWithPath: path)
                try fm.moveItem(at: child, to: base.appendingPathComponent("moved"))
                try fm.createDirectory(at: child, withIntermediateDirectories: false)
                try Data("foreign".utf8).write(to: child.appendingPathComponent("marker"))
                foreign = child
                throw CocoaError(.fileReadCorruptFile)
            }
            XCTAssertNotNil(issue)
            XCTAssertEqual(marker(try XCTUnwrap(foreign)), "foreign")
            XCTAssertEqual(marker(source), "new")
            XCTAssertEqual(marker(final), "old")
            XCTAssertEqual(warnings.count, 1)
        }
    }

    func testCleanupFailureWarnsWithoutFailingPublish() throws {
        for replacing in [false, true] {
            try withCopyFixture(previous: replacing) { _, source, final in
                var warnings = [String]()
                var leftover: URL?
                let issue = BuildHints.publish(staging: source.path, final: final.path,
                                               volume: { _ in nil }, warning: { warnings.append($0) }) { path in
                    let folder = URL(fileURLWithPath: path).deletingLastPathComponent()
                    // rmdir must fail with ENOTEMPTY. Never recursively erase this sibling.
                    try Data("foreign".utf8).write(to: folder.appendingPathComponent("marker"))
                    leftover = folder
                }
                let folder = try XCTUnwrap(leftover)
                XCTAssertNil(issue)
                XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
                XCTAssertEqual(marker(final), "new")
                XCTAssertEqual(marker(folder), "foreign")
                XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent(final.lastPathComponent).path))
                XCTAssertEqual(warnings.count, 1)
                XCTAssertTrue(warnings.first?.contains(folder.path) == true)
            }
        }
    }

    func testCopyCleanupAfterRejectionAndSuccess() throws {
        for replacing in [false, true] {
            try withCopyFixture(previous: replacing) { base, source, final in
                let fm = FileManager.default
                for reject in [true, false] {
                    var warnings = [String]()
                    let issue = BuildHints.publish(staging: source.path, final: final.path,
                                                   volume: { _ in nil }, warning: { warnings.append($0) }) { path in
                        XCTAssertEqual(self.marker(URL(fileURLWithPath: path)), "new")
                        if reject { throw CocoaError(.fileReadCorruptFile) }
                    }
                    XCTAssertEqual(issue != nil, reject)
                    XCTAssertTrue(warnings.isEmpty)
                    XCTAssertEqual(marker(final), reject ? (replacing ? "old" : nil) : "new")
                    XCTAssertEqual(marker(source), reject ? "new" : nil)
                    XCTAssertFalse(try fm.contentsOfDirectory(atPath: base.path).contains { $0.hasPrefix(".nt-copy-") })
                }
            }
        }
    }

    func testDifferentFinalAppDuringVerificationSurvives() throws {
        for replacing in [false, true] {
            try withCopyFixture(previous: replacing) { base, source, final in
                let fm = FileManager.default
                let moved = base.appendingPathComponent("moved")
                var warnings = [String]()
                let issue = BuildHints.publish(staging: source.path, final: final.path,
                                               volume: { _ in nil }, warning: { warnings.append($0) }) { _ in
                    if replacing { try fm.moveItem(at: final, to: moved) }
                    try fm.createDirectory(at: final, withIntermediateDirectories: false)
                    try Data("foreign".utf8).write(to: final.appendingPathComponent("marker"))
                }
                XCTAssertNotNil(issue)
                XCTAssertTrue(warnings.isEmpty)
                XCTAssertEqual(marker(final), "foreign")
                XCTAssertEqual(marker(source), "new")
                if replacing { XCTAssertEqual(marker(moved), "old") }
                XCTAssertFalse(try fm.contentsOfDirectory(atPath: base.path).contains { $0.hasPrefix(".nt-copy-") })
            }
        }
    }

    func testReplacingTemporaryFolderWithSymlinkStopsPublish() throws {
        try withCopyFixture { base, source, final in
            let fm = FileManager.default
            let moved = base.appendingPathComponent("moved")
            var link: URL?
            var warnings = [String]()
            let issue = BuildHints.publish(staging: source.path, final: final.path,
                                           volume: { _ in nil }, warning: { warnings.append($0) }) { path in
                let temp = URL(fileURLWithPath: path).deletingLastPathComponent()
                try fm.moveItem(at: temp, to: moved)
                try fm.createSymbolicLink(at: temp, withDestinationURL: moved)
                link = temp
            }
            XCTAssertNotNil(issue)
            XCTAssertEqual(marker(source), "new")
            XCTAssertEqual(marker(final), "old")
            XCTAssertEqual(marker(moved.appendingPathComponent(final.lastPathComponent)), "new")
            let target = try XCTUnwrap(link)
            XCTAssertEqual(try? fm.destinationOfSymbolicLink(atPath: target.path), moved.path)
            XCTAssertEqual(warnings.count, 1)
        }
    }

    func testSubstitutedStagingDirectorySurvives() throws {
        for reject in [false, true] {
            try withCopyFixture { base, source, final in
                let fm = FileManager.default
                let moved = base.appendingPathComponent("moved")
                var warnings = [String]()
                let issue = BuildHints.publish(staging: source.path, final: final.path,
                                               volume: { _ in nil }, warning: { warnings.append($0) }) { _ in
                    try fm.moveItem(at: source, to: moved)
                    try fm.createDirectory(at: source, withIntermediateDirectories: false)
                    try Data("foreign".utf8).write(to: source.appendingPathComponent("marker"))
                    if reject { throw CocoaError(.fileReadCorruptFile) }
                }
                XCTAssertNotNil(issue)
                XCTAssertFalse(issue?.contains(source.path) == true)
                XCTAssertEqual(marker(source), "foreign")
                XCTAssertEqual(marker(moved), "new")
                XCTAssertEqual(marker(final), "old")
                XCTAssertFalse(try fm.contentsOfDirectory(atPath: base.path).contains { $0.hasPrefix(".nt-copy-") })
            }
        }
    }

    func testNewPartialDoesNotBelongToCompletedCopy() throws {
        try withCopyFixture { _, source, final in
            let fm = FileManager.default
            let sibling = URL(fileURLWithPath: source.path + ".partial")
            var warnings = [String]()
            let issue = BuildHints.publish(staging: source.path, final: final.path,
                                           volume: { _ in nil }, warning: { warnings.append($0) }) { _ in
                try fm.createDirectory(at: sibling, withIntermediateDirectories: false)
                try Data("foreign".utf8).write(to: sibling.appendingPathComponent("marker"))
            }
            XCTAssertNil(issue)
            XCTAssertFalse(fm.fileExists(atPath: source.path))
            XCTAssertEqual(marker(final), "new")
            XCTAssertEqual(marker(sibling), "foreign")
        }
    }

    func testCopyFolderReplacedAfterSwapSurvives() throws {
        try withCopyFixture { base, source, final in
            let fm = FileManager.default
            let partial = URL(fileURLWithPath: source.path + ".partial")
            let moved = base.appendingPathComponent("moved")
            var warnings = [String]()
            var temporary: URL?
            let issue = BuildHints.publish(staging: source.path, final: final.path,
                                           volume: { _ in nil }, warning: { warning in
                warnings.append(warning)
                // The new partial is encountered after the swap, before the copy folder is cleaned.
                guard warning.contains(partial.path), let temporary else { return }
                XCTAssertEqual(self.marker(final), "new")
                do {
                    try fm.moveItem(at: temporary, to: moved)
                    try fm.createDirectory(at: temporary, withIntermediateDirectories: false)
                    try Data("foreign".utf8).write(to: temporary.appendingPathComponent("marker"))
                } catch { XCTFail("Could not substitute the post-swap folder: \(error)") }
            }) { path in
                temporary = URL(fileURLWithPath: path).deletingLastPathComponent()
                try fm.createDirectory(at: partial, withIntermediateDirectories: false)
                try Data("partial".utf8).write(to: partial.appendingPathComponent("marker"))
            }
            let folder = try XCTUnwrap(temporary)
            XCTAssertNil(issue)
            XCTAssertEqual(marker(folder), "foreign")
            XCTAssertEqual(marker(partial), "partial")
            XCTAssertEqual(marker(final), "new")
            XCTAssertEqual(marker(moved.appendingPathComponent(final.lastPathComponent)), "old")
            XCTAssertEqual(warnings.count, 2)
            XCTAssertTrue(warnings.last?.contains(folder.path) == true)
        }
    }

    func testExistingOwnedPartialAndExternalSymlinkTarget() throws {
        try withCopyFixture { base, source, final in
            let fm = FileManager.default
            let partial = URL(fileURLWithPath: source.path + ".partial")
            let outside = base.appendingPathComponent("outside")
            try fm.createDirectory(at: outside, withIntermediateDirectories: false)
            try Data("keep".utf8).write(to: outside.appendingPathComponent("marker"))
            try fm.createDirectory(at: partial, withIntermediateDirectories: false)
            for dir in [partial, final] {
                try fm.createSymbolicLink(at: dir.appendingPathComponent("linked"), withDestinationURL: outside)
            }
            var warnings = [String]()
            let issue = BuildHints.publish(staging: source.path, final: final.path,
                                           volume: { _ in nil }, warning: { warnings.append($0) }) { _ in }
            XCTAssertNil(issue)
            XCTAssertTrue(warnings.isEmpty)
            XCTAssertEqual(marker(outside), "keep")
            XCTAssertEqual(marker(final), "new")
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: base.path).sorted(), ["game.app", "outside"])
        }
    }
}
