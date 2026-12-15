import Darwin
import Foundation
import XCTest
@testable import NativeTactics

/// Real directory swaps on a disposable volume layout. No network or cloud APIs.
final class CloudRecoveryTests: XCTestCase {
    private static let environmentLock = NSLock()
    private let fm = FileManager.default
    private typealias Context = CloudSync.SyncContext

    private struct Fixture {
        let title = "0100123456789000"
        let nx: Bool
        let first: Context
        let second: Context
        var root: URL { nx ? CloudSync.nxNativeTitleRoot(title) : CloudSync.titleRoot(title) }
        var relative: String {
            nx ? "save/progress.dat" : "profile/save/00000000000000000000000000000001/user/test.SAVE"
        }
        var file: URL { root.appendingPathComponent(relative) }
        func cloud(_ c: Context) -> URL {
            c.root.appendingPathComponent((nx ? "nxnative-saves/" : "saves/") + title)
        }
        func bytes(_ c: Context? = nil) throws -> Data {
            try Data(contentsOf: (c.map(cloud) ?? root).appendingPathComponent(relative))
        }
        func value(_ byte: UInt8) -> Data {
            if nx { return Data([byte]) }
            return Data("{\"myElements\":[{\"myNamespace\":\"test\",\"myData\":{\"v\":\(byte)}}]}".utf8)
        }
        func write(_ value: UInt8, _ time: TimeInterval) throws {
            try SecureStore.atomic(self.value(value), to: file)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: time)], ofItemAtPath: file.path)
        }
        @discardableResult func sync(_ direction: String, _ c: Context? = nil) throws -> Int {
            let context = c ?? first
            if nx { return try CloudSync.syncNxNativeTitle(title, direction: direction, ctx: context) }
            return try CloudSync.syncTitle(title, direction: direction, ctx: context)
        }
    }

    private func isolated(_ nx: Bool, _ body: (Fixture) throws -> Void) throws {
        Self.environmentLock.lock()
        defer { Self.environmentLock.unlock() }
        let tmp = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try SecureStore.privateDir(tmp)
        defer { try? fm.removeItem(at: tmp) }
        let support = tmp.appendingPathComponent("support")
        let saves = tmp.appendingPathComponent("local")
        let overrides = ["NT_DATA_DIR": support.path, "NATIVETACTICS_NXNATIVE_SAVES_DIR": saves.path,
                         "NATIVETACTICS_CLOUD_DIR": tmp.appendingPathComponent("mirror").path]
        let previous = ProcessInfo.processInfo.environment
        defer {
            for key in overrides.keys {
                if let value = previous[key] { setenv(key, value, 1) } else { unsetenv(key) }
            }
        }
        for (key, value) in overrides { guard setenv(key, value, 1) == 0 else { throw CloudError.invalid } }
        guard Paths.support.path == support.path, CloudSync.nxNativeSavesBase().path == saves.path else {
            throw CloudError.invalid
        }
        func openRoot(_ p: CloudProvider) throws -> Context {
            let u = tmp.appendingPathComponent(p.rawValue)
            try SecureStore.privateDir(u)
            let identity = try RootIdentity.of(u)
            let status = CloudStatus(enabled: true, provider: p)
            let fd = open(u.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard fd >= 0 else { throw CloudError.invalid }
            return Context(status: status, provider: p, root: u, rootFD: fd, rootID: identity,
                           scopeKey: CloudSync.scopeKey(u, status), isCanonicalDefaultICloud: false)
        }
        let a = try openRoot(.icloud)
        defer { close(a.rootFD) }
        let b = try openRoot(.googleDrive)
        defer { close(b.rootFD) }
        try body(Fixture(nx: nx, first: a, second: b))
    }

    func testMissingLocalNeverReplacesCloudAndPullRestores() throws {
        for nx in [true, false] {
            for direction in ["push", "pull", "auto"] {
                try isolated(nx) { f in
                    try f.write(1, 1000)
                    try f.sync("push")
                    try fm.removeItem(at: f.root)
                    XCTAssertEqual(try f.sync(direction), 0)
                    XCTAssertEqual(try f.bytes(f.first), f.value(1))
                    if direction == "push" {
                        XCTAssertFalse(fm.fileExists(atPath: f.file.path))
                        try f.sync("pull")
                    }
                    XCTAssertEqual(try f.bytes(), f.value(1))
                    try f.write(2, 2000)
                    try f.sync("push")
                    XCTAssertEqual(try f.bytes(f.first), f.value(2))
                    let manifest = try Data(contentsOf: f.cloud(f.first).appendingPathComponent("manifest.json"))
                    XCTAssertFalse(String(decoding: manifest, as: UTF8.self).contains("localRecoveryID"))
                }
            }
        }
    }

    func testMissingRemoteNeverClearsLocalAndPushRestores() throws {
        for nx in [true, false] {
            for direction in ["pull", "push", "auto"] {
                try isolated(nx) { f in
                    try f.write(1, 1000)
                    try f.sync("push")
                    try fm.removeItem(at: f.cloud(f.first))
                    XCTAssertEqual(try f.sync(direction), 0)
                    XCTAssertEqual(try f.bytes(), f.value(1))
                    if direction == "pull" {
                        XCTAssertFalse(fm.fileExists(atPath: f.cloud(f.first).path))
                        try f.sync("push")
                    }
                    XCTAssertEqual(try f.bytes(f.first), f.value(1))
                }
            }
        }
    }

    func testTwoProvidersAfterRestartKeepNewerSnapshotAndArchiveLoser() throws {
        for nx in [true, false] {
            for newestFirst in [true, false] {
                try isolated(nx) { f in
                    let a = newestFirst ? f.second : f.first
                    let b = newestFirst ? f.first : f.second
                    try f.write(1, 1000)
                    try f.sync("push", a)
                    try f.write(2, 2000)
                    try f.sync("push", b)
                    try fm.removeItem(at: f.root)
                    // Each call reopens history from disk, including the later exit push.
                    try f.sync("pull")
                    for direction in ["pull", "push"] {
                        XCTAssertThrowsError(try f.sync(direction, f.second)) {
                            XCTAssertEqual($0 as? CloudError, .recoveryConflict)
                        }
                    }
                    XCTAssertEqual(try f.bytes(), f.value(newestFirst ? 2 : 1))
                    XCTAssertEqual(try f.bytes(a), f.value(1))
                    XCTAssertEqual(try f.bytes(b), f.value(2))
                    XCTAssertEqual(try f.sync("auto", f.second), 1)
                    try f.sync("push")
                    XCTAssertEqual(try f.bytes(), f.value(2))
                    XCTAssertEqual(try f.bytes(a), f.value(2))
                    XCTAssertEqual(try f.bytes(b), f.value(2))
                    let prefix = nx ? "nxnative-conflicts/" : "conflicts/"
                    let folder = f.second.root.appendingPathComponent(prefix + f.title)
                    let saved = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                    XCTAssertEqual(saved.count, 1)
                    let loser = try XCTUnwrap(saved.first).appendingPathComponent(f.relative)
                    XCTAssertEqual(try Data(contentsOf: loser), f.value(1))
                    XCTAssertEqual(try f.sync("auto", a), 0)
                    XCTAssertEqual(try f.sync("auto", b), 0)
                }
            }
        }
    }

    func testIdenticalProvidersNeedNoConflict() throws {
        for nx in [true, false] {
            try isolated(nx) { f in
                try f.write(1, 1000)
                try f.sync("push")
                try f.sync("push", f.second)
                try fm.removeItem(at: f.root)
                try f.sync("auto")
                XCTAssertEqual(try f.sync("auto", f.second), 0)
                try f.write(2, 2000)
                try f.sync("push", f.second)
                XCTAssertEqual(try f.bytes(f.second), f.value(2))
            }
        }
    }

    func testMissingBothAndMalformedRemoteKeepLastBaseline() throws {
        for nx in [true, false] {
            try isolated(nx) { f in
                try f.write(1, 1000)
                try f.sync("push")
                let base = Paths.support.appendingPathComponent("cloud-state/\(f.first.scopeKey)-\(nx ? "nx-" : "")\(f.title).base.json")
                let before = try Data(contentsOf: base)
                try fm.removeItem(at: f.cloud(f.first).appendingPathComponent("manifest.json"))
                XCTAssertThrowsError(try f.sync("auto"))
                XCTAssertEqual(try f.bytes(), f.value(1))
                try fm.removeItem(at: f.cloud(f.first))
                try fm.removeItem(at: f.root)
                XCTAssertThrowsError(try f.sync("auto"))
                XCTAssertEqual(try Data(contentsOf: base), before)
            }
        }
    }

    func testLegacyAccountStubIsNotProgress() throws {
        try isolated(false) { f in
            let uid = f.root.appendingPathComponent("profile/account.uid")
            try SecureStore.atomic(Data(repeating: 1, count: 16), to: uid)
            try f.write(1, 1000)
            try f.sync("push")
            try fm.removeItem(at: f.file)
            try f.sync("pull")
            XCTAssertEqual(try f.bytes(), f.value(1))
            try fm.removeItem(at: f.file)
            try SecureStore.atomic(Data(repeating: 2, count: 16), to: uid)
            XCTAssertThrowsError(try f.sync("auto"))
            XCTAssertEqual(try f.bytes(f.first), f.value(1))
            XCTAssertFalse(fm.fileExists(atPath: f.file.path))
        }
    }

    func testInterruptedRestoreOnlyCommitsVerifiedBaseline() throws {
        for nx in [true, false] {
            try isolated(nx) { f in
                try f.write(1, 1000)
                try f.sync("push")
                try fm.removeItem(at: f.root)
                let key = "NATIVETACTICS_TEST_FAIL_AFTER_STAGE"
                let old = ProcessInfo.processInfo.environment[key]
                do {
                    defer { if let old { setenv(key, old, 1) } else { unsetenv(key) } }
                    setenv(key, "1", 1)
                    XCTAssertThrowsError(try f.sync("pull")) {
                        XCTAssertEqual($0 as? CloudError, .injected)
                    }
                }
                XCTAssertFalse(fm.fileExists(atPath: f.file.path))
                try f.sync("push")
                XCTAssertEqual(try f.bytes(f.first), f.value(1))
                try f.sync("auto")
                XCTAssertEqual(try f.bytes(), f.value(1))
                try f.write(2, 2000)
                try f.sync("push")
                XCTAssertEqual(try f.bytes(f.first), f.value(2))
            }
        }
    }

    func testRestoringFilteredTreeRetainsLocalOnlyData() throws {
        try isolated(true) { f in
            try f.write(1, 1000)
            try f.sync("push")
            try fm.removeItem(at: f.file)
            let localOnly = f.root.appendingPathComponent("save/state.bin")
            let cache = f.root.appendingPathComponent("save/cache/temp")
            try SecureStore.atomic(Data([77]), to: localOnly)
            try SecureStore.atomic(Data([99]), to: cache)
            try f.sync("auto")
            XCTAssertEqual(try f.bytes(), f.value(1))
            XCTAssertEqual(try Data(contentsOf: localOnly), Data([77]))
            XCTAssertEqual(try Data(contentsOf: cache), Data([99]))
            XCTAssertFalse(fm.fileExists(atPath: f.cloud(f.first).appendingPathComponent("save/state.bin").path))
        }
    }

    func testPartialChangesRemainAtomicAndZeroLengthStillCountsAsAFile() throws {
        try isolated(true) { f in
            let sidecar = f.root.appendingPathComponent("save/state.dat")
            let other = f.cloud(f.first).appendingPathComponent("save/state.dat")
            try f.write(1, 1000)
            try SecureStore.atomic(Data(), to: sidecar)
            try SecureStore.atomic(Data([5]), to: f.root.appendingPathComponent("save/second.dat"))
            try f.sync("auto")
            XCTAssertEqual(try Data(contentsOf: other), Data())
            try fm.removeItem(at: f.file)
            try f.sync("push")
            XCTAssertFalse(fm.fileExists(atPath: f.cloud(f.first).appendingPathComponent(f.relative).path))
            XCTAssertEqual(try Data(contentsOf: other), Data())
        }
    }

    func testProviderUnavailableBetweenPullAndPushPreservesDivergentMirror() throws {
        for nx in [true, false] {
            try isolated(nx) { f in
                try f.write(1, 1000)
                try f.sync("push")
                try f.write(2, 2000)
                try f.sync("push", f.second)
                try fm.removeItem(at: f.root)
                try f.sync("pull")
                try f.write(3, 3000)
                try f.sync("push")
                XCTAssertThrowsError(try f.sync("push", f.second)) {
                    XCTAssertEqual($0 as? CloudError, .recoveryConflict)
                }
                XCTAssertEqual(try f.bytes(), f.value(3))
                XCTAssertEqual(try f.bytes(f.second), f.value(2))
                XCTAssertEqual(try f.sync("auto", f.second), 1)
                XCTAssertEqual(try f.bytes(f.second), f.value(3))
            }
        }
    }

    func testOfflineLaunchAfterFailedFirstPullCannotReplacePriorSave() throws {
        for nx in [true, false] {
            try isolated(nx) { f in
                try f.write(1, 1000)
                try f.sync("push")
                try f.sync("push", f.second)
                try fm.removeItem(at: f.root)
                try CloudSync.withSyncLock(blocking: false) {
                    try CloudSaveHistory.protectOfflineStart(title: f.title, nxNative: nx)
                }
                try f.write(2, 2000)
                for provider in [f.first, f.second] {
                    XCTAssertThrowsError(try f.sync("push", provider)) {
                        XCTAssertEqual($0 as? CloudError, .recoveryConflict)
                    }
                    XCTAssertEqual(try f.bytes(provider), f.value(1))
                }
                XCTAssertEqual(try f.bytes(), f.value(2))
                XCTAssertEqual(try f.sync("auto"), 1)
                XCTAssertEqual(try f.bytes(f.first), f.value(2))
            }
        }
    }

    func testTruncationIsNotAnInstructionToDelete() throws {
        try isolated(true) { f in
            try f.write(1, 1000)
            try f.sync("push")
            try SecureStore.atomic(Data(), to: f.file)
            try f.sync("push")
            XCTAssertEqual(try f.bytes(f.first), f.value(1))
            try f.sync("auto")
            XCTAssertEqual(try f.bytes(), f.value(1))
        }
    }

    func testTwoUidStubsDoNotForgetPriorProgress() throws {
        try isolated(false) { f in
            let uid = f.root.appendingPathComponent("profile/account.uid")
            try SecureStore.atomic(Data(repeating: 1, count: 16), to: uid)
            try f.write(1, 1000)
            try f.sync("push")
            try fm.removeItem(at: f.file)
            let stub = try CloudSync.snapshot(f.root)
            let prior = try CloudSync.cloudSnapshot(f.title, ctx: f.first)
            _ = try CloudSync.cloudSet(f.title, stub, expectedRemote: prior.0, ctx: f.first)
            XCTAssertThrowsError(try f.sync("auto")) {
                XCTAssertEqual($0 as? CloudError, .changed)
            }
        }
    }

    func testOtherPlayerPlaceholderDoesNotBlockP1() throws {
        try isolated(true) { f in
            try f.write(1, 1000)
            try f.sync("push")
            try fm.removeItem(at: f.file)
            let placeholder = f.root.appendingPathComponent("save_user2/.progress.icloud")
            try SecureStore.atomic(Data([1]), to: placeholder)
            try f.sync("pull")
            XCTAssertEqual(try f.bytes(), f.value(1))
            XCTAssertEqual(try Data(contentsOf: placeholder), Data([1]))
        }
    }
}
