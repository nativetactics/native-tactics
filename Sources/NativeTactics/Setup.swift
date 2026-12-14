import Foundation
import CryptoKit

/// One-time setup (Task 32): keys and firmware are given once, copied into Application Support and remembered in
/// settings.json. Source files are only read, never removed; the stored copies are removed only by `reset()`.
struct SetupState: Codable, Equatable {
    var keysFingerprint: String?      // sha256 of the stored prod.keys, first 16 hex (identifies the file, reveals no key)
    var keysCount: Int?
    var masterKeyMax: String?
    var titleKeys = false
    var keysSource: String?           // where they came from (display only)
    var firmwareVersion: String?
    var firmwareFiles: [String: Int] = [:]   // stored NCA name -> size
    var firmwareSource: String?
    var updated: String?
    var metalSkipped: Bool?           // "continue without the Metal toolchain" (the status row stays in setup / settings)
    /// Skip keys/firmware setup to build Switch 2 NUP/dump (Switch 1 still requires keys on every path).
    var switch2KeysSkipped: Bool?
    /// User opened the Library without finishing keys/firmware (can restore from Vault / set up later).
    var setupSkipped: Bool? = nil
}

enum SetupError: LocalizedError {
    case invalid(String)
    case saveFailed
    var errorDescription: String? {
        switch self {
        case .invalid(let s): return s
        case .saveFailed: return L.t("Could not write settings.json.", "Не удалось записать settings.json.")
        }
    }
}

enum Setup {
    /// Single serial queue for SecureStore migration, revalidate, and Setup mutations.
    static let queue = DispatchQueue(label: "local.nativetactics.setup", qos: .userInitiated)
    static var settingsURL: URL { Paths.localSupport.appendingPathComponent("settings.json") }
    static var keysDir: URL { Paths.localSub("keys") }
    static var firmwareDir: URL { Paths.localSub("firmware") }
    static var keysPath: String { keysDir.appendingPathComponent("prod.keys.enc").path }
    static var titleKeysPath: String { keysDir.appendingPathComponent("title.keys.enc").path }
    /// Test counters: reading a published SetupSnapshot must not bump these.
    private static let problemLock = NSLock()
    private static var _keysProblemCalls = 0
    private static var _firmwareProblemCalls = 0
    static var keysProblemCalls: Int {
        get { problemLock.lock(); defer { problemLock.unlock() }; return _keysProblemCalls }
        set { problemLock.lock(); _keysProblemCalls = newValue; problemLock.unlock() }
    }
    static var firmwareProblemCalls: Int {
        get { problemLock.lock(); defer { problemLock.unlock() }; return _firmwareProblemCalls }
        set { problemLock.lock(); _firmwareProblemCalls = newValue; problemLock.unlock() }
    }
    static func resetProblemCounters() {
        problemLock.lock(); _keysProblemCalls = 0; _firmwareProblemCalls = 0; problemLock.unlock()
    }
    private static func bumpKeysProblemCall() {
        problemLock.lock(); _keysProblemCalls += 1; problemLock.unlock()
    }
    private static func bumpFirmwareProblemCall() {
        problemLock.lock(); _firmwareProblemCalls += 1; problemLock.unlock()
    }

    static func load() -> SetupState {
        guard let d = try? Data(contentsOf: settingsURL), let s = try? JSONDecoder().decode(SetupState.self, from: d) else { return SetupState() }
        return s
    }
    /// Self-test: next `saveStrict` throws once (simulates settings write failure).
    static var testing_failNextSaveStrict = false
    static func save(_ s: SetupState) {
        try? saveStrict(s)
    }
    /// Atomic settings write that surfaces I/O errors (used by SetupVault restore publish).
    static func saveStrict(_ s: SetupState) throws {
        if testing_failNextSaveStrict {
            testing_failNextSaveStrict = false
            throw SetupError.saveFailed
        }
        var s = s; s.updated = ISO8601DateFormatter().string(from: Date())
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let d = try? e.encode(s) else { throw SetupError.saveFailed }
        do {
            try d.write(to: settingsURL, options: .atomic)
        } catch {
            throw SetupError.saveFailed
        }
        guard FileManager.default.fileExists(atPath: settingsURL.path),
              (try? Data(contentsOf: settingsURL)) != nil else { throw SetupError.saveFailed }
    }

    static func fingerprint(_ path: String) -> String? {
        guard let d = try? SecureStore.withPlaintext([path], { try Data(contentsOf: URL(fileURLWithPath: $0[0])) }) else { return nil }
        return SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined().prefix(16).description
    }
    static func same(_ a: String, _ b: String) -> Bool {
        URL(fileURLWithPath: a).resolvingSymlinksInPath().standardizedFileURL.path == URL(fileURLWithPath: b).resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// Copy `src` over `dst` safely: write a temp file next to dst, then atomically replace. The source is only read;
    /// when src already is dst nothing happens (Task 31's bug deleted the stored copy in that case).
    static func safeCopy(_ src: String, to dst: URL, mode: Int = 0o600) throws {
        if same(src, dst.path) { return }
        let fm = FileManager.default
        let tmp = dst.deletingLastPathComponent().appendingPathComponent(".\(dst.lastPathComponent).\(getpid()).tmp")
        try? fm.removeItem(at: tmp)
        try fm.copyItem(at: URL(fileURLWithPath: src), to: tmp)
        try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: tmp.path)
        if fm.fileExists(atPath: dst.path) { _ = try fm.replaceItemAt(dst, withItemAt: tmp) } else { try fm.moveItem(at: tmp, to: dst) }
        try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: dst.path)
    }

    /// Validate prod.keys (+ optional title.keys) at `src`, then store the copy. Returns the report on the stored copy.
    /// `enginePathOverride` is a temporary CLI `--engine-path` checkout (Prefs not written yet).
    @discardableResult
    static func installKeys(_ src: String, titleKeys: String? = nil, sample: String? = nil, enginePathOverride: String? = nil) throws -> KeysReport {
        let fm = FileManager.default
        var r = Keys.parse(src)
        Keys.verify(&r, against: sample ?? (firmwareReady ? firmwareDir.path : nil), enginePathOverride: enginePathOverride)
        guard r.ok else { throw SetupError.invalid(r.summary) }

        // Read and validate all inputs BEFORE mutating stored key files or settings.json.
        let prodData = try SecureStore.read(URL(fileURLWithPath: src))
        let titleData: Data?
        if let t = titleKeys {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: t, isDirectory: &isDir), !isDir.boolValue else {
                throw SetupError.invalid(L.t("title.keys is not a readable file", "title.keys не является читаемым файлом"))
            }
            titleData = try SecureStore.read(URL(fileURLWithPath: t))
        } else {
            titleData = nil
        }

        let keysURL = URL(fileURLWithPath: keysPath)
        let titleURL = URL(fileURLWithPath: titleKeysPath)
        let hadPrevKeys = fm.fileExists(atPath: keysURL.path)
        let hadPrevTitle = fm.fileExists(atPath: titleURL.path)
        let prevKeysData = hadPrevKeys ? (try? Data(contentsOf: keysURL)) : nil
        let prevTitleData = hadPrevTitle ? (try? Data(contentsOf: titleURL)) : nil

        do {
            try SecureStore.store(prodData, at: keysURL)
            var s = load()
            if let td = titleData {
                try SecureStore.store(td, at: titleURL)
                s.titleKeys = true
            }
            r.path = keysPath
            s.keysFingerprint = fingerprint(keysPath); s.keysCount = r.count
            s.masterKeyMax = r.masterKeys.max().map { String(format: "%02x", $0) }
            if !same(src, keysPath) { s.keysSource = src }
            try saveStrict(s)
            return r
        } catch {
            if let prevKeysData { try? prevKeysData.write(to: keysURL, options: .atomic) }
            else if !hadPrevKeys { try? fm.removeItem(at: keysURL) }
            if titleData != nil {
                if let prevTitleData { try? prevTitleData.write(to: titleURL, options: .atomic) }
                else if !hadPrevTitle { try? fm.removeItem(at: titleURL) }
            }
            throw error
        }
    }

    /// Copy only what builds use (SystemVersion + shared-font data NCAs, ~18 MB of a ~300 MB dump) into firmware/.
    /// `enginePathOverride` is a temporary CLI `--engine-path` checkout (Prefs not written yet).
    @discardableResult
    static func installFirmware(_ src: String, keys: String = Setup.keysPath, enginePathOverride: String? = nil) throws -> FirmwareInfo {
        let fm = FileManager.default
        if same(src, firmwareDir.path) { return try revalidateFirmware(keys: keys, enginePathOverride: enginePathOverride) }
        guard let j = Inspector.run(["firmware", src], keys: keys, enginePathOverride: enginePathOverride) else {
            let detail = PythonEnv.lastInspectorHint.map { " (\($0))" } ?? ""
            throw SetupError.invalid(L.t("inspection unavailable", "чтение недоступно") + detail)
        }
        if let e = j["error"] as? String { throw SetupError.invalid(e) }
        guard let v = j["version"] as? String else { throw SetupError.invalid(L.t("no firmware version found (is this an unpacked firmware NCA folder?)", "не найдена версия прошивки (это папка с NCA прошивки?)")) }
        let needed = (j["needed"] as? [[String: Any]]) ?? []
        let fonts = needed.filter { ($0["title"] as? String ?? "") != "0100000000000809" }
        guard fonts.count >= 5 else { throw SetupError.invalid(L.t("the firmware lacks the shared-font packages", "в прошивке нет пакетов системных шрифтов")) }
        let total = needed.reduce(0) { $0 + ($1["size"] as? Int ?? 0) }
        let free: Int64 = ((try? Paths.localSupport.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage).flatMap { $0 } ?? Int64.max
        guard Int64(total) * 2 < free else { throw SetupError.invalid(L.t("not enough disk space", "мало места на диске")) }
        // build in firmware.partial, then swap: a failure leaves the previous stored firmware intact
        let partial = Paths.localSupport.appendingPathComponent("firmware.partial")
        try? fm.removeItem(at: partial); try fm.createDirectory(at: partial, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: partial) }   // our own scratch folder (gone after a successful swap)
        var files: [String: Int] = [:]
        for n in needed {
            guard let name = n["file"] as? String else { continue }
            guard name == (name as NSString).lastPathComponent, !name.contains("..") else { throw SecureError.io }
            try SecureStore.store(Data(contentsOf: URL(fileURLWithPath: src).appendingPathComponent(name)), at: partial.appendingPathComponent(name + ".enc"))
            files[name] = (try? SecureStore.read(partial.appendingPathComponent(name + ".enc")).count) ?? 0
            guard files[name] == n["size"] as? Int else { throw SetupError.invalid("size mismatch: \(name)") }
        }
        let check = Inspector.firmware(partial.path, keys: keys, enginePathOverride: enginePathOverride)
        guard check.version == v, check.fontNCAs == fonts.count else { throw SetupError.invalid(L.t("the copied firmware does not verify", "скопированная прошивка не проходит проверку")) }
        let old = Paths.localSupport.appendingPathComponent("firmware.old")
        let dst = Paths.localSupport.appendingPathComponent("firmware", isDirectory: true)   // not `firmwareDir`: that getter recreates it
        try? fm.removeItem(at: old)
        if fm.fileExists(atPath: dst.path) { try fm.moveItem(at: dst, to: old) }
        do { try fm.moveItem(at: partial, to: dst) } catch { try? fm.moveItem(at: old, to: dst); throw error }
        try? fm.removeItem(at: old)   // our own previous copy, never the user's source
        var s = load(); s.firmwareVersion = v; s.firmwareFiles = files; s.firmwareSource = src; save(s)
        return check
    }

    static func revalidateFirmware(keys: String = Setup.keysPath, enginePathOverride: String? = nil) throws -> FirmwareInfo {
        let f = Inspector.firmware(firmwareDir.path, keys: keys, enginePathOverride: enginePathOverride)
        guard let v = f.version, f.fontNCAs >= 5 else { throw SetupError.invalid(f.error ?? L.t("stored firmware is incomplete", "сохранённая прошивка неполная")) }
        var s = load(); s.firmwareVersion = v; save(s)
        return f
    }

    static var firmwareReady: Bool { firmwareProblem() == nil }

    /// Cheap checks for every launch (no Python): files exist, fingerprint and sizes match, keys still parse.
    static func keysProblem() -> String? {
        bumpKeysProblemCall()
        let s = load()
        guard let fp = s.keysFingerprint else { return L.t("Keys are not set up yet.", "Ключи ещё не указаны.") }
        guard FileManager.default.fileExists(atPath: keysPath) else { return L.t("The stored copy of the keys is gone; please choose prod.keys again.", "Сохранённая копия ключей пропала; укажите prod.keys заново.") }
        do {
            return try SecureStore.withPlaintext([keysPath]) { plain in
                guard fingerprint(plain[0]) == fp else { return L.t("The stored keys changed on disk; please choose prod.keys again.", "Сохранённые ключи изменились на диске; укажите prod.keys заново.") }
                let r = Keys.parse(plain[0])
                return r.ok ? nil : L.t("The stored keys are invalid: ", "Сохранённые ключи неверны: ") + r.summary
            }
        } catch { return error.localizedDescription }
    }
    static func firmwareProblem() -> String? {
        bumpFirmwareProblemCall()
        let s = load()
        guard s.firmwareVersion != nil, !s.firmwareFiles.isEmpty else { return L.t("Firmware is not set up yet.", "Прошивка ещё не указана.") }
        do {
            return try SecureStore.withPlaintext([firmwareDir.path]) { plain in
                for (name, size) in s.firmwareFiles {
                    guard name == (name as NSString).lastPathComponent, !name.contains("..") else { return SecureError.invalid.localizedDescription }
                    let u = URL(fileURLWithPath: plain[0]).appendingPathComponent(name)
                    let size2 = (try? FileManager.default.attributesOfItem(atPath: u.path)[.size] as? Int) ?? -1
                    if size2 != size { return L.t("Stored firmware is incomplete; choose it again.", "Сохранённая прошивка неполная; выберите её заново.") }
                }
                return nil
            }
        } catch { return error.localizedDescription }
    }
    /// Format status from already-computed problems (no extra Keychain I/O).
    static func statusLine(keysProblem: String?, firmwareProblem: String?, state: SetupState = load()) -> String {
        let k = keysProblem == nil ? L.t("Keys: OK", "Ключи: OK") : L.t("Keys: missing", "Ключи: нет")
        let f = firmwareProblem == nil ? L.t("Firmware \(state.firmwareVersion ?? "?")", "Прошивка \(state.firmwareVersion ?? "?")") : L.t("Firmware: missing", "Прошивка: нет")
        return "\(k) · \(f)"
    }
    static var status: String {
        let kp = keysProblem()
        let fp = firmwareProblem()
        return statusLine(keysProblem: kp, firmwareProblem: fp)
    }

    /// Explicit reset from Settings / CLI: removes only our stored copies and settings, never user files.
    static func reset() {
        let fm = FileManager.default
        for u in [keysDir, firmwareDir, settingsURL] { try? fm.removeItem(at: u) }
        for u in (try? fm.contentsOfDirectory(at: Paths.localSupport, includingPropertiesForKeys: nil)) ?? [] where u.lastPathComponent.hasPrefix("keys.migrating-") { try? fm.removeItem(at: u) }
        _ = SecureStore.deleteKey()
    }
}
