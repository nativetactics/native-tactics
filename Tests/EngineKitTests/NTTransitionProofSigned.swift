import CryptoKit
import Foundation
import XCTest
@testable import NativeTactics

/// End-to-end proof, including the actual signed selection store. All keys and paths are temporary.
final class NTTransitionProofSigned: XCTestCase {
    let title = "0100D0B00FB74000"
    let child = "0100D0B00FB74001"
    let lego = "010085500130A000"
    let rev = String(repeating: "a", count: 40)
    let dummyHash = String(repeating: "b", count: 64)
    let chain = "aabb00994433"
    let key = Curve25519.Signing.PrivateKey()

    private func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func write(_ data: Data, _ path: URL) throws {
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: path, options: .atomic)
    }

    private func create(_ store: EngineKitStore, _ seq: Int, change: String, alias: Bool = false,
                        shared: Bool = false, fixedProfile: Bool = false) throws -> EngineKit.Signed {
        let item = "games/\(change)/game.tsv"
        var copies = [["src": item, "dst": "dm/" + item]]
        if alias { copies.append(["src": item, "dst": "dm/shared.tsv"]) }
        let patch = try JSONSerialization.data(withJSONObject: ["copy_into": copies], options: .sortedKeys)
        let profile = Data("title_id\t\(change)\nquality\t\(fixedProfile ? 0 : seq)\n".utf8)
        let stamp = Data("""
        upstream=\(rev)
        layer=nt-host-v1
        patch sample.json sha256=\(digest(patch))
        payload \(item) sha256=\(digest(profile))
        """.utf8)
        let recipe = try XCTUnwrap(SelectiveProfileUpdate.ParsedHostStamp.parse(data: stamp))
        var files: [String: Data] = [
            "nt-host/apply_nt_host.py": Data("# fixture".utf8),
            "nt-host/patches/sample.json": patch,
            "nt-host/" + item: profile,
            "derived-nxnative/.nt-host-stamp": stamp,
            "derived-nxnative/scripts/build_ipa_from_nsp.py": Data((shared ? "changed" : "fixed").utf8),
            "derived-nxnative/dm/games/\(title)/game.tsv": Data("title_id\t\(title)\nprograms\t1=\(child)\n".utf8),
            "derived-nxnative/dm/games/\(child)/game.tsv": Data("title_id\t\(child)\nprogram_of\t\(title)\n".utf8)
        ]
        files["derived-nxnative/dm/" + item] = profile
        let inventory = try JSONEncoder().encode(files.mapValues(digest))
        let payload = try JSONSerialization.data(withJSONObject: [
            "scope": "org.nativetactics.engine.stable.v1", "sequence": seq, "minimumLauncher": "0.4.9",
            "notes": "Test", "patchCount": 1, "upstream": rev, "chain": chain, "archiveBytes": 10,
            "archiveSHA256": dummyHash, "patchRecipe": recipe.recipe, "inventorySHA256": digest(inventory),
            "translatorSHA256": dummyHash, "upstreamTranslatorSHA256": dummyHash
        ])
        let blob = try JSONEncoder().encode(["payload": payload, "signature": key.signature(for: payload)])
        let release = try store.trust.verify(blob)
        let dir = store.directory(release.id)
        files["inventory.json"] = inventory
        files["release.json"] = blob
        for (path, data) in files { try write(data, dir.appendingPathComponent(path)) }
        return release
    }

    func testDiagnosticVersionsFollowEachHostReceipt() throws {
        let fm = FileManager.default
        // XCTest can use /var as a TMPDIR alias. Receipt reads forbid symlinks
        // in every path component, including /var. Use this test product's physical directory.
        let products = Bundle(for: NTTransitionProofSigned.self).bundleURL.deletingLastPathComponent().resolvingSymlinksInPath()
        let root = products.appendingPathComponent("diagnostic-" + UUID().uuidString + ".noindex", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let store = EngineKitStore(base: root, trust: .init(publicKey: key.publicKey.rawRepresentation,
                                                          launcherVersion: "0.4.36"), bundledLayer: nil)
        let old = try create(store, 10, change: lego)
        let new = try create(store, 11, change: lego)
        let choice = EngineKitStore.Selection(active: new.id, previous: old.id, highest: 11, highestID: new.id)
        try write(try JSONEncoder().encode(choice), root.appendingPathComponent("engine-selection.json"))
        let selected = DiagnosticReport.selectedNXNative(store: store, managed: true)
        XCTAssertEqual(selected["kit_sequence"] as? Int, 11)
        XCTAssertNil(DiagnosticReport.selectedNXNative(store: store, managed: false)["kit_id"])
        let marker = "PrivateFixtureMarker"
        func fixture(_ name: String, _ id: String, _ kit: EngineKit.Signed?) throws -> LibraryEntry {
            let app = root.appendingPathComponent(marker + name + ".app")
            let plist = ["DMTitleID": id, "DMHostEngineCommit": rev, "CFBundleDisplayName": marker]
            try write(try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0),
                      app.appendingPathComponent("Contents/Info.plist"))
            try write(Data(name.utf8), app.appendingPathComponent("Contents/MacOS/dmhost"))
            try fm.createDirectory(at: app.appendingPathComponent("Contents/Resources/dm"), withIntermediateDirectories: true)
            let engine = BuildReceiptEngineContext(upstreamSHA: rev, engineKitID: kit?.id,
                patchRecipe: kit?.kit.patchRecipe, hostProfileSHA256: dummyHash, engineRoot: nil)
            try BuildReceiptStore.updateForFastHost(app: app, hostEngine: engine, prior: nil)
            return LibraryEntry(path: app.path, title: marker, bundleID: marker, titleID: id, engine: "nxnative")
        }
        func build(_ entry: LibraryEntry) throws -> [String: Any] {
            let row = DiagnosticReport.gameSummary(entry, store: store)
            let text = String(decoding: try JSONSerialization.data(withJSONObject: row), as: UTF8.self)
            XCTAssertFalse(text.contains(marker) || text.contains(dummyHash) || text.contains(root.lastPathComponent))
            return try XCTUnwrap(row["host_build"] as? [String: Any])
        }
        let a = try fixture("first", title, old)
        let b = try fixture("second", child, new)
        let legacy = try fixture("legacy", lego, nil)
        XCTAssertEqual(try build(a)["kit_sequence"] as? Int, 10)
        XCTAssertEqual(try build(a)["receipt_kit_id"] as? String, old.id)
        XCTAssertEqual(try build(a)["kit_status"] as? String, "signed_manifest")
        XCTAssertEqual(try build(a)["dmhost_sha256"] as? String, digest(Data("first".utf8)))
        XCTAssertEqual(try build(b)["kit_sequence"] as? Int, 11)
        XCTAssertEqual(try build(legacy)["receipt_kit_id"] as? String, "unknown")
        XCTAssertEqual(try build(legacy)["kit_status"] as? String, "unknown")
        XCTAssertNil(try build(legacy)["kit_sequence"])
        try fm.removeItem(at: BuildReceiptStore.receiptURL(in: legacy.url))
        XCTAssertEqual(try build(legacy)["status"] as? String, "unknown")
        var wrong = a
        wrong.titleID = child
        XCTAssertEqual(try build(wrong)["status"] as? String, "unverified")
        wrong.titleID = marker
        wrong.engine = marker
        XCTAssertEqual(try build(wrong)["status"] as? String, "unknown")
        // Same upstream, wrong signed kit. A mismatched recipe must not get a release number.
        let url = BuildReceiptStore.receiptURL(in: a.url)
        let receipt = try Data(contentsOf: url)
        let text = String(decoding: receipt, as: UTF8.self)
        try write(Data(text.replacingOccurrences(of: old.id, with: new.id).utf8), url)
        XCTAssertEqual(try build(a)["status"] as? String, "unverified")
        try write(Data(text.replacingOccurrences(of: old.id, with: marker).utf8), url)
        XCTAssertEqual(try build(a)["status"] as? String, "unverified")
        try write(receipt, url)
        try fm.removeItem(at: store.directory(old.id).appendingPathComponent("release.json"))
        XCTAssertEqual(try build(a)["receipt_kit_id"] as? String, old.id)
        XCTAssertEqual(try build(a)["kit_status"] as? String, "unverified")
        XCTAssertNil(try build(a)["kit_sequence"])
        try write(Data("other".utf8), a.url.appendingPathComponent("Contents/MacOS/dmhost"))
        XCTAssertEqual(try build(a)["status"] as? String, "unverified")
        XCTAssertNil(try build(a)["receipt_kit_id"])
        try write(Data(marker.utf8), BuildReceiptStore.receiptURL(in: b.url))
        XCTAssertEqual(try build(b)["status"] as? String, "unverified")
    }

    func testSharedScriptDiffersEvenIfThePatchRecipeDidNotChange() throws {
        let fm = FileManager.default
        // Use the test build directory for real receipt reads. macOS resolves its
        // temporary directory under /var, which has a symlink ancestor.
        let box = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
            .appendingPathComponent("script-" + UUID().uuidString)
        try fm.createDirectory(at: box, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: box) }
        let store = EngineKitStore(base: box, trust: .init(publicKey: key.publicKey.rawRepresentation,
                                                            launcherVersion: "0.4.35"), bundledLayer: nil)
        let app = box.appendingPathComponent("Example.app")
        let older = try create(store, 10, change: lego, fixedProfile: true)
        let newer = try create(store, 11, change: lego, shared: true, fixedProfile: true)
        XCTAssertEqual(older.kit.patchRecipe, newer.kit.patchRecipe)
        XCTAssertNotEqual(older.kit.inventorySHA256, newer.kit.inventorySHA256)
        let choice = EngineKitStore.Selection(active: newer.id, previous: older.id, highest: 11, highestID: newer.id)
        try write(try JSONEncoder().encode(choice), box.appendingPathComponent("engine-selection.json"))
        let dir = store.directory(newer.id)
        let source = EngineBuildSource(repo: dir.appendingPathComponent("upstream-nxnative"),
                                       root: dir.appendingPathComponent("derived-nxnative"),
                                       revision: rev, patchRecipe: newer.kit.patchRecipe)
        let plist = ["DMTitleID": title, "DMHostEngineCommit": rev, "DMEnginePatchRecipe": newer.kit.patchRecipe,
                     "DMHostProfileSHA256": dummyHash]
        func matches() -> Bool {
            SelectiveProfileUpdate.matchingInventory(app: app, plist: plist, source: source, store: store)
        }
        XCTAssertFalse(matches())
        for kit in [older, newer] {
            let host = BuildReceipt.HostProvenance(upstreamSHA: rev, engineKitID: kit.id, patchRecipe: kit.kit.patchRecipe,
                hostProfileSHA256: dummyHash, gameProfileSHA256: nil, globalGamePySHA256: nil, dmhostSHA256: nil)
            let receipt = BuildReceipt(schemaVersion: BuildReceipt.currentSchemaVersion, completeness: "partial",
                titleID: title, gameVersion: nil, targetOSMin: nil, host: host, guest: nil, shaders: nil, pso: nil,
                missingOrUnverified: [])
            try write(try BuildReceiptStore.encode(receipt), BuildReceiptStore.receiptURL(in: app))
            XCTAssertEqual(try BuildReceiptStore.kitHint(in: app, plist: plist), kit.id)
            XCTAssertEqual(try store.selection(), choice)
            XCTAssertEqual(EngineKitStore.kitID(for: source.root.deletingLastPathComponent(), base: box), newer.id)
            XCTAssertEqual(matches(), kit.id == newer.id)
        }
        try write(Data([0]), BuildReceiptStore.partialURL(in: app))
        XCTAssertFalse(matches())
    }

    func testRealSignedSnapshotsRejectSharedChangesAndBrokenProofs() throws {
        let fm = FileManager.default
        let box = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("signed-test-" + UUID().uuidString)
        try fm.createDirectory(at: box, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: box) }
        let store = EngineKitStore(base: box, trust: .init(publicKey: key.publicKey.rawRepresentation,
                                                            launcherVersion: "0.4.35"), bundledLayer: nil)
        let app = box.appendingPathComponent("Example.app")
        let programs = app.appendingPathComponent("Contents/Resources/dm/programs.tsv")
        let rows = Data("0\tlabel=base\n1\tlabel=game\tDM_PROGRAM=1\n".utf8)
        try write(rows, programs)
        let record = box.appendingPathComponent("engine-selection.json")
        let data = ["DMTitleID": title, "DMChain": chain, EngineBuildProvenance.hostProfileDigest: dummyHash]
        for (target, alias, shared) in [(lego, false, false), (child, false, false),
                                         (lego, true, false), (lego, false, true)] {
            let previous = try create(store, 10, change: target, alias: alias)
            let active = try create(store, 11, change: target, alias: alias, shared: shared)
            let selection = EngineKitStore.Selection(active: active.id, previous: previous.id,
                                                      highest: 11, highestID: active.id)
            try write(try JSONEncoder().encode(selection), record)
            let dir = store.directory(active.id)
            let root = dir.appendingPathComponent("derived-nxnative")
            let source = EngineBuildSource(repo: dir.appendingPathComponent("upstream-nxnative"),
                                           root: root, revision: rev, patchRecipe: active.kit.patchRecipe)
            let cache = SelectiveProfileUpdate.CheckCache()
            func exempt(_ plist: [String: String]) -> Bool {
                SelectiveProfileUpdate.impact(titleID: title, app: app, root: root, plist: plist,
                    source: source, installedRecipe: previous.kit.patchRecipe, store: store, cache: cache) == .unrelated
            }
            if target == child {
                XCTAssertEqual(SelectiveProfileUpdate.impact(titleID: title, app: app, root: root, plist: data,
                    source: source, installedRecipe: previous.kit.patchRecipe, store: store, cache: cache), .profile)
            }
            if target == child || alias || shared {
                XCTAssertFalse(exempt(data))
                continue
            }
            XCTAssertTrue(exempt(data))
            var bad = data
            bad["DMTitleID"] = lego
            XCTAssertFalse(exempt(bad))
            bad = data
            bad["DMChain"] = "000000000000"
            XCTAssertFalse(exempt(bad))
            bad = data
            bad[EngineBuildProvenance.hostProfileDigest] = nil
            XCTAssertFalse(exempt(bad))
            for path in [record, programs, dir.appendingPathComponent("inventory.json"),
                         store.directory(previous.id).appendingPathComponent("release.json"),
                         root.appendingPathComponent("dm/games/\(child)/game.tsv")] {
                let original = try Data(contentsOf: path)
                try write(Data("broken".utf8), path)
                XCTAssertFalse(exempt(data), path.lastPathComponent)
                try write(original, path)
                XCTAssertTrue(exempt(data))
            }
            var missing = selection
            missing.previous = nil
            try write(try JSONEncoder().encode(missing), record)
            XCTAssertFalse(exempt(data))
        }
    }
}
