import Darwin
import Foundation
import XCTest
@testable import NativeTactics

final class InstalledOutputTests: XCTestCase {
    let fm = FileManager.default
    typealias ID = BuildHints.DirectoryID
    private func fixture(_ test: (URL, URL, URL) throws -> Void) throws {
        let root = fm.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("output-\(UUID().uuidString).noindex", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        let id = try ID(AT_FDCWD, root.path)
        defer {
            if (try? ID(AT_FDCWD, root.path)) == id { try? fm.removeItem(at: root) }
            else { XCTFail("Test root changed") }
        }
        let parent = root.appendingPathComponent("games", isDirectory: true)
        try fm.createDirectory(at: parent, withIntermediateDirectories: false)
        let ready = root.appendingPathComponent("next.app", isDirectory: true)
        try make(ready, "new")
        try test(root, parent.appendingPathComponent("game.app", isDirectory: true), ready)
    }
    private func make(_ url: URL, _ text: String) throws {
        try fm.createDirectory(at: url, withIntermediateDirectories: false)
        try Data(text.utf8).write(to: url.appendingPathComponent("marker"))
    }
    private func check(_ url: URL, _ text: String) {
        XCTAssertEqual(try Data(contentsOf: url.appendingPathComponent("marker")), Data(text.utf8))
    }
    private func publish(_ source: URL, _ app: URL, _ selection: BuildOutput, _ direct: Bool,
                         _ inspect: () throws -> Void = {}) -> String? {
        BuildHints.publish(staging: source.path, final: app.path, selection: selection,
                           volume: { _ in direct ? ("same" as NSString) : nil },
                           space: { _ in UInt64.max }) { _ in
            XCTAssertFalse(direct)
            try inspect()
        }
    }

    func testNormalCreateAndExchangeOnBothBranches() throws {
        for direct in [true, false] {
            for replacing in [true, false] {
                try fixture { _, app, source in
                    if replacing { try make(app, "old") }
                    let snapshot = try BuildOutput(app.path)
                    XCTAssertEqual(snapshot.replacesApp, replacing)
                    XCTAssertNil(publish(source, app, snapshot, direct))
                    check(app, "new")
                    XCTAssertFalse(fm.fileExists(atPath: source.path))
                    XCTAssertEqual(try fm.contentsOfDirectory(atPath: app.deletingLastPathComponent().path), ["game.app"])
                }
            }
        }
    }

    func testAnotherGameAppearsBeforePublishOrOldDisappears() throws {
        for direct in [true, false] {
            for state in 0...2 {
                try fixture { root, app, source in
                    if state > 0 { try make(app, "old") }
                    let snapshot = try BuildOutput(app.path)
                    let saved = root.appendingPathComponent("prior")
                    if state > 0 { try fm.moveItem(at: app, to: saved) }
                    if state < 2 { try make(app, "other") }
                    XCTAssertNotNil(publish(source, app, snapshot, direct))
                    if state > 0 { check(saved, "old") }
                    if state < 2 { check(app, "other") }
                    else { XCTAssertFalse(fm.fileExists(atPath: app.path)) }
                    check(source, "new")
                }
            }
        }
    }

    func testParentReplacementAndAliasRetarget() throws {
        try fixture { root, app, source in
            let parent = app.deletingLastPathComponent()
            let actual = root.appendingPathComponent("actual", isDirectory: true)
            let alias = root.appendingPathComponent("alias", isDirectory: true)
            try fm.createSymbolicLink(at: alias, withDestinationURL: parent)
            try make(app, "old")
            let snapshot = try BuildOutput(app.path)
            let via = try BuildOutput(alias.appendingPathComponent("game.app").path)
            try fm.moveItem(at: parent, to: actual)
            try fm.createDirectory(at: parent, withIntermediateDirectories: false)
            try fm.moveItem(at: actual.appendingPathComponent("game.app"), to: app)
            XCTAssertThrowsError(try snapshot.check(app.path))
            XCTAssertThrowsError(try via.check(via.path))
            XCTAssertNotNil(publish(source, app, snapshot, true))
            check(app, "old")
            check(source, "new")
        }
    }

    func testAbsentAncestorsAndNoClobber() throws {
        try fixture { root, app, source in
            let nested = root.appendingPathComponent("elsewhere/code/Demo.app")
            let create = try BuildOutput(nested.path)
            try create.check(nested.path)
            XCTAssertFalse(fm.fileExists(atPath: nested.deletingLastPathComponent().path))
            let ready = try create.prepareDirectory()
            XCTAssertNil(publish(source, nested, ready, true))
            check(nested, "new")
            XCTAssertThrowsError(try BuildOutput(nested.path, createOnly: true))
            let first = root.appendingPathComponent("newparent")
            let path = first.appendingPathComponent("child/game.app").path
            let intent = try BuildOutput(path)
            try fm.createSymbolicLink(at: first, withDestinationURL: app.deletingLastPathComponent())
            XCTAssertThrowsError(try intent.prepareDirectory())
            XCTAssertFalse(fm.fileExists(atPath: first.appendingPathComponent("child").path))
            try fm.createSymbolicLink(at: app, withDestinationURL: nested)
            XCTAssertThrowsError(try BuildOutput(app.path))
        }
    }

    func testChangeDuringCopyAndSharedReader() throws {
        for replace in [false, true] {
            try fixture { root, app, source in
                try make(app, "old")
                let snapshot = try BuildOutput(app.path)
                let fd = open(app.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                guard fd >= 0 else { throw BuildOutput.changed }
                defer { close(fd) }
                let saved = root.appendingPathComponent("moved")
                let result = publish(source, app, snapshot, false) {
                    if replace {
                        try self.fm.moveItem(at: app, to: saved)
                        try self.make(app, "other")
                    } else { XCTAssertEqual(flock(fd, LOCK_SH | LOCK_NB), 0) }
                }
                XCTAssertNotNil(result)
                check(source, "new")
                check(app, replace ? "other" : "old")
                if replace { check(saved, "old") }
                XCTAssertEqual(try fm.contentsOfDirectory(atPath: app.deletingLastPathComponent().path), ["game.app"])
            }
        }
    }

    func testBothObjectsMustBeAccountedForAfterSwap() throws {
        for victim in [true, false] {
            try fixture { root, app, stage in
                try make(app, "installed")
                let expected = try ID(AT_FDCWD, app.path)
                let moved = try ID(AT_FDCWD, stage.path)
                let folder = open(root.path, O_RDONLY | O_DIRECTORY)
                let parent = open(app.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY)
                defer { close(folder); close(parent) }
                func verify() throws {
                    try BuildHints.verifyExchange(from: stage, folder: folder, to: app, parent: parent,
                                                  ready: expected, replaced: moved)
                }
                try verify()
                let url = victim ? app : stage
                let other = root.appendingPathComponent("other")
                try fm.moveItem(at: url, to: other)
                try make(url, "foreign")
                XCTAssertThrowsError(try verify())
                check(url, "foreign")
                check(other, victim ? "installed" : "new")
            }
        }
    }

    func testUserConfirmationIsSingleUseAndBelongsToOneRequest() throws {
        try fixture { root, app, _ in
            try make(app, "old")
            let form = BuildRequest(keys: "", base: "test.nup", outDir: app.deletingLastPathComponent().path,
                                    appName: "game", workDirRoot: root.path, compat: .none, titleID: "one")
            let ok = try BuildApproval(form)
            XCTAssertEqual(try ok.confirm(form).titleID, form.titleID)
            XCTAssertThrowsError(try ok.confirm(form))
            for change in 0...5 {
                let pending = try BuildApproval(form)
                var edited = form
                switch change {
                case 0: edited.outDir = root.path
                case 1: edited.titleID = "another"
                case 2: edited.updateVersion = "4096"
                case 3: edited.checkoutOverride = "other"
                case 4: edited.dlc = ["pack"]
                default: edited.workDirRoot = "new-root"
                }
                XCTAssertThrowsError(try pending.confirm(edited))
                XCTAssertThrowsError(try pending.confirm(form))
            }
            let pending = try BuildApproval(form)
            try fm.moveItem(at: app, to: root.appendingPathComponent("different"))
            try make(app, "other")
            XCTAssertThrowsError(try pending.confirm(form))
            check(app, "other")
        }
    }
}
