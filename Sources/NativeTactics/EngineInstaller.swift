import Foundation
import CryptoKit

/// Locates bundled or workspace `nt-host` patch layer and checks whether a derived engine tree needs repatching.
enum NtHostBundle {
    static let defaultUpstreamURL = "https://github.com/seedds/nxnative.git"
    static let fallbackPinnedCommit = "39f77b6966eb7d2b64378e62f1dd4b678d720dbf"

    /// Find `nt-host` containing `apply_nt_host.py` and `patches/` (Contents/Resources/nt-host first, then dev repo).
    static func locate() -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = [
            Paths.resources.appendingPathComponent("nt-host", isDirectory: true),
            Paths.resources.deletingLastPathComponent().appendingPathComponent("nt-host", isDirectory: true),
            URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true).appendingPathComponent("nt-host", isDirectory: true),
        ]
        var u = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
        for _ in 0..<6 {
            candidates.append(u.appendingPathComponent("nt-host", isDirectory: true))
            u = u.deletingLastPathComponent()
        }
        var seen = Set<String>()
        for dir in candidates {
            let std = dir.standardizedFileURL
            guard seen.insert(std.path).inserted else { continue }
            let script = std.appendingPathComponent("apply_nt_host.py").path
            let patches = std.appendingPathComponent("patches").path
            if fm.fileExists(atPath: script) && fm.fileExists(atPath: patches) {
                return std
            }
        }
        return nil
    }

    /// Pinned upstream commit from `nt-host/UPSTREAM_PIN` (or fallback).
    static func pinnedCommit(in ntHostDir: URL? = locate()) -> String {
        if let dir = ntHostDir {
            let pinURL = dir.appendingPathComponent("UPSTREAM_PIN")
            if let raw = try? String(contentsOf: pinURL, encoding: .utf8) {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.range(of: #"^[0-9a-f]{7,64}$"#, options: .regularExpression) != nil {
                    return trimmed
                }
            }
        }
        return fallbackPinnedCommit
    }

    static func patchCount(in ntHostDir: URL? = locate()) -> Int {
        guard let dir = ntHostDir else { return 0 }
        let patches = dir.appendingPathComponent("patches", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: patches, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.count
    }

    /// Parse `.nt-host-stamp` into (upstreamCommit, entryHashes: ["patch <name>" / "header <name>": sha256]).
    static func parseStamp(at stampURL: URL) -> (upstream: String, hashes: [String: String])? {
        guard let text = try? String(contentsOf: stampURL, encoding: .utf8) else { return nil }
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        guard lines.count >= 3, lines[0].hasPrefix("upstream=") else { return nil }
        let upstream = String(lines[0].dropFirst("upstream=".count))
        var hashes: [String: String] = [:]
        for line in lines.dropFirst(2) {
            let parts = line.split(separator: " ", maxSplits: 2)
            guard parts.count == 3, parts[2].hasPrefix("sha256=") else { continue }
            let key = "\(parts[0]) \(parts[1])"
            hashes[key] = String(parts[2].dropFirst("sha256=".count))
        }
        return (upstream, hashes)
    }

    private static func sha256Hex(of fileURL: URL) -> String? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// True if `derivedDir/.nt-host-stamp` is missing, doesn't match `upstreamHead`, or any bundled patch/header changed.
    static func needsRepatch(derivedDir: URL, upstreamHead: String, ntHostDir: URL? = locate()) -> Bool {
        guard let ntHost = ntHostDir else { return false }
        let stampURL = derivedDir.appendingPathComponent(".nt-host-stamp")
        guard let stamp = parseStamp(at: stampURL) else { return true }
        if stamp.upstream != upstreamHead { return true }

        let fm = FileManager.default
        let patchesDir = ntHost.appendingPathComponent("patches", isDirectory: true)
        let patchFiles = ((try? fm.contentsOfDirectory(at: patchesDir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }
        var expectedKeys = Set<String>()
        for f in patchFiles {
            let key = "patch \(f.lastPathComponent)"
            expectedKeys.insert(key)
            guard let h = sha256Hex(of: f), stamp.hashes[key] == h else { return true }
        }
        // Check that no extra stale patches remain in stamp
        let stampedPatchKeys = Set(stamp.hashes.keys.filter { $0.hasPrefix("patch ") })
        if stampedPatchKeys != expectedKeys { return true }

        let headersDir = ntHost.appendingPathComponent("headers", isDirectory: true)
        let headerFiles = ((try? fm.contentsOfDirectory(at: headersDir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "h" }
        for f in headerFiles {
            let key = "header \(f.lastPathComponent)"
            if let existing = stamp.hashes[key] {
                guard let h = sha256Hex(of: f), existing == h else { return true }
            }
        }
        return false
    }
}

/// Auto-discovers an existing `nxnative` engine checkout across managed and common user locations.
enum EngineLocator {
    static var managedRoot: URL {
        Paths.support.appendingPathComponent("Engine", isDirectory: true)
    }
    static var managedUpstream: URL {
        managedRoot.appendingPathComponent("upstream-nxnative", isDirectory: true)
    }
    static var managedDerived: URL {
        managedRoot.appendingPathComponent("derived-nxnative", isDirectory: true)
    }

    static func candidatePaths() -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [
            managedUpstream,
            managedDerived,
            home.appendingPathComponent("nxnative", isDirectory: true),
            home.appendingPathComponent("Downloads/nxnative", isDirectory: true),
            home.appendingPathComponent("Developer/nxnative", isDirectory: true),
            home.appendingPathComponent("Projects/nxnative", isDirectory: true),
        ]
    }

    /// Returns the first valid engine checkout path containing `checkFile`, preferring the managed location.
    static func discoverExisting(checkFile: String?) -> String? {
        let fm = FileManager.default
        let check = checkFile ?? "scripts/build_ipa_from_nsp.py"
        for dir in candidatePaths() {
            let marker = dir.appendingPathComponent(check).path
            if fm.fileExists(atPath: marker) {
                return dir.path
            }
        }
        return nil
    }
}

/// Status of the managed or configured `nxnative` engine.
enum EngineInstallState: Equatable {
    case notInstalled
    case needsRepatch(commit: String, patchCount: Int)
    case ready(commit: String, patchCount: Int, isManaged: Bool)
}

/// One-click engine installer, updater, and auto-repatcher for `seedds/nxnative` + `nt-host`.
@MainActor
final class EngineInstaller: ObservableObject {
    static let shared = EngineInstaller()

    @Published var isWorking = false
    @Published var phase = ""
    @Published var progress: Double = 0
    @Published var logLines: [String] = []
    @Published var errorMessage: String?
    @Published var state: EngineInstallState = .notInstalled

    init() {
        refreshState()
    }

    func refreshState() {
        let fm = FileManager.default
        let ntHost = NtHostBundle.locate()
        let configured = Prefs.enginePath("nxnative")
        let activePath: String? = {
            if let c = configured, !c.isEmpty {
                let exp = (c as NSString).expandingTildeInPath
                if fm.fileExists(atPath: (exp as NSString).appendingPathComponent("scripts/build_ipa_from_nsp.py")) {
                    return exp
                }
            }
            return EngineLocator.discoverExisting(checkFile: "scripts/build_ipa_from_nsp.py")
        }()

        guard let path = activePath else {
            state = .notInstalled
            return
        }

        let u = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        let isManaged = u.path.hasPrefix(EngineLocator.managedRoot.standardizedFileURL.path)
        let upstreamDir: URL = (u.lastPathComponent == "derived-nxnative")
            ? u.deletingLastPathComponent().appendingPathComponent("upstream-nxnative", isDirectory: true)
            : u
        let derivedDir: URL = (u.lastPathComponent == "upstream-nxnative")
            ? u.deletingLastPathComponent().appendingPathComponent("derived-nxnative", isDirectory: true)
            : u

        var head = ""
        if fm.fileExists(atPath: upstreamDir.appendingPathComponent(".git").path) {
            _ = Sh.run(["/usr/bin/git", "-C", upstreamDir.path, "rev-parse", "--verify", "HEAD"], onLine: { head = $0.trimmingCharacters(in: .whitespacesAndNewlines) })
        }
        let shortHead = head.isEmpty ? "local" : String(head.prefix(9))
        let totalPatches = NtHostBundle.patchCount(in: ntHost)

        if let ntHost, !head.isEmpty,
           upstreamDir.lastPathComponent == "upstream-nxnative",
           NtHostBundle.needsRepatch(derivedDir: derivedDir, upstreamHead: head, ntHostDir: ntHost) {
            state = .needsRepatch(commit: shortHead, patchCount: totalPatches)
        } else {
            let stampCount: Int = {
                if let s = NtHostBundle.parseStamp(at: derivedDir.appendingPathComponent(".nt-host-stamp")) {
                    return s.hashes.keys.filter { $0.hasPrefix("patch ") }.count
                }
                return 0
            }()
            state = .ready(commit: shortHead, patchCount: stampCount, isManaged: isManaged)
        }
    }

    /// Auto-detect an existing engine checkout and save it to Prefs if found.
    @discardableResult
    func autoDetect(onChanged: (() -> Void)? = nil) -> String? {
        guard let found = EngineLocator.discoverExisting(checkFile: "scripts/build_ipa_from_nsp.py") else {
            refreshState()
            return nil
        }
        Prefs.setEnginePath("nxnative", found)
        NotificationCenter.default.post(name: .stmEnginePathsChanged, object: nil)
        refreshState()
        onChanged?()
        return found
    }

    /// Re-apply bundled `nt-host` patches to the existing upstream checkout (~2s, no download).
    func repatchOnly(onComplete: (() -> Void)? = nil) {
        guard !isWorking else { return }
        guard let ntHost = NtHostBundle.locate() else {
            errorMessage = L.t("Bundled nt-host patches not found.", "Встроенные патчи nt-host не найдены.")
            return
        }
        let configured = Prefs.enginePath("nxnative").map { ($0 as NSString).expandingTildeInPath }
        let upstreamDir: URL = {
            if let c = configured, !c.isEmpty {
                let u = URL(fileURLWithPath: c, isDirectory: true).standardizedFileURL
                if u.lastPathComponent == "derived-nxnative" {
                    return u.deletingLastPathComponent().appendingPathComponent("upstream-nxnative", isDirectory: true)
                }
                return u
            }
            return EngineLocator.managedUpstream
        }()
        let derivedDir = upstreamDir.deletingLastPathComponent().appendingPathComponent("derived-nxnative", isDirectory: true)

        isWorking = true
        errorMessage = nil
        logLines = []
        progress = 0.2
        phase = L.t("Applying Native Tactics patches…", "Применяю патчи Native Tactics…")

        DispatchQueue.global(qos: .userInitiated).async {
            let script = ntHost.appendingPathComponent("apply_nt_host.py").path
            let rc = Sh.run(["/usr/bin/python3", script, "--upstream", upstreamDir.path, "--derived", derivedDir.path], onLine: { line in
                Task { @MainActor in self.appendLog(line) }
            })
            Task { @MainActor in
                self.isWorking = false
                if rc == 0 {
                    self.progress = 1.0
                    self.phase = L.t("Patches updated!", "Патчи обновлены!")
                    Prefs.setEnginePath("nxnative", upstreamDir.path)
                    NotificationCenter.default.post(name: .stmEnginePathsChanged, object: nil)
                    self.refreshState()
                    onComplete?()
                } else {
                    self.errorMessage = L.t("Patching failed (exit \(rc)).", "Ошибка применения патчей (код \(rc)).")
                }
            }
        }
    }

    /// One-click install or update `seedds/nxnative` at the pinned compatible revision + apply `nt-host` patches.
    func installOrUpdate(onComplete: (() -> Void)? = nil) {
        guard !isWorking else { return }
        let ntHost = NtHostBundle.locate()
        let pin = NtHostBundle.pinnedCommit(in: ntHost)
        let root = EngineLocator.managedRoot
        let upstream = EngineLocator.managedUpstream
        let derived = EngineLocator.managedDerived

        isWorking = true
        errorMessage = nil
        logLines = []
        progress = 0.05
        phase = L.t("Preparing engine folder…", "Подготовка папки движка…")

        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            do {
                try fm.createDirectory(at: root, withIntermediateDirectories: true)
            } catch {
                Task { @MainActor in
                    self.isWorking = false
                    self.errorMessage = error.localizedDescription
                }
                return
            }

            let stepLog: (String) -> Void = { line in
                Task { @MainActor in self.appendLog(line) }
            }

            // 1. Initialize or reuse git repo at managedUpstream
            let gitDir = upstream.appendingPathComponent(".git")
            if !fm.fileExists(atPath: gitDir.path) {
                try? fm.createDirectory(at: upstream, withIntermediateDirectories: true)
                let rcInit = Sh.run(["/usr/bin/git", "-C", upstream.path, "init", "-q"], onLine: stepLog)
                guard rcInit == 0 else {
                    Task { @MainActor in
                        self.isWorking = false
                        self.errorMessage = L.t("git init failed (is Xcode Command Line Tools installed?).", "Ошибка git init (проверьте Xcode Command Line Tools).")
                    }
                    return
                }
                _ = Sh.run(["/usr/bin/git", "-C", upstream.path, "remote", "remove", "origin"], onLine: { _ in })
                let rcRem = Sh.run(["/usr/bin/git", "-C", upstream.path, "remote", "add", "origin", NtHostBundle.defaultUpstreamURL], onLine: stepLog)
                guard rcRem == 0 else {
                    Task { @MainActor in
                        self.isWorking = false
                        self.errorMessage = L.t("Failed to configure git remote.", "Не удалось настроить git remote.")
                    }
                    return
                }
            }

            Task { @MainActor in
                self.progress = 0.20
                self.phase = L.t("Downloading nxnative (\(pin.prefix(9)))…", "Скачиваю nxnative (\(pin.prefix(9)))…")
            }

            let rcFetch = Sh.run(["/usr/bin/git", "-C", upstream.path, "fetch", "--depth", "1", "origin", pin], onLine: stepLog)
            guard rcFetch == 0 else {
                Task { @MainActor in
                    self.isWorking = false
                    self.errorMessage = L.t("Download failed. Check internet connection and try again.", "Не удалось скачать движок. Проверьте интернет и попробуйте снова.")
                }
                return
            }

            Task { @MainActor in
                self.progress = 0.50
                self.phase = L.t("Checking out engine files…", "Распаковываю файлы движка…")
            }

            let rcCo = Sh.run(["/usr/bin/git", "-C", upstream.path, "checkout", "-f", "-q", "FETCH_HEAD"], onLine: stepLog)
            guard rcCo == 0 else {
                Task { @MainActor in
                    self.isWorking = false
                    self.errorMessage = L.t("git checkout failed (exit \(rcCo)).", "Ошибка git checkout (код \(rcCo)).")
                }
                return
            }

            // 2. Apply bundled nt-host patches if available
            if let ntHost {
                Task { @MainActor in
                    self.progress = 0.68
                    self.phase = L.t("Applying Native Tactics patches (\(NtHostBundle.patchCount(in: ntHost)))…", "Применяю патчи Native Tactics (\(NtHostBundle.patchCount(in: ntHost)))…")
                }
                let script = ntHost.appendingPathComponent("apply_nt_host.py").path
                let rcPatch = Sh.run(["/usr/bin/python3", script, "--upstream", upstream.path, "--derived", derived.path], onLine: stepLog)
                guard rcPatch == 0 else {
                    Task { @MainActor in
                        self.isWorking = false
                        self.errorMessage = L.t("Failed to apply nt-host patches (exit \(rcPatch)).", "Ошибка применения патчей nt-host (код \(rcPatch)).")
                    }
                    return
                }
            }

            Task { @MainActor in
                self.progress = 1.0
                self.isWorking = false
                self.phase = L.t("Engine ready!", "Движок готов!")
                Prefs.setEnginePath("nxnative", upstream.path)
                NotificationCenter.default.post(name: .stmEnginePathsChanged, object: nil)
                self.refreshState()
                onComplete?()
            }
        }
    }

    private func appendLog(_ line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        logLines.append(trimmed)
        if logLines.count > 8 {
            logLines.removeFirst(logLines.count - 8)
        }
    }
}
