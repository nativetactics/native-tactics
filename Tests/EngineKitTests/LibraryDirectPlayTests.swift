import Darwin
import Foundation
import XCTest
@testable import NativeTactics

/// Isolated, serial XCTest process with a disposable home and no network.
/// The only bundles created here are directories containing one metadata file.
final class LibraryDirectPlayTests: XCTestCase {
    private enum Case: Equatable { case unlisted, listed, failure, stale }

    func testWizardOpensUnlistedPathAndAddsItOnce() throws { try exercise(.unlisted) }
    func testWizardOpensListedPathAndPreservesActivity() throws { try exercise(.listed) }
    func testWizardReportsOpenFailureAndClearsPending() throws { try exercise(.failure) }
    func testWizardRejectsStaleBundleIDBeforeActivation() throws { try exercise(.stale) }

    private func exercise(_ scenario: Case) throws {
        if Thread.isMainThread {
            try onMain(scenario)
        } else {
            try DispatchQueue.main.sync { try self.onMain(scenario) }
        }
    }

    private func onMain(_ scenario: Case) throws {
        let fm = FileManager.default
        let box = fm.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("nt-direct-\(UUID().uuidString).noindex", isDirectory: true)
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

        func fixture(_ name: String) throws -> LibraryEntry {
            let app = games.appendingPathComponent(name + ".app", isDirectory: true)
            let contents = app.appendingPathComponent("Contents", isDirectory: true)
            try fm.createDirectory(at: contents, withIntermediateDirectories: true)
            let bundle = "local.nativetactics.direct." + name.lowercased()
            let metadata = ["CFBundleIdentifier": bundle, "CFBundleExecutable": "NativeTactics",
                            "CFBundleDisplayName": name, "CFBundleName": name]
            try PropertyListSerialization.data(fromPropertyList: metadata, format: .xml, options: 0)
                .write(to: contents.appendingPathComponent("Info.plist"), options: .atomic)
            var entry = try XCTUnwrap(LibraryIndex.detect(app.path))
            guard entry.path == app.path, entry.bundleID == bundle, entry.titleID == nil,
                  entry.engine == "macnativegames", !CloudAppStore.hasUnverifiedOrigin(at: app),
                  try fm.contentsOfDirectory(atPath: contents.path) == ["Info.plist"] else {
                throw LibraryError.invalidApp
            }
            entry.addedAt = Date(timeIntervalSince1970: 1_000_000_000)
            return entry
        }

        let other = try fixture("Other")
        let built = try fixture("Built")
        let path: String = built.path
        var recorded = built
        recorded.favorite = true
        recorded.playTimeSeconds = 64
        recorded.lastPlayed = Date(timeIntervalSince1970: 1_000_000_100)
        if scenario == .failure { recorded.cloudOriginUnverified = true }
        if scenario == .stale { recorded.bundleID = "local.nativetactics.direct.previous" }
        let initial = scenario == .unlisted ? [other] : [other, recorded]
        try LibraryIndex.save(initial)
        let before = try LibraryIndex.load()
        XCTAssertEqual(before, initial)

        let store = LibraryStore()
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        while store.cardCache[other.path] == nil && ProcessInfo.processInfo.systemUptime < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        guard store.entries == before, store.cardCache[other.path] != nil,
              (store.cardCache[path] == nil) == (scenario == .unlisted) else {
            return XCTFail("Initial library was not published")
        }
        store.selection = other.path
        let done = expectation(description: "wizard path completed once")
        done.assertForOverFulfill = true
        var events: [String] = []
        store.play(path, open: { url in
            XCTAssertTrue(Thread.isMainThread)
            events.append("open")
            guard ownsFixture(), url.path == path, scenario != .stale else {
                XCTFail("Unexpected direct-open target")
                return false
            }
            do {
                try CloudSync.withSyncLock(blocking: false) { XCTFail("Launch lock was not held") }
            } catch CloudError.busy {
                // Successful probe of the existing nonblocking lock contract.
            } catch {
                XCTFail("Unexpected launch lock error")
                return false
            }
            return scenario != .failure
        }, activateExisting: { url in
            XCTAssertTrue(Thread.isMainThread)
            events.append("activate")
            XCTAssertEqual(url.path, path)
            return false
        }, confirmUnverified: {
            XCTAssertTrue(Thread.isMainThread)
            events.append("confirm")
            return ownsFixture() && scenario == .failure
        }, completion: {
            XCTAssertTrue(Thread.isMainThread)
            events.append("finish")
            done.fulfill()
        })
        wait(for: [done], timeout: 10)
        guard events.last == "finish", ownsFixture() else { return XCTFail("Incomplete direct play") }
        XCTAssertNoThrow(try CloudSync.withSyncLock(blocking: false) {})
        let after = try LibraryIndex.load()
        XCTAssertEqual(store.entries, after)
        XCTAssertEqual(after.filter { $0.path == other.path }, [other])
        switch scenario {
        case .unlisted, .listed:
            XCTAssertEqual(events, ["activate", "open", "finish"])
            XCTAssertNil(store.message)
            XCTAssertEqual(after.count, 2)
            let matches = after.filter { $0.path == path }
            XCTAssertEqual(matches.count, 1)
            let row = try XCTUnwrap(matches.first)
            XCTAssertEqual(row.title, built.title)
            XCTAssertEqual(row.bundleID, built.bundleID)
            XCTAssertEqual(row.engine, built.engine)
            XCTAssertNil(row.titleID)
            let played = try XCTUnwrap(row.lastPlayed)
            if scenario == .listed {
                XCTAssertGreaterThan(played, try XCTUnwrap(recorded.lastPlayed))
                var expected = recorded
                expected.lastPlayed = played
                XCTAssertEqual(row, expected)
            }
            // A successful open stub does not send an actual system launch notification.
        case .failure:
            XCTAssertEqual(events, ["confirm", "activate", "open", "finish"])
            XCTAssertEqual(store.message, LibraryError.launchFailed.localizedDescription)
            XCTAssertEqual(store.pendingCountForTest, 0)
            XCTAssertEqual(after, before)
        case .stale:
            XCTAssertEqual(events, ["finish"])
            XCTAssertTrue(store.message == LibraryError.invalidApp.localizedDescription ||
                          store.message == LibraryError.appChanged.localizedDescription)
            XCTAssertEqual(store.pendingCountForTest, 0)
            XCTAssertEqual(after, before)
        }
    }
}
