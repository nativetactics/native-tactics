import Foundation
import Darwin

/// A hint to read one signed resource bundle, never an input for compiling code.
/// This checks provenance only. The packer must independently validate the exact old and new bytes.
enum VerifiedGameData {
    static let variable = "NT_VERIFIED_DATA_SOURCE"

    static func environment(_ source: [String:String], request r: BuildRequest, managed: Bool,
                            staging: String, work: String, engineRoot: String) -> [String:String] {
        var result = source
        result.removeValue(forKey: variable)
        let explicit: String?
        #if NT_TEST_CLI
        explicit = r.installed?.input.app.path ?? r.verifiedResourceSource
        #else
        explicit = r.installed?.input.app.path
        #endif
        guard (explicit != nil || (managed && r.work == nil && r.checkoutOverride == nil)),
              r.enginePath == nil, r.compat.buildable, r.compat.extraArgs.isEmpty, r.dlc.isEmpty,
              (r.macSign ?? "-") == "-", let engine = r.compat.engine, engine.id == "nxnative",
              engine.command == ["{python}", "{engine}/scripts/build_ipa_from_nsp.py", "{base}", "--platform", "mac-app", "--progress", "json"],
              let data = try? Data(contentsOf: Paths.resources.appendingPathComponent("engines/nxnative.json")),
              let stock = try? JSONDecoder().decode(EngineManifest.self, from: data), engine == stock,
              r.titleID.utf8.count == 16, r.titleID != "0000000000000000",
              r.titleID.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
              r.effectiveBundleID == "org.nxnative." + r.titleID.lowercased()
        else { return result }
        let name = explicit ?? r.outApp
        let app = URL(fileURLWithPath:name, isDirectory:true)
        let title = r.titleID.uppercased()
        guard name.hasPrefix("/"), !name.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }),
              app.pathExtension == "app", app.standardizedFileURL.path == name,
              app.resolvingSymlinksInPath().path == name else { return result }
        var original = stat()
        var parent = stat()
        let dir = URL(fileURLWithPath:staging).deletingLastPathComponent().path
        guard lstat(name,&original) == 0, original.st_mode & S_IFMT == S_IFDIR,
              original.st_uid == getuid(), original.st_mode & 0o022 == 0,
              lstat(dir,&parent) == 0, parent.st_mode & S_IFMT == S_IFDIR, parent.st_dev == original.st_dev else { return result }
        do {
            try BuildFilePlan.requireSeparate(output:name, inputs:[staging, work, engineRoot] + (explicit == nil ? [] : [r.outApp]))
        } catch { return result }
        if let plan=r.installed {
            guard plan.permits(r), plan.input.app.path == name,
                  (try? plan.input.check()) != nil else { return result }
        } else {
            guard NxNativeVerify.staticCheck(app:name,expectedTitleID:title) == nil,
                  case .valid(let receipt) = BuildReceiptStore.readAndVerify(app:app),
                  receipt.titleID == title, receipt.schemaVersion >= 2,
                  Sh.run(["/usr/bin/codesign","--verify","--deep","--strict",name],onLine:nil) == 0
            else { return result }
        }
        var current = stat()
        guard lstat(name,&current) == 0, original.st_dev == current.st_dev, original.st_ino == current.st_ino
        else { return result }
        result[variable] = name
        return result
    }
}

struct BuildRequest {
    var keys: String; var titleKeys: String?; var firmware: String?
    var base: String; var update: String?; var dlc: [String] = []
    var outDir: String; var appName: String
    var work: String?
    var workDirRoot: String = Prefs.workDirRoot ?? Paths.defaultWorkDirRoot.path
    var compat: Compat
    var titleID: String = ""
    /// Overrides for a test build: separate bundle id and data folder (saves) so a player's own app is never touched.
    var bundleID: String? = nil
    var dataDir: String? = nil
    /// When set, `-o` goes here (staging); `app_name` / bundle still use `outApp`.
    var engineOut: String? = nil
    /// Derived engine checkout (profile app_overlay.engine_overlay); nil = the engine's own path.
    var enginePath: String? = nil
    /// Codesign identity for nxnative `--mac-sign` (default ad-hoc "-").
    var macSign: String? = nil
    /// Content-meta version of the selected update (from inspection), never invented from a filename tag alone.
    var updateVersion: String? = nil
    /// A CLI checkout for this build, independent of the saved engine selection.
    var checkoutOverride: String? = nil
    /// Imported sources in this session. Keep them out of the log, defaults and build command.
    var originalInputs: [String] = []
    /// Only a verified, private workspace prepared from a specific signed installation.
    var installed: InstalledRebuild.Prepared? = nil
    /// When a library action already checked the target, require that exact kit.
    var requiredSource: EngineBuildSource? = nil
    #if NT_TEST_CLI
    var verifiedResourceSource: String? = nil
    #endif
    var profile: GameProfile? { ProfileStore.shared.profile(titleID) }
    /// Runtime settings written into the app (profile system.game_env + the data folder).
    var gameEnv: [String: String]? {
        if let e = compat.engine, e.id == "nxnative" {
            // Do not inherit legacy MACNATIVE_* / TOTK_* / games/totk env for nxnative.
            var env = (profile?.gameEnv ?? [:]).filter { key, value in
                if key.hasPrefix("MACNATIVE_") || key.hasPrefix("TOTK_") { return false }
                if value.contains("games/totk") { return false }
                return true
            }
            if let d = dataDir { env["DM_SAVE"] = d }
            return env.isEmpty ? nil : env
        }
        var env = profile?.gameEnv ?? [:]
        if let d = dataDir { env["MACNATIVE_DATA_DIR"] = d }
        else if env["MACNATIVE_DATA_DIR"] == nil && !titleID.isEmpty { env["MACNATIVE_DATA_DIR"] = "\(Paths.support.lastPathComponent)/games/\(titleID.uppercased())" }
        return env.isEmpty ? nil : env
    }
    /// The title's recorded shader corpus, unless the profile turns it off (graphics.shader_corpus = false).
    var shaderCorpus: String? {
        guard !titleID.isEmpty, profile?.graphics?.shader_corpus != false, Corpus.shaders(titleID) > 0 else { return nil }
        return Corpus.dir(titleID).path
    }
    /// Distinct defaults so CloudSync never merges nxnative ↔ macnativegames on the same title ID.
    var effectiveBundleID: String? {
        if let bundleID { return bundleID }
        guard !titleID.isEmpty else { return nil }
        if compat.engine?.id == "nxnative" { return "org.nxnative.\(titleID.lowercased())" }
        return "local.nativetactics.game.\(titleID.lowercased())"
    }
    var outApp: String { (outDir as NSString).appendingPathComponent(appName.hasSuffix(".app") ? appName : appName + ".app") }
    /// Engine writes here; on success BuildHints.publish swaps into outApp (failed builds never clobber a working app).
    var stagingApp: String { BuildHints.stagingApp(for: outApp) }
    var keysOptional: Bool {
        if let installed { return installed.permits(self) }
        if let e = compat.engine, e.id == "nxnative", NxNativeInput.keysOptional(base) { return true }
        return false
    }
}

enum BuildError: LocalizedError, CustomStringConvertible {
    var errorDescription: String? { description }
    case message(String)
    var description: String { if case .message(let m) = self { return m }; return "" }
}

/// Capture codesign output without waiting for a pipe to reach EOF or buffering the entire log.
enum SigningDiagnostics {
    static func check(_ sign: Process, staging: String, identity: String?, run: () throws -> Int32) throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("nt-sign-" + UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: dir) }
        let url = dir.appendingPathComponent("output")
        guard fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw BuildError.message(L.t("Cannot create the codesign log.", "Не удалось создать журнал codesign."))
        }
        let file = try FileHandle(forUpdating: url)
        defer { try? file.close() }
        sign.standardOutput = file
        sign.standardError = file
        func scrub(_ text: String) -> String {
            var clean = text.replacingOccurrences(of: staging, with: "<app>")
            if let identity, identity.count >= 3 {
                clean = clean.replacingOccurrences(of: identity, with: "<identity>")
            }
            return DiagnosticReport.scrub(clean)
        }
        let code: Int32
        do { code = try run() }
        catch { throw BuildError.message("codesign — " + scrub(error.localizedDescription)) }
        guard code != 0 else { return }
        var message = L.t("codesign failed (exit \(code)).", "Ошибка codesign (код \(code)).")
        // A log read error must not replace the original exit status.
        if let end = try? file.seekToEnd() {
            let start = end > 16384 ? end - 16384 : 0
            if (try? file.seek(toOffset: start)) != nil, let bytes = try? file.read(upToCount: 16384) {
                var text = String(decoding: bytes, as: UTF8.self)
                if start > 0 {
                    // A partial line can lose a redaction prefix at the read boundary.
                    text = text.firstIndex(where: \.isNewline).map { String(text[text.index(after: $0)...]) } ?? ""
                }
                let tail = scrub(text).split(whereSeparator: \.isNewline).suffix(8).joined(separator: "\n")
                if !tail.isEmpty { message += "\n" + String(tail.suffix(1024)) }
            }
        }
        throw BuildError.message(message)
    }
}

/// Runs the engine's build command as a subprocess; streams each output line with the current progress (0…1).
final class Builder {
    private var _process: Process?
    private let logLock = NSLock()
    private var _logFile: (url: URL?, incomplete: Bool) = (nil, false)
    var logFile: (url: URL?, incomplete: Bool) { logLock.withLock { _logFile } }
    var lastLogURL: URL? { logFile.url }
    /// Shared with `cancel()` so GUI cancel cannot race the publish boundary (R49).
    /// Held only for short state transitions — never across filesystem publish I/O.
    private let cancelLock = NSLock()
    private var _cancelled = false
    private var committing = false
    var cancelled: Bool {
        get { cancelLock.lock(); defer { cancelLock.unlock() }; return _cancelled }
        set { cancelLock.lock(); _cancelled = newValue; cancelLock.unlock() }
    }
    var process: Process? {
        get { cancelLock.lock(); defer { cancelLock.unlock() }; return _process }
        set { cancelLock.lock(); _process = newValue; cancelLock.unlock() }
    }

    func publishIfActive(_ publish: () -> String?) -> (started: Bool, error: String?) {
        cancelLock.lock()
        guard !_cancelled else { cancelLock.unlock(); return (false, nil) }
        committing = true
        cancelLock.unlock()
        let err = publish()
        cancelLock.lock(); committing = false; cancelLock.unlock()
        return (true, err)
    }

    /// Attach a running process under `cancelLock`. Returns false if cancel already won — caller must terminate.
    @discardableResult
    func attachProcess(_ p: Process) -> Bool {
        cancelLock.lock()
        if _cancelled {
            cancelLock.unlock()
            return false
        }
        _process = p
        cancelLock.unlock()
        return true
    }

    static func command(_ r: BuildRequest, scratch: BuildScratch = BuildScratch(),
                        writer:EngineKitStore.Writer?=nil,
                        shouldStop: () -> Bool = { false }) throws -> (exe: String, args: [String], env: [String: String], cwd: String) {
        if shouldStop() { throw CancellationError() }
        if let plan = r.installed {
            guard plan.permits(r) else { throw InstalledBuild.unavailable }
            try plan.check(beforeLaunch:true)
        }
        var r = r
        r.dlc = PackageIdentity.unique(r.dlc)
        guard let e = r.compat.engine, r.compat.buildable else { throw BuildError.message(L.t("this title cannot be built here", "эту игру здесь собрать нельзя")) }
        let kind = NxNativeInput.kind(r.base)
        if let message = NxNativeInput.engineProblem(kind, preferred: e.id) {
            throw BuildError.message(message)
        }
        let configuredPath = r.enginePath ?? r.checkoutOverride.map { ($0 as NSString).expandingTildeInPath } ?? e.path
        if e.missingLegacyRoute(for: r.titleID, at: configuredPath) {
            throw BuildError.message(Compat.missingRoute(e).label)
        }
        if e.id == "nxnative" {
            try EngineKitStore.application.checkBuild(at: URL(fileURLWithPath: configuredPath, isDirectory: true))
        }
        if e.id == "nxnative",
           let update = NtHostBundle.managedUpdate(at: URL(fileURLWithPath: configuredPath, isDirectory: true)) {
            throw BuildError.message(update.reason + L.t(" Update the engine in Settings → Engines.",
                                                        " Обновите движок в Настройках → Движки."))
        }
        let decision = r.enginePath.map { EngineManifest.BuildPathDecision.ready($0) }
            ?? e.checkedBuildPath(from: configuredPath)
        let enginePath: String
        switch decision {
        case .ready(let path):
            enginePath = path
        case .stale(let stale):
            // A local operation has already authorized a particular source
            // tree. Do not repair or change it in the middle of that attempt.
            if r.installed != nil { throw BuildError.message(stale) }
            // Auto-repatch derived-nxnative if bundled nt-host is available so users never hit a manual CLI step.
            let upstream = URL(fileURLWithPath: configuredPath, isDirectory: true).standardizedFileURL
            guard EngineLocator.isManaged(upstream, root: EngineLocator.baseRoot),
                  let ntHost = NtHostBundle.bundledLocation(),
                  let repairLease = try EngineKitStore.application.maintenanceLease(for: upstream, using: writer)
            else { throw BuildError.message(stale) }
            defer { withExtendedLifetime(repairLease) {} }
            let derived = upstream.deletingLastPathComponent().appendingPathComponent("derived-nxnative", isDirectory: true)
            let script = ntHost.appendingPathComponent("apply_nt_host.py").path
            if shouldStop() { throw CancellationError() }
            guard Sh.run(["/usr/bin/python3", script, "--upstream", upstream.path, "--derived", derived.path], onLine: { _ in }) == 0,
                  case let .ready(repaired) = e.checkedBuildPath(from: configuredPath),
                  repaired == derived.path else { throw BuildError.message(stale) }
            enginePath = repaired
        }
        try r.installed?.requireDriver(at:enginePath)
        guard e.available(at: enginePath) else { throw BuildError.message(L.t("engine checkout not found: \(enginePath)", "не найдена папка движка: \(enginePath)")) }
        // Packaged imports require keys. A verified local extraction has no packages.
        if r.keys.isEmpty {
            if kind == .switch1 && r.installed == nil {
                throw BuildError.message(L.t("prod.keys are required for Switch 1 packages", "для пакетов Switch 1 нужны prod.keys"))
            }
            if e.id != "nxnative" {
                throw BuildError.message(L.t("prod.keys are required for this input", "для этого входа нужны prod.keys"))
            }
        }
        let work = workDir(r)
        try validateWorkDir(work, internalVolume: e.id == "nxnative")
        var environmentOverrides = e.env ?? [:]
        if let tk = r.titleKeys, let name = e.title_keys_env { environmentOverrides[name] = tk }
        var env = PythonEnv.buildEnvironment(overrides: environmentOverrides, forNxNative: e.id == "nxnative")
        var python = e.python ?? "python3"
        if e.id == "nxnative" {
            let inputs = [r.base] + (r.update.map { [$0] } ?? []) + r.dlc
            let compressed = kind == .switch1 && inputs.contains { ["nsz", "xcz"].contains(URL(fileURLWithPath: $0).pathExtension.lowercased()) }
            // The prepared tree is a source archive. Keep using the configured checkout's Python environment.
            let resolved = try PythonEnv.requireNxNative(configured: python, enginePath: configuredPath,
                                                         work: work, env: env, needsNSZ: compressed)
            python = resolved
            let bin = (resolved as NSString).deletingLastPathComponent
            env["PATH"] = bin + ":" + (env["PATH"] ?? "")
        }
        try FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)
        var packageBase = URL(fileURLWithPath: r.base).standardizedFileURL.path
        var aocDir: String? = nil
        if e.id == "nxnative" {
            if r.installed != nil {
                guard kind == .switch1, packageBase == work else { throw InstalledBuild.unavailable }
            } else if kind == .nup {
                let probed = NxNativeInput.probe(r.base, titleID: r.titleID)
                if let err = probed.error { throw BuildError.message(err) }
                if let nupFile = NxNativeInput.resolvedNUPFile(r.base) {
                    packageBase = nupFile.path
                }
                if !r.dlc.isEmpty {
                    if NxNativeInput.nupHasEmbeddedDLC(r.base) {
                        throw BuildError.message(L.t("this NUP already has embedded DLC; do not pass --aoc-dir",
                                                     "в этом NUP уже есть встроенные DLC; --aoc-dir не передавайте"))
                    }
                    // External DLC for NUP → --aoc-dir (directory of <index>.img), never nsp-links.
                    if r.dlc.count == 1 {
                        var isDir: ObjCBool = false
                        let d = URL(fileURLWithPath: r.dlc[0]).standardizedFileURL.path
                        if FileManager.default.fileExists(atPath: d, isDirectory: &isDir), isDir.boolValue {
                            aocDir = d
                        } else {
                            throw BuildError.message(L.t("NUP external DLC must be an --aoc-dir of numbered .img files",
                                                         "внешние DLC для NUP — каталог --aoc-dir с .img"))
                        }
                    } else {
                        throw BuildError.message(L.t("NUP external DLC: pass one --aoc-dir folder",
                                                     "для NUP укажите один каталог --aoc-dir"))
                    }
                }
            } else if kind == .dump {
                if let err = NxNativeInput.probe(r.base, titleID: r.titleID).error {
                    throw BuildError.message(err)
                }
                if r.update != nil || !r.dlc.isEmpty {
                    throw BuildError.message(L.t("dump builds use the folder as-is; do not attach separate update/DLC as nsp-links",
                                                 "dump собирается из папки как есть; отдельные update/DLC в nsp-links не кладём"))
                }
            } else if NxNativePackages.needsFlatDir(base: r.base, update: r.update, dlc: r.dlc) {
                packageBase = try NxNativePackages.prepareLinks(base: r.base, update: r.update, dlc: r.dlc, work: work, scratch: scratch)
            }
        }
        let vars: [String: String] = ["python": python, "engine": enginePath, "base": packageBase]
        func fill(_ s: String, _ extra: [String: String] = [:]) -> String {
            var s = s; for (k, v) in vars.merging(extra, uniquingKeysWith: { $1 }) { s = s.replacingOccurrences(of: "{\(k)}", with: v) }; return s
        }
        var argv = e.command.map { fill($0) }
        func opt(_ name: String, _ value: String?) { if let value, let t = e.options[name] { argv += t.map { fill($0, [name: value]) } } }
        // nxnative: update/DLC already flattened into packageBase (Switch 1) or passed via --aoc-dir (NUP).
        if e.id != "nxnative" {
            opt("update", r.update)
            for d in r.dlc { opt("dlc", d) }
        }
        if !r.keys.isEmpty { opt("keys", r.keys) }
        opt("firmware", r.firmware); opt("work", work); opt("out", r.engineOut ?? r.outApp)
        if let aocDir { opt("aoc_dir", aocDir) }
        if let env = r.gameEnv {
            if e.options["env_file"] != nil {
                let f = try NxNativeEnvFile.writeTemporary(env, scratch: scratch)
                opt("env_file", f)
            } else if e.options["game_env"] != nil {
                let f = (work as NSString).appendingPathComponent("nativetactics-game_env.json")
                let data = try JSONSerialization.data(withJSONObject: env, options: [.prettyPrinted, .sortedKeys])
                try data.write(to: URL(fileURLWithPath: f))
                opt("game_env", f)
            }
        }
        opt("app_name", (r.outApp as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: ""))
        opt("bundle_id", r.effectiveBundleID)
        opt("shader_corpus", r.shaderCorpus)
        if e.options["mac_sign"] != nil {
            opt("mac_sign", r.macSign ?? "-")
        }
        argv += r.compat.extraArgs
        // Always re-pass --title-id for nxnative so a second probe inside the engine / Builder does not drop the override.
        if e.id == "nxnative", !r.titleID.isEmpty, r.titleID != "0000000000000000" {
            opt("title_id", r.titleID.uppercased())
        }
        // Mario package pin only when the inspected update content-meta version is 589824 (never invent from profile / filename alone).
        if e.id == "nxnative", r.titleID.uppercased() == "010067300059A000", r.update != nil, selectedUpdateVersion(r) == "589824" {
            if !argv.contains("--package") {
                argv += ["--package", "v589824"]
            }
        }
        // Engine defaults may supplement but must not replace an explicit user selection.
        if let plan = r.installed {
            argv += ["--package",plan.options.version]
            try plan.requireCommand(argv)
        }
        let userEnv = ProcessInfo.processInfo.environment
        if let tools = userEnv["TOOLCHAINS"] { env["TOOLCHAINS"] = tools }
        if userEnv["MACNATIVE_NO_METAL"] == "1" { env["MACNATIVE_NO_METAL"] = "1" }
        MetalToolchain.configureBuild(&env, nxNative: e.id == "nxnative")
        let exe = argv.removeFirst()
        return (exe, argv, env, enginePath)
    }

    /// Version of the selected update from inspection (`updateVersion`), never from a filename tag alone.
    /// When `update == nil` (base-only) returns nil — never invents a version from the profile.
    static func selectedUpdateVersion(_ r: BuildRequest) -> String? {
        guard r.update != nil else { return nil }
        if let v = r.updateVersion, !v.isEmpty { return v }
        return nil
    }

    /// Work cache keyed by engine + title/version + profile identity (not only the .app name).
    /// Does not create the `work` directory — callers create after symlink checks.
    static func workDir(_ r: BuildRequest) -> String {
        if let w = r.work { return URL(fileURLWithPath: (w as NSString).expandingTildeInPath).standardizedFileURL.path }
        let engineID = r.compat.engine?.id ?? "none"
        var title = r.titleID.isEmpty ? "game" : r.titleID.uppercased()
        let paths = [r.base] + (r.update.map { [$0] } ?? []) + r.dlc
        let dumpLike = NxNativeInput.kind(r.base) == .dump
        // R49: dump always folds contentTag into the key (even with a known Title ID) so replaced files move the cache.
        if title == "0000000000000000" || dumpLike {
            let tag = NxNativeInput.contentTag(paths)
            if title == "0000000000000000" {
                title = "unknown-\(tag)"
            } else {
                title = "\(title)-\(tag)"
            }
        }
        let version: String = {
            if let v = selectedUpdateVersion(r), !v.isEmpty { return v }
            if r.update == nil { return "base" }
            return "default"
        }()
        let profileTag: String = {
            if let fp = ProfileStore.shared.fingerprint(r.titleID) { return fp }
            return "noprofile"
        }()
        let leaf = "\(engineID)/\(title)_\(version)/\(profileTag)"
            .replacingOccurrences(of: " ", with: "-")
        return URL(fileURLWithPath: (r.workDirRoot as NSString).expandingTildeInPath, isDirectory: true)
            .appendingPathComponent(leaf).path
    }

    /// Shell display only. Execution always uses the original argument array.
    static func commandForLog(_ argv: [String]) -> String {
        argv.map { value in
            if !value.isEmpty && value.range(of: #"[^a-zA-Z0-9_@%+=:,./-]"#, options: .regularExpression) == nil {
                return value
            }
            return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }.joined(separator: " ")
    }

    /// A work cache may not exist yet, so identify the volume through its nearest existing parent.
    static func validateWorkDir(_ path: String, internalVolume: Bool = true) throws {
        var folder = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        try NxNativePackages.ensureNoSymlinkParents(folder)
        _ = try BuildMount.capture(folder)
        guard internalVolume else { return }
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        while folder.path != "/", !fm.fileExists(atPath: folder.path, isDirectory: &isDirectory) {
            folder.deleteLastPathComponent()
        }
        if fm.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue,
           (try? folder.resourceValues(forKeys: [.volumeIsInternalKey]).volumeIsInternal) == true { return }
        throw BuildError.message(L.build("Choose a working folder on an internal drive.", "Выберите рабочую папку на внутреннем диске."))
    }

    /// Blocking; call off the main thread. Returns the exit status.
    /// Builds into a staging .app; on success publishes into outApp (failed builds never replace a working app).
    func run(_ r: BuildRequest, selection: BuildOutput? = nil,
             onPreparation: (BuildProgress.Preparation?) -> Void = { _ in },
             onLine: @escaping (String, Double?) -> Void) -> Int32 {
        onPreparation(.inputs)
        let output: BuildOutput
        do {
            output = try selection ?? BuildOutput(r.outApp, createOnly: r.installed != nil)
            guard r.installed == nil || !output.replacesApp else { throw BuildOutput.changed }
            try output.check(r.outApp)
            try BuildFilePlan.requireDestination(r)
        }
        catch { onLine(error.localizedDescription, nil); return 2 }
        let logURL = Paths.sub("logs").appendingPathComponent("build-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString).log")
        let created = FileManager.default.createFile(atPath: logURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        var log = created ? (try? FileHandle(forWritingTo: logURL)) : nil
        logLock.withLock { _logFile = (log == nil ? nil : logURL, log == nil) }
        defer {
            logLock.withLock {
                do { try log?.close() } catch { _logFile.incomplete = true }
                log = nil
            }
        }

        func report(_ line: String, _ progress: Double?) {
            logLock.withLock {
                guard let handle = log else { return }
                do { try handle.write(contentsOf: Data((line + "\n").utf8)) }
                catch {
                    try? handle.close()
                    log = nil
                    _logFile.incomplete = true
                }
            }
            onLine(line, progress)
        }

        if lastLogURL != nil { report(L.t("log: \(logURL.path)", "журнал: \(logURL.path)"), nil) }
        if r.keys.isEmpty {
            if !r.keysOptional {
                report(L.t("ERROR: prod.keys are required", "ОШИБКА: нужны prod.keys"), nil)
                return 2
            }
            return runPlain(r, original: r, initial: output, onPreparation: onPreparation, onLine: report)
        }
        do {
            let inputs = [r.keys] + (r.titleKeys.map { [$0] } ?? []) + (r.firmware.map { [$0] } ?? [])
            return try SecureStore.withPlaintext(inputs) { plain in
                var request = r; request.keys = plain[0]; var i = 1
                if r.titleKeys != nil { request.titleKeys = plain[i]; i += 1 }
                if r.firmware != nil { request.firmware = plain[i] }
                return runPlain(request, original: r, initial: output, onPreparation: onPreparation, onLine: report)
            }
        } catch { report("[stm-secure] " + error.localizedDescription, nil); return 2 }
    }
    private func runPlain(_ r: BuildRequest, original: BuildRequest, initial: BuildOutput,
                          onPreparation: (BuildProgress.Preparation?) -> Void,
                          onLine: @escaping (String, Double?) -> Void) -> Int32 {
        var target = initial
        var staged = r
        let staging = r.stagingApp
        func cancelStaging() -> Int32 {
            BuildHints.removeStaging(staging)
            onLine(L.t("Cancelled", "Отменено"), nil)
            return 15
        }
        staged.engineOut = staging
        let workPath = Builder.workDir(staged)
        func checkPlan() throws {
            try target.check(r.outApp)
            try r.installed?.check(beforeLaunch:false)
            try BuildFilePlan.requireDestination(original)
            try BuildFilePlan.requireSeparate(output: r.outApp, inputs: [staging, staging + ".partial", workPath])
        }
        do { try checkPlan() }
        catch { onLine(error.localizedDescription, nil); return 2 }
        let stagingFolder = URL(fileURLWithPath: staging, isDirectory: false).deletingLastPathComponent().path
        let destination = URL(fileURLWithPath: r.outApp, isDirectory: false).deletingLastPathComponent().path
        onPreparation(.folders)
        let destinationMount: BuildMount?
        do {
            destinationMount = try BuildMount.capture(URL(fileURLWithPath: destination, isDirectory: true))
        } catch { onLine(error.localizedDescription, nil); return 2 }
        onLine(BuildVolumeLog.line(work: workPath, staging: stagingFolder, destination: destination), nil)
        let profileDir = ProfileStore.shared.dir(r.titleID)
        let engineID = r.compat.engine?.id
        var lease: EngineKitStore.Lease?
        var maintenance: EngineKitStore.Writer?
        if engineID == "nxnative", let engine = r.compat.engine {
            onPreparation(.engine)
            let path = r.enginePath ?? r.checkoutOverride.map { ($0 as NSString).expandingTildeInPath } ?? engine.path
            do {
                let checkout=URL(fileURLWithPath:path,isDirectory:true)
                let store=EngineKitStore.application
                if r.installed==nil, r.enginePath==nil,
                   EngineLocator.isManaged(checkout,root:store.base),
                   engine.staleDerivedReason(from:path) != nil {
                    maintenance=try store.maintenanceLease(for:checkout)
                } else { lease=try store.buildLease(for:checkout) }
                if lease != nil || maintenance != nil { staged.checkoutOverride = path }
            } catch { onLine(error.localizedDescription, nil); return 2 }
        }
        let isManaged=lease != nil || maintenance != nil
        defer { withExtendedLifetime((lease,maintenance)) {} }
        let scratch = BuildScratch()
        defer { scratch.cleanup() }
        // Skip old games/totk engine-overlay for nxnative (uses nt-host / DM_* instead).
        if engineID != "nxnative", let prof = r.profile, let dir = profileDir, let e = r.compat.engine, e.available(at: r.checkoutOverride), prof.app_overlay?.engine_overlay != nil {
            let checkout = r.checkoutOverride.map { ($0 as NSString).expandingTildeInPath } ?? e.path
            onPreparation(.profile)
            do { staged.enginePath = try ProfileOverlay.derivedEngine(e, checkout: checkout, profile: prof, profileDir: dir, onLine: { onLine($0, nil) }) }
            catch { onLine("ERROR: \(error)", nil); return 2 }
        }
        onPreparation(.folders)
        do { try Builder.validateWorkDir(workPath, internalVolume: engineID == "nxnative") }
        catch { onLine("ERROR: \(error)", nil); return 2 }
        let fresh=InstalledImport.begin(original,managed:isManaged,work:workPath)
        onPreparation(.python)
        do { try PythonEnv.prepareWorkVenv(workPath, engineID: engineID, onLine: { onLine($0, nil) }) }
        catch { onLine("ERROR: \(error)", nil); return 2 }
        staged.work = workPath
        let cmd: (exe: String, args: [String], env: [String: String], cwd: String)
        onPreparation(.command)
        do {
            cmd = try Builder.command(staged, scratch:scratch, writer:maintenance, shouldStop: { self.cancelled })
        } catch is CancellationError { return cancelStaging() }
        catch { onLine("ERROR: \(error)", nil); return 2 }
        if cancelled { return cancelStaging() }
        // command() resolves the actual patched tree and Xcode selection for both input paths.
        if engineID == "nxnative" {
            if let message = EngineTarget.warning(cmd.cwd, developerDir: cmd.env["DEVELOPER_DIR"]) {
                onLine(message, nil)
            }
            switch MetalBuildProbe.run(root: cmd.cwd, environment: cmd.env, cancelled: { self.cancelled }) {
            case .cancelled: return cancelStaging()
            case .warning(let message), .loaded(let message): onLine("[Metal] " + message, nil)
            case .skipped: break
            }
        }
        if cancelled { return cancelStaging() }
        let engineSource = engineID == "nxnative" ? EngineBuildSource.capture(at: URL(fileURLWithPath: cmd.cwd)) : nil
        var localProof: InstalledRebuild.Finalization?
        if r.installed != nil {
            do { localProof = try InstalledRebuild.Finalization(engineSource, expected: r.requiredSource) }
            catch { onLine(InstalledBuild.unavailable.localizedDescription, nil); return 2 }
        }
        onPreparation(.folders)
        do {
            try destinationMount?.recheck()
            target = try target.prepareDirectory()
        } catch { onLine(error.localizedDescription, nil); return 2 }
        BuildHints.removeStaging(staging)
        let useJSON = r.compat.engine?.usesJSONProgress == true
        let rules = (r.compat.engine?.progress ?? []).compactMap { rule -> (NSRegularExpression, Double)? in
            (try? NSRegularExpression(pattern: rule.regex)).map { ($0, rule.value) }
        }
        onPreparation(.launch)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env"); p.arguments = [cmd.exe] + cmd.args
        let reuse = ShaderSnapshotPolicy.options(ProcessInfo.processInfo.environment,
            enabled: Prefs.d.bool(forKey: ShaderSnapshotPolicy.preferenceKey),
            xlateEnabled: Prefs.d.bool(forKey: ShaderSnapshotPolicy.xlatePreferenceKey))
        let shaderEnvironment = ShaderSnapshotPolicy.buildEnvironment(cmd.env, original: r, managed: isManaged,
            options: reuse, engineRoot: cmd.cwd, dataRootMode: Paths.mode)
        let freshToken=fresh?.launchToken()
        let importEnvironment=InstalledImport.environment(shaderEnvironment,
            token:engineSource == nil ? nil : freshToken,local:r.installed != nil)
        do { try target.check(r.outApp) }
        catch { onLine(error.localizedDescription, nil); return 2 }
        p.environment = VerifiedGameData.environment(importEnvironment, request: r, managed: isManaged,
                                                      staging: staging, work: workPath, engineRoot: cmd.cwd)
        if let plan = r.installed {
            do {
                try plan.check(beforeLaunch:true)
                try plan.requireDriver(at: cmd.cwd)
                guard p.environment?[VerifiedGameData.variable] == plan.input.app.path else { throw InstalledBuild.unavailable }
            } catch { onLine(error.localizedDescription,nil); return 2 }
        }
        p.currentDirectoryURL = URL(fileURLWithPath: cmd.cwd)
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
        onLine("$ " + Self.commandForLog([cmd.exe] + cmd.args), 0)
        onLine(L.t("staging: \(staging) → \(r.outApp)", "staging: \(staging) → \(r.outApp)"), nil)
        var buffer = Data(); var progressState = NxNativeProgress.State(); var progress = 0.0
        let lock = NSLock()
        var drained = false
        func emit(_ line: String) {
            if useJSON {
                if let v = NxNativeProgress.apply(line, state: &progressState) { progress = v }
            } else {
                for (re, v) in rules where v > progress && re.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil { progress = v }
            }
            onLine(line, progress)
        }
        func consume(_ data: Data) {
            buffer.append(data)
            while let nl = buffer.firstIndex(of: 0x0a) {
                let line = String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self)
                buffer.removeSubrange(buffer.startIndex...nl)
                emit(line)
            }
        }
        pipe.fileHandleForReading.readabilityHandler = { h in
            lock.lock(); defer { lock.unlock() }
            guard !drained else { return }
            consume(h.availableData)
        }
        do { try p.run() } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            onLine("ERROR: \(error)", nil)
            BuildHints.removeStaging(staging)
            return 2
        }
        // Register under cancelLock; if cancel() already won the race, terminate immediately.
        let attached = attachProcess(p)
        if !attached { p.terminate() }
        p.waitUntilExit()
        process = nil
        pipe.fileHandleForReading.readabilityHandler = nil
        lock.lock()
        drained = true
        lock.unlock()
        // The driver has exited. A helper can keep stdout open indefinitely,
        // or keep writing to it. Bound only this final drain, never the build.
        let drainDeadline = DispatchTime.now() + .seconds(1)
        var drainExpired = false
        var output = pollfd(fd: pipe.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
        var bytes = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let stopping = cancelled
            if !stopping && DispatchTime.now() >= drainDeadline {
                drainExpired = true
                break
            }
            let ready = poll(&output, 1, stopping ? 0 : 100)
            if ready == 0 {
                if stopping { break }
                continue
            }
            if ready < 0 {
                if errno == EINTR && !stopping { continue }
                break
            }
            guard output.revents & Int16(POLLIN | POLLHUP) != 0 else { break }
            let count = read(output.fd, &bytes, bytes.count)
            if count < 0 && errno == EINTR && !stopping { continue }
            guard count > 0 else { break }
            consume(Data(bytes.prefix(count)))
            if stopping { break }
        }
        if !buffer.isEmpty { emit(String(decoding: buffer, as: UTF8.self)) }
        if cancelled { return cancelStaging() }
        if drainExpired {
            emit(L.t("The builder has exited. A helper kept the log open, so later messages may be missing.",
                     "Сборка завершилась. Вспомогательный процесс оставил журнал открытым. Последние сообщения могли не сохраниться."))
        }
        var status = p.terminationStatus
        // Output is drained. A later packaging error or a running legacy
        // (plain-text) build must not be attributed to process startup.
        if status == 0 || !useJSON { onPreparation(nil) }
        if status == 0, engineID == "nxnative" {
            if let err = NxNativeVerify.check(app: staging, expectedTitleID: r.titleID, onLine: { emit($0) }) {
                onLine("ERROR: \(err)", nil); BuildHints.removeStaging(staging); status = 4
            }
        } else if status == 0, let prof = r.profile, let dir = profileDir, engineID != "nxnative" {
            if let err = ProfileOverlay.postBuild(app: staging, profile: prof, profileDir: dir, onLine: { emit($0) }) {
                onLine("ERROR: \(err)", nil); BuildHints.removeStaging(staging); status = 4
            }
        }
        if cancelled { return cancelStaging() }
        let achievementRules = try? Data(contentsOf: Achievements.rulesURL(r.titleID))
        let keepLocalMenus = engineID == "nxnative" && MarioOverlay.matches(r.titleID)
        var recheckMenus: MarioOverlay.Recheck?
        if status == 0, r.installed != nil || engineSource != nil || achievementRules != nil || keepLocalMenus {
            onLine(L.t("Finalizing the app", "Завершение сборки приложения"), nil)
            if cancelled { return cancelStaging() }
            do {
                let app = URL(fileURLWithPath: staging, isDirectory: true).resolvingSymlinksInPath()
                if let source = engineSource {
                    guard EngineBuildSource.capture(at: source.root) == source else {
                        throw BuildError.message(L.t("Engine sources changed during the build.", "Исходники движка изменились во время сборки."))
                    }
                    try EngineBuildProvenance.record(source, in: app, fullBuild: true,
                        profileDigest: EngineBuildProvenance.generatedProfileDigest(at: source.root, titleID: r.titleID))
                }
                if keepLocalMenus {
                    try target.check(r.outApp)
                    recheckMenus = try MarioOverlay.preserve(installed: URL(fileURLWithPath: r.outApp),
                                                             staging: app, titleID: r.titleID,
                                                             shouldStop: { self.cancelled })
                }
                if let achievementRules {
                    let dir = app.appendingPathComponent("Contents/Resources/achievements")
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    try achievementRules.write(to: dir.appendingPathComponent("\(r.titleID).achievements.json"), options: .atomic)
                }
                var verifiedReceipt:BuildReceipt?
                if let source=engineSource,
                   FileManager.default.fileExists(atPath: app.appendingPathComponent("Contents/Resources/dm/shader_map.tsv").path) {
                    let id=r.titleID
                    let ctx=BuildReceiptEngineContext(
                        upstreamSHA:source.revision,
                        engineKitID:source.managedKitID,
                        patchRecipe:source.patchRecipe,
                        hostProfileSHA256:EngineBuildProvenance.generatedProfileDigest(at:source.root,titleID:id),
                        engineRoot:source.root,programIDsByIndex:try BuildReceiptStore.profileIDs(root:source.root,titleID:id))
                    let receipt=try BuildReceiptStore.buildFullReceipt(app:app,engine:ctx,stampProgramIDs:true)
                    try BuildReceiptStore.writeAtomically(receipt,in:app)
                    // Check the self-contained result before signing, as a reader without the build tree would.
                    guard case .valid(let readBack)=BuildReceiptStore.readAndVerify(app:app),
                          receipt == readBack else { throw BuildReceiptError.ioFailed("receipt.staging") }
                    verifiedReceipt=readBack
                }
                if let plan = r.installed {
                    let receipt = try plan.finish(app,verified:verifiedReceipt,stop:{ self.cancelled })
                    guard localProof != nil else { throw InstalledBuild.unavailable }
                    try localProof?.record(host: receipt.host.upstreamSHA, guest: receipt.guest?.upstreamSHA,
                                           hostRecipe: receipt.host.patchRecipe, guestRecipe: receipt.guest?.patchRecipe,
                                           kitID:receipt.host.engineKitID)
                } else if let fresh, let source=engineSource {
                    if try fresh.finish(app:app,engine:source.root,verified:verifiedReceipt,stop:{ self.cancelled }) {
                        onLine(L.build("Local update data prepared.","Данные для локального обновления готовы."),nil)
                    }
                }
                AppleDoubleCleaner.strip(in: app, shouldStop: { self.cancelled })
                if cancelled { return cancelStaging() }
                let sign = Process()
                sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
                sign.arguments = ["--force", "--sign", r.macSign ?? "-", staging]
                try SigningDiagnostics.check(sign, staging: staging, identity: r.macSign) {
                    try sign.run()
                    if !attachProcess(sign) { sign.terminate() }
                    sign.waitUntilExit()
                    process = nil
                    return sign.terminationStatus
                }
                if cancelled { return cancelStaging() }
                if engineID == "nxnative", let err = NxNativeVerify.check(app: staging, expectedTitleID: r.titleID, onLine: { emit($0) }) {
                    throw BuildError.message(err)
                }
            } catch {
                if cancelled { return cancelStaging() }
                onLine("ERROR: \(error.localizedDescription)", nil)
                status = 4
            }
        }
        if cancelled { return cancelStaging() }
        if status == 0 {
            func confirmOutput() throws {
                try checkPlan()
                if r.installed != nil {
                    guard let localProof else { throw InstalledBuild.unavailable }
                    try localProof.requirePublish()
                }
            }
            let result = publishIfActive {
                do { try confirmOutput() }
                catch { return error.localizedDescription }
                do {
                    try recheckMenus?()
                } catch {
                    BuildHints.removeStaging(staging)
                    return error.localizedDescription
                }
                return BuildHints.publish(staging: staging, final: r.outApp, mount: destinationMount, selection: target,
                                          warning: { onLine($0, nil) }) { copy in
                    onLine(L.t("Verifying the copied app", "Проверка копии приложения"), nil)
                    try BuildHints.verifyCopiedApp(copy, engineID: engineID, expectedTitleID: r.titleID)
                    // The copy can take minutes. Recheck preserved local changes before the swap.
                    try confirmOutput()
                    try recheckMenus?()
                }
            }
            if !result.started {
                return cancelStaging()
            } else if let err = result.error {
                onLine("ERROR: \(err)", nil); status = 3
            } else {
                onLine(L.t("Published → \(r.outApp)", "Опубликовано → \(r.outApp)"), 1.0)
                // A local rebuild is a candidate until it has been accepted.
                if r.installed == nil {
                    do { try LibraryIndex.add(r.outApp, titleID: r.titleID) }
                    catch { onLine(L.t("Library: ", "Библиотека: ") + error.localizedDescription, nil) }
                }
            }
        } else {
            BuildHints.removeStaging(staging)
            onLine(L.t("Build failed (exit \(status)); see the log above", "Сборка не удалась (код \(status)); смотрите журнал выше"), nil)
        }
        return status
    }
    func cancel() {
        cancelLock.lock()
        _cancelled = true
        let p = _process
        let inCommit = committing
        cancelLock.unlock()
        // Terminate outside the lock so cancel never waits on publish I/O.
        if !inCommit { p?.terminate() }
    }
}
