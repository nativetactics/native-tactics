import AppKit
import Foundation

/// Recursively strips macOS AppleDouble (`._*`) sidecars inside an `.app` bundle
/// so ad-hoc `codesign` never fails on exFAT / external volumes (e.g. `._CodeSignature`).
enum AppleDoubleCleaner {
    @discardableResult
    static func strip(in root: URL) -> Int {
        let fm = FileManager.default
        guard let rels = try? fm.subpathsOfDirectory(atPath: root.path) else {
            return 0
        }
        var removed = 0
        for rel in rels {
            let name = (rel as NSString).lastPathComponent
            if name.hasPrefix("._") {
                let target = root.appendingPathComponent(rel)
                if (try? fm.removeItem(at: target)) != nil {
                    removed += 1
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

/// Performs a fast (~15s) host-only update of an installed `nxnative` `.app` bundle:
/// rebuilds ONLY `dmhost`, `nxnative` launcher, and `launcher.json`, pinning `DMSH_CHAIN`
/// to the app's existing shader bank (`b-<chain>.img`) so zero shaders are rebuilt and zero
/// multi-GB backups are created.
@MainActor
final class FastHostUpdater: ObservableObject {
    static let shared = FastHostUpdater()

    @Published var isRunning = false
    @Published var phase = ""
    @Published var progress: Double = 0
    @Published var lastLog = ""
    @Published var errorMessage: String?
    @Published var successMessage: String?

    /// Detect the existing 12-hex shader chain ID from `b-<hex>.img` inside the installed `.app`.
    nonisolated static func detectShaderChain(in appURL: URL) -> String? {
        let fm = FileManager.default
        let dirs = [
            appURL.appendingPathComponent("Contents/PlugIns/ShaderLibraries.bundle/Contents/Resources/msl", isDirectory: true),
            appURL.appendingPathComponent("Contents/Resources/msl", isDirectory: true),
        ]
        let re = try? NSRegularExpression(pattern: #"^b-([0-9a-f]{12})\.img$"#)
        for dir in dirs {
            guard let items = try? fm.contentsOfDirectory(atPath: dir.path) else { continue }
            for name in items {
                let range = NSRange(name.startIndex..., in: name)
                if let m = re?.firstMatch(in: name, range: range),
                   let r = Range(m.range(at: 1), in: name) {
                    return String(name[r])
                }
            }
        }
        return nil
    }

    func update(entry: LibraryEntry, onDone: (() -> Void)? = nil) {
        guard !isRunning else { return }
        let appURL = URL(fileURLWithPath: entry.path, isDirectory: true)
        guard let titleID = entry.titleID?.uppercased(), titleID.count == 16 else {
            errorMessage = L.t("Missing 16-hex title ID for this app.", "У приложения не указан 16-символьный Title ID.")
            return
        }
        guard let engine = EngineRegistry.shared.engine(id: "nxnative"), engine.available else {
            errorMessage = L.t("nxnative engine not found. Install it in Settings → Engines.", "Движок nxnative не найден. Установите его в Настройках → Движки.")
            return
        }

        let configuredPath = engine.path
        let buildRoot = URL(fileURLWithPath: engine.preferredBuildPath(from: configuredPath), isDirectory: true)

        isRunning = true
        errorMessage = nil
        successMessage = nil
        progress = 0.08
        phase = L.t("Detecting existing shader chain…", "Определяю цепочку шейдеров…")
        lastLog = ""

        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            let chain = Self.detectShaderChain(in: appURL)
            let gameProfileDir = buildRoot.appendingPathComponent("dm/games/\(titleID)", isDirectory: true)
            guard fm.fileExists(atPath: gameProfileDir.path) else {
                Task { @MainActor in
                    self.isRunning = false
                    self.errorMessage = L.t(
                        "No profile dm/games/\(titleID) in local engine — use a full rebuild for custom/provisional profiles.",
                        "В локальном движке нет профиля dm/games/\(titleID) — для таких игр нужна обычная сборка."
                    )
                }
                return
            }

            let chainHeader = buildRoot.appendingPathComponent("dm/gfx/nvn/dmsh_chain.h")
            let origChainContent = try? String(contentsOf: chainHeader, encoding: .utf8)
            var patchedChain = false
            defer {
                if patchedChain, let orig = origChainContent {
                    try? orig.write(to: chainHeader, atomically: true, encoding: .utf8)
                }
            }

            if let chain, let orig = origChainContent {
                let re = try? NSRegularExpression(pattern: #"#define\s+DMSH_CHAIN\s+"[0-9a-f]{12}""#)
                let range = NSRange(orig.startIndex..., in: orig)
                if let re, re.firstMatch(in: orig, range: range) != nil {
                    let replaced = re.stringByReplacingMatches(in: orig, range: range, withTemplate: "#define DMSH_CHAIN \"\(chain)\"")
                    if replaced != orig {
                        try? replaced.write(to: chainHeader, atomically: true, encoding: .utf8)
                        patchedChain = true
                    }
                }
            }

            var env = ProcessInfo.processInfo.environment
            if fm.fileExists(atPath: "/Applications/Xcode.app/Contents/Developer") {
                env["DEVELOPER_DIR"] = "/Applications/Xcode.app/Contents/Developer"
            }
            env["SETTINGS_PLATFORM"] = "mac"

            let stepLog: (String) -> Void = { line in
                let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty else { return }
                Task { @MainActor in self.lastLog = t }
            }

            Task { @MainActor in
                self.progress = 0.25
                self.phase = L.t("Compiling dmhost (no shader rebuild)…", "Собираю dmhost (без пересборки шейдеров)…")
            }

            let hostDir = buildRoot.appendingPathComponent("dm/host").path
            let rcMake = Sh.run(["/usr/bin/make", "-C", hostDir, "-j8", "GAME=\(titleID)"], env: env, onLine: stepLog)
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

            // Build nxnative launcher + launcher.json in a tiny temp staging dir
            let tmp = fm.temporaryDirectory.appendingPathComponent("nt-fast-host-\(UUID().uuidString)", isDirectory: true)
            let stageMacOS = tmp.appendingPathComponent("app/Contents/MacOS", isDirectory: true)
            let stageLauncher = stageMacOS.appendingPathComponent("nxnative")
            let stageJson = tmp.appendingPathComponent("launcher.json")
            defer { try? fm.removeItem(at: tmp) }
            try? fm.createDirectory(at: stageMacOS, withIntermediateDirectories: true)

            Task { @MainActor in
                self.progress = 0.62
                self.phase = L.t("Building launcher & settings…", "Собираю лаунчер и настройки…")
            }

            let pyLauncher = """
import sys, subprocess
from pathlib import Path
sys.path.insert(0, \(Self.pyQuote(buildRoot.appendingPathComponent("dm/mac").path)))
import pack_app
sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
pack_app.build_launcher(Path(\(Self.pyQuote(stageLauncher.path))), "26.6", "clang", "swiftc", sdk)
"""
            let rcLaunch = Sh.run(["/usr/bin/python3", "-c", pyLauncher], env: env, onLine: stepLog)

            let dmDir = appURL.appendingPathComponent("Contents/Resources/dm")
            let nacp = appURL.appendingPathComponent("Contents/Resources/control.nacp")
            let nacpArg = fm.fileExists(atPath: nacp.path) ? nacp.path : ""
            let settingsPy = buildRoot.appendingPathComponent("dm/games/settings.py").path
            let rcSettings = Sh.run(["/usr/bin/python3", settingsPy, titleID, dmDir.path, nacpArg, stageJson.path], env: env, onLine: stepLog)

            Task { @MainActor in
                self.progress = 0.80
                self.phase = L.t("Installing host files & signing…", "Обновляю файлы хоста и подписываю…")
            }

            let dstHost = appURL.appendingPathComponent("Contents/MacOS/dmhost")
            let dstLauncher = appURL.appendingPathComponent("Contents/MacOS/nxnative")
            let dstJson = dmDir.appendingPathComponent("launcher.json")

            do {
                if fm.fileExists(atPath: dstHost.path) { try fm.removeItem(at: dstHost) }
                try fm.copyItem(at: builtHost, to: dstHost)
                if rcLaunch == 0, fm.isExecutableFile(atPath: stageLauncher.path) {
                    if fm.fileExists(atPath: dstLauncher.path) { try fm.removeItem(at: dstLauncher) }
                    try fm.copyItem(at: stageLauncher, to: dstLauncher)
                }
                if rcSettings == 0, fm.fileExists(atPath: stageJson.path) {
                    if fm.fileExists(atPath: dstJson.path) { try fm.removeItem(at: dstJson) }
                    try fm.copyItem(at: stageJson, to: dstJson)
                }
            } catch {
                Task { @MainActor in
                    self.isRunning = false
                    self.errorMessage = error.localizedDescription
                }
                return
            }

            AppleDoubleCleaner.strip(in: appURL)
            _ = Sh.run(["/usr/bin/codesign", "--force", "--sign", "-", dstHost.path], onLine: stepLog)
            if fm.fileExists(atPath: dstLauncher.path) {
                _ = Sh.run(["/usr/bin/codesign", "--force", "--sign", "-", dstLauncher.path], onLine: stepLog)
            }
            let rcSign = Sh.run(["/usr/bin/codesign", "--force", "--sign", "-", appURL.path], onLine: stepLog)
            let rcVerify = Sh.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", appURL.path], onLine: stepLog)
            let rcCheck = fm.isExecutableFile(atPath: dstLauncher.path)
                ? Sh.run([dstLauncher.path, "--check"], onLine: stepLog)
                : 0
            let rcTables = Sh.run([dstHost.path, "--check-tables"], onLine: stepLog)
            let lsreg = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
            if fm.isExecutableFile(atPath: lsreg) {
                _ = Sh.run([lsreg, "-f", appURL.path], onLine: { _ in })
            }

            Task { @MainActor in
                self.isRunning = false
                if rcSign == 0 && rcVerify == 0 && rcCheck == 0 && rcTables == 0 {
                    self.progress = 1.0
                    let chainNote = chain.map { " (shaders \($0) kept)" } ?? ""
                    self.phase = L.t("Done!", "Готово!")
                    self.successMessage = L.t(
                        "Host updated, signed and verified\(chainNote).",
                        "Хост обновлён, подписан и проверен\(chainNote)."
                    )
                    onDone?()
                } else {
                    self.errorMessage = L.t(
                        "Post-update verification failed (sign=\(rcSign) verify=\(rcVerify) check=\(rcCheck) tables=\(rcTables)).",
                        "Проверка после обновления не прошла (sign=\(rcSign) verify=\(rcVerify) check=\(rcCheck) tables=\(rcTables))."
                    )
                }
            }
        }
    }

    private nonisolated static func pyQuote(_ s: String) -> String {
        let escaped = s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }
}
