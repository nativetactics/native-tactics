import Foundation
import CryptoKit

enum DataRootMode: Equatable {
    case envOverride(URL)
    case portable(URL)
    case custom(URL)
    case customOffline(configuredPath: String, volumeName: String, fallback: URL)
    case standard(URL)

    var activeURL: URL {
        switch self {
        case .envOverride(let u), .portable(let u), .custom(let u), .standard(let u): return u
        case .customOffline(_, _, let fallback): return fallback
        }
    }

    var isPortableOrCustom: Bool {
        switch self {
        case .portable, .custom: return true
        case .envOverride, .customOffline, .standard: return false
        }
    }

    var isOffline: Bool {
        if case .customOffline = self { return true }
        return false
    }
}

enum Paths {
    static let fm = FileManager.default
    static let portableMarkerName = "NativeTactics.portable"
    static let portableFolderName = "NativeTacticsData"

    static var envSupport: String? {
        let e = ProcessInfo.processInfo.environment
        for key in ["NT_DATA_DIR", "NATIVETACTICS_SUPPORT", "SWITCHTOMAC_SUPPORT"] {
            if let v = e[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty {
                return (v as NSString).expandingTildeInPath
            }
        }
        return nil
    }

    /// If `path` is on a removable/external volume (`/Volumes/<Name>/...`), returns `<Name>`.
    static func externalVolumeName(for path: String) -> String? {
        guard path.hasPrefix("/Volumes/") else { return nil }
        let rest = path.dropFirst("/Volumes/".count)
        let vol: String
        if let slash = rest.firstIndex(of: "/") {
            vol = String(rest[..<slash])
        } else {
            vol = String(rest)
        }
        return vol.isEmpty ? nil : vol
    }

    /// Returns true if a support folder contains actual persisted user state (not just an empty dir or lock/.DS_Store).
    static func hasUserData(_ dir: URL) -> Bool {
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { return false }
        let markerFiles = ["setup.json", "library.json", "cloud-settings.json"]
        for name in markerFiles {
            if fm.fileExists(atPath: dir.appendingPathComponent(name).path) { return true }
        }
        // Games can contain newly built apps even when all persisted state still lives in SwitchToMac.
        let dataDirs = ["keys", "firmware", "achievements", "cloud-state", "cloud-backups", "corpus", "engines", "profiles"]
        for sub in dataDirs {
            let subURL = dir.appendingPathComponent(sub, isDirectory: true)
            if let items = try? fm.contentsOfDirectory(atPath: subURL.path),
               items.contains(where: { $0 != ".DS_Store" && !$0.hasSuffix(".lock") }) {
                return true
            }
        }
        return false
    }

    /// Decide whether to reuse a pre-rename SwitchToMac support folder inside `appSupport`.
    /// An empty or lock-only NativeTactics folder must never shadow existing SwitchToMac data and Keychain items.
    static func shouldUseLegacySupport(in appSupport: URL) -> Bool {
        let current = appSupport.appendingPathComponent("NativeTactics", isDirectory: true)
        let legacy = appSupport.appendingPathComponent("SwitchToMac", isDirectory: true)
        var legacyIsDir: ObjCBool = false
        guard fm.fileExists(atPath: legacy.path, isDirectory: &legacyIsDir), legacyIsDir.boolValue else { return false }
        if !fm.fileExists(atPath: current.path) { return true }
        return !hasUserData(current) && hasUserData(legacy)
    }

    /// True when reusing an existing pre-rename support folder so keys, saves and library migrate seamlessly.
    static var usingLegacySupport: Bool {
        guard envSupport == nil else { return false }
        let appSupport = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return shouldUseLegacySupport(in: appSupport)
    }

    /// Pure resolver for the active data root (testable without mutating global UserDefaults or env).
    static func resolveMode(
        env: [String: String] = ProcessInfo.processInfo.environment,
        appBundleURL: URL = Bundle.main.bundleURL,
        customPath: String? = Prefs.customDataDir,
        appSupport: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true),
        volumeMounted: (String) -> Bool = { FileManager.default.fileExists(atPath: "/Volumes/\($0)") }
    ) -> DataRootMode {
        for key in ["NT_DATA_DIR", "NATIVETACTICS_SUPPORT", "SWITCHTOMAC_SUPPORT"] {
            if let raw = env[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                let expanded = (raw as NSString).expandingTildeInPath
                return .envOverride(URL(fileURLWithPath: expanded, isDirectory: true))
            }
        }

        #if NT_TEST_CLI
        // A test tool has no application extension. Keep its temporary library
        // separate from machine-local setup, just as in portable app mode.
        if appBundleURL.lastPathComponent == "BuildTool.noindex" {
            let folder = appBundleURL.deletingLastPathComponent().standardizedFileURL
            return .portable(folder.appendingPathComponent(portableFolderName, isDirectory: true))
        }
        #endif

        // Auto-detected Portable Mode next to Native Tactics.app:
        // triggers if `NativeTactics.portable` exists next to the .app, OR if `NativeTacticsData/` exists next to
        // an .app placed outside /Applications and ~/Applications (e.g. on an external SSD).
        if appBundleURL.pathExtension.lowercased() == "app" {
            let parent = appBundleURL.deletingLastPathComponent().standardizedFileURL
            let marker = parent.appendingPathComponent(portableMarkerName)
            let dataDir = parent.appendingPathComponent(portableFolderName, isDirectory: true)
            let hasMarker = fm.fileExists(atPath: marker.path)
            var isDataDir: ObjCBool = false
            let hasDataDir = fm.fileExists(atPath: dataDir.path, isDirectory: &isDataDir) && isDataDir.boolValue
            let homeApps = fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications").standardizedFileURL.path
            let inSystemApps = parent.path == "/Applications" || parent.path == homeApps
            if hasMarker || (hasDataDir && !inSystemApps) {
                return .portable(dataDir)
            }
        }

        let standardFolder = shouldUseLegacySupport(in: appSupport) ? "SwitchToMac" : "NativeTactics"
        let standardURL = appSupport.appendingPathComponent(standardFolder, isDirectory: true)

        if let rawCustom = customPath?.trimmingCharacters(in: .whitespacesAndNewlines), !rawCustom.isEmpty {
            let expanded = (rawCustom as NSString).expandingTildeInPath
            if let vol = externalVolumeName(for: expanded), !volumeMounted(vol) {
                return .customOffline(configuredPath: expanded, volumeName: vol, fallback: standardURL)
            }
            return .custom(URL(fileURLWithPath: expanded, isDirectory: true))
        }

        return .standard(standardURL)
    }

    static var mode: DataRootMode { resolveMode() }

    /// When a custom library folder is configured on a currently disconnected external volume.
    static var offlineCustomRoot: (path: String, volumeName: String)? {
        if case .customOffline(let path, let vol, _) = mode {
            return (path, vol)
        }
        return nil
    }

    /// Always machine-local support directory (~/Library/Application Support/NativeTactics, or envSupport in tests).
    /// Used for Keychain-encrypted keys/firmware, absolute-path Python venvs, and local build staging/work dirs.
    static var localSupport: URL {
        let u: URL
        if let override = envSupport {
            u = URL(fileURLWithPath: override, isDirectory: true)
        } else {
            let folder = usingLegacySupport ? "SwitchToMac" : "NativeTactics"
            u = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/\(folder)", isDirectory: true)
        }
        try? fm.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    static func localSub(_ name: String) -> URL {
        let u = localSupport.appendingPathComponent(name, isDirectory: true)
        try? fm.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    static func localSubURL(_ name: String) -> URL {
        localSupport.appendingPathComponent(name, isDirectory: true)
    }

    /// Active data root (portable / custom external SSD / standard Application Support).
    /// Holds Games/, library.json, portable nxnative saves/cheats, achievements, profiles, corpus, icons, Engine/.
    static var support: URL {
        let m = mode
        let u = m.activeURL
        try? fm.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    static func sub(_ name: String) -> URL {
        let u = support.appendingPathComponent(name, isDirectory: true)
        try? fm.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// Like `sub`, without creating the directory.
    static func subURL(_ name: String) -> URL {
        support.appendingPathComponent(name, isDirectory: true)
    }

    /// Root for `nxnative` per-title data (`<TID>/save`, `<TID>/cheats`, `<TID>/temp`, `system/`).
    /// In Portable / Custom mode this lives inside the portable root so saves & cheats travel with the SSD.
    static var nxNativeDataRoot: URL {
        switch mode {
        case .portable(let u), .custom(let u):
            return u.appendingPathComponent("nxnative", isDirectory: true)
        case .envOverride(let u):
            return u.appendingPathComponent("nxnative-saves", isDirectory: true)
        case .customOffline, .standard:
            return fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/nxnative", isDirectory: true)
        }
    }

    /// Keep work on the Mac when inputs and output are on another volume. Tests may isolate it with NATIVETACTICS_SUPPORT.
    static var defaultWorkDirRoot: URL {
        let root = envSupport.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/NativeTactics", isDirectory: true)
        return root.appendingPathComponent("work", isDirectory: true)
    }

    /// Default library folder for built `.app` game bundles — inside the active data root (`<support>/Games`)
    /// so portable/external-SSD libraries keep games on the chosen volume and keep Launchpad/Applications clean.
    static var defaultGamesDir: URL {
        let u = support.appendingPathComponent("Games", isDirectory: true)
        try? fm.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// Creates a `NativeTactics.portable` marker + `NativeTacticsData/` next to the running `.app` if writable.
    static func enablePortableNextToApp(appBundleURL: URL = Bundle.main.bundleURL) throws -> URL {
        let parent = appBundleURL.deletingLastPathComponent().standardizedFileURL
        let marker = parent.appendingPathComponent(portableMarkerName)
        let dataDir = parent.appendingPathComponent(portableFolderName, isDirectory: true)
        try fm.createDirectory(at: dataDir, withIntermediateDirectories: true)
        if !fm.fileExists(atPath: marker.path) {
            try Data("portable=1\n".utf8).write(to: marker, options: .atomic)
        }
        return dataDir
    }

    /// Writes `NativeTactics.portable` into a chosen library root so a Finder launch of
    /// `<root>/Games/<Game>.app` can find the same data folder without Native Tactics.
    static func writePortableMarker(in root: URL) throws {
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let marker = root.appendingPathComponent(portableMarkerName)
        if !fm.fileExists(atPath: marker.path) {
            try Data("portable=1\n".utf8).write(to: marker, options: .atomic)
        }
    }

    /// True when the games output folder is unset or still the previous default (`<old support>/Games`).
    static func shouldRetargetGamesDir(_ current: String?, previousDefault: String) -> Bool {
        guard let current = current?.trimmingCharacters(in: .whitespacesAndNewlines), !current.isEmpty else {
            return true
        }
        if current == previousDefault { return true }
        let home = fm.homeDirectoryForCurrentUser
        let defaults = [
            home.appendingPathComponent("Library/Application Support/NativeTactics/Games").path,
            home.appendingPathComponent("Library/Application Support/SwitchToMac/Games").path
        ]
        return defaults.contains(current)
    }
    /// Bundled resources (engines/, tools/): the app's Contents/Resources, or the source checkout when run with `swift run`.
    static var resources: URL {
        let env = ProcessInfo.processInfo.environment
        if let e = env["NATIVETACTICS_RESOURCES"] ?? env["SWITCHTOMAC_RESOURCES"] { return URL(fileURLWithPath: e) }
        if let r = Bundle.main.resourceURL, fm.fileExists(atPath: r.appendingPathComponent("engines").path) { return r }
        var u = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
        for _ in 0..<6 {
            let c = u.appendingPathComponent("Resources")
            if fm.fileExists(atPath: c.appendingPathComponent("engines").path) { return c }
            u = u.deletingLastPathComponent()
        }
        return URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("Resources")
    }
}

/// Persistent settings (UserDefaults): engine checkout overrides, last inputs.
enum Prefs {
    private static let migrationLock = NSLock()
    private static var checkedMigration = false
    private static let migratedSentinelKey = "migratedFromSwitchToMacV1"

    /// One-time non-destructive import of pre-rename `local.switchtomac` preferences into `dst`.
    /// Existing keys in `dst` are never overwritten.
    static func migrateLegacy(from legacy: UserDefaults, to dst: UserDefaults) {
        guard !dst.bool(forKey: migratedSentinelKey) else { return }
        let fixedKeys = ["outputDir", "keys", "titleKeys", "firmware", "legalAccepted", "language", "metalSkipped"]
        let legacyDict = legacy.dictionaryRepresentation()
        for key in fixedKeys {
            if dst.object(forKey: key) == nil, let val = legacyDict[key] {
                dst.set(val, forKey: key)
            }
        }
        for (key, val) in legacyDict where key.hasPrefix("engine.") && key.hasSuffix(".path") {
            if dst.object(forKey: key) == nil {
                dst.set(val, forKey: key)
            }
        }
        dst.set(true, forKey: migratedSentinelKey)
    }

    static var d: UserDefaults {
        if let support = Paths.envSupport {
            let id = SHA256.hash(data: Data(support.utf8)).map { String(format: "%02x", $0) }.joined().prefix(20)
            return UserDefaults(suiteName: "local.nativetactics.sandbox.\(id)")!
        }
        let std = UserDefaults.standard
        migrationLock.lock()
        defer { migrationLock.unlock() }
        if !checkedMigration {
            if Bundle.main.bundleIdentifier != "local.switchtomac",
               let legacy = UserDefaults(suiteName: "local.switchtomac") {
                migrateLegacy(from: legacy, to: std)
            }
            checkedMigration = true
        }
        return std
    }
    static func enginePath(_ id: String) -> String? { d.string(forKey: "engine.\(id).path") }
    static func setEnginePath(_ id: String, _ p: String?) { d.set(p, forKey: "engine.\(id).path") }
    static var keysPath: String? { get { d.string(forKey: "keys") } set { d.set(newValue, forKey: "keys") } }
    static var titleKeysPath: String? { get { d.string(forKey: "titleKeys") } set { d.set(newValue, forKey: "titleKeys") } }
    static var firmwarePath: String? { get { d.string(forKey: "firmware") } set { d.set(newValue, forKey: "firmware") } }
    static var outputDir: String? { get { d.string(forKey: "outputDir") } set { d.set(newValue, forKey: "outputDir") } }
    static var workDirRoot: String? { get { d.string(forKey: "workDirRoot") } set { d.set(newValue, forKey: "workDirRoot") } }
    static var librarySortOrder: String? { get { d.string(forKey: "librarySortOrder") } set { d.set(newValue, forKey: "librarySortOrder") } }
    /// Machine-local pointer to a custom library/data root (e.g. `/Volumes/MySSD/NativeTacticsData`).
    static var customDataDir: String? {
        get { d.string(forKey: "customDataDir") }
        set {
            if let v = newValue?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty {
                d.set(v, forKey: "customDataDir")
            } else {
                d.removeObject(forKey: "customDataDir")
            }
        }
    }
}
