import Foundation
import AppKit
import UniformTypeIdentifiers

/// Public game metadata only. This file deliberately has no dependency on setup data.
struct LibraryEntry: Codable, Identifiable, Equatable {
    var path: String
    var title: String
    var bundleID: String
    var titleID: String?
    /// Engine that produced the .app: `nxnative`, `macnativegames` / legacy loader names.
    var engine: String? = nil
    var addedAt: Date = Date()
    var lastPlayed: Date?
    var playTimeSeconds: Double? = nil
    var favorite: Bool? = nil
    var hidden = false
    /// Present when this row came from (or was refreshed by) cloud `library.json`.
    var cloudSynced: Bool? = nil
    /// Set on installation from a manifest whose origin this Mac could not verify.
    var cloudOriginUnverified: Bool? = nil
    var id: String { path }
    var isFavorite: Bool { favorite == true }
    var missing: Bool { !FileManager.default.fileExists(atPath: path) }
    var url: URL { URL(fileURLWithPath: path) }
    var icon: NSImage { NSWorkspace.shared.icon(forFile: path) }

    fileprivate mutating func preserveShelfMetadata(from previous: LibraryEntry) {
        addedAt = previous.addedAt
        lastPlayed = previous.lastPlayed
        playTimeSeconds = previous.playTimeSeconds
        favorite = previous.favorite
        cloudOriginUnverified = cloudOriginUnverified ?? previous.cloudOriginUnverified
    }

    /// If the `.app` lives on an external volume (`/Volumes/<Name>/...`), returns `<Name>`.
    var externalVolumeName: String? {
        guard path.hasPrefix("/Volumes/") else { return nil }
        let rest = path.dropFirst("/Volumes/".count)
        guard let slash = rest.firstIndex(of: "/") else { return nil }
        let vol = String(rest[..<slash])
        return vol.isEmpty ? nil : vol
    }

    /// True when the `.app` is on a disconnected external volume (not deleted, just unplugged).
    var isExternalVolumeOffline: Bool {
        guard missing, let vol = externalVolumeName else { return false }
        return !FileManager.default.fileExists(atPath: "/Volumes/\(vol)")
    }

    static func formatPlayTime(_ seconds: Double?) -> String? {
        guard let seconds, seconds >= 60 else { return nil }
        let totalMin = Int((seconds / 60.0).rounded(.down))
        let h = totalMin / 60
        let m = totalMin % 60
        if h == 0 {
            return L.t("\(m) min", "\(m) мин")
        }
        if m == 0 {
            return L.t("\(h)h", "\(h) ч")
        }
        return L.t("\(h)h \(m)m", "\(h) ч \(m) м")
    }
}

enum LibraryError: LocalizedError {
    case invalidApp, notListed, launchFailed
    var errorDescription: String? {
        switch self {
        case .invalidApp: return L.t("Choose a game app built by Native Tactics.", "Выберите приложение игры, собранное в Native Tactics.")
        case .notListed: return L.t("This app is not in the library.", "Этого приложения нет в библиотеке.")
        case .launchFailed: return L.t("The game could not be opened.", "Не удалось открыть игру.")
        }
    }
}

enum LibraryIndex {
    private static let lock = NSRecursiveLock()
    static var url: URL { Paths.support.appendingPathComponent("library.json") }
    /// Title IDs whose cloud legacy portable row conflicted with a local nxnative `.app` at the same path.
    /// Persisted in `library.json` so legacy save sync survives app restart (R51).
    private static var preservedLegacySyncTitles = Set<String>()
    static func normalized(_ path: String) -> String {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.resolvingSymlinksInPath().path
    }
    static func rememberPreservedLegacySyncTitle(_ id: String) {
        let upper = id.uppercased()
        guard upper.count == 16, upper.allSatisfy(\.isHexDigit) else { return }
        lock.lock(); defer { lock.unlock() }
        // Load first (may replace in-memory set), then insert and persist.
        let entries = (try? loadUnlocked()) ?? []
        preservedLegacySyncTitles.insert(upper)
        try? saveUnlocked(entries)
    }
    static func preservedLegacyTitles() -> Set<String> {
        lock.lock(); defer { lock.unlock() }
        return preservedLegacySyncTitles
    }
    static func detect(_ path: String) -> LibraryEntry? {
        let path = normalized(path)
        let app = URL(fileURLWithPath: path)
        guard app.pathExtension.lowercased() == "app",
              let data = try? Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
              let p = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              let exe = p["CFBundleExecutable"] as? String else { return nil }

        // nxnative Mac apps: full staticCheck (launcher + module pairs + non-empty romfs + DMTitleID String).
        if exe == "nxnative" {
            guard NxNativeVerify.staticCheck(app: path) == nil,
                  let titleID = NxNativeVerify.validTitleID(from: p) else { return nil }
            let title = [p["CFBundleDisplayName"] as? String, p["CFBundleName"] as? String]
                .compactMap { $0 }.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                ?? app.deletingPathExtension().lastPathComponent
            let id = (p["CFBundleIdentifier"] as? String) ?? "org.nxnative.\(titleID.lowercased())"
            return LibraryEntry(path: path, title: title, bundleID: id, titleID: titleID, engine: "nxnative")
        }

        guard (exe == "NativeTactics" || exe == "SwitchToMac"),
              let id = p["CFBundleIdentifier"] as? String,
              (id.hasPrefix("local.nativetactics.") || id.hasPrefix("local.switchtomac.")),
              id != "local.nativetactics" && id != "local.switchtomac" else { return nil }
        let title = [p["CFBundleDisplayName"] as? String, p["CFBundleName"] as? String]
            .compactMap { $0 }.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            ?? app.deletingPathExtension().lastPathComponent
        let suffix = id.split(separator: ".").last.map(String.init) ?? ""
        var titleID = suffix.count == 16 && suffix.allSatisfy(\.isHexDigit) ? suffix.uppercased() : nil
        if titleID == nil {
            let envCandidates = ["Contents/Resources/runtime/game_env.json", "Contents/Resources/totk/game_env.json"]
            for rel in envCandidates {
                if let envData = try? Data(contentsOf: app.appendingPathComponent(rel)),
                   let env = (try? JSONSerialization.jsonObject(with: envData)) as? [String: String],
                   let raw = env["MACNATIVE_TITLE_ID"] {
                    let value = raw.uppercased().hasPrefix("0X") ? String(raw.dropFirst(2)).uppercased() : raw.uppercased()
                    if value.count == 16 && value.allSatisfy(\.isHexDigit) { titleID = value; break }
                }
            }
        }
        return LibraryEntry(path: path, title: title, bundleID: id, titleID: titleID, engine: "macnativegames")
    }
    static var roots: [URL] {
        let env = ProcessInfo.processInfo.environment
        if let override = env["NATIVETACTICS_LIBRARY_ROOTS"] ?? env["SWITCHTOMAC_LIBRARY_ROOTS"] {
            return override.split(separator: ":").map { URL(fileURLWithPath: (String($0) as NSString).expandingTildeInPath) }
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        var roots = [Paths.defaultGamesDir, URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")]
        if let out = Prefs.outputDir { roots.append(URL(fileURLWithPath: out)) }
        return roots
    }
    /// Two directory listings at most: immediate children and their immediate children.
    /// Never descend into apps, hidden directories or symlinks.
    static func discover() -> [LibraryEntry] {
        let fm = FileManager.default
        var found: [String: LibraryEntry] = [:], visited: [String: Int] = [:]
        func visit(_ dir: URL, depth: Int) {
            guard !dir.lastPathComponent.hasPrefix("."),
                  let values = try? dir.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  values.isDirectory == true, values.isSymbolicLink != true,
                  visited[dir.standardizedFileURL.path].map({ $0 > depth }) ?? true,
                  let children = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]) else { return }
            visited[dir.standardizedFileURL.path] = depth
            for child in children.sorted(by: { $0.path < $1.path }) {
                guard let v = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]), v.isSymbolicLink != true, v.isDirectory == true else { continue }
                if child.pathExtension.lowercased() == "app" {
                    if let entry = detect(child.path) { found[entry.path] = entry }
                } else if depth == 0 { visit(child, depth: 1) }
            }
        }
        for root in roots { visit(root, depth: 0) }
        return found.values.sorted { $0.path < $1.path }
    }
    private static func loadUnlocked() throws -> [LibraryEntry] {
        guard FileManager.default.fileExists(atPath: url.path) else {
            preservedLegacySyncTitles = []
            return []
        }
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        // R51: object form `{entries, preservedLegacySyncTitles}` or legacy bare array.
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let rows = obj["entries"] {
            let rowData = try JSONSerialization.data(withJSONObject: rows)
            let entries = try decoder.decode([LibraryEntry].self, from: rowData)
            if let titles = obj["preservedLegacySyncTitles"] as? [String] {
                preservedLegacySyncTitles = Set(titles.map { $0.uppercased() }.filter {
                    $0.count == 16 && $0.allSatisfy(\.isHexDigit)
                })
            } else {
                preservedLegacySyncTitles = []
            }
            return entries
        }
        preservedLegacySyncTitles = []
        return try decoder.decode([LibraryEntry].self, from: data)
    }
    private static func saveUnlocked(_ entries: [LibraryEntry]) throws {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let entryData = try encoder.encode(entries)
        let entryObj = try JSONSerialization.jsonObject(with: entryData)
        var root: [String: Any] = ["entries": entryObj]
        if !preservedLegacySyncTitles.isEmpty {
            root["preservedLegacySyncTitles"] = preservedLegacySyncTitles.sorted()
        }
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: url, options: .atomic)
    }
    static func load() throws -> [LibraryEntry] {
        lock.lock(); defer { lock.unlock() }
        return try loadUnlocked()
    }
    static func save(_ entries: [LibraryEntry]) throws {
        lock.lock(); defer { lock.unlock() }
        try saveUnlocked(entries)
    }
    /// Clear only the in-memory set (self-test restart simulation; disk unchanged).
    static func resetPreservedLegacyForTests() {
        lock.lock(); preservedLegacySyncTitles = []; lock.unlock()
    }
    @discardableResult
    private static func change(reloadAfterSave: Bool = true, _ edit: (inout [LibraryEntry]) throws -> Void) throws -> [LibraryEntry] {
        lock.lock(); defer { lock.unlock() }
        var entries = try loadUnlocked()
        try edit(&entries)
        try saveUnlocked(entries)
        return reloadAfterSave ? try loadUnlocked() : entries
    }
    @discardableResult
    static func add(_ path: String, titleID: String? = nil, cloudOriginUnverified: Bool? = nil) throws -> [LibraryEntry] {
        guard var entry = detect(path) else { throw LibraryError.invalidApp }
        entry.cloudOriginUnverified = cloudOriginUnverified
        // nxnative: always keep verified DMTitleID from Info.plist (never overwrite with CLI/build arg).
        if entry.engine == "nxnative" {
            // titleID argument ignored for nxnative — detect() already set plist DMTitleID.
            _ = titleID
        } else if let titleID {
            let tid = titleID.uppercased()
            if tid.count == 16, tid.allSatisfy(\.isHexDigit), tid != "0000000000000000" {
                entry.titleID = tid
            }
        }
        // The atomic index write is the commit point for cloud installation.
        return try change(reloadAfterSave: cloudOriginUnverified == nil) { entries in
            if let i = entries.firstIndex(where: { $0.path == entry.path }) {
                entry.preserveShelfMetadata(from: entries[i])
                if entry.engine != "nxnative", entry.titleID == nil || entry.titleID == "0000000000000000" {
                    entry.titleID = entries[i].titleID
                }
                entry.engine = entry.engine ?? entries[i].engine
                entry.cloudSynced = entries[i].cloudSynced
                entries[i] = entry
            } else if let i = entries.firstIndex(where: { existing in
                guard existing.missing, existing.cloudSynced == true else { return false }
                let eng = CloudSync.normalizedEngine(existing.engine)
                let newEng = CloudSync.normalizedEngine(entry.engine)
                guard eng == newEng else { return false }
                if existing.bundleID == entry.bundleID { return true }
                return existing.titleID != nil && existing.titleID == entry.titleID
            }) {
                // Link newly added/downloaded local .app directly onto the existing cloud-only row (no duplicate).
                entry.preserveShelfMetadata(from: entries[i])
                entry.hidden = false
                entry.cloudSynced = true
                entries[i] = entry
            } else { entries.append(entry) }
        }
    }
    @discardableResult
    static func remove(_ path: String) throws -> [LibraryEntry] {
        let path = normalized(path)
        return try change { entries in
            guard let i = entries.firstIndex(where: { $0.path == path }) else { throw LibraryError.notListed }
            entries[i].hidden = true
        }
    }
    static func relocate(_ path: String, to newPath: String) throws {
        lock.lock(); defer { lock.unlock() }
        var entries = try loadUnlocked()
        guard let i = entries.firstIndex(where: { $0.path == path }) else { throw LibraryError.notListed }
        entries[i].path = newPath
        try saveUnlocked(entries)
    }
    @discardableResult
    static func scan() throws -> [LibraryEntry] {
        let found = discover()
        return try change { entries in
            // Missing apps on disconnected volumes still belong on the shelf, like cloud rows and tombstones.
            entries.removeAll { !$0.hidden && $0.cloudSynced != true && $0.missing && !$0.isExternalVolumeOffline }
            for var entry in found {
                if let i = entries.firstIndex(where: { $0.path == entry.path }) {
                    entry.preserveShelfMetadata(from: entries[i])
                    entry.hidden = entries[i].hidden; entry.titleID = entry.titleID ?? entries[i].titleID
                    entry.engine = entry.engine ?? entries[i].engine
                    entry.cloudSynced = entries[i].cloudSynced
                    entries[i] = entry
                } else if let i = entries.firstIndex(where: { existing in
                    guard existing.cloudSynced == true, !existing.hidden,
                          existing.missing, !existing.isExternalVolumeOffline else { return false }
                    let eng = CloudSync.normalizedEngine(existing.engine)
                    let foundEng = CloudSync.normalizedEngine(entry.engine)
                    guard eng == foundEng else { return false }
                    if existing.bundleID == entry.bundleID { return true }
                    return existing.titleID != nil && existing.titleID == entry.titleID
                }) {
                    // Link a discovered local .app onto a cloud-only shelf row (no duplicate).
                    entry.preserveShelfMetadata(from: entries[i])
                    entry.hidden = entries[i].hidden
                    entry.cloudSynced = true
                    entries[i] = entry
                } else {
                    entries.append(entry)
                }
            }
        }
    }
    /// Re-verify that a local `.app` path is a genuine Native Tactics / SwitchToMac game bundle
    /// and (when expected* provided) matches the pre-pull entry's bundle ID, engine, and DMTitleID.
    /// `detect()` already runs `staticCheck` for nxnative — do not repeat it here.
    static func verifiedEntry(for path: String, expectedBundleID: String? = nil,
                              expectedEngine: String? = nil, expectedTitleID: String? = nil) -> LibraryEntry? {
        let norm = normalized(path)
        guard let detected = detect(norm), detected.path == norm else { return nil }
        if let expectedBundleID, detected.bundleID != expectedBundleID { return nil }
        if let expectedEngine {
            let a = CloudSync.normalizedEngine(detected.engine)
            let b = CloudSync.normalizedEngine(expectedEngine)
            if a != b { return nil }
        }
        // nxnative: always require a matching Title ID. Legacy: a valid bundle may omit Title ID
        // in plist/game_env.json — keep listed?.titleID via the caller's `??` fallback.
        if let expectedTitleID, !expectedTitleID.isEmpty {
            if let detectedTID = detected.titleID {
                if detectedTID.uppercased() != expectedTitleID.uppercased() { return nil }
            } else if detected.engine == "nxnative" {
                return nil
            }
        }
        return detected
    }
    static func played(_ path: String) throws {
        try editEntry(at: path) { $0.lastPlayed = Date() }
    }

    @discardableResult
    fileprivate static func editEntry(at path: String, _ edit: (inout LibraryEntry) -> Void) throws -> [LibraryEntry] {
        let path = normalized(path)
        return try change { entries in
            guard let i = entries.firstIndex(where: { $0.path == path }) else { throw LibraryError.notListed }
            edit(&entries[i])
        }
    }
}

/// Precomputed card fields so `LibraryView.card` never hits disk/Keychain/JSON in `body`.
struct LibraryCardCache: Equatable {
    var path: String
    var missing: Bool
    var unlocked: Int?
    var total: Int?
    var saveDirectory: URL?
    var logFile: URL?
    var hasAchievements: Bool
    var perfSummary: GamePerfStats.Summary? = nil
    var gameMode: GamePerfStats.GameModeInfo? = nil
    var isCloudOnly: Bool = false
    var cloudApp: CloudAppInfo? = nil
    var cloudApps: [CloudAppInfo] = []
    var cloudStatusByProvider: [CloudProvider: CloudAppSyncStatus] = [:]
    var engineUpdate: EngineUpdateReport? = nil
    var romfsOverlayState: RomfsOverlayState = .empty
    var isExternalOffline: Bool = false
    var externalVolumeName: String? = nil

    var hasOutdatedCloud: Bool {
        cloudStatusByProvider.values.contains { $0.isOutdatedCloud }
    }
    var hasNewerInCloud: Bool {
        cloudStatusByProvider.values.contains { $0.isNewerInCloud }
    }
    var outdatedCloudProviders: [CloudProvider] {
        cloudApps.map(\.provider).filter { cloudStatusByProvider[$0]?.isOutdatedCloud == true }
    }
    var newerCloudProviders: [CloudProvider] {
        cloudApps.map(\.provider).filter { cloudStatusByProvider[$0]?.isNewerInCloud == true }
    }
}

enum LibraryPlatformFilter: String, CaseIterable, Identifiable {
    case all
    case switch1
    case switch2

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: return L.t("All Games", "Все игры")
        case .switch1: return "Switch 1"
        case .switch2: return "Switch 2"
        }
    }

    func matches(_ entry: LibraryEntry) -> Bool {
        switch self {
        case .all: return true
        case .switch1: return !entry.isSwitch2
        case .switch2: return entry.isSwitch2
        }
    }
}

extension LibraryEntry {
    /// Switch 2 titles use 04… program/title IDs; Switch 1 / legacy titles use 01… (or nil).
    var isSwitch2: Bool {
        (titleID ?? "").uppercased().hasPrefix("04")
    }
}

enum LibrarySortOrder: String, CaseIterable, Identifiable {
    case nameAsc
    case nameDesc
    case favoritesFirst
    case lastPlayed
    case mostPlayed
    case recentlyAdded
    case localFirst
    case cloudFirst

    var id: String { rawValue }

    var label: String {
        switch self {
        case .nameAsc: return L.t("Name (A–Z)", "По имени (А–Я)")
        case .nameDesc: return L.t("Name (Z–A)", "По имени (Я–А)")
        case .favoritesFirst: return L.t("Favorites first", "Сначала избранные")
        case .lastPlayed: return L.t("Recently played", "Недавние запуски")
        case .mostPlayed: return L.t("Most played", "По времени в игре")
        case .recentlyAdded: return L.t("Recently added", "Сначала новые")
        case .localFirst: return L.t("On this Mac first", "Сначала на этом Mac")
        case .cloudFirst: return L.t("In cloud first", "Сначала в облаке")
        }
    }

    func sorted(_ entries: [LibraryEntry], cardCache: [String: LibraryCardCache]) -> [LibraryEntry] {
        func byNameAsc(_ a: LibraryEntry, _ b: LibraryEntry) -> Bool {
            let cmp = a.title.localizedStandardCompare(b.title)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return a.path < b.path
        }
        func isCloudOnly(_ e: LibraryEntry) -> Bool {
            if let c = cardCache[e.path] { return c.isCloudOnly }
            return e.missing && e.cloudSynced == true
        }
        return entries.sorted { a, b in
            switch self {
            case .nameAsc:
                return byNameAsc(a, b)
            case .nameDesc:
                let cmp = a.title.localizedStandardCompare(b.title)
                if cmp != .orderedSame { return cmp == .orderedDescending }
                return a.path > b.path
            case .favoritesFirst:
                if a.isFavorite != b.isFavorite { return a.isFavorite }
                return byNameAsc(a, b)
            case .lastPlayed:
                switch (a.lastPlayed, b.lastPlayed) {
                case let (da?, db?):
                    if da != db { return da > db }
                    return byNameAsc(a, b)
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                case (nil, nil):
                    return byNameAsc(a, b)
                }
            case .mostPlayed:
                let pa = a.playTimeSeconds ?? 0
                let pb = b.playTimeSeconds ?? 0
                if pa != pb { return pa > pb }
                return byNameAsc(a, b)
            case .recentlyAdded:
                if a.addedAt != b.addedAt { return a.addedAt > b.addedAt }
                return byNameAsc(a, b)
            case .localFirst:
                let ca = isCloudOnly(a), cb = isCloudOnly(b)
                if ca != cb { return !ca }
                return byNameAsc(a, b)
            case .cloudFirst:
                let ca = isCloudOnly(a), cb = isCloudOnly(b)
                if ca != cb { return ca }
                return byNameAsc(a, b)
            }
        }
    }
}

struct QueuedCloudUpload {
    let entry: LibraryEntry
    let provider: CloudProvider?
    let allProviders: Bool
}

/// Isolated progress state for active cloud pack/upload/download so high-frequency ticks
/// never trigger `LibraryStore.objectWillChange` or dismiss open SwiftUI Menus on other game cards.
final class CloudTransferProgress: ObservableObject {
    @Published var statusText: String? = nil
    @Published var progress: Double? = nil
}

final class LibraryStore: ObservableObject {
    // UI state belongs to the main queue; filesystem work is serialized off-main.
    private let queue = DispatchQueue(label: "local.nativetactics.library", qos: .utility)
    private var hasScanned = false
    @Published var entries: [LibraryEntry] = []
    @Published var cardCache: [String: LibraryCardCache] = [:]
    @Published var icons: [String: NSImage] = [:]
    @Published var message: String?
    @Published var cloudMessage: String?
    @Published var selection: String?
    @Published var hoveredPath: String? = nil
    @Published var gridWidth: CGFloat = 0
    let shelfInput = ShelfInputController()
    @Published var showHidden = false
    @Published var sortOrder: LibrarySortOrder = LibrarySortOrder(rawValue: Prefs.librarySortOrder ?? "") ?? .nameAsc {
        didSet { Prefs.librarySortOrder = sortOrder.rawValue }
    }
    @Published var platformFilter: LibraryPlatformFilter = LibraryPlatformFilter(
        rawValue: UserDefaults.standard.string(forKey: "libraryPlatformFilter") ?? ""
    ) ?? .all {
        didSet { UserDefaults.standard.set(platformFilter.rawValue, forKey: "libraryPlatformFilter") }
    }
    @Published var dockEntry: LibraryEntry?
    @Published var confirmDock = false
    @Published var achievementsTitle: String?
    @Published var engineUpdateEntry: LibraryEntry? = nil
    @Published var cloudAppBusyTitleID: String? = nil
    @Published var cloudAppBusyIsUpload: Bool = false
    let cloudTransfer = CloudTransferProgress()
    var cloudAppStatusText: String? {
        get { cloudTransfer.statusText }
        set { cloudTransfer.statusText = newValue }
    }
    var cloudAppProgress: Double? {
        get { cloudTransfer.progress }
        set { cloudTransfer.progress = newValue }
    }
    @Published var cloudUploadQueue: [QueuedCloudUpload] = []
    @Published var cloudBatchTotal: Int = 0
    @Published var cloudBatchDone: Int = 0
    @Published var cloudBatchFailed: Int = 0
    private var cloudBatchPending = 0
    @Published var availableCloudProviders: [CloudProvider] = []
    @Published var confirmUploadEntry: LibraryEntry? = nil
    @Published var confirmUploadProvider: CloudProvider? = nil
    @Published var confirmUploadAllProviders: Bool = false
    @Published var confirmUploadProviderName: String = ""
    @Published var confirmUploadSizeText: String = ""
    @Published var confirmBatchEntries: [LibraryEntry] = []
    @Published var confirmBatchProvider: CloudProvider? = nil
    @Published var confirmBatchAllProviders: Bool = false
    @Published var confirmBatchProviderName: String = ""
    @Published var confirmDeleteCloudAppEntry: LibraryEntry? = nil
    @Published var confirmDeleteCloudAppProvider: CloudProvider? = nil
    @Published var confirmDeleteCloudAppProviderName: String = ""
    @Published var confirmTrashLocalEntry: LibraryEntry? = nil
    @Published var confirmTrashLocalSizeText: String = ""
    @Published var confirmTrashLocalHasCloudBackup: Bool = true
    @Published var scanning = false
    @Published var movingAppPath: String? = nil
    private var observers: [NSObjectProtocol] = []
    private struct LaunchSession {
        let startedAt: Date
        var endedAt: Date?
        var game: (title: String, path: String)?
    }
    private var launched: [pid_t: LaunchSession] = [:]
    private var pending: [String: String] = [:]
    var pendingCountForTest: Int { pending.count }
    init() {
        let nc = NSWorkspace.shared.notificationCenter
        observers.append(nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] n in
            let startedAt = Date()
            guard let self, !self.pending.isEmpty,
                  let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let path = app.bundleURL?.path else { return }
            let pid = app.processIdentifier
            self.launched[pid] = LaunchSession(startedAt: startedAt)
            DispatchQueue.global(qos: .userInteractive).async { [weak self] in
                let key = LibraryIndex.normalized(path)
                DispatchQueue.main.async {
                    guard let self, var session = self.launched[pid], session.startedAt == startedAt else { return }
                    guard let title = self.pending.removeValue(forKey: key) else {
                        self.launched.removeValue(forKey: pid)
                        return
                    }
                    session.game = (title: title, path: key)
                    if session.endedAt != nil {
                        self.launched.removeValue(forKey: pid)
                        self.finishSession(session)
                    } else {
                        self.launched[pid] = session
                    }
                }
            }
        })
        observers.append(nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let self, let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  var session = self.launched[app.processIdentifier] else { return }
            session.endedAt = Date()
            if session.game == nil {
                // Path resolution can finish after the termination notification.
                self.launched[app.processIdentifier] = session
            } else {
                self.launched.removeValue(forKey: app.processIdentifier)
                self.finishSession(session)
            }
        })
        observers.append(nc.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] _ in
            self?.refreshMetadata(reloadIndex: false)
        })
        observers.append(nc.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { [weak self] _ in
            self?.refreshMetadata(reloadIndex: false)
        })
        observers.append(NotificationCenter.default.addObserver(forName: .stmLibraryMetadataRefresh, object: nil, queue: .main) { [weak self] _ in
            self?.refreshMetadata(reloadIndex: true)
        })
        observers.append(NotificationCenter.default.addObserver(forName: .stmLibraryChanged, object: nil, queue: .main) { [weak self] _ in
            // Reload shelf from disk only — do not re-enter CloudSync (would loop).
            self?.reload(syncCloud: false)
        })
        // Index load is async on the library queue — never blocks the first frame / main.
        queue.async { [weak self] in
            do {
                let loaded = try LibraryIndex.load()
                let built = LibraryStore.buildCardCache(for: loaded)
                DispatchQueue.main.async {
                    self?.entries = loaded
                    self?.cardCache = built.cache
                    self?.icons = built.icons
                }
            } catch {
                DispatchQueue.main.async { self?.message = FriendlyError.describe(error) }
            }
        }
    }
    deinit {
        for observer in observers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            NotificationCenter.default.removeObserver(observer)
        }
    }

    private func finishSession(_ session: LaunchSession) {
        guard let game = session.game, let endedAt = session.endedAt else { return }
        let elapsed = endedAt.timeIntervalSince(session.startedAt)
        if elapsed >= 5 {
            recordPlayTime(path: game.path, seconds: elapsed)
        }
        CloudSync.automatic(direction: "push", title: game.title.isEmpty ? nil : game.title) { [weak self] _ in
            self?.refreshMetadata()
        }
    }

    func recordPlayTime(path: String, seconds: Double) {
        guard seconds >= 5 else { return }
        queue.async { [weak self] in
            guard let list = try? LibraryIndex.editEntry(at: path, {
                $0.playTimeSeconds = ($0.playTimeSeconds ?? 0) + seconds
                $0.lastPlayed = Date()
            }) else { return }
            let built = LibraryStore.buildCardCache(for: list)
            DispatchQueue.main.async {
                self?.entries = list
                self?.cardCache = built.cache
                self?.icons = built.icons
            }
        }
    }

    func toggleFavorite(_ entry: LibraryEntry) {
        let targetPath = entry.path
        queue.async { [weak self] in
            guard let list = try? LibraryIndex.editEntry(at: targetPath, {
                $0.favorite = $0.isFavorite ? nil : true
            }) else { return }
            let built = LibraryStore.buildCardCache(for: list)
            DispatchQueue.main.async {
                self?.entries = list
                self?.cardCache = built.cache
                self?.icons = built.icons
            }
        }
    }

    func moveAppToExternalVolume(_ entry: LibraryEntry) {
        guard !entry.missing, movingAppPath == nil else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: "/Volumes", isDirectory: true)
        panel.prompt = L.t("Move Here", "Перенести сюда")
        panel.message = L.t("Choose a folder (e.g. on an external drive) for \(entry.title).",
                            "Выберите папку (например, на внешнем диске) для «\(entry.title)».")
        guard panel.runModal() == .OK, let destDir = panel.url else { return }
        let appName = entry.url.lastPathComponent
        let destURL = destDir.appendingPathComponent(appName, isDirectory: true)
        let oldPath = entry.path
        guard LibraryIndex.normalized(destURL.path) != LibraryIndex.normalized(oldPath) else { return }
        movingAppPath = oldPath
        message = L.t("Moving \(entry.title) to \(destDir.lastPathComponent)…",
                      "Перенос «\(entry.title)» в «\(destDir.lastPathComponent)»…")
        queue.async { [weak self] in
            let fm = FileManager.default
            var errMsg: String? = nil
            if fm.fileExists(atPath: destURL.path) {
                errMsg = L.t("A file named \(appName) already exists in that folder.",
                             "В выбранной папке уже есть «\(appName)».")
            } else {
                let rc = Sh.run(["/usr/bin/ditto", oldPath, destURL.path], onLine: { _ in })
                if rc != 0 || !fm.fileExists(atPath: destURL.appendingPathComponent("Contents/Info.plist").path) {
                    try? fm.removeItem(at: destURL)
                    errMsg = L.t("Failed to copy \(entry.title) to the selected folder.",
                                 "Не удалось скопировать «\(entry.title)» в выбранную папку.")
                } else {
                    let saved = Result { try LibraryIndex.relocate(oldPath, to: LibraryIndex.normalized(destURL.path)) }
                    switch saved {
                    case .success:
                        do { try fm.removeItem(atPath: oldPath) }
                        catch { errMsg = FriendlyError.describe(error) }
                    case .failure(let error):
                        try? fm.removeItem(at: destURL)
                        errMsg = FriendlyError.describe(error)
                    }
                }
            }
            let updated = try? LibraryIndex.load()
            let built = updated.map { LibraryStore.buildCardCache(for: $0) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.movingAppPath = nil
                if let updated, let built {
                    self.entries = updated
                    self.cardCache = built.cache
                    self.icons = built.icons
                }
                if let errMsg {
                    self.message = errMsg
                } else {
                    self.message = L.t("Moved \(entry.title) to \(destDir.path).",
                                       "«\(entry.title)» перенесена в \(destDir.path).")
                }
            }
        }
    }

    func platformCounts() -> (all: Int, switch1: Int, switch2: Int) {
        let base = entries.filter { showHidden || !$0.hidden }
        let sw2 = base.filter(\.isSwitch2).count
        return (base.count, base.count - sw2, sw2)
    }

    func visibleEntries() -> [LibraryEntry] {
        let filtered = entries.filter { (showHidden || !$0.hidden) && platformFilter.matches($0) }
        return sortOrder.sorted(filtered, cardCache: cardCache)
    }

    func moveSelection(_ direction: ShelfNavDirection) {
        let ids = visibleEntries().map(\.path)
        let cols = ShelfGridNav.columnsCount(forWidth: gridWidth)
        if let next = ShelfGridNav.nextSelection(current: selection, ids: ids, direction: direction, columns: cols) {
            selection = next
        }
    }

    func activateSelection() {
        let list = visibleEntries()
        guard let sel = selection, let entry = list.first(where: { $0.path == sel }) else {
            if let first = list.first { selection = first.path }
            return
        }
        let cache = cardCache[entry.path]
        let missing = cache?.missing ?? entry.missing
        let isBusy = cloudAppBusyTitleID == entry.titleID
        let isDownloading = isBusy && !cloudAppBusyIsUpload
        let isCloudOnly = cache?.isCloudOnly == true
        let hasCloudArchive = isCloudOnly && cache?.cloudApp != nil
        if !missing && !isDownloading {
            play(entry)
        } else if hasCloudArchive && cloudAppBusyTitleID == nil {
            downloadFromCloud(entry)
        } else if isCloudOnly && !hasCloudArchive {
            checkCloudArchive(for: entry)
        }
    }

    /// Rebuild card cache (and optionally reload index from disk after cloud sync).
    func refreshMetadata(reloadIndex: Bool = false) {
        let current = entries
        queue.async { [weak self] in
            let target: [LibraryEntry]
            if reloadIndex, let loaded = try? LibraryIndex.load() {
                target = loaded
            } else {
                target = current
            }
            let built = LibraryStore.buildCardCache(for: target)
            DispatchQueue.main.async {
                guard let self else { return }
                if reloadIndex { self.entries = target }
                self.cardCache = built.cache
                self.icons = built.icons
            }
        }
    }

    static func buildCardCache(for entries: [LibraryEntry]) -> (cache: [String: LibraryCardCache], icons: [String: NSImage]) {
        var cache: [String: LibraryCardCache] = [:]
        var icons: [String: NSImage] = [:]
        for entry in entries {
            let missing = !FileManager.default.fileExists(atPath: entry.path)
            var unlocked: Int?
            var total: Int?
            var hasAchievements = false
            if let title = entry.titleID, FileManager.default.fileExists(atPath: Achievements.rulesURL(title).path) {
                hasAchievements = true
                let r = (try? Achievements.rules(title)) ?? [:]
                let state = (try? Achievements.state(title)) ?? [:]
                unlocked = (state["unlocked"] as? [String: String])?.count ?? 0
                total = (r["achievements"] as? [Any])?.count ?? 0
            }
            let logURL = missing ? nil : GameDataPaths.logFile(for: entry)
            let perf = logURL.flatMap { GamePerfStats.parse(logURL: $0) }
            let gm = missing ? nil : GamePerfStats.gameMode(forAppPath: entry.path)
            let externalOffline = entry.isExternalVolumeOffline
            let cloudOnly = missing && !externalOffline && entry.cloudSynced == true
            let cloudApps = entry.titleID.map { CloudAppStore.inspectAllApps(titleID: $0) } ?? []
            let cloudApp = cloudApps.max { a, b in
                let da = CloudAppStore.parseISO8601(a.hostModifiedAt) ?? CloudAppStore.parseISO8601(a.uploadedAt) ?? .distantPast
                let db = CloudAppStore.parseISO8601(b.hostModifiedAt) ?? CloudAppStore.parseISO8601(b.uploadedAt) ?? .distantPast
                return da < db
            }
            var statusByProvider: [CloudProvider: CloudAppSyncStatus] = [:]
            if !missing && !cloudApps.isEmpty {
                let stamp = CloudAppStore.localBuildStamp(forAppPath: entry.path)
                for info in cloudApps {
                    statusByProvider[info.provider] = CloudAppStore.compare(local: stamp, cloud: info)
                }
            }
            cache[entry.path] = LibraryCardCache(
                path: entry.path, missing: missing, unlocked: unlocked, total: total,
                saveDirectory: missing ? nil : GameDataPaths.saveDirectory(for: entry),
                logFile: logURL,
                hasAchievements: hasAchievements,
                perfSummary: perf,
                gameMode: gm,
                isCloudOnly: cloudOnly,
                cloudApp: cloudApp,
                cloudApps: cloudApps,
                cloudStatusByProvider: statusByProvider,
                engineUpdate: missing ? nil : EngineUpdateChecker.inspect(entry: entry),
                romfsOverlayState: (missing || entry.engine != "nxnative") ? .empty : RomfsOverlayManager.state(of: entry.url),
                isExternalOffline: externalOffline,
                externalVolumeName: entry.externalVolumeName
            )
            if !missing {
                icons[entry.path] = normalizedIcon(NSWorkspace.shared.icon(forFile: entry.path))
            } else if let tid = entry.titleID, let cloudIcon = CloudAppStore.loadCloudIcon(titleID: tid) {
                icons[entry.path] = normalizedIcon(cloudIcon)
            }
        }
        return (cache, icons)
    }

    /// Trims uniform transparent macOS .icns padding so full-bleed and HIG-padded app icons match size on the shelf.
    private static func normalizedIcon(_ image: NSImage) -> NSImage {
        let dim = 256
        var rect = CGRect(x: 0, y: 0, width: dim, height: dim)
        guard let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return image }
        let w = cg.width, h = cg.height
        guard w >= 32, h >= 32 else { return image }
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        var minX = w, minY = h, maxX = -1, maxY = -1
        buf.withUnsafeMutableBytes { pixels in
            guard let ctx = CGContext(
                data: pixels.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            for y in 0..<h {
                let row = y * w * 4
                for x in 0..<w {
                    if pixels[row + x * 4 + 3] > 24 {
                        if x < minX { minX = x }
                        if x > maxX { maxX = x }
                        if y < minY { minY = y }
                        if y > maxY { maxY = y }
                    }
                }
            }
        }
        guard maxX > minX, maxY > minY else { return image }
        let bw = maxX - minX + 1, bh = maxY - minY + 1
        let padX = w - bw, padY = h - bh
        // Only trim when there is noticeable uniform padding (>= 4% and <= 35%) around a roughly square icon.
        guard padX * 100 >= w * 4, padY * 100 >= h * 4,
              padX * 100 <= w * 35, padY * 100 <= h * 35,
              abs(bw - bh) * 10 <= max(bw, bh) else { return image }
        let side = max(bw, bh)
        let cx = max(0, min(w - side, minX - (side - bw) / 2))
        let cy = max(0, min(h - side, minY - (side - bh) / 2))
        guard let cropped = cg.cropping(to: CGRect(x: cx, y: cy, width: side, height: side)) else { return image }
        return NSImage(cgImage: cropped, size: NSSize(width: side, height: side))
    }

    private func refreshCardCache(_ entries: [LibraryEntry]) {
        queue.async { [weak self] in
            let built = LibraryStore.buildCardCache(for: entries)
            DispatchQueue.main.async {
                self?.cardCache = built.cache
                self?.icons = built.icons
            }
        }
    }

    func perform(_ work: @escaping () throws -> Void, completion: (() -> Void)? = nil) {
        queue.async {
            let result = Result { try work(); let entries = try LibraryIndex.load(); Achievements.refresh(entries); return entries }
            let built: (cache: [String: LibraryCardCache], icons: [String: NSImage])?
            if case .success(let entries) = result { built = LibraryStore.buildCardCache(for: entries) } else { built = nil }
            let providers = CloudSync.appsDirectories().map(\.provider)
            DispatchQueue.main.async {
                self.availableCloudProviders = providers
                switch result {
                case .success(let entries):
                    self.entries = entries
                    if let built { self.cardCache = built.cache; self.icons = built.icons }
                    // Keep cloudMessage separate — local scan success must not clear a cloud error unless sync also ran.
                case .failure(let error): self.message = error.localizedDescription
                }
                NotificationCenter.default.post(name: .init("STMAchUpdated"), object: nil)
                completion?()
            }
        }
    }
    func reload(syncCloud: Bool = true) {
        // Publish local index immediately; cloud error is separate.
        perform({})
        guard syncCloud else { return }
        CloudSync.automatic { [weak self] error in
            self?.perform {}
            if let error { self?.cloudMessage = error } else { self?.cloudMessage = nil }
        }
    }
    func prepareUpload(_ entry: LibraryEntry, provider: CloudProvider? = nil) {
        queue.async { [weak self] in
            let url = URL(fileURLWithPath: entry.path)
            let size = (try? FileManager.default.allocatedSizeOfDirectory(at: url)) ?? 0
            let text = ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
            let targetProvider = provider ?? CloudSync.primaryAppsDirectory()?.provider
            let providerName = targetProvider?.displayName ?? L.t("Cloud", "Облако")
            DispatchQueue.main.async {
                self?.confirmUploadSizeText = text
                self?.confirmUploadProvider = targetProvider
                self?.confirmUploadAllProviders = false
                self?.confirmUploadProviderName = providerName
                self?.confirmUploadEntry = entry
            }
        }
    }
    func prepareUploadAll(_ entry: LibraryEntry) {
        queue.async { [weak self] in
            let url = URL(fileURLWithPath: entry.path)
            let size = (try? FileManager.default.allocatedSizeOfDirectory(at: url)) ?? 0
            let text = ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
            let providers = CloudSync.appsDirectories().map(\.provider)
            let providerName = providers.map(\.displayName).joined(separator: " + ")
            DispatchQueue.main.async {
                self?.confirmUploadSizeText = text
                self?.confirmUploadProvider = nil
                self?.confirmUploadAllProviders = true
                self?.confirmUploadProviderName = providerName.isEmpty ? L.t("Cloud", "Облако") : providerName
                self?.confirmUploadEntry = entry
            }
        }
    }
    func isQueuedForUpload(_ titleID: String?) -> Bool {
        guard let tid = titleID else { return false }
        return cloudUploadQueue.contains { $0.entry.titleID == tid }
    }

    /// Local, visible games that are missing from or outdated in at least one target cloud provider.
    func pendingUploadCandidates(for providers: [CloudProvider]) -> [LibraryEntry] {
        let targets = providers.isEmpty ? (availableCloudProviders.isEmpty ? [.icloud] : availableCloudProviders) : providers
        return entries.filter { entry in
            guard !entry.hidden, let tid = entry.titleID else { return false }
            if cloudAppBusyTitleID == tid || isQueuedForUpload(tid) { return false }
            let cache = cardCache[entry.path]
            if cache?.missing == true || cache?.isCloudOnly == true { return false }
            let statuses = cache?.cloudStatusByProvider ?? [:]
            return targets.contains { p in
                guard let st = statuses[p] else { return true } // Not uploaded yet
                return st.isOutdatedCloud
            }
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    func prepareBatchUpload(provider: CloudProvider? = nil, allProviders: Bool = false) {
        let targets = allProviders
            ? (availableCloudProviders.isEmpty ? [.icloud] : availableCloudProviders)
            : [provider ?? availableCloudProviders.first ?? .icloud]
        let candidates = pendingUploadCandidates(for: targets)
        guard !candidates.isEmpty else {
            message = L.t("All local games are already up to date in the cloud.", "Все локальные игры уже актуальны в облаке.")
            return
        }
        confirmBatchEntries = candidates
        confirmBatchProvider = allProviders ? nil : targets.first
        confirmBatchAllProviders = allProviders && targets.count >= 2
        confirmBatchProviderName = targets.map(\.displayName).joined(separator: " + ")
    }

    func startConfirmedBatchUpload() {
        let items = confirmBatchEntries
        let prov = confirmBatchProvider
        let all = confirmBatchAllProviders
        confirmBatchEntries = []
        confirmBatchProvider = nil
        confirmBatchAllProviders = false
        confirmBatchProviderName = ""
        for entry in items {
            enqueueUpload(entry, provider: prov, allProviders: all)
        }
    }

    func cancelUploadQueue() {
        guard cloudAppBusyIsUpload || !cloudUploadQueue.isEmpty else { return }
        let dropped = cloudUploadQueue.count
        cloudUploadQueue.removeAll()
        CloudAppStore.cancelActiveUpload()
        cloudBatchTotal = cloudBatchDone + cloudBatchPending + cloudBatchFailed + (cloudAppBusyIsUpload ? 1 : 0)
        if dropped > 0 {
            message = L.t(
                "Stopping active upload and cleared \(dropped) queued upload(s). Progress is saved for resume.",
                "Останавливаем выгрузку и отменили игр в очереди: \(dropped). Прогресс сохранён для докачки."
            )
        } else {
            message = L.t(
                "Stopping active upload… Progress is saved for resume.",
                "Останавливаем выгрузку… Прогресс сохранён для докачки."
            )
        }
    }

    func uploadToCloud(_ entry: LibraryEntry, provider: CloudProvider? = nil) {
        let chosen = provider ?? confirmUploadProvider
        let uploadAll = (provider == nil) && confirmUploadAllProviders
        confirmUploadEntry = nil
        confirmUploadProvider = nil
        confirmUploadAllProviders = false
        enqueueUpload(entry, provider: chosen, allProviders: uploadAll)
    }

    func enqueueUpload(_ entry: LibraryEntry, provider: CloudProvider? = nil, allProviders: Bool = false) {
        guard let tid = entry.titleID else { return }
        if cloudAppBusyTitleID == tid || isQueuedForUpload(tid) { return }
        if cloudAppBusyTitleID != nil {
            guard cloudAppBusyIsUpload else { return }
            cloudUploadQueue.append(QueuedCloudUpload(entry: entry, provider: provider, allProviders: allProviders))
            cloudBatchTotal += 1
            return
        }
        if cloudBatchTotal == 0 {
            cloudBatchTotal = 1
            cloudBatchDone = 0
            cloudBatchFailed = 0
            cloudBatchPending = 0
        }
        startSingleUpload(QueuedCloudUpload(entry: entry, provider: provider, allProviders: allProviders))
    }

    private func startSingleUpload(_ job: QueuedCloudUpload) {
        guard let tid = job.entry.titleID else {
            advanceUploadQueue(lastUpload: nil, lastError: nil)
            return
        }
        let allList = availableCloudProviders
        cloudAppBusyTitleID = tid
        cloudAppBusyIsUpload = true
        cloudAppProgress = 0.01
        let current = cloudBatchDone + cloudBatchFailed + cloudBatchPending + 1
        let prefix = cloudBatchTotal > 1 ? "(\(current)/\(cloudBatchTotal)) \(job.entry.title) · " : ""
        cloudAppStatusText = prefix + L.t("Preparing upload…", "Подготовка выгрузки…")
        let onProgress: (Double?, String) -> Void = { [weak self] frac, status in
            DispatchQueue.main.async {
                guard let self else { return }
                if let frac { self.cloudAppProgress = frac }
                let pfx = self.cloudBatchTotal > 1 ? "(\(current)/\(self.cloudBatchTotal)) \(job.entry.title) · " : ""
                self.cloudAppStatusText = pfx + status
            }
        }
        let onDone: (Result<CloudAppStore.UploadResult, Error>) -> Void = { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                switch result {
                case .success(let upload):
                    if upload.confirmed {
                        self.cloudBatchDone += 1
                    } else {
                        self.cloudBatchPending += 1
                    }
                    self.refreshMetadata()
                    self.advanceUploadQueue(lastUpload: upload, lastError: nil)
                case .failure(let error):
                    self.cloudBatchFailed += 1
                    self.advanceUploadQueue(lastUpload: nil, lastError: error)
                }
            }
        }
        if job.allProviders && allList.count >= 2 {
            CloudAppStore.uploadAppToAll(entry: job.entry, providers: allList, progress: onProgress, completion: onDone)
        } else {
            CloudAppStore.uploadApp(entry: job.entry, provider: job.provider, progress: onProgress, completion: onDone)
        }
    }

    private func advanceUploadQueue(lastUpload: CloudAppStore.UploadResult?, lastError: Error?) {
        if !cloudUploadQueue.isEmpty {
            let next = cloudUploadQueue.removeFirst()
            startSingleUpload(next)
            return
        }
        let total = cloudBatchTotal
        let done = cloudBatchDone
        let failed = cloudBatchFailed
        let pending = cloudBatchPending
        cloudAppBusyTitleID = nil
        cloudAppBusyIsUpload = false
        cloudAppStatusText = nil
        cloudAppProgress = nil
        cloudBatchTotal = 0
        cloudBatchDone = 0
        cloudBatchFailed = 0
        cloudBatchPending = 0
        if total > 1 {
            if pending > 0 {
                message = L.t("Batch upload finished: \(done) confirmed, \(pending) awaiting cloud confirmation, \(failed) failed.",
                              "Пакетная выгрузка завершена. Подтверждено: \(done), ожидают подтверждения доставки: \(pending), ошибок: \(failed).")
            } else if failed == 0 {
                message = L.t(
                    "Uploaded \(done) of \(total) games to cloud (Native Tactics/Apps).",
                    "Выгружено в облако: \(done) из \(total) игр (Native Tactics/Apps)."
                )
            } else {
                message = L.t(
                    "Batch upload finished: \(done) uploaded, \(failed) failed.",
                    "Пакетная выгрузка завершена: успешно \(done), ошибок \(failed)."
                )
            }
        } else if let upload = lastUpload {
            let providerName = upload.providerNames
            message = upload.confirmed
                ? L.t("Upload confirmed by \(providerName).", "Выгрузка в \(providerName) подтверждена.")
                : L.t("Copied to \(providerName). Cloud delivery is unconfirmed. Check the cloud client for upload status.",
                      "Архив скопирован в папку \(providerName). Доставка в облако пока не подтверждена. Проверьте статус выгрузки в клиенте облака.")
        } else if let error = lastError {
            message = FriendlyError.describe(error)
        }
    }
    func downloadFromCloud(_ entry: LibraryEntry, provider: CloudProvider? = nil, replaceExisting: Bool = false) {
        guard cloudAppBusyTitleID == nil, let tid = entry.titleID else { return }
        let effectiveProvider = provider ?? cardCache[entry.path]?.cloudApp?.provider
        cloudAppBusyTitleID = tid
        cloudAppBusyIsUpload = false
        cloudAppProgress = 0.01
        cloudAppStatusText = L.t("Starting download…", "Начало загрузки…")
        let dest = URL(fileURLWithPath: Prefs.outputDir ?? Paths.defaultGamesDir.path)
        CloudAppStore.downloadApp(entry: entry, destinationDir: dest, provider: effectiveProvider, replaceExisting: replaceExisting,
                                  approveUnverified: {
            DispatchQueue.main.sync { Self.confirmUnverifiedCloudApp(installing: true) }
        }, progress: { [weak self] frac, status in
            DispatchQueue.main.async {
                if let frac { self?.cloudAppProgress = frac }
                self?.cloudAppStatusText = status
            }
        }) { [weak self] result in
            DispatchQueue.main.async {
                self?.cloudAppBusyTitleID = nil
                self?.cloudAppStatusText = nil
                self?.cloudAppProgress = nil
                switch result {
                case .success(let url):
                    self?.message = L.t("Downloaded: ", "Загружено: ") + url.lastPathComponent
                    self?.perform({})
                case .failure(let error):
                    self?.message = FriendlyError.describe(error)
                }
            }
        }
    }

    private static func confirmUnverifiedCloudApp(installing: Bool) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L.t("Unverified cloud app origin", "Происхождение облачного приложения не подтверждено")
        alert.informativeText = L.t(
            "This Mac could not verify who uploaded this app. Continue only if you trust the source.",
            "Этот Mac не смог подтвердить, кто выгрузил приложение. Продолжайте, только если доверяете источнику."
        )
        alert.addButton(withTitle: L.t("Cancel", "Отмена"))
        let proceed = alert.addButton(withTitle: installing
            ? L.t("Install Anyway", "Всё равно установить")
            : L.t("Launch Anyway", "Всё равно запустить"))
        proceed.keyEquivalent = ""
        return alert.runModal() == .alertSecondButtonReturn
    }
    func checkCloudArchive(for entry: LibraryEntry) {
        guard let tid = entry.titleID else {
            reload()
            return
        }
        message = L.t("Checking cloud for \(entry.title)…", "Проверяем облако для «\(entry.title)»…")
        queue.async { [weak self] in
            let apps = CloudAppStore.inspectAllApps(titleID: tid)
            let report: String
            if let first = apps.first {
                let size = ByteCountFormatter.string(fromByteCount: first.sizeBytes, countStyle: .file)
                report = L.t(
                    "Archive found in \(first.providerName) (\(size)). Click the cover to download.",
                    "Архив найден в \(first.providerName) (\(size)). Нажмите на обложку для загрузки."
                )
            } else {
                report = CloudAppStore.diagnoseMissingArchive(titleID: tid)
            }
            let current = (try? LibraryIndex.load()) ?? []
            let built = LibraryStore.buildCardCache(for: current)
            DispatchQueue.main.async {
                self?.entries = current
                self?.cardCache = built.cache
                self?.icons = built.icons
                self?.message = report
            }
        }
    }

    func prepareTrashLocal(_ entry: LibraryEntry) {
        queue.async { [weak self] in
            let url = URL(fileURLWithPath: entry.path)
            let size = (try? FileManager.default.allocatedSizeOfDirectory(at: url)) ?? 0
            let text = ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
            let hasBackup = entry.titleID.map { !CloudAppStore.inspectAllApps(titleID: $0).isEmpty } ?? false
            DispatchQueue.main.async {
                self?.confirmTrashLocalSizeText = text
                self?.confirmTrashLocalHasCloudBackup = hasBackup
                self?.confirmTrashLocalEntry = entry
            }
        }
    }
    func trashLocalApp(_ entry: LibraryEntry) {
        confirmTrashLocalEntry = nil
        perform {
            guard LibraryIndex.detect(entry.path) != nil else { throw LibraryError.invalidApp }
            try FileManager.default.trashItem(at: entry.url, resultingItemURL: nil)
            // If the game is synced/uploaded to cloud, keep it on the shelf as cloud-only (Steam-style).
            let hasCloudArchive = entry.titleID.map { !CloudAppStore.inspectAllApps(titleID: $0).isEmpty } ?? false
            if entry.cloudSynced == true || hasCloudArchive {
                do { try LibraryIndex.editEntry(at: entry.path) { $0.cloudSynced = true } }
                catch LibraryError.notListed {}
            }
            _ = try LibraryIndex.scan()
        } completion: { [weak self] in
            self?.message = L.t("Moved \(entry.title) to Trash (saves kept).", "«\(entry.title)» перемещена в Корзину (сохранения не затронуты).")
        }
    }
    func requestDeleteFromCloud(_ entry: LibraryEntry, provider: CloudProvider) {
        confirmDeleteCloudAppProvider = provider
        confirmDeleteCloudAppProviderName = provider.displayName
        confirmDeleteCloudAppEntry = entry
    }
    func deleteFromCloud(_ entry: LibraryEntry, provider: CloudProvider? = nil) {
        guard let tid = entry.titleID else { return }
        guard cloudAppBusyTitleID == nil else {
            message = L.t("Wait for the current cloud transfer to finish before removing another archive.",
                          "Дождитесь завершения текущей облачной передачи, прежде чем удалять другой архив.")
            return
        }
        let targetProvider = provider ?? confirmDeleteCloudAppProvider
        let providerLabel = targetProvider?.displayName ?? L.t("cloud", "облака")
        cloudAppBusyTitleID = tid
        confirmDeleteCloudAppEntry = nil
        confirmDeleteCloudAppProvider = nil
        confirmDeleteCloudAppProviderName = ""
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                try CloudAppStore.deleteApp(titleID: tid, provider: targetProvider)
                DispatchQueue.main.async {
                    if self?.cloudAppBusyTitleID == tid { self?.cloudAppBusyTitleID = nil }
                    self?.message = L.t("Removed from \(providerLabel)", "Удалено из \(providerLabel)")
                    self?.refreshMetadata()
                }
            } catch {
                DispatchQueue.main.async {
                    if self?.cloudAppBusyTitleID == tid { self?.cloudAppBusyTitleID = nil }
                    self?.message = error.localizedDescription
                }
            }
        }
    }
    func locateApp(for entry: LibraryEntry) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        perform {
            guard let detected = LibraryIndex.detect(url.path) else {
                throw LibraryError.invalidApp
            }
            if let expectedTID = entry.titleID, !expectedTID.isEmpty,
               let actualTID = detected.titleID, actualTID.uppercased() != expectedTID.uppercased() {
                throw NSError(domain: "NativeTactics.Library", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: L.t("Selected app belongs to a different game.", "Выбранное приложение относится к другой игре.")
                ])
            }
            _ = try LibraryIndex.add(url.path)
            _ = try LibraryIndex.scan()
        }
    }
    func scanIfNeeded() { if !hasScanned { scan() } }
    func scan(completion: (() -> Void)? = nil) {
        hasScanned = true
        // Local scan first so a cloud failure cannot hide newly found games.
        perform({ _ = try LibraryIndex.scan() }) { [weak self] in
            CloudSync.automatic { error in
                if let error { self?.cloudMessage = error } else { self?.cloudMessage = nil }
                self?.perform({}, completion: completion)
            }
        }
    }
    func add(_ path: String) { perform { try LibraryIndex.add(path) } }
    func remove(_ entry: LibraryEntry) { perform { try LibraryIndex.remove(entry.path) } }

    func openSavesFolder(for entry: LibraryEntry) {
        guard let saveDir = GameDataPaths.saveDirectory(for: entry) else {
            message = SaveTransfer.TransferError.unsupportedGame.localizedDescription
            return
        }
        try? FileManager.default.createDirectory(at: saveDir, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([saveDir])
    }

    func reportProblem(for entry: LibraryEntry) {
        let fm = FileManager.default
        let gameURL = entry.url
        let candidates = [
            gameURL.appendingPathComponent("Contents/Resources/report/Сообщить о проблеме.app"),
            Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/report/Сообщить о проблеме.app")
        ]
        if let reportApp = candidates.first(where: { fm.fileExists(atPath: $0.path) }) {
            let cfg = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.open([gameURL], withApplicationAt: reportApp, configuration: cfg) { [weak self] _, err in
                if let err {
                    DispatchQueue.main.async {
                        self?.message = L.t("Could not open report helper: \(err.localizedDescription)",
                                            "Не удалось открыть «Сообщить о проблеме»: \(err.localizedDescription)")
                    }
                }
            }
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let res = try DiagnosticReport.collect()
                DispatchQueue.main.async {
                    NSWorkspace.shared.activateFileViewerSelecting([res.zipURL])
                    self?.message = L.t("Diagnostic report saved: \(res.zipURL.lastPathComponent)",
                                        "Отчёт о проблеме сохранён: \(res.zipURL.lastPathComponent)")
                }
            } catch {
                DispatchQueue.main.async {
                    self?.message = L.t("Could not collect diagnostic report: \(error.localizedDescription)",
                                        "Не удалось собрать отчёт: \(error.localizedDescription)")
                }
            }
        }
    }

    func exportSaves(for entry: LibraryEntry) {
        guard let saveDir = GameDataPaths.saveDirectory(for: entry) else {
            message = SaveTransfer.TransferError.unsupportedGame.localizedDescription
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = SaveTransfer.defaultExportFileName(for: entry)
        panel.title = L.t("Export Save", "Экспорт сохранения")
        panel.message = L.t("Save a ZIP backup of «\(entry.title)».", "Сохранить ZIP-копию прогресса «\(entry.title)».")
        guard panel.runModal() == .OK, let dstURL = panel.url else { return }
        queue.async { [weak self] in
            do {
                let count = try SaveTransfer.exportSave(saveDir: saveDir, to: dstURL)
                DispatchQueue.main.async {
                    self?.message = L.t("Exported save (\(count) files): \(dstURL.lastPathComponent)",
                                        "Сохранение экспортировано (файлов: \(count)): \(dstURL.lastPathComponent)")
                    NSWorkspace.shared.activateFileViewerSelecting([dstURL])
                }
            } catch {
                DispatchQueue.main.async { self?.message = FriendlyError.describe(error) }
            }
        }
    }

    func importSaves(for entry: LibraryEntry) {
        guard let saveDir = GameDataPaths.saveDirectory(for: entry) else {
            message = SaveTransfer.TransferError.unsupportedGame.localizedDescription
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.title = L.t("Import Save", "Импорт сохранения")
        panel.message = L.t("Choose a save folder or .zip archive (Switch / JKSV / Checkpoint / Ryujinx). Your current save is backed up automatically.",
                            "Выберите папку сохранения или .zip-архив (Switch / JKSV / Checkpoint / Ryujinx). Текущее сохранение автоматически сохранится в резервную копию.")
        guard panel.runModal() == .OK, let srcURL = panel.url else { return }
        queue.async { [weak self] in
            do {
                let res = try SaveTransfer.importSave(from: srcURL, into: saveDir, entry: entry)
                DispatchQueue.main.async {
                    if res.backupURL != nil {
                        self?.message = L.t("Imported save (\(res.importedFiles) files). Previous save backed up in save-backups.",
                                            "Сохранение импортировано (файлов: \(res.importedFiles)). Предыдущее сохранено в save-backups.")
                    } else {
                        self?.message = L.t("Imported save (\(res.importedFiles) files).",
                                            "Сохранение импортировано (файлов: \(res.importedFiles)).")
                    }
                    self?.refreshMetadata()
                }
                if CloudSync.status().enabled {
                    CloudSync.automatic(direction: "push", title: entry.titleID) { err in
                        if let err { DispatchQueue.main.async { self?.cloudMessage = err } }
                    }
                }
            } catch {
                DispatchQueue.main.async { self?.message = FriendlyError.describe(error) }
            }
        }
    }
    func play(_ entry: LibraryEntry) { play(entry.path) }
    func play(_ path: String, open: ((URL) -> Bool)? = nil, confirmUnverified: (() -> Bool)? = nil,
              completion: (() -> Void)? = nil) {
        // Capture listed metadata by path equality on main; symlink resolve happens on the library queue.
        let entriesSnap = entries
        queue.async { [weak self] in
            guard let self else { return }
            let norm = LibraryIndex.normalized(path)
            let listedSnapshot = entriesSnap.first(where: { LibraryIndex.normalized($0.path) == norm || $0.path == path })
            let expectedBundle = listedSnapshot?.bundleID
            let expectedEngine = listedSnapshot?.engine
            let expectedTitle = listedSnapshot?.titleID
            // Bundle verification off the main thread (detect already covers nxnative staticCheck).
            guard let verified = LibraryIndex.verifiedEntry(for: path, expectedBundleID: expectedBundle,
                                                            expectedEngine: expectedEngine,
                                                            expectedTitleID: expectedTitle) else {
                DispatchQueue.main.async { self.message = LibraryError.invalidApp.localizedDescription; completion?() }
                return
            }
            let syncTitle = verified.titleID ?? expectedTitle
            let cloudOn = CloudSync.status().enabled
            if cloudOn {
                // Second verify only after a real pull; a cloud error must warn rather than block playing a verified local app.
                CloudSync.automatic(direction: "pull", title: syncTitle) { error in
                    if let error {
                        DispatchQueue.main.async { self.cloudMessage = error }
                    }
                    self.queue.async {
                        self.openAfterVerify(path: verified.path, expectedBundleID: verified.bundleID,
                                             expectedEngine: verified.engine, expectedTitleID: verified.titleID,
                                             titleID: syncTitle, reverify: true, open: open,
                                             confirmUnverified: confirmUnverified, completion: completion)
                    }
                }
            } else {
                // Cloud off — already verified once; do not check the bundle a second time.
                self.openAfterVerify(path: verified.path, expectedBundleID: verified.bundleID,
                                     expectedEngine: verified.engine, expectedTitleID: verified.titleID,
                                     titleID: syncTitle, reverify: false, open: open,
                                     confirmUnverified: confirmUnverified, completion: completion)
            }
        }
    }
    private func openAfterVerify(path: String, expectedBundleID: String?, expectedEngine: String?,
                                 expectedTitleID: String?, titleID: String?, reverify: Bool,
                                 open: ((URL) -> Bool)?, confirmUnverified: (() -> Bool)?, completion: (() -> Void)?) {
        // Still on library queue; open itself must run on main.
        let launchPath: String
        let launchTitleID: String?
        if reverify {
            guard let still = LibraryIndex.verifiedEntry(for: path, expectedBundleID: expectedBundleID,
                                                         expectedEngine: expectedEngine,
                                                         expectedTitleID: expectedTitleID) else {
                DispatchQueue.main.async { self.message = LibraryError.invalidApp.localizedDescription; completion?() }
                return
            }
            launchPath = still.path
            launchTitleID = titleID ?? still.titleID
        } else {
            // First-phase verify already succeeded; skip a redundant detect when cloud pull did not run.
            launchPath = path
            launchTitleID = titleID ?? expectedTitleID
        }
        let pendingKey = LibraryIndex.normalized(launchPath)
        let pendingTitle = launchTitleID ?? ""
        DispatchQueue.main.async {
            let lockFD: Int32
            do {
                lockFD = try CloudSync.acquireSyncLock(blocking: false)
            } catch {
                self.message = FriendlyError.describe(error)
                completion?()
                return
            }
            let url = URL(fileURLWithPath: launchPath)
            let listedOrigin = (try? LibraryIndex.load())?.first { $0.path == pendingKey }?.cloudOriginUnverified
            if listedOrigin == true || CloudAppStore.hasUnverifiedOrigin(at: url) {
                guard confirmUnverified?() ?? Self.confirmUnverifiedCloudApp(installing: false) else {
                    close(lockFD)
                    completion?()
                    return
                }
            }
            self.pending[pendingKey] = pendingTitle
            let finish: (Bool) -> Void = { success in
                close(lockFD)
                guard success else {
                    self.pending.removeValue(forKey: pendingKey)
                    self.message = LibraryError.launchFailed.localizedDescription
                    completion?()
                    return
                }
                self.message = nil
                self.queue.async {
                    if let entries = try? LibraryIndex.load(), !entries.contains(where: { $0.path == launchPath }) {
                        _ = try? LibraryIndex.add(launchPath)
                    }
                    try? LibraryIndex.played(launchPath)
                    let entries = (try? LibraryIndex.load()) ?? []
                    let built = LibraryStore.buildCardCache(for: entries)
                    DispatchQueue.main.async {
                        self.entries = entries
                        self.cardCache = built.cache
                        self.icons = built.icons
                        completion?()
                    }
                }
            }
            if let open {
                finish(open(url))
            } else {
                let targetStd = url.standardizedFileURL
                if let running = NSWorkspace.shared.runningApplications.first(where: { $0.bundleURL?.standardizedFileURL == targetStd }) {
                    running.activate(options: [])
                    finish(true)
                    return
                }
                let cfg = NSWorkspace.OpenConfiguration()
                NSWorkspace.shared.openApplication(at: url, configuration: cfg) { app, _ in
                    if app != nil {
                        DispatchQueue.main.async { finish(true) }
                        return
                    }
                    // Recover from macOS LaunchServices -10810 after ad-hoc re-signing by re-registering the bundle once.
                    DispatchQueue.global(qos: .userInitiated).async {
                        let lsreg = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
                        if FileManager.default.isExecutableFile(atPath: lsreg) {
                            _ = Sh.run([lsreg, "-f", url.path], onLine: { _ in })
                        }
                        DispatchQueue.main.async {
                            NSWorkspace.shared.openApplication(at: url, configuration: cfg) { retryApp, _ in
                                DispatchQueue.main.async { finish(retryApp != nil) }
                            }
                        }
                    }
                }
            }
        }
    }
}
