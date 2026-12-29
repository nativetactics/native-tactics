import XCTest
import CryptoKit
@testable import NativeTactics

final class EngineKitTests: XCTestCase {
    private let signing = Curve25519.Signing.PrivateKey()
    private var trust: EngineKit.Trust {
        // Bundle.main identifies the XCTest runner. Exercise the specified release of the launcher.
        .init(publicKey: signing.publicKey.rawRepresentation,
              launcherVersion: ProcessInfo.processInfo.environment["KIT_LAUNCHER_VERSION"] ?? "0.4.39")
    }
    private var fixture: [String: Any] {
        let hash = String(repeating: "b", count: 64)
        return ["scope": "org.nativetactics.engine.stable.v1", "sequence": 21,
                "minimumLauncher": "0.4.9", "notes": "Test", "patchCount": 247,
                "upstream": String(repeating: "a", count: 40), "chain": "aabb00994433",
                "archiveBytes": 10, "archiveSHA256": hash, "patchRecipe": hash, "inventorySHA256": hash,
                "translatorSHA256": hash, "upstreamTranslatorSHA256": hash]
    }

    private func signed(_ data: Data, overriding: Data? = nil) throws -> Data {
        let sig = try signing.signature(for: data)
        return try JSONEncoder().encode(["payload": overriding ?? data, "signature": sig])
    }

    private func offer(_ changes: [String: Any] = [:], basedOn data: Data? = nil) throws -> EngineKit.Signed {
        var item = try data.map { try XCTUnwrap(JSONSerialization.jsonObject(with: $0) as? [String: Any]) } ?? fixture
        for (key, value) in changes { item[key] = value }
        return try trust.verify(signed(JSONSerialization.data(withJSONObject: item, options: .sortedKeys)))
    }

    private func fails<T>(_ error: EngineKit.Failure, _ body: @autoclosure () throws -> T,
                          file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try body(), file: file, line: line) {
            XCTAssertEqual($0 as? EngineKit.Failure, error, "actual \($0)", file: file, line: line)
        }
    }

    func testEnvelopeAndCompatibility() throws {
        let data = try JSONSerialization.data(withJSONObject: fixture, options: .sortedKeys)
        let bytes = try signed(data)
        let item = try trust.verify(bytes)
        XCTAssertEqual(item.kit.sequence, 21)
        XCTAssertEqual(item.kit.archiveURL.absoluteString,
                       "https://github.com/nativetactics/native-tactics/releases/download/engine-21/engine-21.zip")
        let missing = EngineKit.Trust(publicKey: Data(), launcherVersion: "9.0.0")
        fails(.noKey, try missing.verify(bytes))
        let other = EngineKit.Trust(publicKey: Curve25519.Signing.PrivateKey().publicKey.rawRepresentation,
                                    launcherVersion: "0.4.34")
        fails(.invalidSignature, try other.verify(bytes))
        fails(.invalidSignature, try trust.verify(signed(data, overriding: data + Data("\n".utf8))))
        fails(.invalidSignature, try trust.verify(Data(repeating: 32, count: EngineKit.maxFeedSize + 1)))
        let earlier = EngineKit.Trust(publicKey: signing.publicKey.rawRepresentation, launcherVersion: "0.4.35")
        var requiresUpdate = fixture
        requiresUpdate["minimumLauncher"] = "0.4.38"
        let newer = try signed(JSONSerialization.data(withJSONObject: requiresUpdate))
        fails(.incompatible("0.4.38"), try earlier.verify(newer))
        for change: [String: Any] in [["scope": "other"], ["sequence": -1], ["chain": "a"],
                                      ["patchRecipe": "../"], ["upstream": "main"], ["archiveBytes": 0],
                                      ["archiveBytes": EngineKit.maxArchiveSize + 1], ["patchCount": 0],
                                      ["translatorSHA256": "wrong"], ["minimumLauncher": "latest"]] {
            fails(.invalidManifest, try offer(change))
        }
    }

    func testRollbackDoesNotResetHighWaterMark() throws {
        let latest = try offer()
        let state = EngineKitStore.Selection(active: EngineKit.bundled, previous: latest.id,
                                             highest: 21, highestID: latest.id)
        try state.accepts(latest)
        try state.accepts(offer(["sequence": 22]))
        fails(.olderRelease, try state.accepts(offer(["sequence": 20])))
        fails(.olderRelease, try state.accepts(offer(["notes": "different payload"])))
    }

    func testBundledSequenceMatchesReviewedLayer() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let lock = root.appendingPathComponent("scripts/engine_kit_lock.json")
        // Review the sequence and the approved inputs together whenever the bundled layer changes.
        XCTAssertEqual(EngineKitStore.bundledSequence, 2026122803)
        XCTAssertEqual(try EngineKit.fingerprint(lock), EngineKitStore.bundledLockSHA256)
    }

    func testStaleChannelDoesNotOfferOrInstallADowngrade() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: base) }
        let store = EngineKitStore(base: base, trust: trust, bundledLayer: nil)
        let clean = try store.selection()
        let floor = EngineKitStore.bundledSequence
        let old = try offer(["sequence": floor - 1])
        let current = try offer(["sequence": floor])
        let next = try offer(["sequence": floor + 1])
        let absent = base.appendingPathComponent("missing.zip")
        XCTAssertEqual(try store.channelStatus(old, expected: clean), .noUpdate)
        XCTAssertEqual(try store.channelStatus(current, expected: clean), .available)
        XCTAssertEqual(try store.channelStatus(next, expected: clean), .available)
        fails(.olderRelease, try store.install(old, archive: absent, expected: clean))
        let forged = EngineKit.Signed(kit: old.kit, envelope: Data(), id: old.id)
        fails(.invalidSignature, try store.install(forged, archive: absent, expected: clean))
        XCTAssertEqual(try store.selection(), clean)
        XCTAssertFalse(fm.fileExists(atPath: base.appendingPathComponent("engine-selection.json").path))
        XCTAssertFalse(fm.fileExists(atPath: base.appendingPathComponent("Kits").path))

        for item in [old, current, next] {
            let state = EngineKitStore.Selection(active: item.id, highest: item.kit.sequence, highestID: item.id)
            XCTAssertEqual(try store.channelStatus(old, expected: state), .noUpdate)
            XCTAssertEqual(try store.channelStatus(item, expected: state), item == old ? .noUpdate : .current)
            let conflict = try offer(["sequence": item.kit.sequence, "notes": "different"])
            fails(.olderRelease, try store.channelStatus(conflict, expected: state))
        }
        let rolledBack = EngineKitStore.Selection(active: old.id, previous: current.id,
                                                 highest: floor, highestID: current.id)
        XCTAssertEqual(try store.channelStatus(current, expected: rolledBack), .available)
        XCTAssertEqual(try store.channelStatus(old, expected: rolledBack), .noUpdate)
    }

    func testCustomPathsAndRollbackPreferences() throws {
        let base = URL(fileURLWithPath: "/sample/Engine", isDirectory: true)
        let root = base.appendingPathComponent("Kits/\(try offer().id)")
        let original = base.appendingPathComponent("upstream-nxnative")
        let active = root.appendingPathComponent("upstream-nxnative")
        XCTAssertEqual(EngineLocator.resolveSelection(original, base: base, active: root).path, active.path)
        XCTAssertEqual(EngineLocator.resolveSelection(active, base: base, active: base).path, original.path)
        let current = EngineKitStore.Context(base: base, configured: active.path)
        XCTAssertTrue(current.managed)
        XCTAssertNotEqual(current, EngineKitStore.Context(base: URL(fileURLWithPath: "/other/Engine"), configured: active.path))
        let sharedPython = base.appendingPathComponent("venv").path
        XCTAssertTrue(PythonEnv.engineVenvRoots(active, managedBase: base).map(\.path).contains(sharedPython))
        for checkout in ["/sample/Engine2/upstream-nxnative", "/sample/Engine/Kits/local/derived-nxnative",
                         "/custom/derived-nxnative", "/sample/Engine/other", "/sample/Engine/Kits"] {
            let custom = URL(fileURLWithPath: checkout, isDirectory: true)
            XCTAssertEqual(EngineLocator.resolveSelection(custom, base: base, active: root), custom)
            XCTAssertFalse(EngineKitStore.Context(base: base, configured: custom.path).managed)
            XCTAssertLessThanOrEqual(PythonEnv.engineVenvRoots(custom, managedBase: base).count, 4)
        }
    }

    func testDownloadScope() throws {
        func reply(_ url: String, _ status: Int = 200) throws -> URLResponse {
            try XCTUnwrap(HTTPURLResponse(url: URL(string: url)!, statusCode: status,
                                          httpVersion: nil, headerFields: nil))
        }
        try EngineKit.checkResponse(reply(EngineKit.feed.absoluteString), feed: true)
        try EngineKit.checkResponse(reply("https://release-assets.githubusercontent.com/download"), feed: false)
        fails(.noRelease, try EngineKit.checkResponse(reply(EngineKit.feed.absoluteString, 404), feed: true))
        fails(.network, try EngineKit.checkResponse(reply("http://github.com/update"), feed: false))
        fails(.network, try EngineKit.checkResponse(reply("https://github.com.invalid/update"), feed: false))
        fails(.network, try EngineKit.checkResponse(reply("https://github.com/update", 404), feed: false))
    }

    func testInstallFailsWithoutChangingSelection() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: base, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: base) }
        let store = EngineKitStore(base: base, trust: trust, bundledLayer: nil, minimumSequence: 21)
        let state = try store.selection()
        let file = base.appendingPathComponent("broken.zip")
        try Data(repeating: 12, count: 10).write(to: file)
        fails(.archive, try store.install(offer(), archive: file, expected: state))
        fails(.archive, try store.install(offer(["archiveSHA256": EngineKit.fingerprint(file)]), archive: file, expected: state))
        fails(.noRollback, try store.rollBack(expected: state))
        XCTAssertEqual(try store.selection(), state)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: base.appendingPathComponent("Kits").path), [])
        try Data("{}".utf8).write(to: base.appendingPathComponent("engine-selection.json"))
        fails(.state, try store.activeRoot())
        fails(.state, try store.checkBuild(at: base.appendingPathComponent("upstream-nxnative")))
        try store.checkBuild(at: base.appendingPathComponent("other"))
    }

    func testSwitchWhilePreparing() throws {
        guard let path = ProcessInfo.processInfo.environment["KIT_TEST"] else {
            throw XCTSkip("Set KIT_TEST to a locally packaged engine fixture")
        }
        let input = URL(fileURLWithPath: path, isDirectory: true)
        let release = try trust.verify(signed(Data(contentsOf: input.appendingPathComponent("payload.json"))))
        let archive = input.appendingPathComponent("engine-\(release.kit.sequence).zip")
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = EngineKitStore(base: base, trust: trust, bundledLayer: nil, minimumSequence: release.kit.sequence)
        defer { try? fm.removeItem(at: base) }
        let before = try store.selection()
        var sameContext = true
        var blockedOtherWriter = false
        let report: (Double) -> Void = { progress in
            if progress == 0.96 { sameContext = false }
            if progress == 0.73 {
                do {
                    _ = try store.install(release, archive: archive, expected: before)
                    XCTFail("Simultaneous install succeeded")
                } catch EngineKit.Failure.busy { blockedOtherWriter = true }
                catch { XCTFail("Unexpected concurrent install result: \(error)") }
            }
        }
        fails(.changed, try store.install(release, archive: archive, expected: before,
                                          activateIf: { sameContext }, progress: report))
        XCTAssertTrue(blockedOtherWriter)
        XCTAssertFalse(sameContext)
        XCTAssertEqual(try store.selection(), before)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: base.appendingPathComponent("Kits").path), [])
    }

    /// Two actual releases, with separate upstream revisions, layers and translator builds.
    func testSwitchBetweenKits() throws {
        let env = ProcessInfo.processInfo.environment
        guard let first = env["KIT_TEST"], let second = env["KIT_NEXT"] else {
            throw XCTSkip("Set KIT_TEST and KIT_NEXT to two local fixtures")
        }
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: base, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: base) }
        func read(_ path: String) throws -> (EngineKit.Signed, URL) {
            let input = URL(fileURLWithPath: path, isDirectory: true)
            let item = try trust.verify(signed(Data(contentsOf: input.appendingPathComponent("payload.json"))))
            let archive = input.appendingPathComponent("engine-\(item.kit.sequence).zip")
            return (item, archive)
        }
        let (a, archiveA) = try read(first)
        let (b, archiveB) = try read(second)
        let oldLauncher = EngineKit.Trust(publicKey: signing.publicKey.rawRepresentation, launcherVersion: "0.4.34")
        if b.kit.minimumLauncher.compare("0.4.34", options: .numeric) == .orderedDescending {
            let bytes = try Data(contentsOf: URL(fileURLWithPath: second).appendingPathComponent("payload.json"))
            fails(.incompatible(b.kit.minimumLauncher), try oldLauncher.verify(signed(bytes)))
        }
        // A launcher upgrade changes the bundled floor, never the existing selection.
        let prior = EngineKitStore(base: base, trust: trust, bundledLayer: nil, minimumSequence: a.kit.sequence)
        let installedA = try prior.install(a, archive: archiveA, expected: prior.selection())
        let saved = try prior.selection()
        let patchUpdate = env["KIT_PATCH_ONLY"] == "1"
        let sameShaderChain = env["KIT_SAME_CHAIN"] == "1"
        XCTAssertFalse(patchUpdate && sameShaderChain, "Choose one upgrade scenario")
        XCTAssertGreaterThan(b.kit.sequence, a.kit.sequence)
        let store: EngineKitStore
        if patchUpdate {
            XCTAssertEqual(b.kit.sequence, EngineKitStore.bundledSequence)
            XCTAssertEqual(a.kit.upstream, b.kit.upstream)
            XCTAssertEqual(a.kit.chain, b.kit.chain)
            XCTAssertNotEqual(a.kit.patchRecipe, b.kit.patchRecipe)
            store = EngineKitStore(base: base, trust: trust, bundledLayer: nil)
            XCTAssertEqual(try store.channelStatus(a, expected: .init()), .noUpdate)
            XCTAssertEqual(try store.channelStatus(b, expected: .init()), .available)
        } else {
            XCTAssertNotEqual(a.kit.upstream, b.kit.upstream)
            if sameShaderChain {
                // Exercise a new upstream kit with the already shipped launcher and its existing floor.
                XCTAssertEqual(a.kit.chain, b.kit.chain)
                XCTAssertEqual(a.kit.translatorSHA256, b.kit.translatorSHA256)
                store = EngineKitStore(base: base, trust: trust, bundledLayer: nil, minimumSequence: a.kit.sequence)
            } else {
                XCTAssertNotEqual(a.kit.chain, b.kit.chain)
                store = EngineKitStore(base: base, trust: trust, bundledLayer: nil, minimumSequence: b.kit.sequence)
            }
        }
        XCTAssertEqual(try store.activeRoot(), installedA)
        if sameShaderChain {
            // The old release is current until the standalone kit is accepted.
            XCTAssertEqual(try store.channelStatus(a, expected: saved), .current)
            XCTAssertEqual(try store.install(a, archive: archiveA, expected: saved), installedA)
        } else {
            XCTAssertEqual(try store.channelStatus(a, expected: saved), .noUpdate)
            fails(.olderRelease, try store.install(a, archive: archiveA, expected: saved))
        }
        XCTAssertEqual(try store.selection(), saved)
        XCTAssertEqual(try store.channelStatus(b, expected: saved), .available)
        _ = try store.install(b, archive: archiveB, expected: saved)
        let current = try store.selection()
        XCTAssertEqual(try store.channelStatus(b, expected: current), .current)
        XCTAssertEqual(try store.channelStatus(a, expected: current), .noUpdate)
        fails(.olderRelease, try store.install(a, archive: archiveA, expected: current))
        XCTAssertEqual(try store.selection(), current)
        XCTAssertEqual(current.active, b.id)
        XCTAssertEqual(current.previous, a.id)
        let currentCheckout = store.directory(b.id).appendingPathComponent("upstream-nxnative")
        try withExtendedLifetime(try store.buildLease(for: currentCheckout)) { lease in
            XCTAssertNotNil(lease)
            XCTAssertNotNil(try store.buildLease(for: currentCheckout))
            fails(.busy, try store.rollBack(expected: current))
        }
        fails(.changed, try store.rollBack(expected: current, activateIf: { false }))
        XCTAssertEqual(try store.selection(), current)
        let target = try store.rollBack(expected: current)
        let previous = try store.selection()
        XCTAssertEqual(previous.active, a.id)
        XCTAssertEqual(previous.previous, b.id)
        XCTAssertEqual(previous.highestID, b.id)
        XCTAssertEqual(previous.highest, b.kit.sequence)
        fails(.olderRelease, try previous.accepts(a))
        let oldPath = store.directory(b.id).appendingPathComponent("upstream-nxnative")
        let resolved = EngineLocator.resolveSelection(oldPath, base: base, active: target)
        XCTAssertEqual(resolved.path, store.directory(a.id).appendingPathComponent("upstream-nxnative").path)
        try store.checkBuild(at: resolved)
        let back = try store.rollBack(expected: previous)
        XCTAssertEqual(try store.selection(), current)
        let derived = back.appendingPathComponent("derived-nxnative")
        let layer = back.appendingPathComponent("nt-host")
        let source = try XCTUnwrap(EngineBuildSource.capture(at: derived))
        let staging = base.appendingPathComponent("Fast update")
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        let staged = try FastHostUpdater.stageEngine(source, in: staging, patchLayer: layer, onLine: { _ in })
        XCTAssertEqual(staged.revision, b.kit.upstream)
        XCTAssertEqual(staged.patchRecipe, b.kit.patchRecipe)
        XCTAssertEqual(FastHostUpdater.expectedShaderChain(in: staged.root), b.kit.chain)
        // A later release retires only an intact, unselected two-versions-old kit.
        let input = URL(fileURLWithPath: second)
        let payload = try Data(contentsOf: input.appendingPathComponent("payload.json"))
        let archive = input.appendingPathComponent("engine-\(b.kit.sequence).zip")
        let c = try offer(["sequence": b.kit.sequence + 1], basedOn: payload)
        _ = try store.install(c, archive: archive, expected: current)
        XCTAssertFalse(fm.fileExists(atPath: store.directory(a.id).path))
        XCTAssertEqual(try store.selection().previous, b.id)
        let local = store.directory(b.id).appendingPathComponent("user-note.txt")
        try Data("keep".utf8).write(to: local)
        let d = try offer(["sequence": b.kit.sequence + 2], basedOn: payload)
        _ = try store.install(d, archive: archive, expected: store.selection())
        XCTAssertEqual(try store.selection().active, d.id)
        XCTAssertEqual(try store.selection().previous, c.id)
        XCTAssertEqual(try Data(contentsOf: local), Data("keep".utf8))
    }

    /// Run with KIT_TEST set to the engine_kit.py build output. No downloads or signing credentials.
    func testFullKitRoundTrip() throws {
        guard let path = ProcessInfo.processInfo.environment["KIT_TEST"] else {
            throw XCTSkip("Set KIT_TEST to a locally packaged engine fixture")
        }
        let input = URL(fileURLWithPath: path, isDirectory: true)
        let payload = try Data(contentsOf: input.appendingPathComponent("payload.json"))
        let release = try trust.verify(signed(payload))
        let archive = input.appendingPathComponent("engine-\(release.kit.sequence).zip")
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent("NT kit \(UUID().uuidString).noindex")
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: scratch) }

        let first = EngineKitStore(base: scratch.appendingPathComponent("seed"), trust: trust,
                                   bundledLayer: nil, minimumSequence: release.kit.sequence)
        let initial = try first.install(release, archive: archive, expected: first.selection())
        XCTAssertNil(try first.selection().previous)
        XCTAssertEqual(try first.activeRoot(), initial)
        let base = scratch.appendingPathComponent("Engine", isDirectory: true)
        try fm.moveItem(at: initial, to: base)
        let store = EngineKitStore(base: base, trust: trust, bundledLayer: base.appendingPathComponent("nt-host"),
                                   minimumSequence: release.kit.sequence)
        let old = try store.selection()
        let active = try store.install(release, archive: archive, expected: old)
        let installed = try store.selection()
        XCTAssertEqual(installed.previous, EngineKit.bundled)
        XCTAssertEqual(try store.activeRoot(), active)
        let upstream = active.appendingPathComponent("upstream-nxnative")
        let derived = active.appendingPathComponent("derived-nxnative")
        try store.checkBuild(at: upstream)
        try store.checkBuild(at: derived)
        let captured = try XCTUnwrap(EngineBuildSource.capture(at: derived))
        XCTAssertEqual(captured.patchRecipe, release.kit.patchRecipe)
        XCTAssertEqual(captured.revision, release.kit.upstream)
        XCTAssertEqual(FastHostUpdater.expectedShaderChain(in: derived), release.kit.chain)
        XCTAssertNotNil(EngineBuildSource.git(upstream, ["rev-list", "--count", "HEAD"]))
        fails(.changed, try store.rollBack(expected: old))
        let incorrect = try offer(["sequence": release.kit.sequence + 1,
                                   "chain": String(repeating: "0", count: 12)], basedOn: payload)
        fails(.chain, try store.install(incorrect, archive: archive, expected: installed))
        XCTAssertEqual(try store.selection(), installed)
        XCTAssertEqual(try store.rollBack(expected: installed), base)
        let back = try store.selection()
        XCTAssertEqual(try store.activeRoot(), base)
        XCTAssertEqual(back.highest, release.kit.sequence)
        XCTAssertEqual(try store.rollBack(expected: back), active)
        XCTAssertEqual(try store.selection(), installed)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: base.appendingPathComponent("Kits").path), [release.id])
        let edited = derived.appendingPathComponent("scripts/build_ipa_from_nsp.py")
        let original = try Data(contentsOf: edited)
        try (original + Data("\n# Edited after install".utf8)).write(to: edited)
        fails(.layer, try store.checkBuild(at: upstream))
        try original.write(to: edited)
        let bad = derived.appendingPathComponent(EngineKit.translator)
        try Data([0]).write(to: bad)
        fails(.chain, try store.checkBuild(at: upstream))
        XCTAssertEqual(try store.rollBack(expected: installed), base)
        fails(.chain, try store.rollBack(expected: store.selection()))
        XCTAssertEqual(try store.activeRoot(), base)
        XCTAssertEqual(try EngineKit.fingerprint(base.appendingPathComponent("derived-nxnative/" + EngineKit.translator)),
                       release.kit.translatorSHA256)
    }
}
