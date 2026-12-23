import Darwin
import CryptoKit
import Foundation

/// One selection per data root. A kit never overwrites the launcher's original checkout.
/// Active and rollback slots are always siblings, so switching is a single atomic write.
struct EngineKitStore: Sendable {
    typealias Failure = EngineKit.Failure

    /// Two libraries can have identical selection records. Capture the user's choice as well.
    struct Context: Equatable, Sendable {
        let base: URL
        let configured: String?

        static var current: Self {
            Self(base: EngineLocator.baseRoot, configured: Prefs.enginePath("nxnative"))
        }

        var managed: Bool {
            guard let configured, !configured.isEmpty else { return true }
            return EngineKitStore.owns(URL(fileURLWithPath: (configured as NSString).expandingTildeInPath),
                                       base: base)
        }
    }

    struct Selection: Codable, Equatable, Sendable {
        var active: String = EngineKit.bundled
        var previous: String?
        var highest: Int = 0
        var highestID: String?

        func accepts(_ release: EngineKit.Signed) throws {
            guard release.kit.sequence > highest ||
                    (release.kit.sequence == highest && highestID == release.id) else { throw Failure.olderRelease }
        }
    }

    let base: URL
    let trust: EngineKit.Trust
    let bundledLayer: URL?
    // Review both values together. The packaging preflight reads these literals before building.
    static let bundledSequence = 2026122301
    static let bundledLockSHA256 = "28698ee3d0ab922088fee8a71c6e1d0472751ede5a9fe0df3dccfcbcbbaca925"
    private let minimumSequence: Int

    init(base: URL, trust: EngineKit.Trust, bundledLayer: URL?, minimumSequence: Int = Self.bundledSequence) {
        self.base = base
        self.trust = trust
        self.bundledLayer = bundledLayer
        self.minimumSequence = minimumSequence
    }

    enum ChannelStatus { case noUpdate, current, available }

    /// Only evaluate a verified feed item for a new installation. Previously selected
    /// kits and explicit rollback still use their original signed manifests.
    func channelStatus(_ release: EngineKit.Signed, expected: Selection) throws -> ChannelStatus {
        if release.kit.sequence < expected.highest { return .noUpdate }
        try expected.accepts(release) // A reused number with a different payload is still an error.
        if release.kit.sequence < minimumSequence { return .noUpdate }
        return release.id == expected.active ? .current : .available
    }

    private func requireInstallable(_ release: EngineKit.Signed, expected: Selection) throws {
        guard try channelStatus(release, expected: expected) != .noUpdate else { throw Failure.olderRelease }
    }

    private var fm: FileManager { .default }
    private var record: URL { base.appendingPathComponent("engine-selection.json") }
    private var versions: URL { base.appendingPathComponent("Kits", isDirectory: true) }

    static var application: Self {
        Self(base: EngineLocator.baseRoot, trust: .application, bundledLayer: NtHostBundle.bundledLocation())
    }

    static func kitID(for root: URL, base: URL) -> String? {
        let path = root.standardizedFileURL
        guard path.deletingLastPathComponent().path == base.standardizedFileURL.appendingPathComponent("Kits").path,
              EngineKit.isHex(path.lastPathComponent, 64) else { return nil }
        return path.lastPathComponent
    }

    static func owns(_ checkout: URL, base: URL) -> Bool {
        guard ["upstream-nxnative", "derived-nxnative"].contains(checkout.lastPathComponent) else { return false }
        let root = checkout.standardizedFileURL.deletingLastPathComponent()
        return root.path == base.standardizedFileURL.path || kitID(for: root, base: base) != nil
    }

    func selection() throws -> Selection {
        guard fm.fileExists(atPath: record.path) else { return Selection() }
        func valid(_ id: String) -> Bool { id == EngineKit.bundled || EngineKit.isHex(id, 64) }
        guard let state = try? JSONDecoder().decode(Selection.self, from: EngineKit.readSmall(record)),
              valid(state.active), state.previous.map(valid) ?? true, state.active != state.previous,
              state.highest > 0, let highest = state.highestID, EngineKit.isHex(highest, 64),
              highest == state.active || highest == state.previous else { throw Failure.state }
        return state
    }

    func directory(_ id: String) -> URL {
        id == EngineKit.bundled ? base : versions.appendingPathComponent(id, isDirectory: true)
    }

    func signedRelease(_ id: String) throws -> EngineKit.Signed {
        guard EngineKit.isHex(id, 64) else { throw Failure.state }
        let url = directory(id)
        guard url.resolvingSymlinksInPath().path == base.resolvingSymlinksInPath()
            .appendingPathComponent("Kits").appendingPathComponent(id).path else { throw Failure.state }
        let release = try trust.verify(EngineKit.readSmall(url.appendingPathComponent("release.json")))
        guard release.id == id else { throw Failure.state }
        return release
    }

    func activeRoot() throws -> URL {
        let state = try selection()
        if state.active != EngineKit.bundled { _ = try signedRelease(state.active) }
        return directory(state.active)
    }

    /// Check the snapshot captured by the build, even if another window has switched kits.
    func checkBuild(at checkout: URL) throws {
        let root = checkout.standardizedFileURL.deletingLastPathComponent()
        guard Self.owns(checkout, base: base) else { return }
        let current = try selection()
        guard let id = Self.kitID(for: root, base: base) else {
            guard current.active == EngineKit.bundled else { throw Failure.changed }
            return
        }
        let release = try signedRelease(id)
        try verifyTree(root, release: release.kit)
    }

    final class Lease {
        private let fd: Int32
        fileprivate init(_ fd: Int32) { self.fd = fd }
        deinit { close(fd) }
    }

    /// Hold a shared lease through a complete game build, including a fast
    /// update whose temporary Git clone may still reference this kit.
    func buildLease(for checkout: URL) throws -> Lease? {
        guard Self.owns(checkout, base: base) else { return nil }
        return try acquire(LOCK_SH)
    }

    private func acquire(_ mode: Int32) throws -> Lease {
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        let fd = open(base.appendingPathComponent(".engine-update.lock").path, O_CREAT | O_NOFOLLOW | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure.state }
        guard flock(fd, mode | LOCK_NB) == 0 else { close(fd); throw Failure.busy }
        return Lease(fd)
    }

    private func locked<T>(_ work: () throws -> T) throws -> T {
        try withExtendedLifetime(acquire(LOCK_EX), work)
    }

    private func save(_ state: Selection, replacing expected: Selection, activateIf: () -> Bool) throws {
        guard try selection() == expected, activateIf() else { throw Failure.changed }
        try JSONEncoder().encode(state).write(to: record, options: .atomic)
    }

    private func bundledReady() -> Bool {
        guard let layer = bundledLayer else { return false }
        let pin = NtHostBundle.pinnedCommit(in: layer)
        let upstream = base.appendingPathComponent("upstream-nxnative")
        let derived = base.appendingPathComponent("derived-nxnative")
        let head = NtHostBundle.checkoutHead(at: upstream)
        guard !head.isEmpty, head == pin,
              let translator = try? EngineKit.fingerprint(derived.appendingPathComponent(EngineKit.translator)),
              let expected = try? EngineKit.fingerprint(layer.appendingPathComponent("include/dmsh_xlate")),
              translator == expected else { return false }
        return fm.fileExists(atPath: derived.appendingPathComponent("scripts/build_ipa_from_nsp.py").path)
            && !NtHostBundle.needsRepatch(derivedDir: derived, upstreamHead: head, ntHostDir: layer)
            && EngineBuildSource.capture(at: derived)?.revision == head
    }

    func rollBack(expected: Selection, activateIf: () -> Bool = { true }) throws -> URL {
        try locked {
            guard try selection() == expected else { throw Failure.changed }
            guard let target = expected.previous else { throw Failure.noRollback }
            if target == EngineKit.bundled {
                guard bundledReady() else { throw Failure.noRollback }
            } else {
                let saved = try signedRelease(target)
                try verifyTree(directory(target), release: saved.kit)
            }
            var restored = expected
            restored.active = target
            restored.previous = expected.active
            try save(restored, replacing: expected, activateIf: activateIf)
            return directory(target)
        }
    }

    /// Obtain the complete archive only on explicit approval. The signed release chooses no arbitrary URL.
    func download(_ release: EngineKit.Signed, expected: Selection,
                  activateIf: @escaping @Sendable () -> Bool,
                  progress: @escaping (Double) -> Void) async throws -> URL {
        let item = try trust.verify(release.envelope)
        guard item == release, try selection() == expected, activateIf() else { throw Failure.changed }
        try requireInstallable(item, expected: expected)
        let request = URLRequest(url: item.kit.archiveURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 180)
        let (temp, response) = try await URLSession.shared.download(for: request)
        defer { try? fm.removeItem(at: temp) }
        try EngineKit.checkResponse(response, feed: false)
        try Task.checkCancellation()
        progress(0.45)
        return try install(item, archive: temp, expected: expected, activateIf: activateIf, progress: progress)
    }

    func install(_ release: EngineKit.Signed, archive: URL, expected: Selection,
                 activateIf: () -> Bool = { true },
                 progress: (Double) -> Void = { _ in }) throws -> URL {
        try locked {
            guard try selection() == expected, activateIf() else { throw Failure.changed }
            let item = try trust.verify(release.envelope)
            guard item == release else { throw Failure.invalidSignature }
            try requireInstallable(item, expected: expected)
            let kit = item.kit
            guard try EngineKit.fingerprint(archive, size: kit.archiveBytes) == kit.archiveSHA256 else { throw Failure.archive }
            progress(0.53)
            try fm.createDirectory(at: versions, withIntermediateDirectories: true)
            guard versions.resolvingSymlinksInPath().path == base.resolvingSymlinksInPath().appendingPathComponent("Kits").path
            else { throw Failure.state }
            let final = directory(item.id)
            let existing = fm.fileExists(atPath: final.path)
            if existing {
                guard try signedRelease(item.id).kit == item.kit else { throw Failure.state }
                try verifyTree(final, release: kit)
            } else {
                let stage = versions.appendingPathComponent(".prepare-\(UUID().uuidString).noindex", isDirectory: true)
                try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                defer { try? fm.removeItem(at: stage) }
                try prepare(archive: archive, root: stage, kit: kit, progress: progress)
                try item.envelope.write(to: stage.appendingPathComponent("release.json"), options: .atomic)
                // Only our own unchanged snapshots may later be retired.
                if let digest = try? installedDigest(stage) {
                    try digest.write(to: stage.appendingPathComponent(".nt-installed"), options: .atomic)
                }
                try fm.moveItem(at: stage, to: final)
            }
            guard expected.active != item.id else { return final }
            progress(0.96)
            var next = expected
            next.previous = expected.active == EngineKit.bundled && !bundledReady() ? nil : expected.active
            next.highest = kit.sequence
            next.highestID = item.id
            next.active = item.id
            do {
                try save(next, replacing: expected, activateIf: activateIf)
            } catch {
                if !existing { try? fm.removeItem(at: final) }
                throw error
            }
            if let retired = expected.previous, retired != EngineKit.bundled,
               retired != next.active, retired != next.previous {
                retireIfUnchanged(retired)
            }
            return final
        }
    }

    /// Includes untracked files, empty directories, the checkout and its Git
    /// database. A local change, extra file or unreadable entry keeps the kit.
    private func installedDigest(_ root: URL) throws -> Data {
        var records = [String]()
        func visit(_ dir: URL, prefix: String) throws {
            for entry in try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) {
                let name = prefix + entry.lastPathComponent
                if name == ".nt-installed" { continue }
                let values = try entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values.isSymbolicLink == false else { throw Failure.state }
                if values.isDirectory == true {
                    records.append(name + "/")
                    try visit(entry, prefix: name + "/")
                } else {
                    records.append(name + "\0" + (try EngineKit.fingerprint(entry)))
                }
            }
        }
        try visit(root, prefix: "")
        let listing = try JSONEncoder().encode(records.sorted())
        return Data(SHA256.hash(data: listing))
    }

    private func retireIfUnchanged(_ id: String) {
        let root = directory(id)
        guard (try? signedRelease(id)) != nil,
              let receipt = try? EngineKit.readSmall(root.appendingPathComponent(".nt-installed")),
              receipt.count == 32, (try? installedDigest(root)) == receipt,
              let selected = try? selection(), selected.active != id, selected.previous != id else { return }
        try? keepProfileEvidence(from: root)
        try? fm.removeItem(at: root)
    }

    private var toolEnvironment: [String: String] {
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") && !$0.key.hasPrefix("PYTHON") }
        env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        env["GIT_CONFIG_GLOBAL"] = "/dev/null"
        env["GIT_CONFIG_NOSYSTEM"] = "1"
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_NO_REPLACE_OBJECTS"] = "1"
        return env
    }

    private func prepare(archive: URL, root: URL, kit: EngineKit, progress: (Double) -> Void) throws {
        let env = toolEnvironment
        guard Sh.run(["/usr/bin/ditto", "-x", "-k", "--norsrc", archive.path, root.path], env: env) == 0
        else { throw Failure.archive }
        let layer = root.appendingPathComponent("nt-host")
        let pin = try String(contentsOf: layer.appendingPathComponent("UPSTREAM_PIN"), encoding: .utf8)
        guard pin.trimmingCharacters(in: .whitespacesAndNewlines) == kit.upstream,
              NtHostBundle.patchCount(in: layer) == kit.patchCount else { throw Failure.layer }
        let upstream = root.appendingPathComponent("upstream-nxnative", isDirectory: true)
        let derived = root.appendingPathComponent("derived-nxnative", isDirectory: true)
        let pack = root.appendingPathComponent("engine.pack")
        let boundary = root.appendingPathComponent("history.shallow")
        let edges = try String(contentsOf: boundary, encoding: .ascii).split(separator: "\n")
        guard !edges.isEmpty, edges.allSatisfy({ EngineKit.isHex(String($0), 40) }) else { throw Failure.sources }
        try fm.createDirectory(at: upstream, withIntermediateDirectories: false)
        func git(_ args: [String]) throws {
            guard Sh.run(["/usr/bin/git", "-C", upstream.path] + args, env: env) == 0 else { throw Failure.sources }
        }
        try git(["init", "--template=", "-q"])
        try fm.moveItem(at: boundary, to: upstream.appendingPathComponent(".git/shallow"))
        let input = try FileHandle(forReadingFrom: pack)
        do {
            defer { try? input.close() }
            let index = Process()
            index.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            index.arguments = ["-C", upstream.path, "index-pack", "--stdin"]
            index.environment = env
            index.standardInput = input
            index.standardOutput = FileHandle.nullDevice
            index.standardError = FileHandle.nullDevice
            try index.run()
            index.waitUntilExit()
            guard index.terminationStatus == 0 else { throw Failure.sources }
        }
        try fm.removeItem(at: pack)
        try git(["checkout", "--detach", "-q", kit.upstream])
        try git(["fsck", "--connectivity-only", "--no-dangling", "--no-progress"])
        guard try EngineKit.fingerprint(upstream.appendingPathComponent(EngineKit.translator)) == kit.upstreamTranslatorSHA256
        else { throw Failure.chain }
        progress(0.73)
        guard Sh.run(["/usr/bin/python3", "-IB", layer.appendingPathComponent("apply_nt_host.py").path,
                      "--upstream", upstream.path, "--derived", derived.path], env: env) == 0 else { throw Failure.layer }
        progress(0.88)
        try verifyTree(root, release: kit)
    }

    private func verifyTree(_ root: URL, release kit: EngineKit) throws {
        let layer = root.appendingPathComponent("nt-host")
        let upstream = root.appendingPathComponent("upstream-nxnative")
        let derived = root.appendingPathComponent("derived-nxnative")
        guard NtHostBundle.checkoutHead(at: upstream) == kit.upstream,
              NtHostBundle.pinnedCommit(in: layer) == kit.upstream,
              try EngineKit.fingerprint(upstream.appendingPathComponent(EngineKit.translator)) == kit.upstreamTranslatorSHA256
        else { throw Failure.sources }
        guard fm.fileExists(atPath: derived.appendingPathComponent("scripts/build_ipa_from_nsp.py").path),
              NtHostBundle.patchCount(in: layer) == kit.patchCount,
              !NtHostBundle.needsRepatch(derivedDir: derived, upstreamHead: kit.upstream, ntHostDir: layer),
              let source = EngineBuildSource.capture(at: derived),
              source.revision == kit.upstream, source.patchRecipe == kit.patchRecipe else { throw Failure.layer }
        let translator = derived.appendingPathComponent(EngineKit.translator)
        let header = try String(contentsOf: derived.appendingPathComponent("dm/gfx/nvn/dmsh_chain.h"), encoding: .utf8)
        let lock = try String(contentsOf: derived.appendingPathComponent("dm/gfx/tools/dmsh_chain.lock"), encoding: .utf8)
        guard fm.isExecutableFile(atPath: translator.path),
              try EngineKit.fingerprint(translator) == kit.translatorSHA256,
              try EngineKit.fingerprint(layer.appendingPathComponent("include/dmsh_xlate")) == kit.translatorSHA256,
              header.split(separator: "\n").filter({ $0.hasPrefix("#define DMSH_CHAIN") }) == ["#define DMSH_CHAIN \"\(kit.chain)\""],
              lock.split(separator: "\n").filter({ $0.hasPrefix("dmsh_xlate\t") }) == ["dmsh_xlate\t\(kit.translatorSHA256.prefix(16))"]
        else { throw Failure.chain }
        try verifyInventory(root: root, kit: kit)
    }

    /// An intact stamp describes the input recipe. It cannot catch edits to the output.
    /// One metadata-only record for a game built on a kit other than the rollback target.
    /// Contains no code or user data and can never be selected as an engine or rollback.
    struct ProfileEvidence: Codable {
        let envelope: Data
        let inventory: Data
        let stamp: Data

        func signed(by trust: EngineKit.Trust) throws -> EngineKit.Signed {
            let item = try trust.verify(envelope)
            let paths = try EngineKitStore.signedInventory(bytes: inventory, kit: item.kit)
            guard stamp.count <= 2 << 20,
                  SHA256.hash(data: stamp).map({ String(format: "%02x", $0) }).joined()
                    == paths["derived-nxnative/.nt-host-stamp"] else { throw Failure.layer }
            return item
        }
    }

    var profileEvidenceURL: URL { base.appendingPathComponent("engine-profile-proof.plist") }

    func readProfileEvidence() throws -> ProfileEvidence {
        try PropertyListDecoder().decode(ProfileEvidence.self, from: Self.boundedFile(profileEvidenceURL, limit: 19 << 20))
    }

    /// Keep a single proof, and only for a transition with matching upstream and shader inputs.
    func keepProfileEvidence(from root: URL) throws {
        let state = try selection()
        let current = try signedRelease(state.active).kit
        let proof = ProfileEvidence(
            envelope: try EngineKit.readSmall(root.appendingPathComponent("release.json")),
            inventory: try Self.boundedFile(root.appendingPathComponent("inventory.json"), limit: 16 << 20),
            stamp: try Self.boundedFile(root.appendingPathComponent("derived-nxnative/.nt-host-stamp"), limit: 2 << 20)
        )
        let item = try proof.signed(by: trust)
        guard item.id != state.active, item.id != state.previous,
              item.kit.upstream == current.upstream, item.kit.chain == current.chain,
              item.kit.translatorSHA256 == current.translatorSHA256,
              item.kit.upstreamTranslatorSHA256 == current.upstreamTranslatorSHA256,
              try selection() == state else { throw Failure.changed }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let bytes = try encoder.encode(proof)
        guard bytes.count <= 19 << 20 else { throw Failure.layer }
        if fm.fileExists(atPath: profileEvidenceURL.path) {
            let existing = try readProfileEvidence()
            let prior = try existing.signed(by: trust)
            if prior.id == item.id { return }
        }
        try bytes.write(to: profileEvidenceURL, options: .atomic)
    }

    private static func boundedFile(_ url: URL, limit: Int) throws -> Data {
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true else { throw Failure.layer }
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        guard let bytes = try input.read(upToCount: limit + 1), !bytes.isEmpty, bytes.count <= limit
        else { throw Failure.layer }
        return bytes
    }

    static func signedInventory(root: URL, kit: EngineKit) throws -> [String: String] {
        let url = root.appendingPathComponent("inventory.json")
        return try signedInventory(bytes: boundedFile(url, limit: 16 << 20), kit: kit)
    }

    static func signedInventory(bytes: Data, kit: EngineKit) throws -> [String: String] {
        guard bytes.count <= 16 << 20,
              SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == kit.inventorySHA256,
              let paths = try? JSONDecoder().decode([String: String].self, from: bytes),
              paths["nt-host/apply_nt_host.py"] != nil,
              paths["derived-nxnative/.nt-host-stamp"] != nil,
              paths["derived-nxnative/scripts/build_ipa_from_nsp.py"] != nil
        else { throw Failure.layer }
        return paths
    }

    private func verifyInventory(root: URL, kit: EngineKit) throws {
        for (name, hash) in try Self.signedInventory(root: root, kit: kit) {
            let file = root.appendingPathComponent(name)
            guard name.hasPrefix("nt-host/") || name.hasPrefix("derived-nxnative/"),
                  !name.split(separator: "/").contains(".."),
                  (try? EngineKit.fingerprint(file)) == hash else { throw Failure.layer }
        }
    }
}
