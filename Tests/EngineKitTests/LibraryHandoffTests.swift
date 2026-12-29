import Darwin
import Foundation
import XCTest
@testable import NativeTactics

/// Run this class alone in an offline XCTest process with a disposable home.
/// The fixture contains just a plist. Neither terminal callback opens an application.
final class LibraryHandoffTests: XCTestCase {
    private enum Change: Equatable {
        case replaceRow, hideInIndex, renameInPlist, swapDirectory, activity, removeAtOpen, aliasInIndex, staleEnd, liveEnd, reassigned, pull, freshPull, invalidIndex
        case hiddenEnd, hiddenReplacement, latePull, unrelatedInsert
    }

    func testHidingKeepsSessionButDoesNotAuthorizeLaunch() throws { try exercise(.hiddenEnd) }
    func testHidingDoesNotCreditReplacement() throws { try exercise(.hiddenReplacement) }
    func testLateBatchCannotWriteAnyRowsAfterReplacement() throws { try exercise(.latePull) }
    func testUnrelatedInsertDoesNotRebaseReplacement() throws { try exercise(.unrelatedInsert) }
    func testReplacedRowAfterPromptCannotBeActivated() throws { try exercise(.replaceRow) }
    func testHiddenIndexWhilePublishedRowLags() throws { try exercise(.hideInIndex) }
    func testDisplayNameChangedInSameDirectory() throws { try exercise(.renameInPlist) }
    func testNewDirectoryWithIdenticalMetadata() throws { try exercise(.swapDirectory) }
    func testFavoriteAndPlayTimeSurviveActivation() throws { try exercise(.activity) }
    func testSuccessDoesNotReAddRemovedShelfRow() throws { try exercise(.removeAtOpen) }

    func testHiddenAliasDuringConfirmationBlocksLaunch() throws { try exercise(.aliasInIndex) }
    func testEndOfPreviousSessionDoesNotCreditReplacement() throws { try exercise(.staleEnd) }
    func testActivityEditDoesNotDropElapsedTime() throws { try exercise(.liveEnd) }

    func testRecreatedCardInSameSecondIsNotOriginal() throws { try exercise(.reassigned) }

    func testCloudPullKeepsLocalChangesMadeDuringDownload() throws { try exercise(.pull) }
    func testCloudPullCreatesLocalIdentityOnce() throws { try exercise(.freshPull) }
    func testCloudPullRefusesUnreadableLocalIndex() throws { try exercise(.invalidIndex) }

    private func exercise(_ change: Change) throws {
        if Thread.isMainThread {
            try onMain(change)
        } else {
            try DispatchQueue.main.sync { try self.onMain(change) }
        }
    }

    private func onMain(_ change: Change) throws {
        let fm = FileManager.default
        let box = fm.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("nt-handoff-\(UUID().uuidString).noindex", isDirectory: true)
        try fm.createDirectory(at: box, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { XCTAssertNoThrow(try fm.removeItem(at: box)) }
        let support = box.appendingPathComponent("support", isDirectory: true)
        let cloud = box.appendingPathComponent("absent", isDirectory: true)
        let games = box.appendingPathComponent("fixtures", isDirectory: true)
        let overrides = [
            "NT_DATA_DIR": support.path,
            "NATIVETACTICS_CLOUD_DIR": cloud.path,
            "NATIVETACTICS_CLOUDSTORAGE_DIR": box.appendingPathComponent("empty-provider").path,
            "NATIVETACTICS_LIBRARY_ROOTS": games.path,
            "NATIVETACTICS_NXNATIVE_SAVES_DIR": box.appendingPathComponent("empty-slots").path
        ]
        let prior = overrides.keys.map { key -> (String, String?) in
            (key, getenv(key).map { String(cString: $0) })
        }
        defer {
            for (key, previous) in prior {
                if let previous { XCTAssertEqual(setenv(key, previous, 1), 0) }
                else { XCTAssertEqual(unsetenv(key), 0) }
            }
        }
        for (key, value) in overrides {
            guard setenv(key, value, 1) == 0 else { return XCTFail("Could not isolate fixture") }
        }
        func ownsFixture() -> Bool {
            Paths.envSupport == support.path && CloudSync.envCloudDir == cloud.path &&
            Paths.support.path == support.path && LibraryIndex.url.deletingLastPathComponent().path == support.path &&
            CloudSync.statusURL.deletingLastPathComponent().path == support.path
        }
        guard ownsFixture() else {
            return XCTFail("Refusing non-fixture data roots")
        }
        let disabled = CloudStatus(enabled: false, enabledProviders: [])
        try JSONEncoder().encode(disabled).write(to: CloudSync.statusURL, options: .atomic)
        guard !CloudSync.status().enabled, CloudSync.status().enabledProviders?.isEmpty == true,
              !fm.fileExists(atPath: cloud.path), CloudSync.appsDirectories().isEmpty else {
            return XCTFail("Expected disabled and unavailable cloud providers")
        }

        let app = games.appendingPathComponent("Sample.app", isDirectory: true)
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        let plist = contents.appendingPathComponent("Info.plist")
        let bundleID = "local.nativetactics.handoff.sample"
        func putName(_ displayName: String) throws {
            let metadata = ["CFBundleIdentifier": bundleID, "CFBundleExecutable": "NativeTactics",
                            "CFBundleDisplayName": displayName, "CFBundleName": "Sample"]
            try PropertyListSerialization.data(fromPropertyList: metadata, format: .xml, options: 0)
                .write(to: plist, options: .atomic)
        }
        try fm.createDirectory(at: contents, withIntermediateDirectories: true)
        try putName("Sample")
        var seed = try XCTUnwrap(LibraryIndex.detect(app.path))
        guard seed.path == app.path, seed.bundleID == bundleID, seed.titleID == nil,
              seed.engine == "macnativegames", !fm.fileExists(atPath: contents.appendingPathComponent("MacOS").path)
        else { return XCTFail("The plist-only fixture is not recognized") }
        seed.cloudOriginUnverified = true
        seed.addedAt = Date(timeIntervalSince1970: 1_000_000_000)
        try LibraryIndex.save([seed])
        let first = try XCTUnwrap(try LibraryIndex.load().first)
        if change == .hiddenEnd || change == .hiddenReplacement {
            var started = first
            started.localCardID = UUID()
            let request = try XCTUnwrap(ShelfRequest(started))
            var current = started
            current.favorite = true
            current.hidden = true
            current.lastPlayed = Date(timeIntervalSince1970: 999)
            current.playTimeSeconds = 13
            if change == .hiddenReplacement { current.localCardID = UUID() }
            try LibraryIndex.save([current])
            let add: (inout LibraryEntry) -> Void = { $0.addSession(seconds: 9, endedAt: Date(timeIntervalSince1970: 100)) }
            XCTAssertThrowsError(try LibraryIndex.updateActivity(for: request, add))
            if change == .hiddenEnd {
                try LibraryIndex.updateActivity(for: request, endingSession: true, add)
                current.playTimeSeconds = 22
            } else {
                XCTAssertThrowsError(try LibraryIndex.updateActivity(for: request, endingSession: true, add))
            }
            XCTAssertEqual(try LibraryIndex.load(), [current])
            return
        }
        if change == .latePull || change == .unrelatedInsert {
            let state = CloudSync.LibraryPass()
            state.observed = [first]
            var current = first
            current.localCardID = UUID()
            try LibraryIndex.save([current])
            var remote = first
            remote.hidden = true
            var other = first
            other.bundleID += ".other"
            other.path += ".other.app"
            if change == .unrelatedInsert {
                let added = try LibraryIndex.mergePulled([other], preserving: [], pass: state)
                XCTAssertEqual(added.count, 2)
                XCTAssertEqual(added[0], current)
                XCTAssertNotNil(added[1].localCardID)
                XCTAssertFalse(state.conflicted)
            }
            let previous = try Data(contentsOf: LibraryIndex.url)
            XCTAssertThrowsError(try LibraryIndex.mergePulled([other, remote], preserving: [], pass: state)) { error in
                XCTAssertEqual(error as? CloudError, .changed)
            }
            XCTAssertTrue(state.conflicted)
            XCTAssertEqual(try Data(contentsOf: LibraryIndex.url), previous)
            return
        }
        if change == .invalidIndex {
            let damaged = Data("invalid test row".utf8)
            try damaged.write(to: LibraryIndex.url, options: .atomic)
            XCTAssertThrowsError(try LibraryIndex.mergePulled([first], preserving: ["0100123456789ABC"]))
            XCTAssertEqual(try Data(contentsOf: LibraryIndex.url), damaged)
            return
        }
        if change == .pull || change == .freshPull {
            var remote = first
            remote.localCardID = UUID()
            remote.lastPlayed = Date(timeIntervalSince1970: 100)
            remote.playTimeSeconds = 700
            if change == .freshPull {
                try LibraryIndex.save([])
                let a = try XCTUnwrap(try LibraryIndex.mergePulled([remote], preserving: []).first)
                XCTAssertNotNil(a.localCardID)
                XCTAssertNotEqual(a.localCardID, remote.localCardID)
                XCTAssertNil(a.playTimeSeconds)
                remote.localCardID = UUID()
                remote.hidden = true
                remote.lastPlayed = Date(timeIntervalSince1970: 500)
                let b = try LibraryIndex.mergePulled([remote], preserving: [])
                XCTAssertEqual(b.count, 1)
                let other = try XCTUnwrap(b.first)
                XCTAssertEqual(other.localCardID, a.localCardID)
                XCTAssertTrue(other.hidden)
                XCTAssertEqual(other.lastPlayed, remote.lastPlayed)
                XCTAssertTrue(other.cloudSynced == true)
                XCTAssertNil(CloudSync.portable(other)["localCardID"])
                return
            }
            // The read completes first. The local edit lands before the incoming batch commits.
            var latest = first
            latest.engine = nil
            latest.localCardID = UUID()
            latest.favorite = true
            latest.playTimeSeconds = 12
            latest.lastPlayed = Date(timeIntervalSince1970: 200)
            try LibraryIndex.save([latest])
            let request = try XCTUnwrap(ShelfRequest(latest))
            let rows = try LibraryIndex.mergePulled([remote], preserving: ["0100123456789abc"])
            XCTAssertEqual(rows.count, 1)
            let saved = try XCTUnwrap(try LibraryIndex.load().first)
            XCTAssertEqual(saved.engine, "macnativegames")
            XCTAssertEqual(saved.localCardID, latest.localCardID)
            XCTAssertEqual(saved.lastPlayed, latest.lastPlayed)
            XCTAssertEqual(saved.playTimeSeconds, 12)
            XCTAssertTrue(saved.isFavorite)
            XCTAssertTrue(request.matches([saved]))
            XCTAssertTrue(LibraryIndex.preservedLegacyTitles().contains("0100123456789ABC"))
            var other = saved
            other.engine = "unrelated"
            XCTAssertFalse(request.matches([other]))
            remote.engine = "nxnative"
            XCTAssertEqual(try LibraryIndex.mergePulled([remote], preserving: []).count, 2)
            return
        }
        if change == .reassigned {
            // Legacy rows remain readable, without rewriting their identifiers.
            XCTAssertNil(first.localCardID)
            let legacy = try XCTUnwrap(ShelfRequest(first))
            try LibraryIndex.save([])
            let a = try XCTUnwrap(try LibraryIndex.add(app.path, cloudOriginUnverified: true).first)
            XCTAssertNotNil(a.localCardID)
            let request = try XCTUnwrap(ShelfRequest(a))
            let refresh = try XCTUnwrap(try LibraryIndex.add(app.path, cloudOriginUnverified: true).first)
            XCTAssertEqual(refresh.localCardID, a.localCardID)
            _ = try LibraryIndex.remove(app.path)
            let visible = try XCTUnwrap(try LibraryIndex.add(app.path, cloudOriginUnverified: true).first)
            XCTAssertFalse(visible.hidden)
            XCTAssertEqual(visible.localCardID, a.localCardID)
            try LibraryIndex.save([])
            var b = try XCTUnwrap(try LibraryIndex.add(app.path, cloudOriginUnverified: true).first)
            b.addedAt = a.addedAt
            XCTAssertNotNil(b.localCardID)
            XCTAssertNotEqual(a.localCardID, b.localCardID)
            var identical = b
            identical.localCardID = a.localCardID
            XCTAssertTrue(ShelfRequest.sameCard(a, identical))
            XCTAssertFalse(ShelfRequest.sameCard(a, b))
            try LibraryIndex.save([b])
            XCTAssertThrowsError(try LibraryIndex.updateActivity(for: request) { $0.playTimeSeconds = 12 })
            b.addedAt = first.addedAt
            try LibraryIndex.save([b])
            XCTAssertThrowsError(try LibraryIndex.updateActivity(for: legacy) { $0.playTimeSeconds = 12 })
            XCTAssertEqual(try LibraryIndex.load(), [b])
            return
        }
        if change == .staleEnd || change == .liveEnd {
            let request = try XCTUnwrap(ShelfRequest(first))
            var latest = first
            latest.favorite = true
            latest.playTimeSeconds = 13
            if change == .staleEnd { latest.addedAt = latest.addedAt.addingTimeInterval(1) }
            try LibraryIndex.save([latest])
            let add: (inout LibraryEntry) -> Void = { $0.addSession(seconds: 9, endedAt: first.addedAt) }
            if change == .liveEnd {
                try LibraryIndex.updateActivity(for: request, add)
                latest.playTimeSeconds = 22
                latest.lastPlayed = first.addedAt
            } else {
                XCTAssertThrowsError(try LibraryIndex.updateActivity(for: request, add))
            }
            XCTAssertEqual(try LibraryIndex.load(), [latest])
            return
        }
        let directory = try RootIdentity.of(app)
        let store = LibraryStore()
        // Wait for the real initial queue read and its main-thread publication, not a sleep.
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        while store.cardCache[first.path] == nil && ProcessInfo.processInfo.systemUptime < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        guard store.entries == [first], store.canUseLocalShelfApp(first),
              store.visibleEntries().contains(first), first.cloudOriginUnverified == true else {
            return XCTFail("Initial shelf publication missing or filtered")
        }
        let done = expectation(description: "play completion")
        done.assertForOverFulfill = true
        var events: [String] = []
        store.play(first, open: { url in
            XCTAssertTrue(Thread.isMainThread)
            events.append("open")
            guard ownsFixture(), change == .removeAtOpen, url.path == app.path else {
                XCTFail("Unexpected request to open")
                return false
            }
            do {
                try CloudSync.withSyncLock(blocking: false) { XCTFail("Expected held launch lock") }
            } catch CloudError.busy {
                // Same check as the existing unverified-origin self-test.
            } catch {
                XCTFail("Unexpected lock error")
                return false
            }
            do {
                // Removal really drops this row. LibraryIndex.remove alone would leave a tombstone.
                try LibraryIndex.save([])
                store.entries = []
                store.cardCache = [:]
                return true
            } catch {
                XCTFail("Fixture removal failed")
                return false
            }
        }, activateExisting: { url in
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertEqual(url.path, app.path)
            events.append("activate")
            return ownsFixture() && change == .activity
        }, confirmUnverified: {
            XCTAssertTrue(Thread.isMainThread)
            events.append("confirm")
            guard ownsFixture() else {
                XCTFail("Expired test scope")
                return false
            }
            do {
                switch change {
                case .replaceRow:
                    var other = first
                    other.bundleID = "local.nativetactics.handoff.replacement"
                    store.entries = [other] // The disk still contains the original row.
                case .hideInIndex:
                    let now = try LibraryIndex.remove(first.path)
                    XCTAssertEqual(now.first?.hidden, true)
                    XCTAssertEqual(store.entries, [first]) // The main queue still sees it.
                case .renameInPlist:
                    try putName("Other name")
                    XCTAssertEqual(try RootIdentity.of(app), directory)
                    XCTAssertEqual(LibraryIndex.detect(app.path)?.title, "Other name")
                case .swapDirectory:
                    let held = box.appendingPathComponent("retired.noindex", isDirectory: true)
                    try fm.moveItem(at: app, to: held)
                    try fm.copyItem(at: held, to: app)
                    XCTAssertNotEqual(try RootIdentity.of(app), directory)
                    XCTAssertEqual(try Data(contentsOf: plist),
                                   try Data(contentsOf: held.appendingPathComponent("Contents/Info.plist")))
                case .activity:
                    var updated = first
                    updated.favorite = true
                    updated.playTimeSeconds = 123
                    try LibraryIndex.save([updated])
                    store.entries = [updated]
                case .aliasInIndex:
                    let alias = games.appendingPathComponent("Alias.app")
                    try fm.createSymbolicLink(at: alias, withDestinationURL: app)
                    var other = first
                    other.path = alias.path
                    other.hidden = true
                    try LibraryIndex.save([first, other])
                    XCTAssertEqual(store.entries, [first])
                case .removeAtOpen:
                    break
                case .staleEnd, .liveEnd, .reassigned, .pull, .freshPull, .invalidIndex,
                     .hiddenEnd, .hiddenReplacement, .latePull, .unrelatedInsert:
                    XCTFail("No UI expected")
                }
                return true // Never mistake the user's cancellation for a guard refusal.
            } catch {
                XCTFail("Fixture change failed")
                return false
            }
        }, completion: {
            XCTAssertTrue(Thread.isMainThread)
            events.append("finish")
            done.fulfill()
        })
        wait(for: [done], timeout: 10)
        guard events.last == "finish", ownsFixture() else { return XCTFail("No terminal handoff") }
        XCTAssertNoThrow(try CloudSync.withSyncLock(blocking: false) {})
        let rows = try LibraryIndex.load()
        switch change {
        case .activity:
            XCTAssertEqual(events, ["confirm", "activate", "finish"])
            XCTAssertEqual(rows.count, 1)
            XCTAssertEqual(rows.first?.favorite, true)
            XCTAssertEqual(rows.first?.playTimeSeconds, 123)
            XCTAssertNotNil(rows.first?.lastPlayed)
            XCTAssertEqual(store.entries, rows)
            XCTAssertNil(store.message)
            XCTAssertEqual(store.pendingCountForTest, 0)
        case .removeAtOpen:
            XCTAssertEqual(events, ["confirm", "activate", "open", "finish"])
            XCTAssertTrue(rows.isEmpty)
            XCTAssertTrue(store.entries.isEmpty)
            XCTAssertTrue(fm.fileExists(atPath: app.path))
            // A successful synthetic open sends no NSWorkspace launch notification.
        default:
            XCTAssertEqual(events, ["confirm", "finish"])
            XCTAssertEqual(store.pendingCountForTest, 0)
            XCTAssertEqual(rows.count, change == .aliasInIndex ? 2 : 1)
            XCTAssertNil(rows.first?.lastPlayed)
            XCTAssertEqual(rows.first?.hidden, change == .hideInIndex)
        }
    }
}
