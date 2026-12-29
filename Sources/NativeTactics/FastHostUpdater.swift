import AppKit
import Darwin
import Foundation

/// Recursively strips macOS AppleDouble (`._*`) sidecars inside an `.app` bundle
/// so ad-hoc `codesign` never fails on exFAT / external volumes (e.g. `._CodeSignature`).
enum AppleDoubleCleaner {
    @discardableResult
    static func strip(in root: URL, shouldStop: () -> Bool = { false }) -> Int {
        let fm = FileManager.default
        var directories = [root]
        var removed = 0
        // Foundation's lazy directory enumerators omit AppleDouble files on macOS.
        while !shouldStop(), let directory = directories.popLast() {
            guard let entries = opendir(directory.path) else { continue }
            defer { closedir(entries) }
            while !shouldStop(), let entry = readdir(entries) {
                let length = Int(entry.pointee.d_namlen)
                let name = withUnsafePointer(to: &entry.pointee.d_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: length + 1) {
                        fm.string(withFileSystemRepresentation: $0, length: length)
                    }
                }
                if name == "." || name == ".." { continue }
                let target = directory.appendingPathComponent(name)
                if name.hasPrefix("._") {
                    if !shouldStop(), (try? fm.removeItem(at: target)) != nil { removed += 1 }
                } else if entry.pointee.d_type == DT_DIR || (entry.pointee.d_type == DT_UNKNOWN
                            && (try? fm.attributesOfItem(atPath: target.path)[.type] as? FileAttributeType) == .typeDirectory) {
                    directories.append(target)
                }
            }
        }
        return removed
    }
}

/// Manages per-game `Contents/Resources/romfs-overlay` mods (e.g. DualSense button packs)
/// with automatic AppleDouble cleanup, ad-hoc re-signing, and LaunchServices re-registration.
enum RomfsOverlayState: Equatable {
    case empty
    case enabled(fileCount: Int)
    case disabled(fileCount: Int)

    var hasFiles: Bool {
        switch self {
        case .empty: return false
        case .enabled(let n), .disabled(let n): return n > 0
        }
    }
}

enum RomfsOverlayManager {
    private static func activeURL(for appURL: URL) -> URL {
        appURL.appendingPathComponent("Contents/Resources/romfs-overlay", isDirectory: true)
    }

    private static func disabledURL(for appURL: URL) -> URL {
        appURL.appendingPathComponent("Contents/Resources/romfs-overlay.disabled", isDirectory: true)
    }

    private static func countFiles(in dir: URL) -> Int {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue,
              let en = fm.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else {
            return 0
        }
        var n = 0
        for case let u as URL in en {
            if (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                n += 1
            }
        }
        return n
    }

    static func state(of appURL: URL) -> RomfsOverlayState {
        let activeCount = countFiles(in: activeURL(for: appURL))
        if activeCount > 0 { return .enabled(fileCount: activeCount) }
        let disabledCount = countFiles(in: disabledURL(for: appURL))
        if disabledCount > 0 { return .disabled(fileCount: disabledCount) }
        return .empty
    }

    static func openFolder(for appURL: URL) {
        let fm = FileManager.default
        let target: URL
        switch state(of: appURL) {
        case .disabled:
            target = disabledURL(for: appURL)
        case .enabled, .empty:
            target = activeURL(for: appURL)
            try? fm.createDirectory(at: target, withIntermediateDirectories: true)
        }
        NSWorkspace.shared.open(target)
    }

    static func resignAndRegister(_ appURL: URL) -> Bool {
        AppleDoubleCleaner.strip(in: appURL)
        _ = Sh.run(["/usr/bin/xattr", "-cr", appURL.path], onLine: { _ in })
        let rcSign = Sh.run(["/usr/bin/codesign", "--force", "--sign", "-", appURL.path], onLine: { _ in })
        guard rcSign == 0 else { return false }
        let lsreg = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
        if FileManager.default.isExecutableFile(atPath: lsreg) {
            _ = Sh.run([lsreg, "-f", appURL.path], onLine: { _ in })
        }
        return true
    }

    static func toggle(for appURL: URL) -> (ok: Bool, state: RomfsOverlayState) {
        let fm = FileManager.default
        let cur = state(of: appURL)
        let active = activeURL(for: appURL)
        let disabled = disabledURL(for: appURL)
        do {
            switch cur {
            case .enabled:
                if fm.fileExists(atPath: disabled.path) { try fm.removeItem(at: disabled) }
                try fm.moveItem(at: active, to: disabled)
            case .disabled:
                if fm.fileExists(atPath: active.path) { try fm.removeItem(at: active) }
                try fm.moveItem(at: disabled, to: active)
            case .empty:
                return (true, .empty)
            }
        } catch {
            return (false, state(of: appURL))
        }
        let signed = resignAndRegister(appURL)
        return (signed, state(of: appURL))
    }
}

/// Builds the host and launcher from an isolated checkout. The game's shader bank,
/// guest modules, and launcher settings stay in the verified app clone.
@MainActor
final class FastHostUpdater: ObservableObject {
    static let shared = FastHostUpdater()

    @Published var isRunning = false
    @Published var phase = ""
    @Published var progress: Double = 0
    @Published var lastLog = ""
    @Published var errorMessage: String?
    @Published var successMessage: String?
    @Published private(set) var preparingLocal = false
    @Published private(set) var canStopPreparation = false
    private var localBuilder:Builder?
    private var session:UUID?

    // Transfer the immutable reader and builder to exactly one work item.
    // The main queue only calls Builder.cancel(), guarded by its cancelLock.
    private struct BackgroundInput: @unchecked Sendable {
        let reader:InstalledUpdateTicket
        let worker:Builder
    }

    nonisolated static func localRow(_ selected:LibraryEntry, rows:[LibraryEntry],
                                     presented:String?, busy:String?) throws -> LibraryEntry {
        guard let id=selected.titleID, presented?.utf8.elementsEqual(selected.path.utf8)==true,
              busy?.uppercased() != id.uppercased() else { throw LibraryError.appChanged }
        let matches=rows.filter { $0.path.utf8.elementsEqual(selected.path.utf8) }
        guard matches.count==1,let item=matches.first,!item.hidden,
              item.titleID==id,item.bundleID==selected.bundleID,item.engine==selected.engine,
              item.title==selected.title, item.cloudOriginUnverified != true
        else { throw LibraryError.appChanged }
        return item
    }

    func stopPreparation() {
        guard preparingLocal,canStopPreparation else { return }
        canStopPreparation=false
        localBuilder?.cancel()
    }

    func prepareLocal(entry:LibraryEntry, displayed:EngineUpdateReport, store:LibraryStore) {
        guard !isRunning else { return }
        errorMessage=nil
        successMessage=nil
        lastLog=""
        progress=0
        let job=UUID()
        let worker=Builder()
        let unavailable=L.t("Local data could not be verified. You can still open the builder.",
                            "Не удалось проверить локальные данные. Можно открыть мастер.")
        let read: () throws -> LibraryEntry = {
            try Self.localRow(entry,rows:store.entries,presented:store.engineUpdateEntry?.path,
                              busy:store.cloudAppBusyTitleID)
        }
        let ticket:InstalledUpdateTicket
        // Capture the exact row and its small markers before returning to the event loop.
        do { ticket=try InstalledUpdateTicket(entry:read(),displayed:displayed) }
        catch { errorMessage=unavailable;return }
        session=job
        localBuilder=worker
        isRunning=true
        preparingLocal=true
        canStopPreparation=true
        phase=L.t("Checking the installed game…","Проверяю установленную игру…")
        let input=BackgroundInput(reader:ticket,worker:worker)
        DispatchQueue.global(qos:.userInitiated).async {
            let worker=input.worker
            var good:String?
            var bad:String?
            do {
                let result=try InstalledPreparation.run(input.reader,builder:worker,current:{
                    try DispatchQueue.main.sync(execute:read)
                },phase:{ next in
                    // Finish any queued Stop action before moving the one-use
                    // right to the builder and disable Stop synchronously.
                    DispatchQueue.main.sync {
                        guard self.session==job else { return }
                        switch next {
                        case .checking: self.progress=0.03
                        case .inputs:
                            self.phase=L.t("Checking local update data…","Проверяю данные для обновления…")
                            self.progress=0.08
                        case .building:
                            self.canStopPreparation=false
                            self.phase=L.t("Building a test copy…","Собираю тестовую копию…")
                            self.progress=0.12
                        case .verifying:
                            self.canStopPreparation=false
                            self.phase=L.t("Verifying the test copy…","Проверяю тестовую копию…")
                            self.progress=0.95
                        }
                    }
                },progress:{ amount in
                    DispatchQueue.main.async {
                        guard self.session==job else { return }
                        self.progress=max(self.progress,0.12+amount*0.82)
                    }
                })
                switch result {
                case .current: good=L.t("This game is up to date.","Игра уже обновлена.")
                case .prepared:
                    good=L.t("Test copy ready for game checks. Your installed game is unchanged.",
                             "Копия готова к проверке в игре. Установленная игра без изменений.")
                case .recovered:
                    good=L.t("Existing test copy verified. No new build was started.",
                             "Готовая копия проверена. Повторная сборка не запускалась.")
                }
            } catch InstalledCandidateSlot.Failure.busy {
                bad=L.t("Another window is already preparing this game.","Эта игра уже готовится в другом окне.")
            } catch InstalledPreparation.Failure.cleanup {
                bad=L.t("The temporary folder needs inspection before another attempt.",
                        "Перед следующим запуском нужно проверить временную папку.")
            } catch InstalledPreparation.Failure.build(_),InstalledPreparation.Failure.interrupted,
                    InstalledCandidateSlot.Failure.invalid {
                bad=L.t("Preparation is incomplete. Check the previous attempt before starting again.",
                        "Подготовка не завершена. Сначала проверьте предыдущую попытку.")
            } catch {
                bad=worker.cancelled ? L.t("Preparation stopped.","Подготовка остановлена.") : unavailable
            }
            let success=good, failure=bad
            DispatchQueue.main.async {
                guard self.session==job else { return }
                self.session=nil
                self.localBuilder=nil
                self.canStopPreparation=false
                self.preparingLocal=false
                self.isRunning=false
                self.successMessage=success
                self.errorMessage=failure
                self.progress=success==nil ? 0 : 1
            }
        }
    }

    nonisolated static func profileIssue(exit: Int32, expected: String,
                                         generated: @autoclosure () -> String?) -> String? {
        guard exit == 0 else {
            return L.t("make failed to generate game_profile.h (exit \(exit)).",
                       "Ошибка make при подготовке game_profile.h (код \(exit)).")
        }
        guard let actual = generated() else {
            return L.t("Cannot verify the generated game_profile.h.",
                       "Не удалось проверить созданный game_profile.h.")
        }
        guard expected == actual else {
            return L.t("The host game profile differs from the installed build. Use a full rebuild.",
                       "Профиль хоста отличается от установленной сборки. Пересоберите игру.")
        }
        return nil
    }

    /// The swap owns the exact realpath and no-follow descriptors. The signing,
    /// receipt and profile writers use Foundation URLs, which shorten the system
    /// /private/var and /private/tmp aliases. Never resolve a user-provided link.
    nonisolated static func writerURL(_ physical: URL) throws -> URL {
        try InstalledExtraction.canonical(physical)
        let url = physical.resolvingSymlinksInPath()
        let name = url.path
        if !name.utf8.elementsEqual(physical.path.utf8) {
            guard name.hasPrefix("/var/") || name.hasPrefix("/tmp/"),
                  physical.path.utf8.elementsEqual(("/private" + name).utf8)
            else { throw CocoaError(.fileWriteInvalidFileName) }
        }
        let current = try InstalledPlayLease.canonical(name)
        guard current.path.utf8.elementsEqual(physical.path.utf8) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        return url
    }

    nonisolated static func installVerifiedClone(at app: URL, expected: InstalledExchange.Identity? = nil,
                                                 canReplace: () -> Bool,
                                                 prepareAndVerify: (URL) throws -> Void) throws {
        try InstalledLibraryLease.swapHost(at: app, expected: expected, canReplace: canReplace) { physical in
            let candidate = try writerURL(physical)
            try prepareAndVerify(candidate)
            guard try writerURL(physical).path.utf8.elementsEqual(candidate.path.utf8)
            else { throw CloudError.changed }
        }
    }

    private static func isRunning(_ app: URL) -> Bool {
        NSWorkspace.shared.runningApplications.contains { $0.bundleURL?.resolvingSymlinksInPath().path == app.path }
    }

    nonisolated static func stageEngine(_ source: EngineBuildSource, in directory: URL,
                                        patchLayer: URL? = nil,
                                        onLine: @escaping (String) -> Void) throws -> EngineBuildSource {
        let upstream = directory.appendingPathComponent("upstream-nxnative", isDirectory: true)
        func run(_ command: [String]) throws {
            let code = Sh.run(command, onLine: onLine)
            guard code == 0 else {
                throw BuildError.message(L.t("Could not stage engine sources (exit \(code)).",
                                             "Не удалось подготовить копию исходников движка (код \(code))."))
            }
        }
        try run(["/usr/bin/git", "clone", "--shared", "--no-checkout", "--quiet", "--", source.repo.path, upstream.path])
        try run(["/usr/bin/git", "-C", upstream.path, "checkout", "--detach", "--quiet", source.revision])
        let root: URL
        if source.patchRecipe == "stock" {
            root = upstream
        } else {
            try EngineKitStore.application.checkBuild(at: source.repo)
            guard let patchLayer = patchLayer ?? NtHostBundle.locate(for: source.repo) else {
                throw BuildError.message(L.t("Bundled nt-host patches not found.", "Встроенные патчи nt-host не найдены."))
            }
            root = directory.appendingPathComponent("derived-nxnative", isDirectory: true)
            try run(["/usr/bin/python3", patchLayer.appendingPathComponent("apply_nt_host.py").path,
                     "--upstream", upstream.path, "--derived", root.path])
        }
        guard let staged = EngineBuildSource.capture(at: root), staged.revision == source.revision,
              staged.patchRecipe == source.patchRecipe else {
            throw BuildError.message(L.t("The staged engine revision or patch recipe differs from the verified update.",
                                         "Ревизия или состав патчей копии движка отличаются от проверенного обновления."))
        }
        return staged
    }

    /// The engine chooses its own chain. A plist or a matching filename alone
    /// does not prove that the linked shader library can be opened.
    nonisolated static func expectedShaderChain(in buildRoot: URL) -> String? {
        guard let header = try? String(contentsOf: buildRoot.appendingPathComponent("dm/gfx/nvn/dmsh_chain.h"), encoding: .utf8),
              let re = try? NSRegularExpression(pattern: #"(?m)^#define[ \t]+DMSH_CHAIN[ \t]+"([0-9a-f]{12})"[ \t]*\r?$"#),
              re.numberOfMatches(in: header, range: NSRange(header.startIndex..., in: header)) == 1,
              let match = re.firstMatch(in: header, range: NSRange(header.startIndex..., in: header)),
              let id = Range(match.range(at: 1), in: header) else { return nil }
        return String(header[id])
    }

    nonisolated static func matchingShaderChain(_ declared: String?, in buildRoot: URL, app: URL) -> String? {
        guard let chain = expectedShaderChain(in: buildRoot) else { return nil }
        guard declared == nil || declared == chain, ShaderBank.valid(in: app, chain: chain) else { return nil }
        return chain
    }

    /// Old Kingdom Battle 1.9 builds stored the two pacing IDs in main.gates.tsv.
    /// Later hosts reused 27/28 for the Snowdrop allocator. Shader identity cannot
    /// prove callback compatibility. Check the actual dispatch table, never edit it.
    nonisolated static func pacingGatesMatch(_ titleID: String, in root: URL, app: URL) -> Bool {
        guard titleID.uppercased() == "010067300059A000" else { return true }
        let gates = app.appendingPathComponent("Contents/Resources/dm/main.gates.tsv")
        guard FileManager.default.fileExists(atPath: gates.path) else { return true }
        guard let table = try? String(contentsOf: gates, encoding: .utf8) else { return false }
        let sites: [UInt64: String] = [0x11084d4: "OBS_MARIO_PACE_ENTRY",
                                       0x110860c: "OBS_MARIO_PACE_INTERVAL"]
        var required: [String: Int] = [:]
        for line in table.split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count == 4, fields[1] == "obs" else { continue }
            let hex = fields[3].lowercased()
            guard let site = UInt64(hex.hasPrefix("0x") ? hex.dropFirst(2) : hex[...], radix: 16),
                  let symbol = sites[site] else { continue }
            guard let id = Int(fields[2]), required.updateValue(id, forKey: symbol) == nil else { return false }
        }
        guard !required.isEmpty else { return true }
        guard required.count == sites.count,
              let header = try? String(contentsOf: root.appendingPathComponent("dm/host/dm.h"), encoding: .utf8)
        else { return false }
        for (symbol, id) in required {
            let pattern = #"(?m)^[ \t]*"# + symbol + #"[ \t]*=[ \t]*([0-9]+)[ \t]*,"#
            guard let re = try? NSRegularExpression(pattern: pattern) else { return false }
            let matches = re.matches(in: header, range: NSRange(header.startIndex..., in: header))
            guard matches.count == 1, let range = Range(matches[0].range(at: 1), in: header),
                  Int(header[range]) == id else { return false }
        }
        return true
    }

    func update(entry: LibraryEntry, displayed:EngineUpdateReport,
                openBuilder:@escaping ()->Void, onDone: (() -> Void)? = nil) {
        guard !isRunning else { return }
        let appURL = URL(fileURLWithPath: entry.path, isDirectory: true).resolvingSymlinksInPath()
        if displayed.updateAction == .tryFastHost, Self.isRunning(appURL) {
            errorMessage = CloudError.changed.localizedDescription
            return
        }
        guard let titleID = entry.titleID?.uppercased(), titleID.count == 16, titleID.allSatisfy(\.isHexDigit) else {
            errorMessage = L.t("Missing 16-hex title ID for this app.", "У приложения не указан 16-символьный Title ID.")
            return
        }
        guard let engine = EngineRegistry.shared.engine(id: "nxnative"), engine.available else {
            errorMessage = L.t("nxnative engine not found. Install it in Settings → Engines.", "Движок nxnative не найден. Установите его в Настройках → Движки.")
            return
        }

        guard let configuredRoot = EngineUpdateChecker.buildRoot(for: engine) else {
            errorMessage = L.t("Update the local engine checkout and its patches before building.",
                               "Перед сборкой обновите локальный репозиторий движка и его патчи.")
            return
        }

        isRunning = true
        errorMessage = nil
        successMessage = nil
        progress = 0.08
        phase = L.t("Checking host update compatibility…", "Проверяю совместимость обновления хоста…")
        lastLog = ""

        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            let info = appURL.appendingPathComponent("Contents/Info.plist")
            func fail(_ message: String) {
                Task { @MainActor in
                    self.isRunning = false
                    self.errorMessage = message
                }
            }
            let engineLease: EngineKitStore.Lease?
            do { engineLease = try EngineKitStore.application.buildLease(for: configuredRoot) }
            catch { fail(error.localizedDescription); return }
            defer { withExtendedLifetime(engineLease) {} }
            // Hold a read lease for this decision, never across its own final swap.
            let source:EngineBuildSource
            let observedApp:InstalledExchange.Identity
            let originalInfo:Data
            do {
                let pin=try InstalledPlayLease(reading:entry.path)
                defer { withExtendedLifetime(pin) {} }
                guard pin.matches(appURL.path),EngineUpdateChecker.buildRoot(for:engine)==configuredRoot,
                      LibraryIndex.verifiedEntry(for:appURL.path,expectedBundleID:entry.bundleID,
                                                 expectedEngine:entry.engine,expectedTitleID:titleID) != nil
                else { throw LibraryError.appChanged }
                originalInfo=try Data(contentsOf:info)
                let fresh=EngineUpdateChecker.inspect(entry:entry,buildRootOverride:configuredRoot)
                try pin.verify(entry.path)
                guard try Data(contentsOf:info)==originalInfo,
                      EngineUpdateChecker.buildRoot(for:engine)==configuredRoot else { throw LibraryError.appChanged }
                switch displayed.revalidate(for:entry,now:fresh) {
                case .current:
                    Task { @MainActor in
                        self.isRunning=false
                        self.progress=1.0
                        self.successMessage=fresh?.recommendationTitle
                        onDone?()
                    }
                    return
                case .builder:
                    Task { @MainActor in
                        self.isRunning=false
                        openBuilder()
                    }
                    return
                case .refresh: throw LibraryError.appChanged
                case .fast(let selected):
                    source=selected
                    observedApp=try InstalledLibraryLease.hostIdentity(at:appURL)
                    try pin.verify(appURL.path)
                }
            } catch {
                Task { @MainActor in
                    self.isRunning=false
                    self.errorMessage=FriendlyError.describe(error)
                    onDone?()
                }
                return
            }
            guard let plist = try? EngineBuildProvenance.read(from: appURL),
                  (try? Data(contentsOf:info))==originalInfo,
                  let profileDigest = EngineBuildProvenance.profileDigest(in: plist) else {
                fail(NxNativeVerify.componentIssue(app: appURL.path, knownEngine: entry.engine) ??
                     L.t("A fast host update could not be verified for this game. Use a full rebuild.",
                         "Для этой игры нельзя подтвердить совместимость быстрой замены хоста. Пересоберите игру."))
                return
            }
            let stepLog: (String) -> Void = { line in
                let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty else { return }
                Task { @MainActor in self.lastLog = t }
            }
            guard Sh.run(["/usr/bin/codesign", "--verify", "--strict", appURL.path], onLine: stepLog) == 0 else {
                fail(L.t("The installed app failed signature verification.", "Установленная игра не прошла проверку подписи."))
                return
            }
            let tmp = fm.temporaryDirectory.resolvingSymlinksInPath()
                .appendingPathComponent("nt-fast-host-\(UUID().uuidString)", isDirectory: true)
            defer { try? fm.removeItem(at: tmp) }
            let snapshot: EngineBuildSource
            let stageLauncher = tmp.appendingPathComponent("app/Contents/MacOS/nxnative")
            do {
                try fm.createDirectory(at: tmp, withIntermediateDirectories: false)
                snapshot = try Self.stageEngine(source, in: tmp, onLine: stepLog)
                try fm.createDirectory(at: stageLauncher.deletingLastPathComponent(), withIntermediateDirectories: true)
            } catch {
                fail(error.localizedDescription)
                return
            }
            let buildRoot = snapshot.root
            let useTable = RuntimeGameProfile.usesTable(buildRoot)
            let stagedProfile = "gen/\(titleID)/" + (useTable ? RuntimeGameProfile.filename : "game_profile.h")
            guard Self.pacingGatesMatch(titleID, in: buildRoot, app: appURL) else {
                fail(L.t("A fast host update could not be verified for this game. Use a full rebuild.",
                         "Для этой игры нельзя подтвердить совместимость быстрой замены хоста. Пересоберите игру."))
                return
            }
            guard let chain = Self.matchingShaderChain(plist["DMChain"] as? String, in: buildRoot, app: appURL) else {
                fail(L.t("The installed shader bank does not match the engine. Use a full rebuild.",
                         "Установленный банк шейдеров не совпадает с движком. Пересоберите игру."))
                return
            }

            var env = ShaderSnapshotPolicy.unscoped(ProcessInfo.processInfo.environment)
            // Keep a deliberate selection local to the build. Do not silently switch SDKs.
            if (env["DEVELOPER_DIR"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               fm.fileExists(atPath: "/Applications/Xcode.app/Contents/Developer") {
                env["DEVELOPER_DIR"] = "/Applications/Xcode.app/Contents/Developer"
            }
            env.removeValue(forKey: "DM_GAMES_DIR")
            env.removeValue(forKey: "DM_GAMES_FIRST")
            env.removeValue(forKey: "MAKEFLAGS")
            env.removeValue(forKey: "MAKEFILES")

            if let issue = PythonEnv.hostUpdateIssue(in: buildRoot, env: env) { fail(issue); return }
            let hostDir = buildRoot.appendingPathComponent("dm/host").path
            let rcProfile = Sh.run(["/usr/bin/make", "-C", hostDir, "GAME=\(titleID)", stagedProfile], env: env, onLine: stepLog)
            let generatedTable: RuntimeGameProfile?
            let legacy: String?
            let profiles: [Int:String]?
            let incompatible = L.t("The host game profile differs from the installed build. Use a full rebuild.",
                                   "Профиль хоста отличается от установленной сборки. Пересоберите игру.")
            do { profiles = try BuildReceiptStore.profileIDs(root:buildRoot, titleID:titleID) }
            catch { fail(incompatible); return }
            if useTable {
                guard rcProfile == 0, let table = RuntimeGameProfile.generated(buildRoot,titleID) else {
                    fail(incompatible); return
                }
                // A legacy digest covers generated C, not the new TSV. Recompute
                // the original representation as an independent migration gate.
                if RuntimeGameProfile.isLegacy(app:appURL,plist:plist) {
                    let header = buildRoot.appendingPathComponent("dm/host/gen/\(titleID)/game_profile.h")
                    guard !fm.fileExists(atPath:header.path),
                          Sh.run(["/usr/bin/python3","-IB",buildRoot.appendingPathComponent("dm/games/game.py").path,
                                  "header",titleID,header.path],env:env,onLine:stepLog) == 0 else {
                        fail(incompatible); return
                    }
                    legacy = EngineBuildProvenance.legacyProfileDigest(at:buildRoot,titleID:titleID)
                } else { legacy = nil }
                guard table.mayReplace(app:appURL,plist:plist,legacyHash:legacy,programs:profiles) else {
                    fail(incompatible); return
                }
                generatedTable = table
            } else {
                legacy = EngineBuildProvenance.legacyProfileDigest(at:buildRoot,titleID:titleID)
                guard RuntimeGameProfile.isLegacy(app:appURL,plist:plist) else { fail(incompatible); return }
                if let issue = Self.profileIssue(exit:rcProfile,expected:profileDigest,generated:legacy) {
                    fail(issue); return
                }
                generatedTable = nil
            }

            Task { @MainActor in
                self.progress = 0.25
                self.phase = L.t("Compiling dmhost (no shader rebuild)…", "Собираю dmhost (без пересборки шейдеров)…")
            }

            let rcMake = Sh.run(["/usr/bin/make", "-C", hostDir, "-j8", "-o", stagedProfile,
                                 "GAME=\(titleID)", "gen/\(titleID)/dmhost"], env: env, onLine: stepLog)
            guard rcMake == 0 else {
                Task { @MainActor in
                    self.isRunning = false
                    self.errorMessage = L.t("dmhost build failed (exit \(rcMake)).", "Ошибка сборки dmhost (код \(rcMake)).")
                }
                return
            }

            let builtHost = buildRoot.appendingPathComponent("dm/host/gen/\(titleID)/dmhost")
            guard fm.isExecutableFile(atPath: builtHost.path) else {
                Task { @MainActor in
                    self.isRunning = false
                    self.errorMessage = L.t("Built dmhost binary not found.", "Собранный бинарник dmhost не найден.")
                }
                return
            }

            Task { @MainActor in
                self.progress = 0.62
                self.phase = L.t("Building launcher…", "Собираю лаунчер…")
            }

            let pyLauncher = """
import sys, subprocess
from pathlib import Path
sys.path.insert(0, sys.argv[1])
import pack_app
def xcrun(*args):
    return subprocess.check_output(["/usr/bin/xcrun", *args], text=True).strip()
sdk = xcrun("--sdk", "macosx", "--show-sdk-path")
pack_app.build_launcher(Path(sys.argv[2]), sys.argv[3], xcrun("--find", "clang"), xcrun("--find", "swiftc"), sdk)
"""
            let minOS = plist["LSMinimumSystemVersion"] as? String ?? "26.6"
            let rcLaunch = Sh.run(["/usr/bin/python3", "-c", pyLauncher, buildRoot.appendingPathComponent("dm/mac").path,
                                   stageLauncher.path, minOS], env: env, onLine: stepLog)
            guard rcLaunch == 0, fm.isExecutableFile(atPath: stageLauncher.path) else {
                fail(L.t("Could not build the launcher (exit \(rcLaunch)).", "Не удалось собрать лаунчер (код \(rcLaunch))."))
                return
            }

            Task { @MainActor in
                self.progress = 0.80
                self.phase = L.t("Installing host files & signing…", "Обновляю файлы хоста и подписываю…")
            }

            do {
                try Self.installVerifiedClone(at: appURL, expected: observedApp, canReplace: {
                    (try? Data(contentsOf: info)) == originalInfo && DispatchQueue.main.sync { !Self.isRunning(appURL) }
                }) { candidate in
                    guard Self.pacingGatesMatch(titleID, in: buildRoot, app: candidate) else {
                        throw BuildError.message(L.t("A fast host update could not be verified for this game. Use a full rebuild.",
                                                     "Для этой игры нельзя подтвердить совместимость быстрой замены хоста. Пересоберите игру."))
                    }
                    guard ShaderTableProof.reusable(candidate, plist: plist) else {
                        throw BuildError.message(L.t("The installed NVN shader tables could not be verified. Use a full rebuild.",
                                                     "Не удалось проверить таблицы шейдеров NVN. Пересоберите игру."))
                    }
                    guard ShaderBank.valid(in: candidate, chain: chain) else {
                        throw BuildError.message(L.t("The installed shader bank does not match the engine. Use a full rebuild.",
                                                     "Установленный банк шейдеров не совпадает с движком. Пересоберите игру."))
                    }
                    // Validate prior evidence while the original signed host is still present.
                    guard try BuildReceiptStore.profileIDs(root:buildRoot,titleID:titleID) == profiles,
                          try Data(contentsOf: candidate.appendingPathComponent("Contents/Info.plist")) == originalInfo,
                          RuntimeGameProfile.usesTable(buildRoot) == useTable else { throw BuildError.message(incompatible) }
                    if let table = generatedTable {
                        guard RuntimeGameProfile.generated(buildRoot,titleID)?.bytes == table.bytes,
                              legacy == nil || legacy == EngineBuildProvenance.legacyProfileDigest(at:buildRoot,titleID:titleID),
                              table.mayReplace(app:candidate,plist:plist,legacyHash:legacy,programs:profiles)
                        else { throw BuildError.message(incompatible) }
                    } else {
                        guard RuntimeGameProfile.isLegacy(app:candidate,plist:plist),
                              EngineBuildProvenance.legacyProfileDigest(at:buildRoot,titleID:titleID) == profileDigest
                        else { throw BuildError.message(incompatible) }
                    }
                    let context=BuildReceiptEngineContext(
                        upstreamSHA:snapshot.revision,
                        engineKitID:EngineKitStore.kitID(for:source.repo.deletingLastPathComponent(),base:EngineLocator.baseRoot),
                        patchRecipe:snapshot.patchRecipe,hostProfileSHA256:generatedTable?.digest ?? profileDigest,
                        engineRoot:buildRoot,programIDsByIndex:profiles)
                    let previous=try BuildReceiptStore.previous(in:candidate,ids:context.programIDsByIndex)
                    let dstHost = candidate.appendingPathComponent("Contents/MacOS/dmhost")
                    let dstLauncher = candidate.appendingPathComponent("Contents/MacOS/nxnative")
                    for (src, dst) in [(builtHost, dstHost), (stageLauncher, dstLauncher)] {
                        let directory = dst.deletingLastPathComponent()
                        guard directory.resolvingSymlinksInPath().path == directory.path else {
                            throw CocoaError(.fileWriteInvalidFileName)
                        }
                        if fm.fileExists(atPath: dst.path) { try fm.removeItem(at: dst) }
                        try fm.copyItem(at: src, to: dst)
                    }
                    try EngineBuildProvenance.record(snapshot, in: candidate, fullBuild:false, hostTable:generatedTable)
                    AppleDoubleCleaner.strip(in: candidate)
                    let codesign = "/usr/bin/codesign"
                    func runStep(_ step:[String]) throws {
                        let code = Sh.run(step, onLine: stepLog)
                        guard code == 0 else {
                            let name = URL(fileURLWithPath: step[0]).lastPathComponent
                            throw NSError(domain: "NativeTactics.FastHostUpdate", code: Int(code), userInfo: [NSLocalizedDescriptionKey: L.t(
                                "The staged update failed verification in \(name) (exit \(code)).",
                                "Тестовая копия обновления не прошла проверку \(name) (код \(code)).")])
                        }
                    }
                    for step in [
                        [codesign, "--force", "--sign", "-", dstHost.path],
                        [codesign, "--force", "--sign", "-", dstLauncher.path],
                    ] { try runStep(step) }
                    // The launcher is the main executable. The outer seal changes its hash.
                    // Only persist the secondary host's digest, after the inner signatures.
                    try BuildReceiptStore.updateForFastHost(app:candidate,hostEngine:context,prior:previous)
                    for step in [
                        [codesign, "--force", "--sign", "-", candidate.path],
                        [codesign, "--verify", "--deep", "--strict", candidate.path],
                        [dstLauncher.path, "--check"],
                        [dstHost.path, "--check-tables"],
                    ] { try runStep(step) }
                }
            } catch {
                Task { @MainActor in
                    self.isRunning = false
                    self.errorMessage = error.localizedDescription
                }
                return
            }

            let lsreg = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
            if fm.isExecutableFile(atPath: lsreg) {
                _ = Sh.run([lsreg, "-f", appURL.path], onLine: { _ in })
            }

            Task { @MainActor in
                self.isRunning = false
                self.progress = 1.0
                let chainNote = " (shaders \(chain) kept)"
                self.phase = L.t("Done!", "Готово!")
                self.successMessage = L.t("Host updated, signed and verified\(chainNote).",
                                          "Хост обновлён, подписан и проверен\(chainNote).")
                onDone?()
            }
        }
    }

}
