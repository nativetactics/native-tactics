import Foundation
import CryptoKit

enum Paths {
    static let fm = FileManager.default
    static var envSupport: String? {
        let e = ProcessInfo.processInfo.environment
        return e["NATIVETACTICS_SUPPORT"] ?? e["SWITCHTOMAC_SUPPORT"]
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
    /// ~/Library/Application Support/NativeTactics (keys copy, settings, logs, work folders, icon cache). Never inside output apps.
    static var support: URL {
        // NATIVETACTICS_SUPPORT (legacy alias SWITCHTOMAC_SUPPORT): separate folder for tests and screenshots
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
    static func sub(_ name: String) -> URL {
        let u = support.appendingPathComponent(name, isDirectory: true)
        try? fm.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    /// Like `sub`, without creating the directory.
    static func subURL(_ name: String) -> URL {
        support.appendingPathComponent(name, isDirectory: true)
    }
    /// Keep work on the Mac when inputs and output are on another volume. Tests may isolate it with NATIVETACTICS_SUPPORT.
    static var defaultWorkDirRoot: URL {
        let root = envSupport.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/NativeTactics", isDirectory: true)
        return root.appendingPathComponent("work", isDirectory: true)
    }
    /// Default library folder for built `.app` game bundles — kept inside Application Support/NativeTactics/Games
    /// so macOS Launchpad and the Applications list stay clean unless the user explicitly creates a shortcut.
    static var defaultGamesDir: URL {
        let root = envSupport.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/NativeTactics", isDirectory: true)
        let u = root.appendingPathComponent("Games", isDirectory: true)
        try? fm.createDirectory(at: u, withIntermediateDirectories: true)
        return u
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
}
