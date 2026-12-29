import Foundation

/// Headless mode sharing the GUI's code path:
///   SwitchToMac --cli --keys prod.keys [--title-keys title.keys] [--firmware DIR] --base game.nsp [--update u.nsp]
///               [--dlc d.nsp ...] --out DIR [--name "App Name"] [--work DIR] [--engine-path DIR] [--inspect-only]
///               [--bundle-id ID] [--data-dir DIR]  (test builds: separate bundle id / saves folder)
///   SwitchToMac --cli --game-folder DIR --out DIR [...]   (base + newest update + DLC found in DIR and its subfolders)
///   SwitchToMac --cli --setup-keys prod.keys [--title-keys title.keys] [--setup-firmware DIR] | --setup-status | --reset-setup
///               (once; later builds need neither --keys nor --firmware)
///   SwitchToMac --cli --record-corpus DATA_DIR --title TITLEID   (merge a played run's shaders into the title's corpus)
enum CLI {
    static func say(_ s: String) { print(s); fflush(stdout) }
    static func run(_ argv: [String]) -> Int32 {
        if InstalledRebuild.isRequested(argv) { return InstalledRebuild.run(argv) }
        if argv == ["--cli", "--install-build-modules"] {
            do {
                try BuildPython.install()
                say("Build Python and NSZ/XCZ modules verified.")
                return 0
            } catch {
                say("ERROR: \(error)")
                return 1
            }
        }
        if argv.contains(where: { $0.hasPrefix("--remote-") }) { return RemoteCLI.run(argv) }
        if argv.contains(where: { $0.hasPrefix("--cloud-") }) { return CloudSync.cli(argv) }
        if argv.contains("--secure-migrate") { SecureStore.launch(); say("[stm-secure] migration completed; " + Setup.status); return Setup.keysProblem() == nil ? 0 : 1 }
        if argv.contains("--secure-status") { say("[stm-secure] " + Setup.status); return Setup.keysProblem() == nil ? 0 : 1 }
        if argv.contains(where: { $0.hasPrefix("--achievements-") }) { return Achievements.cli(argv) }
        if argv.contains(where: { $0.hasPrefix("--library-") }) { return library(argv) }
        var o: [String: String] = [:]; var dlc: [String] = []; var flags = Set<String>()
        var i = 0
        while i < argv.count {
            let a = argv[i]
            if ["--cli", "--inspect-only", "--no-save-engine-path", "--list-engines", "--detect-keys", "--setup-status", "--reset-setup", "--self-test", "--diagnostic-report"].contains(a) { flags.insert(a); i += 1; continue }
            guard a.hasPrefix("--"), i + 1 < argv.count else { say("unknown argument \(a)"); return 64 }
            if a == "--dlc" { dlc.append(argv[i + 1]) } else { o[String(a.dropFirst(2))] = argv[i + 1] }
            i += 2
        }
        // Literal `--aoc-dir` is an alias for NUP external DLC (same validation as `--dlc` directory).
        if let aoc = o["aoc-dir"] {
            if !dlc.isEmpty {
                say("ERROR: pass either --dlc or --aoc-dir, not both"); return 64
            }
            dlc = [aoc]
        }
        let reg = EngineRegistry.shared
        // User-explicit `--engine` (before `--game-folder` may auto-fill nxnative for Switch 2).
        let pendingEnginePath = o["engine-path"]
        let preferredEngineEarly = o["engine"]
        // R53: verify `--engine-path` checkout BEFORE GameFolder.scan / keys / Switch 1 inspect (Prefs stay untouched).
        if let ep = pendingEnginePath {
            if let id = preferredEngineEarly {
                guard let e = reg.engine(id: id), e.available(at: ep) else {
                    say(L.t("ERROR: engine '\(id)' is unknown or unavailable at \(ep)",
                            "ОШИБКА: движок '\(id)' неизвестен или недоступен в \(ep)"))
                    return 67
                }
                say("[engine-path] checked \(id) → \(ep)")
            } else if !reg.engines.contains(where: { $0.available(at: ep) }) {
                say(L.t("ERROR: no engine available at \(ep)",
                        "ОШИБКА: нет доступного движка в \(ep)"))
                return 67
            } else {
                say("[engine-path] checked → \(ep)")
            }
        }
        // R51/R53: never persist `--engine-path` until the checkout is verified for the chosen engine after compat.
        if flags.contains("--list-engines") {
            for e in reg.engines { say("\(e.id)\t\(e.available ? "OK" : "missing")\t\(e.path)\t\(e.titles.count) profiles") }
            return 0
        }
        if flags.contains("--detect-keys") { for k in Keys.autodetect() { say(k) }; return 0 }
        if let from = o["record-corpus"] {   // SwitchToMac --cli --record-corpus DATA_DIR --title TITLEID
            guard let t = o["title"] else { say("--record-corpus needs --title TITLEID"); return 64 }
            do { let r = try Corpus.record(from: from, titleID: t); say("corpus \(t): +\(r.added) shaders, \(r.total) total → \(Corpus.dir(t).path)"); return 0 }
            catch { say("ERROR: \(error)"); return 1 }
        }
        if flags.contains("--self-test") { return SelfTest.run() }
        if flags.contains("--diagnostic-report") {
            do {
                let dst = o["out"].map { URL(fileURLWithPath: $0) }
                let res = try DiagnosticReport.collect(to: dst)
                say("diagnostic-report: OK \(res.zipURL.path) (\(res.sizeBytes) bytes, crashes=\(res.crashLogCount), receipt=\(res.hasBuildReceipt))")
                return 0
            } catch {
                say("diagnostic-report: ERROR \(error.localizedDescription)")
                return 1
            }
        }
        if flags.contains("--reset-setup") { Setup.reset(); say(L.t("stored keys and firmware copies removed (your source files untouched)", "сохранённые копии ключей и прошивки удалены (исходные файлы не тронуты)")); return 0 }
        // one-time setup: SwitchToMac --cli --setup-keys prod.keys [--title-keys t.keys] / --setup-firmware DIR
        if o["setup-keys"] != nil || o["setup-firmware"] != nil || flags.contains("--setup-status") {
            if let k = o["setup-keys"] {
                do { let r = try Setup.installKeys(k, titleKeys: o["title-keys"], sample: o["setup-firmware"], enginePathOverride: pendingEnginePath); say("keys: OK — \(r.summary) → \(Setup.keysPath)") }
                catch { say("keys: ERROR — \(error.localizedDescription)"); return 65 }
            }
            if let f = o["setup-firmware"] {
                guard Setup.keysProblem() == nil else { say("firmware: ERROR — " + (Setup.keysProblem() ?? "")); return 65 }
                do { let fi = try Setup.installFirmware(f, enginePathOverride: pendingEnginePath); say("firmware: OK — \(fi.version ?? "?"), \(fi.fontNCAs) font NCA → \(Setup.firmwareDir.path)") }
                catch { say("firmware: ERROR — \(error.localizedDescription)"); return 65 }
            }
            say(Setup.status + "  [" + Setup.settingsURL.path + "]")
            return Setup.keysProblem() == nil && Setup.firmwareProblem() == nil ? 0 : 1
        }
        if let folder = o["game-folder"] {   // the GUI's "choose the game folder": base + newest update + this game's DLC
            if NxNativeInput.keysOptional(folder) {
                if o["base"] == nil { o["base"] = folder }
                if o["engine"] == nil { o["engine"] = "nxnative" }
                say("[folder] Switch 2 \(NxNativeInput.kind(folder).rawValue): \(folder) (keys optional)")
            } else {
                guard let k = o["keys"] ?? (Setup.keysProblem() == nil ? Setup.keysPath : nil) else {
                    say("--game-folder: " + L.t("set up keys first (--setup-keys prod.keys)", "сначала настройте ключи (--setup-keys prod.keys)")); return 65
                }
                let s = GameFolder.scan(folder, keys: k, enginePathOverride: pendingEnginePath)
                guard let b = s.base else { say(L.t("ERROR: no base game in \(folder)", "ОШИБКА: в \(folder) нет базовой игры")); return 66 }
                say("[folder] \(folder): base \((b.path as NSString).lastPathComponent)" + (s.update.map { ", update \(($0.path as NSString).lastPathComponent)" } ?? "") + ", \(s.dlc.count) DLC")
                if o["base"] == nil { o["base"] = b.path }
                if o["update"] == nil, let u = s.update { o["update"] = u.path }
                if dlc.isEmpty { dlc = s.dlc.map(\.path) }
            }
        }
        guard let base = o["base"] else {
            say("usage: NativeTactics --cli (--base game.nsp|.nup | --game-folder DIR) [--update u.nsp] [--dlc d.nsp]... --out DIR [--keys prod.keys] [--engine nxnative|macnativegames] [--firmware DIR]\n" +
                "       (keys/firmware once: NativeTactics --cli --setup-keys prod.keys --setup-firmware DIR; Switch 2 .nup/dump: keys optional with --engine nxnative)"); return 64
        }
        dlc = PackageIdentity.unique(dlc)
        let inputKind = NxNativeInput.kind(base)
        if let message = NxNativeInput.engineProblem(inputKind, preferred: o["engine"]) {
            say(message)
            return 67
        }
        let keysOptionalInput = inputKind != .switch1
        // 1. keys: required for Switch 1 packages; optional for Switch 2 .nup / dump
        let keysCopy: String
        if keysOptionalInput {
            if let keys = o["keys"] {
                do { let r = try Setup.installKeys(keys, titleKeys: o["title-keys"], sample: o["firmware"], enginePathOverride: pendingEnginePath); keysCopy = r.path; say("[1/4] " + L.t("keys", "ключи") + ": OK — \(r.summary) (optional for this input)") }
                catch { say("[1/4] " + L.t("keys", "ключи") + ": ERROR — \(error.localizedDescription)"); return 65 }
            } else if Setup.keysProblem() == nil {
                keysCopy = Setup.keysPath
                say("[1/4] " + L.t("keys: stored copy (optional)", "ключи: сохранённая копия (необяз.)"))
            } else {
                keysCopy = ""
                say("[1/4] " + L.t("keys: skipped (Switch 2 NUP/dump)", "ключи: пропущены (Switch 2 NUP/dump)"))
            }
        } else if let keys = o["keys"] {
            do { let r = try Setup.installKeys(keys, titleKeys: o["title-keys"], sample: o["firmware"] ?? base, enginePathOverride: pendingEnginePath); keysCopy = r.path; say("[1/4] " + L.t("keys", "ключи") + ": OK — \(r.summary)") }
            catch { say("[1/4] " + L.t("keys", "ключи") + ": ERROR — \(error.localizedDescription)"); return 65 }
        } else {
            if let p = Setup.keysProblem() { say("[1/4] ERROR: \(p) " + L.t("Run: NativeTactics --cli --setup-keys prod.keys", "Выполните: NativeTactics --cli --setup-keys prod.keys")); return 65 }
            keysCopy = Setup.keysPath
            say("[1/4] " + L.t("keys: stored copy", "ключи: сохранённая копия"))
        }
        let titleKeys: String? = FileManager.default.fileExists(atPath: Setup.titleKeysPath) ? Setup.titleKeysPath : nil
        // 2. firmware: --firmware DIR (used as is) or the stored copy
        var firmware = o["firmware"]
        if !keysCopy.isEmpty, let fw = firmware {
            let f = Inspector.firmware(fw, keys: keysCopy, enginePathOverride: pendingEnginePath)
            say("[2/4] " + L.t("firmware", "прошивка") + ": \(f.version ?? "?") (\(f.ncaCount) NCA, \(f.fontNCAs) font NCA)\(f.error.map { " — \($0)" } ?? "")")
        } else if Setup.firmwareProblem() == nil {
            firmware = Setup.firmwareDir.path
            say("[2/4] " + L.t("firmware: stored copy", "прошивка: сохранённая копия") + " \(Setup.load().firmwareVersion ?? "?")")
        } else { say("[2/4] " + L.t("firmware: not set up (", "прошивка: не указана (") + (Setup.firmwareProblem() ?? "") + ")") }
        let preferredEngine = o["engine"]
        // 3. game
        let g: GameInfo
        if keysOptionalInput {
            g = NxNativeInput.probe(base, titleID: o["title-id"] ?? o["title"])
            if let warning = g.inputWarning { say("[3/4] " + warning) }
            if let e = g.error {
                say("[3/4] ERROR: \(e)")
                // inspect-only must not return 0 on garbage / unverified NUP
                return 66
            }
        } else {
            g = Inspector.game(base, keys: keysCopy, enginePathOverride: pendingEnginePath)
            if let e = g.error { say("[3/4] ERROR: \(e)"); return 66 }
        }
        say("[3/4] " + L.t("game", "игра") + ": \(g.displayName) — \(g.titleID) (\(g.roleLabel)) v\(g.displayVersion) \(g.publisher)\(g.icon.map { " icon=\($0)" } ?? "")")
        guard g.role == "base" else { say(L.t("ERROR: the base game file is \(g.roleLabel)", "ОШИБКА: в поле базовой игры — \(g.roleLabel)")); return 66 }
        var upd: GameInfo?
        if let u = o["update"] {
            let ui = keysOptionalInput || NxNativeInput.keysOptional(u)
                ? NxNativeInput.probe(u)
                : Inspector.game(u, keys: keysCopy, enginePathOverride: pendingEnginePath)
            upd = ui
            say("      update: \(ui.titleID) \(ui.displayVersion) (v\(ui.versionNumber.map(String.init) ?? "?"))\(ui.error.map { " — \($0)" } ?? "")")
            if let e = ui.error { say(L.t("ERROR: update inspection failed: \(e)", "ОШИБКА: инспекция обновления: \(e)")); return 66 }
            if !keysOptionalInput, ui.role != "update" || ui.applicationID != g.applicationID {
                say(L.t("ERROR: update does not belong to this game", "ОШИБКА: обновление не от этой игры")); return 66
            }
        }
        for d in dlc {
            // NUP `--aoc-dir` / external DLC folder: directory of numbered .img — skip NSP role checks.
            var isDir: ObjCBool = false
            let dirOK = FileManager.default.fileExists(atPath: d, isDirectory: &isDir) && isDir.boolValue
            if keysOptionalInput, dirOK {
                say("      aoc-dir: \(d)")
                continue
            }
            let di = keysOptionalInput || NxNativeInput.keysOptional(d)
                ? NxNativeInput.probe(d)
                : Inspector.game(d, keys: keysCopy, enginePathOverride: pendingEnginePath)
            say("      dlc: \(di.titleID)\(di.error.map { " — \($0)" } ?? "")")
            if let e = di.error { say(L.t("ERROR: DLC inspection failed: \(e)", "ОШИБКА: инспекция DLC: \(e)")); return 66 }
            if !keysOptionalInput, di.role != "dlc" || di.applicationID != g.applicationID {
                say(L.t("ERROR: \(d) is not DLC of this game", "ОШИБКА: \(d) — не DLC этой игры")); return 66
            }
        }
        let enginePref = preferredEngine ?? (keysOptionalInput ? "nxnative" : nil)
        let compat = reg.compat(applicationID: g.applicationID, preferredEngine: enginePref, enginePathOverride: pendingEnginePath)
        say("      " + L.t("compatibility", "совместимость") + ": \(compat.label)\(compat.engine.map { " [\($0.id)]" } ?? "")")
        if let pref = enginePref, compat.engine?.id != pref {
            say(L.t("ERROR: engine '\(pref)' is unknown or unavailable", "ОШИБКА: движок '\(pref)' неизвестен или недоступен"))
            return 67
        }
        if case .missingRoute = compat { return 67 }
        let engineID = compat.engine?.id
        if let ep = pendingEnginePath, compat.engine?.available(at: ep) != true {
            say(L.t("ERROR: --engine-path not saved (no compatible engine at checkout)",
                    "ОШИБКА: --engine-path не сохранён (нет совместимого движка в checkout)"))
            return 67
        }
        if let pr = ProfileStore.shared.profile(g.applicationID) {
            say("      " + L.t("profile", "профиль") + ": \(pr.engine), \(pr.statusLabel)\(pr.status?.tested.map { " (\($0))" } ?? ""), fps \(pr.pacing?.fps_target.map(String.init) ?? "—")")
        }
        func saveEnginePath(_ id: String, _ path: String) {
            Prefs.setEnginePath(id, path)
            say("[engine-path] \(id) → \(path)")
        }
        let persistCheckout = !flags.contains("--no-save-engine-path")
        if flags.contains("--inspect-only") {
            return finishBuild(0, engineID: engineID, checkout: pendingEnginePath,
                               persist: persistCheckout, save: saveEnginePath)
        }
        guard compat.buildable else { return 67 }
        // 4. build
        guard let out = o["out"] else { say("--out is required"); return 64 }
        let mt = MetalToolchain.detect()
        say("[env] " + mt.label + (mt.developerDir.map { " (\($0))" } ?? " — " + mt.detail(for: engineID)))
        if !mt.ok {
            say(mt.hasXcode ? L.t("[env] install it: DEVELOPER_DIR=\(mt.xcodeDir!) xcodebuild -downloadComponent MetalToolchain", "[env] установка: DEVELOPER_DIR=\(mt.xcodeDir!) xcodebuild -downloadComponent MetalToolchain")
                            : L.t("[env] Xcode: \(MetalToolchain.appStore.absoluteString)", "[env] Xcode: \(MetalToolchain.appStore.absoluteString)"))
        }
        let name = o["name"] ?? (g.name.isEmpty ? g.applicationID : g.name).replacingOccurrences(of: ":", with: " ").replacingOccurrences(of: "/", with: "-")
        var req = BuildRequest(keys: keysCopy, titleKeys: titleKeys, firmware: firmware, base: base, update: upd?.path, dlc: dlc,
                               outDir: out, appName: name, work: o["work"], compat: compat,
                               titleID: g.applicationID, bundleID: o["bundle-id"], dataDir: o["data-dir"], macSign: o["mac-sign"],
                               updateVersion: upd?.versionNumber.map(String.init), checkoutOverride: pendingEnginePath,
                               originalInputs: [o["keys"], o["title-keys"], o["firmware"]].compactMap { $0 })
        #if NT_TEST_CLI
        req.verifiedResourceSource = o["nt-prior-app"]
        #endif
        say("[4/4] " + L.t("build", "сборка") + " → \(req.outApp)")
        if let c = req.shaderCorpus { say("      " + L.t("shader corpus", "записанные шейдеры") + ": \(Corpus.shaders(req.titleID)) → \(c)") }
        var last = -1
        let status = Builder().run(req) { line, p in
            if let p, Int(p * 100) != last { last = Int(p * 100); say("[progress \(last)%]") }
            say(line)
        }
        return finishBuild(status, engineID: engineID, checkout: pendingEnginePath,
                           persist: persistCheckout, save: saveEnginePath)
    }

    static func finishBuild(_ status: Int32, engineID: String?, checkout: String?,
                            persist: Bool = true, save: (String, String) -> Void) -> Int32 {
        if status == 0, persist, let engineID, let checkout { save(engineID, checkout) }
        return status
    }

    private static func library(_ argv: [String]) -> Int32 {
        let args = argv.filter { $0 != "--cli" }
        do {
            if args == ["--library-scan"] {
                let entries = try LibraryIndex.scan()
                say(L.t("Library: ", "Библиотека: ") + "\(entries.filter { !$0.hidden }.count)")
            } else if args == ["--library-list"] || (args.count == 2 && Set(args) == Set(["--library-list", "--json"])) {
                let entries = try LibraryIndex.load()
                if args.contains("--json") {
                    // Missing is a live filesystem property, not persisted state.
                    struct Item: Encodable { let entry: LibraryEntry; let missing: Bool
                        func encode(to encoder: Encoder) throws {
                            // The identity of a local shelf row is not a CLI field.
                            var published = entry
                            published.localCardID = nil
                            try published.encode(to: encoder)
                            var container = encoder.container(keyedBy: Field.self)
                            try container.encode(missing, forKey: .missing)
                        }
                        enum Field: String, CodingKey { case missing }
                    }
                    let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                    say(String(decoding: try encoder.encode(entries.map { Item(entry: $0, missing: $0.missing) }), as: UTF8.self))
                } else {
                    for e in entries { say("\(e.title)\t\(e.path)\t\(e.hidden ? "hidden" : (e.missing ? "missing" : "ready"))") }
                }
            } else if args.count == 2 && args[0] == "--library-add" {
                try LibraryIndex.add(args[1]); say(L.t("Added to library", "Добавлено в библиотеку"))
            } else if args.count == 2 && args[0] == "--library-remove" {
                try LibraryIndex.remove(args[1]); say(L.t("Hidden from library; files kept", "Скрыто из библиотеки; файлы сохранены"))
            } else if args.count == 3 && args[0] == "--library-shortcut", let target = Shortcuts.Target(rawValue: args[1]) {
                // The explicit CLI command is the user's shortcut request; GUI Dock requests have a confirmation dialog.
                say(try Shortcuts.create(target, app: args[2]).path)
            } else {
                say("usage: --cli --library-list [--json] | --library-scan | --library-add PATH | --library-remove PATH | --library-shortcut desktop|applications|dock PATH")
                return 64
            }
            return 0
        } catch { say("ERROR: " + error.localizedDescription); return 1 }
    }
}
