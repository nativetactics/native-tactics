import Foundation
import AppKit
import UniformTypeIdentifiers

/// Immutable setup/firmware status for UI — computed off the main thread.
struct SetupSnapshot {
    var keysProblem: String?
    var firmwareProblem: String?
    var status: String
    var setupReady: Bool
    var loading: Bool
    var state: SetupState
    var keysPath: String
    var titleKeysPath: String
    var keys: KeysReport?
    var firmwarePath: String
    var firmware: FirmwareInfo?
    var detectedKeys: [String]
    var switch2KeysSkipped: Bool
    var setupSkipped: Bool
    var metalSkipped: Bool
    static let loading = SetupSnapshot(
        keysProblem: nil, firmwareProblem: nil, status: L.t("Checking…", "Проверка…"),
        setupReady: false, loading: true, state: SetupState(), keysPath: "", titleKeysPath: "",
        keys: nil, firmwarePath: "", firmware: nil, detectedKeys: [], switch2KeysSkipped: false,
        setupSkipped: false, metalSkipped: false
    )
}

struct LogCopyFeedback {
    enum Status { case idle, copying, copied, failed }
    private(set) var status = Status.idle
    private(set) var request: UUID?

    @discardableResult
    mutating func begin() -> UUID {
        let id = UUID()
        request = id
        status = .copying
        return id
    }

    mutating func finish(_ id: UUID, text: String, write: (String) -> Bool) {
        // A superseded read must not even clear the pasteboard.
        guard request == id, status == .copying else { return }
        status = !text.isEmpty && write(text) ? .copied : .failed
    }

    mutating func dismiss(_ id: UUID) {
        if request == id { self = Self() }
    }

    @MainActor static func waitForDisplay() async throws {
        // A stalled main thread should consume at most one interval.
        for _ in 0..<20 { try await Task.sleep(for: .milliseconds(100)) }
    }
}

final class WizardModel: ObservableObject {
    let library = LibraryStore()
    @Published var showingBuild = false
    enum Step: Int, CaseIterable { case notice, keys, firmware, metal, game, build }
    @Published var step: Step = .notice
    @Published var accepted = Prefs.d.bool(forKey: "legalAccepted")

    // Path references exist only in this wizard. Never store them in preferences.
    private var importedSources = [String: String]()
    @Published var keysPath: String = ""
    @Published var titleKeysPath: String = ""
    @Published var keys: KeysReport?
    @Published var detectedKeys: [String] = []
    @Published var keysError: String?

    @Published var firmwarePath: String = ""
    @Published var firmware: FirmwareInfo?
    @Published var firmwareError: String?
    /// true once keys + firmware are stored and valid: the app opens on the Library screen instead of the setup steps
    @Published var setupDone = Prefs.d.bool(forKey: "legalAccepted") && Prefs.d.bool(forKey: "setupCompleted")
    @Published var setupMessage: String?   // why the app came back to setup (stored copy missing / changed)
    @Published var status = L.t("Checking…", "Проверка…")
    @Published var setupSnapshot = SetupSnapshot.loading
    @Published var metal: MetalToolchain? = MetalToolchain.cached

    @Published var metalSkipped = false
    @Published var metalInstalling = false
    @Published var metalProgress: Double?
    @Published private(set) var metalWatch = MetalDownloadWatch()
    @Published var metalLog: [String] = []
    @Published var metalResult: Int32?

    /// Setup/Keychain work shares `Setup.queue` with SecureStore migration.
    private var setupGeneration = 0

    /// Background inspections of game inputs (base/update/DLC) — separate generations per slot.
    private let inspectQueue = DispatchQueue(label: "local.nativetactics.inspect", qos: .userInitiated)
    private var baseGen = 0
    private var updateGen = 0
    private var dlcGen = 0
    private var activeInspectTokens: Set<UUID> = []
    private var testInspectTokens: [UUID] = []
    private var originalBase: GameInfo? = nil
    @Published var cachedKeysOptional = false
    @Published var cachedInputKind: NxNativeInput.Kind? = nil
    @Published var cachedNupHasEmbeddedDLC = false
    @Published var cachedRequest: BuildRequest? = nil
    @Published var inspectPending = false

    private var activeOps = 0
    @Published var busy = false
    @Published var lastBuiltAppURL: URL?
    @Published var logRevision = 0
    private var enginePathsObserver: NSObjectProtocol?

    init() {
        enginePathsObserver = NotificationCenter.default.addObserver(forName: .stmEnginePathsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.refreshCompat()
            self?.rebuildCachedRequest()
        }
        revalidate()
        refreshVaultInfo()
        if metal == nil { recheckMetal() }
    }
    deinit {
        if let enginePathsObserver {
            NotificationCenter.default.removeObserver(enginePathsObserver)
        }
    }

    func recheckMetal() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let t = MetalToolchain.detect(refresh: true)
            DispatchQueue.main.async { self?.metal = t }
        }
    }
    /// "Continue without it": remembered in settings.json on Setup.queue; bumps setupGeneration so an older revalidate cannot roll it back.
    func skipMetal(_ on: Bool = true) {
        setupGeneration += 1
        metalSkipped = on
        setupSnapshot.metalSkipped = on
        Setup.queue.async { var s = Setup.load(); s.metalSkipped = on; Setup.save(s) }
    }
    /// Download Xcode's Metal Toolchain component (xcodebuild -downloadComponent MetalToolchain), then check again.
    func installMetal() {
        guard let x = metal?.xcodeDir, !metalInstalling else { return }
        metalInstalling = true; metalLog = []; metalProgress = nil; metalResult = nil
        let attempt = metalWatch.begin(now: ProcessInfo.processInfo.systemUptime)
        DispatchQueue.main.asyncAfter(deadline: .now() + MetalDownloadWatch.delay) { [weak self] in
            self?.metalWatch.check(attempt, now: ProcessInfo.processInfo.systemUptime)
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let st = MetalToolchain.install(xcode: x) { [weak self] line, p in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.metalWatch.progress(attempt, percent: p) else { return }
                    self.metalLog.append(line)
                    if let p { self.metalProgress = p }
                }
            }
            DispatchQueue.main.async { [weak self] in self?.metalWatch.end(attempt) }
            let t = MetalToolchain.detect(refresh: true)
            DispatchQueue.main.async {
                guard let self else { return }
                self.metalInstalling = false; self.metalResult = st; self.metal = t
                if t.ok { self.metalProgress = 1; self.skipMetal(false) }
            }
        }
    }
    /// A saved MacNativeGames choice applies only while that engine is selected.
    var metalEngineID: String? { compat.engine?.id ?? preferredEngine }
    var canSkipMetal: Bool { metalEngineID == "macnativegames" }
    var metalSkipApplies: Bool { canSkipMetal && metalSkipped }
    var metalNeedsAttention: Bool { metal?.ok == false && !metalSkipApplies }

    private func beginOp() { activeOps += 1; busy = activeOps > 0 }
    private func endOp() { activeOps = max(0, activeOps - 1); busy = activeOps > 0 }
    // Self-test hooks (C33/C34).
    func beginOpForTest() { beginOp() }
    func endOpForTest() { endOp() }
    var inspectGenerationForTest: Int {
        get { baseGen }
        set { baseGen = newValue; updateGen = newValue; dlcGen = newValue }
    }
    var pendingInspectionsForTest: Int { activeInspectTokens.count }
    func beginInspectForTest() { testInspectTokens.append(beginInspect()) }
    func endInspectForTest() {
        if let tok = testInspectTokens.popLast() { endInspect(tok) }
    }
    func applySetupSnapshotForTest(_ snap: SetupSnapshot, completeSetup: Bool) {
        applySetupSnapshot(snap, completeSetup: completeSetup)
    }
    func trimLogForTest() { trimLog(&log) }
    func bumpLogRevisionForTest() { bumpLogRevision() }

    @discardableResult
    private func beginInspect() -> UUID {
        let token = UUID()
        activeInspectTokens.insert(token)
        inspectPending = true
        beginOp()
        return token
    }
    private func endInspect(_ token: UUID) {
        guard activeInspectTokens.remove(token) != nil else { return }
        inspectPending = !activeInspectTokens.isEmpty
        endOp()
    }

    /// Capture a SetupSnapshot off-main (Keychain / SecureStore I/O).
    static func computeSetupSnapshot(accepted: Bool) -> SetupSnapshot {
        let s = Setup.load()
        let kp = Setup.keysProblem()
        // When keys are missing/invalid, firmware cannot be reported healthy/green.
        let fp: String?
        if kp == nil {
            fp = Setup.firmwareProblem()
        } else if s.firmwareFiles.isEmpty {
            fp = L.t("Firmware is not set up yet.", "Прошивка ещё не указана.")
        } else {
            fp = L.t("Keys are required to verify stored firmware.", "Для проверки прошивки нужны рабочие ключи.")
        }
        let detected = Keys.autodetect()
        var keysPath = ""
        var titleKeysPath = ""
        var keys: KeysReport?
        var firmwarePath = ""
        var firmware: FirmwareInfo?
        if kp == nil {
            keysPath = Setup.keysPath
            keys = Keys.parse(Setup.keysPath)
            if FileManager.default.fileExists(atPath: Setup.titleKeysPath) { titleKeysPath = Setup.titleKeysPath }
        }
        if fp == nil {
            firmwarePath = Setup.firmwareDir.path
            firmware = FirmwareInfo(version: s.firmwareVersion, ncaCount: s.firmwareFiles.count, fontNCAs: max(0, s.firmwareFiles.count - 1))
        }
        let status = Setup.statusLine(keysProblem: kp, firmwareProblem: fp, state: s)
        let switch2 = s.switch2KeysSkipped == true
        let setupSkipped = s.setupSkipped == true
        let ready = accepted && ((kp == nil && fp == nil) || switch2 || setupSkipped)
        return SetupSnapshot(
            keysProblem: kp, firmwareProblem: fp, status: status, setupReady: ready, loading: false,
            state: s, keysPath: keysPath, titleKeysPath: titleKeysPath, keys: keys,
            firmwarePath: firmwarePath, firmware: firmware, detectedKeys: detected,
            switch2KeysSkipped: switch2, setupSkipped: setupSkipped, metalSkipped: s.metalSkipped == true
        )
    }

    /// - Parameter completeSetup: when false (mid-wizard install), do not auto-jump to the library — user must finish Metal + «Готово».
    private func applySetupSnapshot(_ snap: SetupSnapshot, preserveMessage: String? = nil, completeSetup: Bool = true) {
        setupSnapshot = snap
        status = snap.status
        keysPath = snap.keysPath
        titleKeysPath = snap.titleKeysPath
        keys = snap.keys
        firmwarePath = snap.firmwarePath
        firmware = snap.firmware
        detectedKeys = snap.detectedKeys
        metalSkipped = snap.metalSkipped
        let hadSetup = snap.state.keysFingerprint != nil
        if completeSetup {
            setupDone = snap.setupReady
            Prefs.d.set(setupDone, forKey: "setupCompleted")
        } else if snap.setupReady {
            // Firmware (and keys) valid inside the wizard — advance to Metal; stay on setup until Finish.
            setupDone = false
            step = .metal
            setupMessage = preserveMessage
            rebuildCachedRequest()
            return
        } else {
            setupDone = false
        }
        if !setupDone {
            setupMessage = preserveMessage ?? (hadSetup ? (snap.keysProblem ?? snap.firmwareProblem) : nil)
            if step != .metal {
                step = !accepted ? .notice : (snap.keysProblem != nil ? .keys : (snap.firmwareProblem != nil ? .firmware : .metal))
            }
        } else {
            setupMessage = preserveMessage
            if step != .game && step != .build && step != .metal { step = .game }
        }
        rebuildCachedRequest()
    }

    /// Silent check at launch (no Python): stored copies present and unchanged — runs on `Setup.queue` (after migration).
    func revalidate(completion: (() -> Void)? = nil) {
        setupGeneration += 1
        let gen = setupGeneration
        let acceptedNow = accepted
        setupSnapshot.loading = true
        Setup.queue.async { [weak self] in
            let snap = WizardModel.computeSetupSnapshot(accepted: acceptedNow)
            DispatchQueue.main.async {
                guard let self, gen == self.setupGeneration else { completion?(); return }
                self.applySetupSnapshot(snap, preserveMessage: nil, completeSetup: true)
                completion?()
            }
        }
    }

    /// Enter library/build for Switch 2 NUP/dump without prod.keys (Switch 1 still gated in Builder/CLI).
    func skipKeysForSwitch2() {
        setupDone = accepted
        setupMessage = nil
        step = .game
        preferredEngine = preferredEngine ?? "nxnative"
        showingBuild = true
        Setup.queue.async { var s = Setup.load(); s.switch2KeysSkipped = true; Setup.save(s) }
        revalidate()
    }
    /// Open Library immediately after accepting the notice; keys/firmware can be restored from Vault or set up later.
    func skipSetupForNow() {
        guard accepted else { return }
        setupGeneration += 1
        setupDone = true
        Prefs.d.set(true, forKey: "setupCompleted")
        showingBuild = false
        setupMessage = nil
        setupSnapshot.setupSkipped = true
        setupSnapshot.setupReady = true
        setupSnapshot.loading = false
        Setup.queue.async { var s = Setup.load(); s.setupSkipped = true; Setup.save(s) }
    }
    func finishSetup() {
        revalidate { [weak self] in
            guard let self else { return }
            if self.setupDone { self.showingBuild = false }
        }
    }
    func resetSetup() {
        Prefs.d.set(false, forKey: "setupCompleted")
        invalidateInspections()
        Setup.queue.async { [weak self] in
            Setup.reset()
            DispatchQueue.main.async {
                guard let self else { return }
                self.importedSources.removeAll()
                self.keys = nil; self.keysPath = ""; self.titleKeysPath = ""
                self.firmware = nil; self.firmwarePath = ""
                self.metalSkipped = false; self.recheckResult = nil
                self.base = nil; self.update = nil; self.dlc = []
                self.cachedRequest = nil; self.cachedKeysOptional = false
                self.cachedInputKind = nil; self.cachedNupHasEmbeddedDLC = false
                self.rebuildCachedRequest()
                self.revalidate { self.setupMessage = nil }
            }
        }
    }

    /// Clear selected game inputs and cancel in-flight inspections.
    func clearGame() {
        invalidateInspections()
        base = nil; originalBase = nil; update = nil; dlc = []
        titleIDOverride = ""
        cachedKeysOptional = false; cachedInputKind = nil; cachedNupHasEmbeddedDLC = false
        compat = .none
        rebuildCachedRequest()
    }

    @Published var base: GameInfo?
    @Published var update: GameInfo?
    @Published var dlc: [GameInfo] = []
    @Published var compat: Compat = .none
    /// Active build engine id (`nxnative` by default).
    @Published var preferredEngine: String? = "nxnative"
    /// Manual Title ID for NUP/dump when the container does not embed one.
    @Published var titleIDOverride: String = ""

    @Published var outDir: String = Prefs.outputDir ?? Paths.defaultGamesDir.path
    @Published private(set) var workDirRoot = Prefs.workDirRoot ?? Paths.defaultWorkDirRoot.path
    @Published var appName = ""
    @Published var log: [String] = []
    @Published var logURL: URL?
    private var incompleteLogFile = false
    @Published var progress = 0.0
    @Published private(set) var progressDetails = BuildProgress()
    @Published var buildHint: String? = nil
    @Published private(set) var versionWarning: BuildHints.VersionWarning?
    @Published var building = false
    @Published var result: Int32?
    private var builder: Builder?

    var storedKeys: String? { keys?.ok == true && !keysPath.isEmpty ? keysPath : nil }
    /// Switch 2 NUP/dump can proceed without prod.keys when building with nxnative.
    var keysOptionalForBase: Bool { cachedKeysOptional }

    func bg(_ work: @escaping () -> Void) {
        beginOp()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            work()
            DispatchQueue.main.async { self?.endOp() }
        }
    }

    func refreshCompat() {
        guard let b = base, b.error == nil else { compat = .none; rebuildCachedRequest(); return }
        if cachedKeysOptional { preferredEngine = "nxnative" }
        compat = EngineRegistry.shared.compat(applicationID: b.applicationID, preferredEngine: preferredEngine)
        rebuildCachedRequest()
    }

    private func trimLog(_ lines: inout [String]) {
        if lines.count > 5000 { lines.removeFirst(lines.count - 5000) }
    }
    private func bumpLogRevision() { logRevision &+= 1 }

    private func updateInputCache(for path: String?) {
        guard let path, !path.isEmpty else {
            cachedKeysOptional = false; cachedInputKind = nil; cachedNupHasEmbeddedDLC = false
            return
        }
        cachedKeysOptional = NxNativeInput.keysOptional(path)
        cachedInputKind = NxNativeInput.kind(path)
        cachedNupHasEmbeddedDLC = cachedInputKind == .nup && NxNativeInput.nupHasEmbeddedDLC(path)
    }
    /// Snapshot harness helper: refresh input cache after fixture fields are set directly.
    func updateInputCacheForSnapshot(path: String) { updateInputCache(for: path) }

    func rebuildCachedRequest() {
        cachedRequest = computeRequest()
    }

    func setWorkDirRoot(_ path: String?) throws {
        if let path { try Builder.validateWorkDir(path) }
        Prefs.workDirRoot = path
        workDirRoot = path ?? Paths.defaultWorkDirRoot.path
        rebuildCachedRequest()
    }

    /// Strict 16-char ASCII hex non-zero Title ID validator (rejects fullwidth Unicode digits).
    private static func validASCIIHexTitleID(_ raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.utf8.count == 16,
              s.utf8.allSatisfy({ ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x46) || ($0 >= 0x61 && $0 <= 0x66) }) else { return nil }
        let up = s.uppercased()
        return up == "0000000000000000" ? nil : up
    }

    private func computeRequest() -> BuildRequest? {
        guard let b = base, gameProblems.isEmpty else { return nil }
        let kind = cachedInputKind ?? NxNativeInput.kind(b.path)
        let keyless = compat.engine?.id == "nxnative" && kind != .switch1
        guard keyless || storedKeys != nil else { return nil }
        let tid: String = {
            if kind == .nup || kind == .dump, let o = WizardModel.validASCIIHexTitleID(titleIDOverride) { return o }
            return b.applicationID
        }()
        return BuildRequest(keys: keyless ? "" : (storedKeys ?? ""),
                            titleKeys: keyless || titleKeysPath.isEmpty ? nil : titleKeysPath,
                            firmware: keyless || firmwarePath.isEmpty ? nil : firmwarePath,
                            base: b.path, update: update?.path, dlc: dlc.map(\.path), outDir: outDir, appName: appName.isEmpty ? b.applicationID : appName,
                            workDirRoot: workDirRoot, compat: compat, titleID: tid,
                            updateVersion: update?.versionNumber.map(String.init),
                            originalInputs: Array(importedSources.values))
    }

    var request: BuildRequest? { cachedRequest }

    /// Validate and store a private copy (0600); the chosen file is only read.
    func setKeys(_ path: String) {
        let titleCandidate = (path as NSString).deletingLastPathComponent + "/title.keys"
        let midWizard = !setupDone
        beginOp()
        Setup.queue.async { [weak self] in
            var isTitleDir: ObjCBool = false
            let fm = FileManager.default
            let title = fm.fileExists(atPath: titleCandidate, isDirectory: &isTitleDir) && !isTitleDir.boolValue && fm.isReadableFile(atPath: titleCandidate) && !Setup.same(titleCandidate, Setup.titleKeysPath) ? titleCandidate : nil
            do {
                let r = try Setup.installKeys(path, titleKeys: title)
                let snap = WizardModel.computeSetupSnapshot(accepted: true)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.importedSources["keys"] = path
                    if let title { self.importedSources["title"] = title }
                    self.keys = r; self.keysPath = r.path; self.keysError = nil
                    if title != nil { self.titleKeysPath = Setup.titleKeysPath }
                    self.applySetupSnapshot(snap, completeSetup: !midWizard)
                    self.endOp()
                }
            } catch {
                var r = Keys.parse(path); if r.ok { r.problems.append(error.localizedDescription) }
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.keys = r; self.keysError = error.localizedDescription
                    self.endOp()
                }
            }
        }
    }
    func setTitleKeys(_ path: String) {
        beginOp()
        Setup.queue.async { [weak self] in
            let ok = (try? SecureStore.store(SecureStore.read(URL(fileURLWithPath: path)), at: URL(fileURLWithPath: Setup.titleKeysPath))) != nil
            if ok {
                var s = Setup.load(); s.titleKeys = true; Setup.save(s)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                if ok {
                    self.importedSources["title"] = path
                    self.titleKeysPath = Setup.titleKeysPath
                    self.rebuildCachedRequest()
                } else {
                    self.keysError = SecureError.io.localizedDescription
                }
                self.endOp()
            }
        }
    }
    /// Copy the needed firmware files (version + shared fonts) into Application Support.
    func setFirmware(_ path: String) {
        guard storedKeys != nil else { return }
        let keysAtStart = storedKeys
        let midWizard = !setupDone
        beginOp()
        Setup.queue.async { [weak self] in
            do {
                let f = try Setup.installFirmware(path)
                let snap = WizardModel.computeSetupSnapshot(accepted: true)
                DispatchQueue.main.async {
                    guard let self else { return }
                    // Keep previous good state if keys vanished mid-install.
                    if keysAtStart != nil {
                        self.importedSources["firmware"] = path
                        self.firmware = f; self.firmwarePath = Setup.firmwareDir.path; self.firmwareError = nil
                        // Mid-wizard: stay on Metal / Finish — do not auto-open the library.
                        self.applySetupSnapshot(snap, completeSetup: !midWizard)
                    }
                    self.endOp()
                }
            } catch {
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.firmwareError = error.localizedDescription
                    self.endOp()
                }
            }
        }
    }
    func recheck() {
        beginOp()
        Setup.queue.async { [weak self] in
            var msg: String?
            var r = Keys.parse(Setup.keysPath); Keys.verify(&r, against: Setup.firmwareDir.path)
            if !r.ok { msg = r.summary } else { do { _ = try Setup.revalidateFirmware() } catch { msg = error.localizedDescription } }
            let snap = WizardModel.computeSetupSnapshot(accepted: true)
            DispatchQueue.main.async {
                guard let self else { return }
                self.applySetupSnapshot(snap, preserveMessage: msg ?? self.setupMessage, completeSetup: true)
                self.recheckResult = msg ?? L.t("Keys and firmware verified", "Ключи и прошивка проверены")
                self.endOp()
            }
        }
    }
    enum SettingsTab: String { case general, setup, cloud, engines, diagnostics }
    @Published var recheckResult: String?
    @Published var showSettings = false
    @Published var settingsTab: SettingsTab = .general
    @Published var showBuildLog = false
    @Published var showGameControlsHelp = false
    @Published var overwrite: BuildApproval?
    @Published var confirmReset = false

    func openSettings(tab: SettingsTab = .general) {
        settingsTab = tab
        showSettings = true
    }

    var buildBlockReason: String? {
        if building { return nil }
        if inspectPending || pendingInspectionsForTest > 0 {
            return L.t("Checking game files…", "Проверяем файлы игры…")
        }
        guard let b = base else {
            return L.t("Choose a game folder or base file on the left.", "Выберите папку с игрой или базовый файл слева.")
        }
        if let err = b.error { return err }
        if !cachedKeysOptional {
            if let kp = setupSnapshot.keysProblem { return kp }
            if let fp = setupSnapshot.firmwareProblem { return fp }
        }
        if let firstProb = gameProblems.first { return firstProb }
        if request == nil {
            return L.t("Fill in the game files, engine, and output folder.", "Укажите файлы игры, движок и папку для приложения.")
        }
        return nil
    }

    private func refuseBuild(_ error: Error) {
        log = [error.localizedDescription]
        logURL = nil
        result = 2
        buildHint = error.localizedDescription
        progress = 0
        versionWarning = nil
        lastBuiltAppURL = nil
        bumpLogRevision()
    }

    func requestBuild() {
        guard !building, activeInspectTokens.isEmpty, !inspectPending, overwrite == nil,
              let form = computeRequest() else { return }
        do {
            let approval = try BuildApproval(form)
            if approval.output.replacesApp { overwrite = approval }
            else { startBuild(try approval.confirm(form), selection: approval.output) }
        } catch { refuseBuild(error) }
    }

    func replaceApp(_ approval: BuildApproval) {
        guard !building, overwrite == nil || overwrite === approval else { return }
        overwrite = nil
        do {
            guard approval.output.replacesApp, activeInspectTokens.isEmpty,
                  !inspectPending else { throw BuildOutput.changed }
            let frozen = try approval.confirm(computeRequest())
            startBuild(frozen, selection: approval.output)
        } catch { refuseBuild(error) }
    }

    // Opt-in E2E cloud vault (keys + firmware). Off by default; passphrase never logged.
    @Published var vaultInfo: SetupVault.VaultInfo?
    @Published var vaultBusy = false
    @Published var vaultMessage: String?
    @Published var vaultError: String?
    @Published var showVaultExport = false
    @Published var showVaultRestore = false
    @Published var showVaultHelp = false
    @Published var confirmVaultDelete = false
    @Published var confirmVaultExportOverwrite = false
    @Published var confirmVaultRestoreOverwrite = false
    @Published var vaultPassphrase = ""
    /// Passphrase held while waiting for an overwrite confirmation.
    private var pendingVaultPassphrase = ""
    /// Bound to the vault path the user last saw (export/restore/delete must match).
    private var vaultActionExpectedPath: String?

    func refreshVaultInfo() {
        Setup.queue.async { [weak self] in
            let info = SetupVault.info()
            let exists = SetupVault.fileExists()
            DispatchQueue.main.async {
                guard let self else { return }
                self.vaultInfo = info
                // Keep expected path aligned with what the UI shows (info path, or raw existence).
                if let info {
                    self.vaultActionExpectedPath = info.path
                } else if !exists {
                    self.vaultActionExpectedPath = nil
                }
            }
        }
    }

    /// Self-test: current setup generation counter.
    var setupGenerationForTest: Int { setupGeneration }

    func exportVault(passphrase: String, allowOverwrite: Bool = false) {
        guard !vaultBusy else { return }
        vaultBusy = true; vaultError = nil; vaultMessage = nil
        beginOp()
        let expected = vaultActionExpectedPath ?? vaultInfo?.path
        Setup.queue.async { [weak self] in
            do {
                if !allowOverwrite, SetupVault.fileExists() {
                    DispatchQueue.main.async {
                        guard let self else { return }
                        self.pendingVaultPassphrase = passphrase
                        self.confirmVaultExportOverwrite = true
                        self.vaultBusy = false
                        self.endOp()
                    }
                    return
                }
                let expectedPaths = expected.map { [$0] }
                let info = try SetupVault.exportToAllEnabled(passphrase: passphrase, expectedPaths: expectedPaths)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.vaultInfo = info
                    self.vaultActionExpectedPath = info.path
                    self.vaultMessage = L.t("Vault saved.", "Сейф сохранён.")
                    self.vaultPassphrase = ""
                    self.pendingVaultPassphrase = ""
                    self.showVaultExport = false
                    self.confirmVaultExportOverwrite = false
                    self.vaultBusy = false
                    self.endOp()
                }
            } catch {
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.vaultError = error.localizedDescription
                    self.vaultBusy = false
                    self.endOp()
                }
            }
        }
    }

    func confirmExportOverwrite() {
        let p = pendingVaultPassphrase.isEmpty ? vaultPassphrase : pendingVaultPassphrase
        confirmVaultExportOverwrite = false
        exportVault(passphrase: p, allowOverwrite: true)
    }

    func restoreVault(passphrase: String, allowOverwriteLocal: Bool = false) {
        guard !vaultBusy else { return }
        vaultBusy = true; vaultError = nil; vaultMessage = nil
        beginOp()
        let midWizard = !setupDone
        let expected = vaultActionExpectedPath ?? vaultInfo?.path
        let hasLocal = setupSnapshot.keysProblem == nil || setupSnapshot.firmwareProblem == nil
            || setupSnapshot.state.keysFingerprint != nil || !setupSnapshot.state.firmwareFiles.isEmpty
        if !allowOverwriteLocal, hasLocal {
            pendingVaultPassphrase = passphrase
            confirmVaultRestoreOverwrite = true
            vaultBusy = false
            endOp()
            return
        }
        setupGeneration += 1
        let gen = setupGeneration
        Setup.queue.async { [weak self] in
            do {
                let snap = try SetupVault.restore(passphrase: passphrase, expectedPath: expected)
                DispatchQueue.main.async {
                    guard let self else { return }
                    defer {
                        self.vaultBusy = false
                        self.endOp()
                    }
                    guard gen == self.setupGeneration else {
                        // A newer setup op (e.g. skipMetal) won — refresh without clobbering it.
                        self.vaultPassphrase = ""
                        self.pendingVaultPassphrase = ""
                        self.showVaultRestore = false
                        self.confirmVaultRestoreOverwrite = false
                        self.vaultMessage = L.t("Restored from vault.", "Восстановлено из сейфа.")
                        self.revalidate()
                        self.refreshVaultInfo()
                        return
                    }
                    self.applySetupSnapshot(snap, completeSetup: !midWizard)
                    self.rebuildCachedRequest()
                    self.vaultMessage = L.t("Restored from vault.", "Восстановлено из сейфа.")
                    self.vaultPassphrase = ""
                    self.pendingVaultPassphrase = ""
                    self.showVaultRestore = false
                    self.confirmVaultRestoreOverwrite = false
                    self.refreshVaultInfo()
                }
            } catch {
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.vaultError = error.localizedDescription
                    self.vaultBusy = false
                    self.endOp()
                }
            }
        }
    }

    func confirmRestoreOverwrite() {
        let p = pendingVaultPassphrase.isEmpty ? vaultPassphrase : pendingVaultPassphrase
        confirmVaultRestoreOverwrite = false
        restoreVault(passphrase: p, allowOverwriteLocal: true)
    }

    func deleteVault() {
        guard !vaultBusy else { return }
        vaultBusy = true; vaultError = nil; vaultMessage = nil
        beginOp()
        let expected = vaultActionExpectedPath ?? vaultInfo?.path
        Setup.queue.async { [weak self] in
            do {
                let expectedPaths = expected.map { [$0] }
                try SetupVault.deleteAll(expectedPaths: expectedPaths)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.vaultInfo = nil
                    self.vaultActionExpectedPath = nil
                    self.vaultMessage = L.t("Vault deleted.", "Сейф удалён.")
                    self.confirmVaultDelete = false
                    self.vaultBusy = false
                    self.endOp()
                }
            } catch {
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.vaultError = error.localizedDescription
                    self.confirmVaultDelete = false
                    self.vaultBusy = false
                    self.endOp()
                }
            }
        }
    }

    /// Apply Title ID override from already-inspected base metadata — no file probe / I/O.
    /// Only NUP/dump (keys-optional) accept an override; zero ID is rejected; clearing restores original metadata.
    func applyTitleIDOverride() {
        guard let current = base else { return }
        if originalBase == nil || originalBase?.path != current.path {
            originalBase = current
        }
        guard var orig = originalBase else { return }
        let kind = cachedInputKind ?? NxNativeInput.kind(orig.path)
        guard kind == .nup || kind == .dump else { return }
        let raw = titleIDOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty {
            base = orig
            cachedInputKind = kind
            cachedKeysOptional = true
            refreshCompat()
            return
        }
        guard let o = WizardModel.validASCIIHexTitleID(raw) else {
            // Invalid / zero / non-ASCII override — restore original metadata without applying.
            base = orig
            refreshCompat()
            return
        }
        // Only clear the specific "unverified NUP title ID" error; never clear container corruption errors.
        let unverifiedErrEN = "NUP title ID unverified — pass --title-id"
        let unverifiedErrRU = "ID тайтла NUP не подтверждён — укажите --title-id"
        if orig.error == unverifiedErrEN || orig.error == unverifiedErrRU {
            orig.error = nil
        }
        orig.applicationID = o
        orig.titleID = o
        base = orig
        cachedInputKind = kind
        cachedKeysOptional = true
        refreshCompat()
    }

    /// External DLC folder for NUP without embedded DLC (`--aoc-dir`).
    func setAocDir(_ path: String) {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return }
        var g = GameInfo(path: path); g.role = "dlc"; g.titleID = "aoc-dir"; g.applicationID = base?.applicationID ?? ""
        dlc = [g]
        rebuildCachedRequest()
    }

    func setBase(_ path: String) {
        let keysPath = storedKeys
        let pref = preferredEngine
        let optional = NxNativeInput.keysOptional(path)
        baseGen += 1
        let gen = baseGen
        let tok = beginInspect()
        if optional {
            updateGen += 1
            dlcGen += 1
            inspectQueue.async { [weak self] in
                let raw = Inspector.game(path, keys: "")
                let kind = NxNativeInput.kind(path)
                let hasDLC = kind == .nup && NxNativeInput.nupHasEmbeddedDLC(path)
                DispatchQueue.main.async {
                    guard let self else { return }
                    defer { self.endInspect(tok) }
                    guard gen == self.baseGen else { return }
                    self.preferredEngine = "nxnative"
                    self.originalBase = raw
                    self.base = raw; self.update = nil; self.dlc = []
                    self.cachedKeysOptional = true
                    self.cachedInputKind = kind
                    self.cachedNupHasEmbeddedDLC = hasDLC
                    self.applyTitleIDOverride()
                    if let cur = self.base, self.appName.isEmpty || cur.error == nil {
                        self.appName = cur.name.replacingOccurrences(of: ":", with: " ").replacingOccurrences(of: "/", with: "-")
                    }
                    self.rebuildCachedRequest()
                }
            }
            return
        }
        guard let k = keysPath else { endInspect(tok); return }
        inspectQueue.async { [weak self] in
            let g = Inspector.game(path, keys: k)
            let c = g.error == nil ? EngineRegistry.shared.compat(applicationID: g.applicationID, preferredEngine: pref) : .none
            DispatchQueue.main.async {
                guard let self else { return }
                defer { self.endInspect(tok) }
                guard gen == self.baseGen else { return }
                self.originalBase = g
                self.base = g; self.compat = c
                self.cachedKeysOptional = false
                self.cachedInputKind = NxNativeInput.kind(path)
                self.cachedNupHasEmbeddedDLC = false
                if self.appName.isEmpty || g.error == nil { self.appName = g.name.replacingOccurrences(of: ":", with: " ").replacingOccurrences(of: "/", with: "-") }
                self.rebuildCachedRequest()
            }
        }
    }
    func setUpdate(_ path: String?) {
        guard let path else { updateGen += 1; update = nil; rebuildCachedRequest(); return }
        let keysPath = storedKeys
        let optional = NxNativeInput.keysOptional(path)
        updateGen += 1
        let gen = updateGen
        let tok = beginInspect()
        if optional {
            inspectQueue.async { [weak self] in
                let g = NxNativeInput.probe(path)
                DispatchQueue.main.async {
                    guard let self else { return }
                    defer { self.endInspect(tok) }
                    guard gen == self.updateGen else { return }
                    self.update = g
                    self.rebuildCachedRequest()
                }
            }
            return
        }
        guard let k = keysPath else { update = nil; endInspect(tok); rebuildCachedRequest(); return }
        inspectQueue.async { [weak self] in
            let g = Inspector.game(path, keys: k)
            DispatchQueue.main.async {
                guard let self else { return }
                defer { self.endInspect(tok) }
                guard gen == self.updateGen else { return }
                self.update = g
                self.rebuildCachedRequest()
            }
        }
    }
    func addDLC(_ paths: [String]) {
        // Cancelled file picker — leave generations untouched so in-flight base/update stay valid.
        guard !paths.isEmpty else { return }
        let needKeys = paths.contains { !NxNativeInput.keysOptional($0) }
        let keysPath = storedKeys
        if needKeys, keysPath == nil { return }
        let existingPaths = dlc.map(\.path)
        dlcGen += 1
        let gen = dlcGen
        let tok = beginInspect()
        inspectQueue.async { [weak self] in
            let gs: [GameInfo] = PackageIdentity.unique(paths, excluding: existingPaths).compactMap { p -> GameInfo? in
                if NxNativeInput.keysOptional(p) { return NxNativeInput.probe(p) }
                guard let k = keysPath else { return nil }
                return Inspector.game(p, keys: k)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                defer { self.endInspect(tok) }
                guard gen == self.dlcGen else { return }
                self.dlc += gs
                self.rebuildCachedRequest()
            }
        }
    }

    /// Scan packages in nested folders or accept a Switch 2 dump/NUP without keys.
    func setGameFolder(_ path: String) {
        let keysPath = storedKeys
        let pref = preferredEngine
        baseGen += 1; updateGen += 1; dlcGen += 1
        let gen = baseGen
        let tok = beginInspect()
        inspectQueue.async { [weak self] in
            if NxNativeInput.keysOptional(path) {
                let raw = Inspector.game(path, keys: "")
                let kind = NxNativeInput.kind(path)
                let hasDLC = kind == .nup && NxNativeInput.nupHasEmbeddedDLC(path)
                DispatchQueue.main.async {
                    guard let self else { return }
                    defer { self.endInspect(tok) }
                    guard gen == self.baseGen else { return }
                    self.preferredEngine = "nxnative"
                    self.originalBase = raw
                    self.base = raw; self.update = nil; self.dlc = []
                    self.cachedKeysOptional = true
                    self.cachedInputKind = kind
                    self.cachedNupHasEmbeddedDLC = hasDLC
                    self.applyTitleIDOverride()
                    if let cur = self.base, self.appName.isEmpty || cur.error == nil {
                        self.appName = cur.name.replacingOccurrences(of: ":", with: " ").replacingOccurrences(of: "/", with: "-")
                    }
                    self.rebuildCachedRequest()
                }
                return
            }
            guard let k = keysPath else {
                DispatchQueue.main.async { self?.endInspect(tok) }
                return
            }
            let (baseG, updateG, dlcG) = GameFolder.scan(path, keys: k)
            let c = baseG.flatMap { $0.error == nil ? EngineRegistry.shared.compat(applicationID: $0.applicationID, preferredEngine: pref) : nil } ?? .none
            DispatchQueue.main.async {
                guard let self else { return }
                defer { self.endInspect(tok) }
                guard gen == self.baseGen else { return }
                if let b = baseG {
                    self.originalBase = b
                    self.base = b; self.compat = c
                    self.updateInputCache(for: b.path)
                    if self.appName.isEmpty || b.error == nil {
                        self.appName = b.name.replacingOccurrences(of: ":", with: " ").replacingOccurrences(of: "/", with: "-")
                    }
                }
                self.update = updateG
                self.dlc = dlcG
                self.rebuildCachedRequest()
            }
        }
    }

    /// Invalidate in-flight inspections (Clear / reset / base change).
    func invalidateInspections() {
        baseGen += 1
        updateGen += 1
        dlcGen += 1
        let dropped = activeInspectTokens.count
        activeInspectTokens.removeAll()
        testInspectTokens.removeAll()
        inspectPending = false
        for _ in 0..<dropped { endOp() }
    }

    var gameProblems: [String] {
        var p: [String] = []
        guard let b = base else { return [L.t("pick the base game", "выберите базовую игру")] }
        if let e = b.error { return [e] }
        if b.role != "base" { p.append(L.t("the base file is \(b.roleLabel), not the base game", "в поле базовой игры — \(b.roleLabel)")) }
        if let u = update {
            if let e = u.error { p.append(L.t("update inspection failed: \(e)", "инспекция обновления: \(e)")) }
            else if u.role != "update" || u.applicationID != b.applicationID {
                p.append(L.t("the update does not belong to this game", "обновление не от этой игры"))
            }
        }
        for d in dlc {
            // NUP aoc-dir placeholder keeps role "dlc" and titleID "aoc-dir".
            if d.titleID == "aoc-dir" { continue }
            if let e = d.error { p.append(L.t("DLC inspection failed: \(e)", "инспекция DLC: \(e)")) }
            else if d.role != "dlc" || d.applicationID != b.applicationID {
                p.append(L.t("\((d.path as NSString).lastPathComponent) is not DLC of this game", "\((d.path as NSString).lastPathComponent) — не DLC этой игры"))
            }
        }
        if !compat.buildable { p.append(compat.label) }
        return p
    }

    private func startBuild(_ r: BuildRequest, selection: BuildOutput) {
        log = []; logURL = nil; progress = 0; result = nil; buildHint = nil; building = true
        progressDetails = BuildProgress()
        versionWarning = nil
        incompleteLogFile = false
        showBuildLog = false
        lastBuiltAppURL = nil
        bumpLogRevision()
        let builtURL = URL(fileURLWithPath: r.outApp)
        let b = Builder(); builder = b
        DispatchQueue.global(qos: .userInitiated).async {
            var pending: [String] = []; var lastFlush = Date(); var lastP = 0.0
            var detail = BuildProgress()
            // Profile messages can arrive well before the last 5,000 visible log lines.
            var warning: BuildHints.VersionWarning?
            let status = b.run(r, selection: selection, onPreparation: { detail.preparation = $0 }) { line, p in
                if let found = BuildHints.versionWarning(in: line) { warning = found }
                pending.append(line)
                lastP = BuildProgress.advancing(lastP, with: p)
                let oldDetail = detail
                detail.apply(line)
                if Date().timeIntervalSince(lastFlush) > 0.2 || detail.needsDisplay(after: oldDetail) {
                    let chunk = pending; pending = []; lastFlush = Date(); let pp = lastP
                    let snapshot = detail
                    DispatchQueue.main.async {
                        self.log += chunk
                        self.trimLog(&self.log)
                        self.bumpLogRevision()
                        let file = b.logFile
                        self.incompleteLogFile = file.incomplete
                        self.logURL = file.url
                        self.progress = pp
                        if !b.cancelled { self.progressDetails = snapshot }
                    }
                }
            }
            let completedWarning = status == 0 ? warning : nil
            let finalDetails = detail.finished(status: status, cancelled: b.cancelled)
            DispatchQueue.main.async {
                self.log += pending
                self.trimLog(&self.log)
                self.bumpLogRevision()
                let file = b.logFile
                self.incompleteLogFile = file.incomplete
                self.logURL = file.url
                self.progress = status == 0 ? 1 : lastP
                self.progressDetails = b.cancelled ? BuildProgress() : finalDetails
                self.versionWarning = completedWarning
                if status == 0 { Prefs.outputDir = r.outDir }
                self.result = status
                self.building = false
                if status == 0 { self.lastBuiltAppURL = builtURL }
                self.library.reload()
                if status != 0 {
                    self.buildHint = BuildHints.classify(log: self.log, status: status, cancelled: b.cancelled)
                }
            }
        }
    }

    static func buildLogText(at url: URL?, incomplete: Bool, visible: String) -> String {
        let data = url.flatMap { try? Data(contentsOf: $0) } ?? Data()
        if !incomplete {
            return (data.isEmpty ? nil : String(data: data, encoding: .utf8)) ?? visible
        }
        let prefix = String(decoding: data, as: UTF8.self)
        if !prefix.isEmpty && (visible.hasPrefix(prefix) || prefix == visible + "\n") { return visible }
        let boundary = "[build log incomplete; retained window output follows]\n"
        let separator = prefix.isEmpty || prefix.hasSuffix("\n") ? "" : "\n"
        return prefix + separator + boundary + visible
    }

    @MainActor func logTextForCopy() async -> String {
        let url = logURL
        let incomplete = incompleteLogFile
        let lines = log
        return await Task.detached(priority: .utility) {
            Self.buildLogText(at: url, incomplete: incomplete, visible: lines.joined(separator: "\n"))
        }.value
    }
    func saveLog() {
        let url = logURL
        let incomplete = incompleteLogFile
        let fallback = log.joined(separator: "\n")
        let suggested = logURL?.lastPathComponent ?? "build.log"
        let p = NSSavePanel(); p.nameFieldStringValue = suggested
        p.allowedContentTypes = [.plainText]
        guard p.runModal() == .OK, let dest = p.url else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let text = Self.buildLogText(at: url, incomplete: incomplete, visible: fallback)
            do {
                try text.write(to: dest, atomically: true, encoding: .utf8)
            } catch {
                DispatchQueue.main.async { self?.buildHint = error.localizedDescription }
            }
        }
    }
    func revealLog() {
        if let u = logURL, FileManager.default.fileExists(atPath: u.path) {
            NSWorkspace.shared.activateFileViewerSelecting([u])
        }
    }

    func cancel() {
        builder?.cancel()
        progressDetails = BuildProgress()
    }
    func reveal() {
        if let u = lastBuiltAppURL {
            NSWorkspace.shared.activateFileViewerSelecting([u])
        } else if let r = cachedRequest {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: r.outApp)])
        }
    }
    func launch() {
        if let u = lastBuiltAppURL {
            library.play(u.path)
        } else if let r = cachedRequest {
            library.play(r.outApp)
        }
    }
}

extension Notification.Name {
    static let stmEnginePathsChanged = Notification.Name("STMEnginePathsChanged")
}
