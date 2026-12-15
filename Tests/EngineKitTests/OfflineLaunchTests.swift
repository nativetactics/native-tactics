import AppKit
import XCTest
@testable import NativeTactics

final class OfflineLaunchTests: XCTestCase {
    private let fm = FileManager.default
    private let id = "0100000000000001"
    private var root: URL!
    private var app: URL { root.appendingPathComponent("synthetic") }
    private var entry: LibraryEntry {
        LibraryEntry(path: app.path, title: "Test", bundleID: "test.fixture", titleID: id, engine: "nxnative")
    }

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        if let root { try fm.removeItem(at: root) }
    }

    private func put(_ path: String, _ text: String = "value") throws {
        let file = root.appendingPathComponent(path)
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    private func plan(user: String? = nil) -> LibraryStore.OfflinePlan {
        LibraryStore.offlinePlan(entry, pullFailed: true, profiles: { _ in
            try ManualSaveProfiles.read(app: self.app, titleRoot: self.root, savedUser: user)
        }, titleRoot: { _ in self.root })
    }

    private func needsConsent(user: String? = nil) -> Bool { plan(user: user).ask }

    func testMissingEmptyAndLocalOnlyProgress() throws {
        XCTAssertTrue(needsConsent())
        try fm.createDirectory(at: root.appendingPathComponent("save"), withIntermediateDirectories: false)
        XCTAssertTrue(needsConsent())
        try put("save/empty.dat", "")
        for path in [".DS_Store", "slot.icloud", "logs/test.log", "cache/file", "state.work/slot", "slot.lock"] {
            try put("save/" + path)
        }
        XCTAssertTrue(needsConsent())
        try put("save/profile/slot.bin")
        XCTAssertFalse(needsConsent())
        XCTAssertEqual(plan().protect?.title, id)
        try put("save/profile/progress.dat")
        XCTAssertNil(plan().protect)
        XCTAssertFalse(needsConsent())
    }

    func testExplicitChoiceOutsideCloud() throws {
        try put("save.users", "nxnative-users-1 3\n")
        try put("save_user2/slot.dat")
        XCTAssertTrue(needsConsent(user: "1"))
        XCTAssertFalse(needsConsent(user: "2"))
        XCTAssertNil(plan(user: "2").protect)
        XCTAssertFalse(plan(user: "2").participates)
        try put("env.txt", "DM_USER=2\n")
        XCTAssertFalse(needsConsent(user: "1"))
        try fm.removeItem(at: root.appendingPathComponent("save_user2/slot.dat"))
        XCTAssertFalse(needsConsent(user: "1"))
        try put("env.txt", "DM_SAVE=separate\nDM_USER=1\n")
        XCTAssertFalse(needsConsent())
    }

    func testCustomRootWithUnselectedUserIsOutsideCloud() throws {
        try put("env.txt", "DM_SAVE=separate\n")
        try put("separate.users", "nxnative-users-1 3\n")
        XCTAssertFalse(needsConsent())
    }

    func testUncertainOrLinkedSlotDoesNotSilentlyStart() throws {
        try put("save.users", "nxnative-users-1 3\n")
        XCTAssertTrue(needsConsent())
        try put("other/slot.dat")
        try fm.createSymbolicLink(at: root.appendingPathComponent("save"), withDestinationURL: root.appendingPathComponent("other"))
        XCTAssertTrue(needsConsent(user: "1"))
        try put("save.users", "invalid")
        XCTAssertTrue(needsConsent(user: "1"))
    }

    func testSuccessSkipsProfileLookup() {
        let unexpected: (LibraryEntry) throws -> ManualSaveProfiles = { _ in
            XCTFail("No save inspection expected")
            throw CloudError.invalid
        }
        XCTAssertFalse(LibraryStore.offlinePlan(entry, pullFailed: false, profiles: unexpected).ask)
    }

    func testOnlyExplicitSecondButtonAllowsStartingFresh() {
        XCTAssertTrue(LibraryStore.allowOfflineLaunch(ifNeeded: false) { XCTFail("Unexpected prompt"); return .cancel })
        XCTAssertFalse(LibraryStore.allowOfflineLaunch(ifNeeded: true) { .alertFirstButtonReturn })
        XCTAssertFalse(LibraryStore.allowOfflineLaunch(ifNeeded: true) { .cancel })
        XCTAssertFalse(LibraryStore.allowOfflineLaunch(ifNeeded: true) { .abort })
        XCTAssertTrue(LibraryStore.allowOfflineLaunch(ifNeeded: true) { .alertSecondButtonReturn })
    }
}
