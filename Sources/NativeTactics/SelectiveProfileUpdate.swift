import CryptoKit
import Darwin
import Foundation

/// Strictly verified selective-update proof for single-game profile changes between two
/// Ed25519-signed engine kits of the same upstream revision, shader chain, and translator.
///
/// Fail-closed by construction: any missing kit, signature failure, stamp anomaly, shared file
/// change, second-path `copy_into`, child-program overlap, or missing provenance returns `false`.
enum SelectiveProfileUpdate {
    struct ParsedHostStamp: Equatable {
        let upstream: String
        let layer: String
        let entries: [String: String] // "<kind> <path>" -> 64-hex sha256
        let order: [String]
        let recipe: String

        static func parse(data: Data) -> Self? {
            guard !data.isEmpty, data.count <= 2 * 1024 * 1024,
                  let text = String(data: data, encoding: .utf8) else { return nil }
            let lines = text.split(whereSeparator: \.isNewline).map(String.init)
            guard lines.count >= 3,
                  lines[0].hasPrefix("upstream=") else { return nil }
            let upstream = String(lines[0].dropFirst("upstream=".count))
            guard EngineKit.isHex(upstream, 40),
                  lines[1].range(of: #"^layer=nt-host(-[a-z0-9]+)*$"#, options: .regularExpression) != nil else {
                return nil
            }
            var entries: [String: String] = [:]
            entries.reserveCapacity(lines.count - 2)
            var order: [String] = []
            var hasPatch = false
            for line in lines.dropFirst(2) {
                let parts = line.split(separator: " ", omittingEmptySubsequences: false)
                guard parts.count == 3 else { return nil }
                let kind = String(parts[0])
                let path = String(parts[1])
                let shaField = String(parts[2])
                guard kind == "patch" || kind == "header" || kind == "payload",
                      !path.isEmpty,
                      shaField.hasPrefix("sha256=") else { return nil }
                let sha = String(shaField.dropFirst("sha256=".count))
                guard EngineKit.isHex(sha, 64) else { return nil }
                let key = "\(kind) \(path)"
                // Duplicate key in stamp -> fail closed.
                guard entries[key] == nil else { return nil }
                entries[key] = sha
                order.append(key)
                if kind == "patch" { hasPatch = true }
            }
            guard hasPatch else { return nil }
            let recipeBytes = Data(lines.dropFirst().joined(separator: "\n").utf8)
            let recipe = SHA256.hash(data: recipeBytes).map { String(format: "%02x", $0) }.joined()
            return Self(upstream: upstream, layer: lines[1], entries: entries, order: order, recipe: recipe)
        }
    }

    struct VerifiedTransition: Equatable {
        let upstream: String
        let oldRecipe: String
        let newRecipe: String
        let chain: String
        let profiles: [String: String]
        let changedProfileTIDs: Set<String>
    }

    /// Pass-scoped cache created once per library refresh so stamps and patch JSONs are read
    /// at most once across all games (never reading kit ZIPs).
    final class CheckCache {
        private struct Key: Hashable {
            let activeID: String
            let previousID: String
            let storeBase: String
            let activeRoot: String
            let installedRecipe: String
            let sourceRecipe: String
        }
        private var memo: [Key: VerifiedTransition] = [:]
        private(set) var stampReads = 0
        private(set) var patchDirScans = 0
        private(set) var cacheHits = 0

        func transition(
            installedRecipe: String,
            installedID: String?,
            source: EngineBuildSource,
            store: EngineKitStore
        ) -> VerifiedTransition? {
            guard let selection = try? store.selection(),
                  let previous = installedID ?? selection.previous, previous != selection.active,
                  let activeKit = try? store.signedRelease(selection.active).kit else { return nil }
            let previousKit: EngineKit
            let archive: EngineKitStore.ProfileEvidence?
            if previous == selection.previous {
                guard let old = try? store.signedRelease(previous) else { return nil }
                previousKit = old.kit
                archive = nil
            } else {
                // A receipt can name a different, retired kit. It may only select
                // the one signed metadata record, never another build directory.
                guard let proof = try? store.readProfileEvidence(),
                      let old = try? proof.signed(by: store.trust), old.id == previous else { return nil }
                previousKit = old.kit
                archive = proof
            }
            let key = Key(
                activeID: selection.active, previousID: previous,
                storeBase: store.base.resolvingSymlinksInPath().path,
                activeRoot: source.root.resolvingSymlinksInPath().path,
                installedRecipe: installedRecipe,
                sourceRecipe: source.patchRecipe
            )
            if let cached = memo[key] {
                guard cached.upstream == source.revision,
                      (try? EngineKit.fingerprint(store.directory(selection.active).appendingPathComponent("inventory.json"))) == activeKit.inventorySHA256,
                      archive != nil || (try? EngineKit.fingerprint(store.directory(previous).appendingPathComponent("inventory.json"))) == previousKit.inventorySHA256,
                      (try? store.selection()) == selection else { return nil }
                cacheHits += 1
                return cached
            }
            let result = SelectiveProfileUpdate.verifyTransition(
                installedRecipe: installedRecipe,
                activeKit: activeKit, prevKit: previousKit, prevID: previous, activeID: selection.active,
                archive: archive,
                source: source,
                store: store,
                stampReads: &stampReads,
                patchDirScans: &patchDirScans
            )
            guard (try? store.selection()) == selection else { return nil }
            memo[key] = result
            return result
        }
    }

    enum Impact { case unrelated, profile, unknown }

    /// The same recipe can ship with changed build scripts. Compare signed output
    /// fingerprints if the installed host identifies a different kit.
    static func matchingInventory(app: URL, plist: [String: Any], source: EngineBuildSource,
                                  store: EngineKitStore) -> Bool {
        let root = source.root.deletingLastPathComponent()
        guard let id = EngineKitStore.kitID(for: root, base: store.base) else { return true }
        do {
            let state = try store.selection()
            guard state.active == id else { return false }
            let hint = try BuildReceiptStore.kitHint(in: app, plist: plist)
            if hint == id { return true }
            guard let previous = state.previous, previous != EngineKit.bundled else { return hint == nil }
            if let hint, hint != previous { return false }
            let old = try store.signedRelease(previous).kit
            guard old.upstream == source.revision, old.patchRecipe == source.patchRecipe else {
                return hint == nil
            }
            return try store.signedRelease(id).kit.inventorySHA256 == old.inventorySHA256
        } catch { return false }
    }

    static func impact(
        titleID: String,
        app: URL,
        root: URL,
        plist: [String: Any],
        source: EngineBuildSource,
        installedRecipe: String,
        store: EngineKitStore,
        cache: CheckCache
    ) -> Impact {
        let tid = titleID.uppercased()
        guard validTitle(tid), (plist["DMTitleID"] as? String)?.uppercased() == tid,
              root.resolvingSymlinksInPath().path == source.root.path else { return .unknown }
        guard let installedProfileDigest = EngineBuildProvenance.profileDigest(in: plist) else { return .unknown }
        let installedID: String?
        do { installedID = try BuildReceiptStore.kitHint(in: app, plist: plist) }
        catch { return .unknown }
        guard let proof = cache.transition(installedRecipe: installedRecipe, installedID: installedID,
                                           source: source, store: store) else {
            return .unknown
        }
        guard proof.chain == plist["DMChain"] as? String else { return .unknown }

        // Multi-program / child TID check: fail closed if any child TID changed or programs.tsv is corrupt.
        guard let relatedTIDs = relatedProgramTIDs(titleID: tid, app: app, root: root) else { return .unknown }
        guard relatedTIDs.isDisjoint(with: proof.changedProfileTIDs) else { return .profile }
        for id in relatedTIDs {
            let path = "dm/games/\(id)/game.tsv"
            guard let recorded = proof.profiles["derived-nxnative/" + path],
                  let bytes = readRegularSmall(root.appendingPathComponent(path)),
                  digest(bytes) == recorded else { return .unknown }
        }

        guard RuntimeGameProfile.valid(app:app, plist:plist, expected:installedProfileDigest) else { return .unknown }
        let name = RuntimeGameProfile.usesTable(root) ? RuntimeGameProfile.filename : "game_profile.h"
        let headerURL = root.appendingPathComponent("dm/host/gen/\(tid)/" + name)
        if FileManager.default.fileExists(atPath: headerURL.path) {
            guard EngineBuildProvenance.generatedProfileDigest(at: root, titleID: tid) == installedProfileDigest else {
                return .unknown
            }
        }
        return .unrelated
    }

    // MARK: - Transition Verification

    private static func verifyTransition(
        installedRecipe: String,
        activeKit: EngineKit, prevKit: EngineKit, prevID: String, activeID: String,
        archive: EngineKitStore.ProfileEvidence?,
        source: EngineBuildSource,
        store: EngineKitStore,
        stampReads: inout Int,
        patchDirScans: inout Int
    ) -> VerifiedTransition? {
        guard EngineKit.isHex(installedRecipe, 64),
              EngineKit.isHex(source.patchRecipe, 64),
              installedRecipe != source.patchRecipe else { return nil }

        let activeKitDir = source.root.resolvingSymlinksInPath().deletingLastPathComponent()
        guard EngineKitStore.kitID(for: activeKitDir, base: store.base) == activeID,
              source.root.lastPathComponent == "derived-nxnative",
              prevID != activeID, activeKit.scope == prevKit.scope,
              activeKit.patchCount == prevKit.patchCount,
              activeKit.upstream == source.revision,
              prevKit.upstream == source.revision,
              activeKit.chain == prevKit.chain,
              activeKit.translatorSHA256 == prevKit.translatorSHA256,
              activeKit.upstreamTranslatorSHA256 == prevKit.upstreamTranslatorSHA256,
              activeKit.patchRecipe == source.patchRecipe,
              prevKit.patchRecipe == installedRecipe else { return nil }

        let prevKitDir = store.directory(prevID)
        let prevStampURL = prevKitDir.appendingPathComponent("derived-nxnative/.nt-host-stamp")
        let activeStampURL = source.root.appendingPathComponent(".nt-host-stamp")

        guard let oldData = archive?.stamp ?? readRegularSmall(prevStampURL),
              let newData = readRegularSmall(activeStampURL) else { return nil }
        stampReads += 2

        guard let oldStamp = ParsedHostStamp.parse(data: oldData),
              let newStamp = ParsedHostStamp.parse(data: newData),
              oldStamp.upstream == source.revision,
              newStamp.upstream == source.revision,
              oldStamp.layer == newStamp.layer,
              oldStamp.order == newStamp.order,
              oldStamp.order.filter({ $0.hasPrefix("patch ") }).count == activeKit.patchCount,
              oldStamp.recipe == installedRecipe,
              newStamp.recipe == source.patchRecipe else { return nil }

        // The ordered keys must match. Only a profile payload hash may differ.
        var changedTIDs: Set<String> = []
        for k in oldStamp.order {
            if oldStamp.entries[k] == newStamp.entries[k] { continue }
            guard let tid = singleGameProfilePayloadTID(fromStampKey: k) else { return nil }
            changedTIDs.insert(tid)
        }
        let before: [String: String]
        do {
            if let archive {
                before = try EngineKitStore.signedInventory(bytes: archive.inventory, kit: prevKit)
            } else {
                before = try EngineKitStore.signedInventory(root: prevKitDir, kit: prevKit)
            }
        } catch { return nil }
        guard !changedTIDs.isEmpty,
              let after = try? EngineKitStore.signedInventory(root: activeKitDir, kit: activeKit),
              before["derived-nxnative/.nt-host-stamp"] == digest(oldData),
              after["derived-nxnative/.nt-host-stamp"] == digest(newData),
              profileOnlyChanges(old: before, new: after, previous: oldStamp,
                                 current: newStamp, tids: changedTIDs) else { return nil }

        // Verify `copy_into` in both kits' `nt-host/patches/*.json`: each changed `games/<TID>/game.tsv`
        // must map strictly 1-to-1 to `dm/games/<TID>/game.tsv` (never copied to a second path).
        let prevPatches = prevKitDir.appendingPathComponent("nt-host/patches", isDirectory: true)
        let activePatches = activeKitDir.appendingPathComponent("nt-host/patches", isDirectory: true)
        // In the compact proof, every old patch must be byte-identical to
        // the active file whose copy targets we check. No code is archived.
        if archive != nil {
            for (key, sha) in oldStamp.entries where key.hasPrefix("patch ") {
                let name = "nt-host/patches/" + String(key.dropFirst("patch ".count))
                guard before[name] == sha, after[name] == sha else { return nil }
            }
        }
        patchDirScans += archive == nil ? 2 : 1
        guard archive != nil || verifyCopyIntoIsolation(patchesDir: prevPatches, stamp: oldStamp, changedTIDs: changedTIDs),
              verifyCopyIntoIsolation(patchesDir: activePatches, stamp: newStamp, changedTIDs: changedTIDs) else {
            return nil
        }

        return VerifiedTransition(
            upstream: source.revision,
            oldRecipe: installedRecipe,
            newRecipe: source.patchRecipe,
            chain: activeKit.chain,
            profiles: after.filter { $0.key.hasSuffix("/game.tsv") },
            changedProfileTIDs: changedTIDs
        )
    }

    /// Compare the signed output inventories as well as the input recipes. A shared
    /// change outside the stamp (e.g. a different build script) must force a rebuild.
    static func profileOnlyChanges(old: [String: String], new: [String: String],
                                   previous: ParsedHostStamp, current: ParsedHostStamp,
                                   tids: Set<String>) -> Bool {
        guard !tids.isEmpty else { return false }
        let stamp = "derived-nxnative/.nt-host-stamp"
        guard let oldStamp = old[stamp], let newStamp = new[stamp], oldStamp != newStamp else { return false }
        var allowed: Set<String> = [stamp]
        for tid in tids {
            let item = "games/\(tid)/game.tsv"
            let input = "nt-host/" + item
            let output = "derived-nxnative/dm/" + item
            guard let before = previous.entries["payload " + item],
                  let after = current.entries["payload " + item], before != after,
                  old[input] == before, old[output] == before,
                  new[input] == after, new[output] == after else { return false }
            allowed.formUnion([input, output])
        }
        let changed = Set(old.keys).union(new.keys).filter { old[$0] != new[$0] }
        // Unit tests shipped alongside patches are not part of a game build.
        return allowed.isSubset(of: changed) && changed.subtracting(allowed).allSatisfy {
            $0.range(of: #"^nt-host/tests/test_[a-z0-9_]+\.py$"#, options: .regularExpression) != nil
        }
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Matches strictly `payload games/<16-UPPER-HEX>/game.tsv` and returns `<TID>`.
    static func singleGameProfilePayloadTID(fromStampKey key: String) -> String? {
        let prefix = "payload games/"
        let suffix = "/game.tsv"
        guard key.hasPrefix(prefix), key.hasSuffix(suffix) else { return nil }
        let start = key.index(key.startIndex, offsetBy: prefix.count)
        let end = key.index(key.endIndex, offsetBy: -suffix.count)
        guard start < end else { return nil }
        let tid = String(key[start..<end])
        guard tid.count == 16, tid.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) }) else {
            return nil
        }
        return tid
    }

    private static func verifyCopyIntoIsolation(patchesDir: URL, stamp: ParsedHostStamp, changedTIDs: Set<String>) -> Bool {
        let fm = FileManager.default
        guard patchesDir.resolvingSymlinksInPath().path == patchesDir.path,
              let names = try? fm.contentsOfDirectory(atPath: patchesDir.path) else { return false }
        let jsonNames = names.filter { $0.hasSuffix(".json") }.sorted()
        let patches = stamp.entries.keys.filter { $0.hasPrefix("patch ") }
        guard !jsonNames.isEmpty, jsonNames.count == patches.count else { return false }

        var destinationsByTID: [String: Set<String>] = [:]
        for name in jsonNames {
            let fileURL = patchesDir.appendingPathComponent(name)
            guard let data = readRegularSmall(fileURL),
                  stamp.entries["patch " + name] == digest(data),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return false
            }
            guard let copies = obj["copy_into"] else { continue }
            guard let arr = copies as? [[String: Any]] else { return false }
            for entry in arr {
                guard let src = entry["src"] as? String,
                      let dst = entry["dst"] as? String else { return false }
                for tid in changedTIDs {
                    let expectedSrc = "games/\(tid)/game.tsv"
                    let expectedDst = "dm/games/\(tid)/game.tsv"
                    if src == expectedSrc {
                        guard dst == expectedDst, destinationsByTID[tid] == nil else { return false }
                        destinationsByTID[tid, default: []].insert(dst)
                    } else if dst == expectedDst {
                        // Another source writes to the same destination -> fail closed.
                        return false
                    }
                }
            }
        }
        for tid in changedTIDs {
            guard destinationsByTID[tid] == ["dm/games/\(tid)/game.tsv"] else { return false }
        }
        return true
    }

    /// The package names programs by ordinal. Only game.tsv maps an ordinal to its title.
    /// Require both sides of that mapping, including program 0 (the parent).
    static func relatedProgramTIDs(titleID: String, app: URL, root: URL) -> Set<String>? {
        let tsvURL = root.appendingPathComponent("dm/games/\(titleID)/game.tsv")
        let programsURL = app.appendingPathComponent("Contents/Resources/dm/programs.tsv")
        guard validTitle(titleID), let data = readRegularSmall(tsvURL),
              let text = String(data: data, encoding: .utf8) else { return nil }

        func ordinal(_ text: Substring) -> UInt8? {
            guard let value = UInt8(text), String(value) == text else { return nil }
            return value
        }

        var ids: Set<String> = [titleID]
        var declared: Set<UInt8> = [0]
        var hasTitle = false
        var hasPrograms = false
        for line in text.split(whereSeparator: \.isNewline) {
            let raw = line.trimmingCharacters(in: .whitespaces)
            if raw.isEmpty || raw.hasPrefix("#") { continue }
            let fields = raw.split(separator: "\t", omittingEmptySubsequences: false)
            switch fields.first?.trimmingCharacters(in: .whitespaces) {
            case "title_id":
                guard !hasTitle, fields.count == 2, fields[1] == titleID else { return nil }
                hasTitle = true
            case "programs":
                guard !hasPrograms, fields.count == 2 else { return nil }
                hasPrograms = true
                for item in fields[1].split(whereSeparator: \.isWhitespace) {
                    let pair = item.split(separator: "=", omittingEmptySubsequences: false)
                    guard pair.count == 2, let key = ordinal(pair[0]),
                          declared.insert(key).inserted else { return nil }
                    let child = String(pair[1])
                    guard validTitle(child), ids.insert(child).inserted else { return nil }
                }
                guard declared.count > 1 else { return nil }
            default:
                // A malformed declaration must not look like a single-program game.
                guard raw.split(whereSeparator: \.isWhitespace).first != "programs" else { return nil }
            }
        }
        guard hasTitle else { return nil }
        if !hasPrograms {
            var st = stat()
            guard lstat(programsURL.path, &st) != 0, errno == ENOENT else { return nil }
            return ids
        }

        guard let rows = readRegularSmall(programsURL),
              let body = String(data: rows, encoding: .utf8) else { return nil }
        var seen = Set<UInt8>()
        for line in body.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("#") { continue }
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count > 1, let first = fields.first, let key = ordinal(first),
                  declared.contains(key), seen.insert(key).inserted else { return nil }
            let program = fields.dropFirst().filter { $0.hasPrefix("DM_PROGRAM=") }
            guard key == 0 ? program.isEmpty :
                    (program.count == 1 && program.first == "DM_PROGRAM=\(key)") else { return nil }
        }
        return seen == declared ? ids : nil
    }

    private static func validTitle(_ tid: String) -> Bool {
        tid.utf8.count == 16 && tid.utf8.allSatisfy { (48...57).contains($0) || (65...70).contains($0) }
    }

    private static func readRegularSmall(_ url: URL) -> Data? {
        var st = stat()
        guard url.resolvingSymlinksInPath().path == url.path,
              lstat(url.path, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_size >= 0,
              st.st_size <= 2 * 1024 * 1024 else { return nil }
        return try? Data(contentsOf: url)
    }
}
