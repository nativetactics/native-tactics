import Foundation
import CryptoKit

enum EngineSourceCheckout {
    enum Phase { case fetch, checkout }

    enum Failure: LocalizedError {
        case initialization, remote, status, localChanges, download, unexpectedRevision, checkout(Int32)

        var errorDescription: String? {
            switch self {
            case .initialization:
                return L.t("git init failed (is Xcode Command Line Tools installed?).", "Ошибка git init (проверьте Xcode Command Line Tools).")
            case .remote:
                return L.t("Failed to configure git remote.", "Не удалось настроить git remote.")
            case .status:
                return L.t("Could not check the engine checkout for local changes.", "Не удалось проверить локальные изменения в исходниках движка.")
            case .localChanges:
                return L.t("Save your local changes to the engine checkout before updating.", "Сохраните локальные изменения в исходниках движка перед обновлением.")
            case .download:
                return L.t("Download failed. Check internet connection and try again.", "Не удалось скачать движок. Проверьте интернет и попробуйте снова.")
            case .unexpectedRevision:
                return L.t("The downloaded engine revision does not match the pinned commit.", "Скачанная ревизия движка не совпадает с закреплённым коммитом.")
            case .checkout(let code):
                return L.t("git checkout failed (exit \(code)).", "Ошибка git checkout (код \(code)).")
            }
        }
    }

    static func update(at directory: URL, pin: String, remoteURL: String = NtHostBundle.defaultUpstreamURL,
                       onPhase: (Phase) -> Void, onLine: @escaping (String) -> Void) throws {
        func git(_ args: [String], output: ((String) -> Void)? = nil) -> Int32 {
            Sh.run(["/usr/bin/git", "-C", directory.path] + args, onLine: output ?? onLine)
        }

        func requireCleanTrackedFiles() throws {
            var changed = false
            let result = git(["status", "--porcelain=v1", "--untracked-files=no", "--ignore-submodules=none"]) {
                changed = true
                onLine($0)
            }
            guard result == 0 else { throw Failure.status }
            guard !changed else { throw Failure.localChanges }
        }

        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        if !fm.fileExists(atPath: directory.appendingPathComponent(".git").path) {
            guard git(["init", "-q"]) == 0 else { throw Failure.initialization }
        }
        try requireCleanTrackedFiles()

        var hasOrigin = false
        guard git(["remote"], output: { if $0 == "origin" { hasOrigin = true } }) == 0 else {
            throw Failure.remote
        }
        if !hasOrigin {
            guard git(["remote", "add", "origin", remoteURL]) == 0 else { throw Failure.remote }
        }

        onPhase(.fetch)
        guard git(["fetch", "--depth", "1", "origin", pin]) == 0 else { throw Failure.download }
        var fetched = ""
        guard git(["rev-parse", "--verify", "FETCH_HEAD^{commit}"], output: { fetched = $0 }) == 0,
              fetched.hasPrefix(pin) else { throw Failure.unexpectedRevision }

        onPhase(.checkout)
        try requireCleanTrackedFiles()
        let result = git(["checkout", "--detach", "--no-overwrite-ignore", "-q", fetched])
        guard result == 0 else { throw Failure.checkout(result) }
    }
}

/// Locates bundled or workspace `nt-host` patch layer and checks whether a derived engine tree needs repatching.
enum NtHostBundle {
    static let defaultUpstreamURL = "https://github.com/seedds/nxnative.git"
    static let fallbackPinnedCommit = "6304ee3c50f92b400dc1fc8dd4e2c35950b70c69"

    /// Find `nt-host` containing `apply_nt_host.py` and `patches/` (Contents/Resources/nt-host first, then dev repo).
    static func bundledLocation() -> URL? {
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

    /// Use the layer belonging to the snapshot. Never apply a newly selected kit
    /// to a custom checkout or to an in-flight build using an earlier kit.
    static func locate(for checkout: URL? = nil) -> URL? {
        let root = checkout?.standardizedFileURL.deletingLastPathComponent() ?? EngineLocator.managedRoot
        if EngineKitStore.kitID(for: root, base: EngineLocator.baseRoot) != nil {
            return root.appendingPathComponent("nt-host", isDirectory: true)
        }
        return bundledLocation()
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

    struct EngineUpdate: Equatable {
        let installed: String
        let required: String

        var reason: String {
            let target = required.prefix(9)
            if installed.isEmpty {
                return L.t("The installed revision could not be verified. The bundled patches require nxnative \(target).",
                           "Не удалось проверить установленную версию. Для встроенных патчей нужен nxnative \(target).")
            }
            return L.t("Installed nxnative \(installed.prefix(9)). The bundled patches require \(target).",
                       "Установлен nxnative \(installed.prefix(9)). Для встроенных патчей нужна версия \(target).")
        }
    }

    static func checkoutHead(at upstream: URL) -> String {
        guard FileManager.default.fileExists(atPath: upstream.appendingPathComponent(".git").path) else { return "" }
        var head = ""
        let rc = Sh.run(["/usr/bin/git", "-C", upstream.path, "rev-parse", "--verify", "HEAD^{commit}"],
                        onLine: { head = $0.trimmingCharacters(in: .whitespacesAndNewlines) })
        guard rc == 0, head.range(of: #"^[0-9a-f]{40}([0-9a-f]{24})?$"#, options: .regularExpression) != nil else { return "" }
        return head
    }

    /// Only the two installer-owned directories follow the bundled pin. The derived stamp
    /// can match a previous checkout perfectly even when its source is no longer compatible.
    static func managedUpdate(at checkout: URL, head: String? = nil, pin: String? = nil,
                              root: URL = EngineLocator.managedRoot) -> EngineUpdate? {
        guard EngineLocator.isManaged(checkout, root: root) else { return nil }
        let installed = head ?? checkoutHead(at: root.appendingPathComponent("upstream-nxnative", isDirectory: true))
        let required = pin ?? pinnedCommit(in: locate(for: checkout))
        guard !installed.hasPrefix(required) else { return nil }
        return EngineUpdate(installed: installed, required: required)
    }

    static func selfTestEngineUpdate() -> Bool {
        let root = URL(fileURLWithPath: "/fixture/Engine", isDirectory: true)
        let current = fallbackPinnedCommit
        let old = String(repeating: "0", count: 40)
        func update(_ path: String, _ head: String, _ pin: String) -> EngineUpdate? {
            managedUpdate(at: URL(fileURLWithPath: path, isDirectory: true), head: head, pin: pin, root: root)
        }
        for path in ["/fixture/Engine/upstream-nxnative", "/fixture/Engine/derived-nxnative"] {
            guard update(path, old, current) == EngineUpdate(installed: old, required: current),
                  update(path, "", current) == EngineUpdate(installed: "", required: current),
                  update(path, current, current) == nil,
                  update(path, current, String(current.prefix(9))) == nil else { return false }
        }
        return ["/fixture/Engine2/upstream-nxnative", "/fixture/Engine/custom/upstream-nxnative",
                "/fixture/Engine/other", "/custom/derived-nxnative"].allSatisfy { update($0, old, current) == nil }
    }

    static func patchCount(in ntHostDir: URL? = locate()) -> Int {
        guard let dir = ntHostDir else { return 0 }
        let patches = dir.appendingPathComponent("patches", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: patches, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.count
    }

    /// Parse `.nt-host-stamp` into an upstream commit and hashes of patch inputs.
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

    private struct PatchInputs: Decodable {
        struct Copy: Decodable { let src: String }
        let copy_into: [Copy]?
    }

    /// True if the checkout, patches, headers or files copied by the patches have changed.
    static func needsRepatch(derivedDir: URL, upstreamHead: String, ntHostDir: URL? = locate()) -> Bool {
        guard let ntHost = ntHostDir else { return false }
        let stampURL = derivedDir.appendingPathComponent(".nt-host-stamp")
        guard let stamp = parseStamp(at: stampURL) else { return true }
        if stamp.upstream != upstreamHead { return true }

        let fm = FileManager.default
        let patchesDir = ntHost.appendingPathComponent("patches", isDirectory: true)
        guard let entries = try? fm.contentsOfDirectory(at: patchesDir, includingPropertiesForKeys: nil) else { return true }
        let patchFiles = entries.filter { $0.pathExtension == "json" }
        guard !patchFiles.isEmpty else { return true }
        var inputs: [String: URL] = [:]
        var payloadPaths: Set<String> = ["apply_nt_host.py"]
        for f in patchFiles {
            guard let data = try? Data(contentsOf: f),
                  let patch = try? JSONDecoder().decode(PatchInputs.self, from: data) else { return true }
            inputs["patch \(f.lastPathComponent)"] = f
            payloadPaths.formUnion((patch.copy_into ?? []).map(\.src))
        }
        for folder in ["include", "headers"] {
            let directory = ntHost.appendingPathComponent(folder, isDirectory: true)
            guard let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return true }
            for file in files where file.pathExtension == "h" {
                let path = "\(folder)/\(file.lastPathComponent)"
                inputs["header \(path)"] = file
                payloadPaths.remove(path)
            }
        }
        for path in payloadPaths { inputs["payload \(path)"] = ntHost.appendingPathComponent(path) }
        guard Set(stamp.hashes.keys) == Set(inputs.keys) else { return true }
        for (key, file) in inputs {
            guard let digest = sha256Hex(of: file), digest == stamp.hashes[key] else { return true }
        }
        return false
    }
}

/// Auto-discovers an existing `nxnative` engine checkout across managed and common user locations.
enum EngineLocator {
    static var baseRoot: URL {
        Paths.support.appendingPathComponent("Engine", isDirectory: true)
    }
    static var managedRoot: URL {
        let base = baseRoot
        guard FileManager.default.fileExists(atPath: base.appendingPathComponent("engine-selection.json").path)
        else { return base }
        return (try? EngineKitStore.application.activeRoot()) ?? base
    }

    static func resolveSelection(_ checkout: URL, base: URL, active: URL) -> URL {
        guard EngineKitStore.owns(checkout, base: base) else { return checkout }
        return active.appendingPathComponent("upstream-nxnative", isDirectory: true)
    }
    static var managedUpstream: URL {
        managedRoot.appendingPathComponent("upstream-nxnative", isDirectory: true)
    }
    static var managedDerived: URL {
        managedRoot.appendingPathComponent("derived-nxnative", isDirectory: true)
    }

    static func isManaged(_ directory: URL, root: URL = managedRoot) -> Bool {
        let path = directory.standardizedFileURL
        return (path.lastPathComponent == "upstream-nxnative" || path.lastPathComponent == "derived-nxnative")
            && path.deletingLastPathComponent().path == root.standardizedFileURL.path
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
    case needsEngineUpdate(NtHostBundle.EngineUpdate)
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
    @Published private(set) var kitOffer: EngineKit.Signed?
    @Published private(set) var kitSelection = EngineKitStore.Selection()
    @Published private(set) var activeKit: EngineKit?
    @Published private(set) var kitNotice: String?
    @Published private(set) var kitIssue: String?
    private var selectionContext: EngineKitStore.Context?
    @Published private(set) var checkingPython = false
    @Published private(set) var pythonReadiness: PythonEnv.NxNativeReadiness?
    private var pythonCheckID = UUID()
    private var scheduledPythonCheck: Task<Void, Never>?

    func installBuildModules() {
        guard !isWorking, !checkingPython else { return }
        clearPythonCheck()
        isWorking = true
        progress = 0
        phase = L.t("Installing build modules from PyPI…", "Устанавливаем модули для сборки с PyPI…")
        logLines = []
        errorMessage = nil
        Task { @MainActor in
            do {
                try await Task.detached(priority: .utility) { try BuildPython.install() }.value
            } catch {
                errorMessage = String(describing: error)
            }
            phase = ""
            isWorking = false
            checkPython()
        }
    }

    private func clearPythonCheck() {
        scheduledPythonCheck?.cancel()
        pythonCheckID = UUID()
        checkingPython = false
        pythonReadiness = nil
    }

    /// Only called by explicit engine actions. Opening Settings never runs a checkout's Python.
    func checkPython(at rawPath: String? = nil, afterTyping: Bool = false) {
        clearPythonCheck()
        guard !isWorking, let engine = EngineRegistry.shared.engine(id: "nxnative") else { return }
        let path = rawPath.map { engine.resolvedCheckout(saved: $0) } ?? engine.path
        guard engine.available(at: path) else { return }
        let configured = engine.python ?? "python3"
        let env = PythonEnv.buildEnvironment(overrides: engine.env)
        let id = pythonCheckID
        checkingPython = true
        scheduledPythonCheck = Task { @MainActor in
            if afterTyping { try? await Task.sleep(nanoseconds: 400_000_000) }
            guard !Task.isCancelled else { return }
            DispatchQueue.global(qos: .utility).async {
                let result = PythonEnv.nxNativeReadiness(configured: configured, enginePath: path, env: env)
                Task { @MainActor in
                    guard self.pythonCheckID == id else { return }
                    self.pythonReadiness = result
                    self.checkingPython = false
                }
            }
        }
    }

    init() {
        refreshState()
    }

    func refreshState() {
        updateSelection()
        guard let engine = EngineRegistry.shared.engine(id: "nxnative"), engine.available else {
            state = .notInstalled
            return
        }

        let u = URL(fileURLWithPath: engine.path, isDirectory: true).standardizedFileURL
        let ntHost = NtHostBundle.locate(for: u)
        let isManaged = EngineLocator.isManaged(u)
        let upstreamDir: URL = (u.lastPathComponent == "derived-nxnative")
            ? u.deletingLastPathComponent().appendingPathComponent("upstream-nxnative", isDirectory: true)
            : u
        let derivedDir: URL = (u.lastPathComponent == "upstream-nxnative")
            ? u.deletingLastPathComponent().appendingPathComponent("derived-nxnative", isDirectory: true)
            : u

        let head = NtHostBundle.checkoutHead(at: upstreamDir)
        if let update = NtHostBundle.managedUpdate(at: u, head: head, pin: NtHostBundle.pinnedCommit(in: ntHost)) {
            state = .needsEngineUpdate(update)
            return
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

    private func updateSelection() {
        let store = EngineKitStore.application
        let context = EngineKitStore.Context.current
        kitIssue = nil
        activeKit = nil
        do {
            let current = try store.selection()
            guard context.base == store.base else { throw EngineKit.Failure.changed }
            if kitSelection != current || context != selectionContext {
                kitOffer = nil
                kitNotice = nil
            }
            selectionContext = context
            kitSelection = current
            if current.active != EngineKit.bundled {
                activeKit = try store.signedRelease(current.active).kit
            }
            if !context.managed { kitIssue = EngineKit.Failure.custom.localizedDescription }
        } catch {
            selectionContext = nil
            kitOffer = nil
            kitNotice = nil
            kitIssue = error.localizedDescription
        }
    }

    func checkEngineChannel() {
        guard !isWorking else { return }
        updateSelection()
        guard kitIssue == nil, let context = selectionContext else { return }
        let store = EngineKitStore.application
        let expected = kitSelection
        clearPythonCheck()
        kitNotice = nil
        kitOffer = nil
        isWorking = true
        logLines = []
        progress = 0.1
        phase = L.t("Checking for signed engine releases…", "Проверяю подписанные выпуски движка…")
        errorMessage = nil
        Task {
            defer { isWorking = false }
            do {
                let release = try await EngineKit.fetch(trust: store.trust)
                guard store.base == context.base, context == .current, try store.selection() == expected else {
                    throw EngineKit.Failure.changed
                }
                switch try store.channelStatus(release, expected: expected) {
                case .noUpdate:
                    kitNotice = L.t("No newer engine kit is available.", "Новых комплектов движка пока нет.")
                case .current:
                    kitNotice = L.t("The latest engine kit is active.", "Уже используется последний комплект движка.")
                case .available:
                    kitOffer = release
                }
            } catch EngineKit.Failure.noRelease {
                kitNotice = EngineKit.Failure.noRelease.localizedDescription
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func switchEngineKit(rollback: Bool, onChanged: ((String) -> Void)?) {
        guard !isWorking else { return }
        let store = EngineKitStore.application
        let expected = kitSelection
        let offer = kitOffer
        let context = EngineKitStore.Context.current
        if !context.managed {
            errorMessage = EngineKit.Failure.custom.localizedDescription
            return
        }
        guard context == selectionContext, context.base == store.base, rollback || offer != nil else {
            errorMessage = EngineKit.Failure.changed.localizedDescription
            return
        }
        let activateIf: @Sendable () -> Bool = { context == .current && !Task.isCancelled }
        clearPythonCheck()
        isWorking = true
        progress = 0.05
        errorMessage = nil
        kitNotice = nil
        logLines = []
        phase = rollback
            ? L.t("Verifying the previous engine…", "Проверяю предыдущий движок…")
            : L.t("Downloading the engine, patches and shader translator…", "Скачиваю движок, патчи и переводчик шейдеров…")
        Task {
            do {
                let root: URL
                if rollback {
                    root = try await Task.detached(priority: .userInitiated) {
                        try store.rollBack(expected: expected, activateIf: activateIf)
                    }.value
                } else if let offer {
                    root = try await store.download(offer, expected: expected, activateIf: activateIf) { fraction in
                        Task { @MainActor in
                            guard self.isWorking else { return }
                            self.progress = fraction
                            self.phase = L.t("Checking the engine and applying patches…", "Проверяю движок и применяю патчи…")
                        }
                    }
                } else { throw EngineKit.Failure.changed }
                guard context == .current else {
                    throw EngineKit.Failure.changed
                }
                let selected = root.appendingPathComponent("upstream-nxnative", isDirectory: true).path
                Prefs.setEnginePath("nxnative", selected)
                isWorking = false
                progress = 1
                refreshState()
                checkPython(at: selected)
                kitNotice = L.t("Engine switched. Check the library for game updates. Installed games were kept.",
                                "Движок переключён. Обновления игр смотрите в библиотеке. Установленные игры сохранены.")
                NotificationCenter.default.post(name: .stmEnginePathsChanged, object: nil)
                NotificationCenter.default.post(name: .stmLibraryMetadataRefresh, object: nil)
                onChanged?(selected)
            } catch {
                isWorking = false
                refreshState()
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Auto-detect an existing engine checkout and save it to Prefs if found.
    @discardableResult
    func autoDetect(onChanged: (() -> Void)? = nil) -> String? {
        guard let found = EngineLocator.discoverExisting(checkFile: "scripts/build_ipa_from_nsp.py") else {
            clearPythonCheck()
            refreshState()
            return nil
        }
        Prefs.setEnginePath("nxnative", found)
        NotificationCenter.default.post(name: .stmEnginePathsChanged, object: nil)
        refreshState()
        checkPython(at: found)
        onChanged?()
        return found
    }

    /// Re-apply bundled `nt-host` patches to the existing upstream checkout (~2s, no download).
    func repatchOnly(onComplete: (() -> Void)? = nil) {
        guard !isWorking else { return }
        let context = EngineKitStore.Context.current
        let store = EngineKitStore.application
        let configured = EngineRegistry.shared.engine(id: "nxnative")?.path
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
        guard let plan = try? EngineKitStore.Maintenance(store: store, context: context,
                            upstream: upstreamDir, allowExternalRepair: true),
              let ntHost = NtHostBundle.bundledLocation() else {
            errorMessage = EngineKit.Failure.layer.localizedDescription
            return
        }
        let derivedDir = plan.derived

        isWorking = true
        errorMessage = nil
        logLines = []
        progress = 0.2
        clearPythonCheck()
        phase = L.t("Applying Native Tactics patches…", "Применяю патчи Native Tactics…")

        DispatchQueue.global(qos: .userInitiated).async {
            let writer: EngineKitStore.Writer
            do { writer = try plan.acquire(in: .current) }
            catch {
                Task { @MainActor in
                    self.isWorking=false
                    self.errorMessage=error.localizedDescription
                }
                return
            }
            defer { withExtendedLifetime(writer) {} }
            if let update = NtHostBundle.managedUpdate(at: plan.upstream, pin: NtHostBundle.pinnedCommit(in: ntHost),
                                                       root: plan.store.base) {
                Task { @MainActor in
                    self.isWorking = false
                    guard plan.valid(writer, in: .current) else {
                        self.refreshState()
                        self.errorMessage = EngineKit.Failure.changed.localizedDescription
                        return
                    }
                    self.state = .needsEngineUpdate(update)
                }
                return
            }
            let script = ntHost.appendingPathComponent("apply_nt_host.py").path
            guard plan.valid(writer, in: .current) else {
                Task { @MainActor in
                    self.isWorking = false
                    self.refreshState()
                    self.errorMessage = EngineKit.Failure.changed.localizedDescription
                }
                return
            }
            let rc = Sh.run(["/usr/bin/python3", script, "--upstream", plan.upstream.path, "--derived", derivedDir.path], onLine: { line in
                Task { @MainActor in self.appendLog(line) }
            })
            Task { @MainActor in
                self.isWorking = false
                guard plan.valid(writer, in: .current) else {
                    self.refreshState()
                    self.errorMessage = EngineKit.Failure.changed.localizedDescription
                    return
                }
                if rc == 0 {
                    self.progress = 1.0
                    self.phase = L.t("Patches updated!", "Патчи обновлены!")
                    Prefs.setEnginePath("nxnative", plan.upstream.path)
                    NotificationCenter.default.post(name: .stmEnginePathsChanged, object: nil)
                    self.refreshState()
                    self.checkPython(at: plan.upstream.path)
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
        let context = EngineKitStore.Context.current
        let store = EngineKitStore.application
        let root = store.base
        let upstream = root.appendingPathComponent("upstream-nxnative", isDirectory: true)
        guard let plan = try? EngineKitStore.Maintenance(store: store, context: context, upstream: upstream) else {
            errorMessage = EngineKit.Failure.changed.localizedDescription
            return
        }
        let ntHost = NtHostBundle.bundledLocation()
        let pin = NtHostBundle.pinnedCommit(in: ntHost)
        let derived = plan.derived

        isWorking = true
        errorMessage = nil
        logLines = []
        progress = 0.05
        clearPythonCheck()
        phase = L.t("Preparing engine folder…", "Подготовка папки движка…")

        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            let writer: EngineKitStore.Writer
            do {
                writer = try plan.acquire(in: .current)
                try fm.createDirectory(at: root, withIntermediateDirectories: true)
                guard plan.valid(writer, in: .current) else { throw EngineKit.Failure.changed }
            } catch {
                Task { @MainActor in
                    self.isWorking = false
                    self.errorMessage = error.localizedDescription
                }
                return
            }

            defer { withExtendedLifetime(writer) {} }
            let stepLog: (String) -> Void = { line in
                Task { @MainActor in self.appendLog(line) }
            }

            do {
                try EngineSourceCheckout.update(at: upstream, pin: pin, onPhase: { phase in
                    Task { @MainActor in
                        switch phase {
                        case .fetch:
                            self.progress = 0.20
                            self.phase = L.t("Downloading nxnative (\(pin.prefix(9)))…", "Скачиваю nxnative (\(pin.prefix(9)))…")
                        case .checkout:
                            self.progress = 0.50
                            self.phase = L.t("Checking out engine files…", "Распаковываю файлы движка…")
                        }
                    }
                }, onLine: stepLog)
                guard plan.valid(writer, in: .current) else { throw EngineKit.Failure.changed }
                if NtHostBundle.managedUpdate(at: upstream, pin: pin, root: plan.store.base) != nil {
                    throw EngineSourceCheckout.Failure.unexpectedRevision
                }
            } catch {
                Task { @MainActor in
                    self.isWorking = false
                    self.refreshState()
                    self.errorMessage = error.localizedDescription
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
                guard plan.valid(writer, in: .current) else {
                    Task { @MainActor in
                        self.isWorking = false
                        self.refreshState()
                        self.errorMessage = EngineKit.Failure.changed.localizedDescription
                    }
                    return
                }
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
                self.isWorking = false
                guard plan.valid(writer, in: .current) else {
                    self.refreshState()
                    self.errorMessage = EngineKit.Failure.changed.localizedDescription
                    return
                }
                self.progress = 1.0
                self.phase = L.t("Engine ready!", "Движок готов!")
                Prefs.setEnginePath("nxnative", upstream.path)
                NotificationCenter.default.post(name: .stmEnginePathsChanged, object: nil)
                self.refreshState()
                self.checkPython(at: upstream.path)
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
