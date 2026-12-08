import SwiftUI
import AppKit

/// Offscreen screenshots of the GUI (same views; no screen-recording permission needed):
///   SwitchToMac --snapshots DIR --flow first --keys K --firmware F   (run with SWITCHTOMAC_SUPPORT=<empty temp folder>)
///       first run: notice → keys → firmware → library, plus "stored copy changed" → back to setup
///   SwitchToMac --snapshots DIR --flow second [--base B --update U --dlc D... --out O --log build.log]
///       later launch with the stored keys/firmware: library with the status chip, settings pane
enum Snapshots {
    static func shot(_ view: some View, _ path: String, size: NSSize = NSSize(width: 1000, height: 660)) {
        let v = NSHostingView(rootView: view.frame(width: size.width, height: size.height).background(Color(nsColor: .windowBackgroundColor)))
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: ProcessInfo.processInfo.environment["SWITCHTOMAC_DARK"] == "1" ? .darkAqua : .aqua); v.appearance = w.appearance
        w.contentView = v; w.layoutIfNeeded(); v.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        print(path)
    }

    static func run(dir: String, args: [String]) -> Int32 {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        func val(_ k: String) -> String? { args.firstIndex(of: k).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        if val("--flow") == "remote" {
            let remote = RemoteModel(); remote.connected = true; remote.status = L.t("Connected to synthetic host · P2 only", "Подключено к синтетическому хосту · только P2"); remote.stats = "RTT 2.4 ms · 30.0 FPS · 8000 kbps"
            if let path = val("--frame") { remote.preview = NSImage(contentsOfFile: path) }
            shot(RemoteJoinView(model: remote), "\(dir)/remote-join.png", size: NSSize(width: 1040, height: 740)); return 0
        }
        let m = WizardModel()
        func waitSetup(_ model: WizardModel = m) {
            var done = false
            model.revalidate { done = true }
            let deadline = Date().addingTimeInterval(10)
            while !done && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        }
        if val("--flow") == "build-error" {
            guard ProcessInfo.processInfo.environment["SWITCHTOMAC_SUPPORT"] != nil else { return 64 }
            LocaleState.shared.setLanguage(val("--language") ?? "en")
            m.accepted = true; waitSetup(); m.setupDone = true; m.showingBuild = true
            m.log = (1...5000).map { "[\($0)] Preparing the synthetic build inputs" }
            m.log[m.log.count - 1] = "[error] Synthetic compiler failure"
            let log = URL(fileURLWithPath: dir).appendingPathComponent("build.log")
            do { try m.log.joined(separator: "\n").write(to: log, atomically: true, encoding: .utf8) }
            catch { print(error); return 1 }
            m.logURL = log
            m.progress = 0.6
            m.result = 1
            m.buildHint = "Synthetic compiler failure. The detailed output can be opened or saved."
            let size = NSSize(width: 800, height: 440)
            let content = ContentView(m: m).environmentObject(LocaleState.shared)
            shot(content, "\(dir)/build-error-collapsed.png", size: size)
            m.showBuildLog = true
            shot(content, "\(dir)/build-error-expanded.png", size: size)
            m.building = true; m.result = nil; m.buildHint = nil
            shot(content, "\(dir)/build-running-expanded.png", size: size)
            return 0
        }
        if val("--flow") == "settings-ui" {
            LocaleState.shared.setLanguage("ru")
            waitSetup()
            m.settingsTab = .setup
            shot(SettingsView(wizard: m, isSheet: true).environmentObject(LocaleState.shared),
                 "\(dir)/settings-sheet-cloud-normal.png", size: NSSize(width: 740, height: 580))
            m.settingsTab = .general
            shot(SettingsView(wizard: m, isSheet: true).environmentObject(LocaleState.shared),
                 "\(dir)/settings-sheet-general-compact.png", size: NSSize(width: 540, height: 420))
            return 0
        }
        if val("--flow") == "settings-cloud" {
            guard ProcessInfo.processInfo.environment["SWITCHTOMAC_SUPPORT"] != nil,
                  ProcessInfo.processInfo.environment["SWITCHTOMAC_CLOUD_DIR"] != nil else { return 64 }
            waitSetup()
            var status = CloudSync.status(); status.enabled = CloudSync.available; status.lastSync = CloudSync.now()
            status.result = L.t("Sync complete", "Синхронизация завершена"); status.conflicts = 2; CloudSync.saveStatus(status)
            shot(SetupSettingsView(m: m), "\(dir)/settings-cloud.png", size: NSSize(width: 740, height: 630))
            setenv("SWITCHTOMAC_CLOUD_DIR", Paths.support.appendingPathComponent("missing-cloud").path, 1)
            CloudSync.enable(false)
            shot(SetupSettingsView(m: m), "\(dir)/settings-cloud-missing.png", size: NSSize(width: 740, height: 650))
            return 0
        }
        if val("--flow") == "achievements" {
            guard ProcessInfo.processInfo.environment["SWITCHTOMAC_SUPPORT"] != nil else { return 64 }
            shot(AchievementList(title: val("--title") ?? Achievements.defaultTitle), "\(dir)/achievements-list.png", size: NSSize(width: 660, height: 580))
            return 0
        }
        if val("--flow") == "library" {
            guard ProcessInfo.processInfo.environment["SWITCHTOMAC_SUPPORT"] != nil else { print("--flow library needs SWITCHTOMAC_SUPPORT=<temp folder>"); return 64 }
            // Wait for the initial Setup snapshot before forcing the library shelf (avoids first-run notice).
            waitSetup()
            m.setupDone = true; m.showingBuild = false; m.step = .game
            var scanned = false
            m.library.scan { scanned = true }
            let deadline = Date().addingTimeInterval(15)
            while !scanned && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            guard scanned else { print("library scan timed out"); return 1 }
            shot(ContentView(m: m), "\(dir)/library-1-shelf.png", size: NSSize(width: 1100, height: 700))
            let entries = m.library.entries
            m.library.entries = []
            shot(ContentView(m: m), "\(dir)/library-2-empty.png", size: NSSize(width: 1100, height: 700))
            m.library.entries = entries + [LibraryEntry(path: Paths.support.appendingPathComponent("Moved Game.app").path,
                title: L.t("Moved game", "Перемещённая игра"), bundleID: "local.switchtomac.game.moved")]
            let missingBuilt = LibraryStore.buildCardCache(for: m.library.entries)
            m.library.cardCache = missingBuilt.cache
            m.library.icons = missingBuilt.icons
            shot(ContentView(m: m), "\(dir)/library-3-missing.png", size: NSSize(width: 1100, height: 700))
            return 0
        }
        if val("--flow") == "first" {
            guard ProcessInfo.processInfo.environment["SWITCHTOMAC_SUPPORT"] != nil else { print("--flow first needs SWITCHTOMAC_SUPPORT=<temp folder>"); return 64 }
            m.accepted = false; waitSetup()
            shot(ContentView(m: m), "\(dir)/first-1-notice.png")
            m.accepted = true; waitSetup(); m.step = .keys
            shot(ContentView(m: m), "\(dir)/first-2-keys.png")
            // Notice and key selection can be verified without supplying any private setup files.
            if val("--keys") == nil { return 0 }
            if let k = val("--keys") { do { let r = try Setup.installKeys(k); m.keys = r; m.keysPath = r.path } catch { print("keys: \(error)") } }
            shot(ContentView(m: m), "\(dir)/first-3-keys-ok.png")
            m.step = .firmware
            shot(ContentView(m: m), "\(dir)/first-4-firmware.png")
            if let f = val("--firmware") { do { m.firmware = try Setup.installFirmware(f); m.firmwarePath = Setup.firmwareDir.path } catch { print("firmware: \(error)") } }
            shot(ContentView(m: m), "\(dir)/first-5-firmware-ok.png")
            m.finishSetup()
            let shelfDeadline = Date().addingTimeInterval(10)
            while !m.setupDone && Date() < shelfDeadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            shot(ContentView(m: m), "\(dir)/first-6-library.png")
            // the stored copy disappears (e.g. support folder cleaned): next launch routes back to setup with a message
            try? FileManager.default.removeItem(atPath: Setup.keysPath)
            let again = WizardModel(); again.accepted = true; waitSetup(again)
            shot(ContentView(m: again), "\(dir)/first-7-keys-missing.png")
            return 0
        }
        if val("--flow") == "metal" {   // the Metal toolchain notice in its states (injected; nothing is installed)
            m.accepted = true; waitSetup(); m.setupDone = false; m.step = .metal; m.setupMessage = nil
            let x = "/Applications/Xcode.app/Contents/Developer"
            let wait = Date().addingTimeInterval(8)   // let the launch-time detection land before injecting states
            while m.metal == nil && Date() < wait { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
            m.metal = MetalToolchain(); m.metalSkipped = false
            shot(ContentView(m: m), "\(dir)/metal-1-no-xcode.png")
            m.metal = MetalToolchain(developerDir: nil, xcodeDir: x, xcodeVersion: "27.1", compiler: nil)
            shot(ContentView(m: m), "\(dir)/metal-2-no-toolchain.png")
            m.metalInstalling = true; m.metalProgress = 0.42; m.metalLog = ["Downloading Metal Toolchain: 42%"]
            shot(ContentView(m: m), "\(dir)/metal-3-installing.png")
            m.metalInstalling = false; m.metalProgress = 1; m.metalLog = []
            m.metal = MetalToolchain.detect(refresh: true)
            shot(ContentView(m: m), "\(dir)/metal-4-ready.png")
            m.metalProgress = nil
            m.metal = MetalToolchain(developerDir: nil, xcodeDir: x, xcodeVersion: "27.1", compiler: nil); m.metalSkipped = true
            shot(ContentView(m: m), "\(dir)/metal-5-continued-without.png")
            waitSetup()
            if let b = val("--base"), let k = m.storedKeys {
                let g = Inspector.game(b, keys: k); m.base = g; m.compat = EngineRegistry.shared.compat(applicationID: g.applicationID); m.appName = g.name
                m.updateInputCacheForSnapshot(path: b); m.rebuildCachedRequest()
            }
            m.metalSkipped = false
            m.showingBuild = true
            shot(ContentView(m: m), "\(dir)/metal-6-before-build.png", size: NSSize(width: 1100, height: 700))
            m.metalSkipped = true
            shot(SetupSettingsView(m: m), "\(dir)/metal-7-settings-row.png", size: NSSize(width: 640, height: 470))
            return 0
        }
        m.accepted = true; waitSetup()
        let dlc = args.indices.filter { args[$0] == "--dlc" && $0 + 1 < args.count }.map { args[$0 + 1] }
        if let b = val("--base"), let k = m.storedKeys {
            let g = Inspector.game(b, keys: k); m.base = g; m.compat = EngineRegistry.shared.compat(applicationID: g.applicationID); m.appName = g.name
            m.updateInputCacheForSnapshot(path: b)
        }
        if let u = val("--update"), let k = m.storedKeys { m.update = Inspector.game(u, keys: k) }
        if let k = m.storedKeys { m.dlc = dlc.map { Inspector.game($0, keys: k) } }
        if let o = val("--out") { m.outDir = o }
        if let l = val("--log"), let t = try? String(contentsOfFile: l, encoding: .utf8) {
            m.log = Array(t.split(separator: "\n").suffix(22).map(String.init)); m.progress = 1; m.result = 0; m.logRevision = 1
        }
        m.rebuildCachedRequest()
        m.showingBuild = true
        shot(ContentView(m: m), "\(dir)/second-1-library.png", size: NSSize(width: 1100, height: 700))
        shot(SetupSettingsView(m: m), "\(dir)/second-2-settings.png", size: NSSize(width: 640, height: 330))
        return 0
    }
}
