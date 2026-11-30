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
    var hidden = false
    /// Present when this row came from (or was refreshed by) cloud `library.json`.
    var cloudSynced: Bool? = nil
    var id: String { path }
    var missing: Bool { !FileManager.default.fileExists(atPath: path) }
    var url: URL { URL(fileURLWithPath: path) }
    var icon: NSImage { NSWorkspace.shared.icon(forFile: path) }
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
        var roots = [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")]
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
    private static func change(_ edit: (inout [LibraryEntry]) throws -> Void) throws -> [LibraryEntry] {
        lock.lock(); defer { lock.unlock() }
        var entries = try loadUnlocked(); try edit(&entries); try saveUnlocked(entries); return try loadUnlocked()
    }
    @discardableResult
    static func add(_ path: String, titleID: String? = nil) throws -> [LibraryEntry] {
        guard var entry = detect(path) else { throw LibraryError.invalidApp }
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
        return try change { entries in
            if let i = entries.firstIndex(where: { $0.path == entry.path }) {
                entry.addedAt = entries[i].addedAt; entry.lastPlayed = entries[i].lastPlayed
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
                entry.addedAt = entries[i].addedAt
                entry.lastPlayed = entries[i].lastPlayed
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
    @discardableResult
    static func scan() throws -> [LibraryEntry] {
        let found = discover()
        return try change { entries in
            // Keep hidden tombstones and cloud-synced shelf rows even when the .app is absent on this Mac.
            entries.removeAll { !$0.hidden && $0.missing && $0.cloudSynced != true }
            for var entry in found {
                if let i = entries.firstIndex(where: { $0.path == entry.path }) {
                    entry.addedAt = entries[i].addedAt; entry.lastPlayed = entries[i].lastPlayed
                    entry.hidden = entries[i].hidden; entry.titleID = entry.titleID ?? entries[i].titleID
                    entry.engine = entry.engine ?? entries[i].engine
                    entry.cloudSynced = entries[i].cloudSynced
                    entries[i] = entry
                } else if let i = entries.firstIndex(where: { existing in
                    guard existing.missing, existing.cloudSynced == true, existing.hidden == false else { return false }
                    let eng = CloudSync.normalizedEngine(existing.engine)
                    let foundEng = CloudSync.normalizedEngine(entry.engine)
                    guard eng == foundEng else { return false }
                    if existing.bundleID == entry.bundleID { return true }
                    return existing.titleID != nil && existing.titleID == entry.titleID
                }) {
                    // Link a discovered local .app onto a cloud-only shelf row (no duplicate).
                    entry.addedAt = entries[i].addedAt
                    entry.lastPlayed = entries[i].lastPlayed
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
        let path = normalized(path)
        try change { entries in
            guard let i = entries.firstIndex(where: { $0.path == path }) else { throw LibraryError.notListed }
            entries[i].lastPlayed = Date()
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
    @Published var showHidden = false
    @Published var dockEntry: LibraryEntry?
    @Published var confirmDock = false
    @Published var achievementsTitle: String?
    @Published var cloudAppBusyTitleID: String? = nil
    @Published var cloudAppBusyIsUpload: Bool = false
    @Published var cloudAppStatusText: String? = nil
    @Published var cloudAppProgress: Double? = nil
    @Published var availableCloudProviders: [CloudProvider] = []
    @Published var confirmUploadEntry: LibraryEntry? = nil
    @Published var confirmUploadProvider: CloudProvider? = nil
    @Published var confirmUploadAllProviders: Bool = false
    @Published var confirmUploadProviderName: String = ""
    @Published var confirmUploadSizeText: String = ""
    @Published var confirmDeleteCloudAppEntry: LibraryEntry? = nil
    @Published var confirmDeleteCloudAppProvider: CloudProvider? = nil
    @Published var confirmDeleteCloudAppProviderName: String = ""
    @Published var confirmTrashLocalEntry: LibraryEntry? = nil
    @Published var confirmTrashLocalSizeText: String = ""
    @Published var scanning = false
    private var observers: [NSObjectProtocol] = []
    private var launched: [pid_t: String] = [:]
    private var pending: [String: String] = [:]
    var pendingCountForTest: Int { pending.count }
    init() {
        let nc = NSWorkspace.shared.notificationCenter
        observers.append(nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let self, let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, let path = app.bundleURL?.path else { return }
            // Resolve symlink / normalize off the main thread.
            self.queue.async {
                let key = LibraryIndex.normalized(path)
                DispatchQueue.main.async {
                    guard let title = self.pending.removeValue(forKey: key) else { return }
                    self.launched[app.processIdentifier] = title
                }
            }
        })
        observers.append(nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let self, let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, let title = self.launched.removeValue(forKey: app.processIdentifier) else { return }
            CloudSync.automatic(direction: "push", title: title.isEmpty ? nil : title) { [weak self] _ in
                self?.refreshMetadata()
            }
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
            let cloudOnly = missing && entry.cloudSynced == true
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
                cloudStatusByProvider: statusByProvider
            )
            if !missing {
                icons[entry.path] = NSWorkspace.shared.icon(forFile: entry.path)
            } else if let tid = entry.titleID, let cloudIcon = CloudAppStore.loadCloudIcon(titleID: tid) {
                icons[entry.path] = cloudIcon
            }
        }
        return (cache, icons)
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
    func uploadToCloud(_ entry: LibraryEntry, provider: CloudProvider? = nil) {
        guard let tid = entry.titleID else { return }
        let chosen = provider ?? confirmUploadProvider
        let uploadAll = (provider == nil) && confirmUploadAllProviders
        let allList = availableCloudProviders
        cloudAppBusyTitleID = tid
        cloudAppBusyIsUpload = true
        cloudAppProgress = 0.01
        cloudAppStatusText = L.t("Preparing upload…", "Подготовка выгрузки…")
        confirmUploadEntry = nil
        confirmUploadProvider = nil
        confirmUploadAllProviders = false
        let onProgress: (Double?, String) -> Void = { [weak self] frac, status in
            DispatchQueue.main.async {
                if let frac { self?.cloudAppProgress = frac }
                self?.cloudAppStatusText = status
            }
        }
        let onDone: (Result<String, Error>) -> Void = { [weak self] result in
            DispatchQueue.main.async {
                self?.cloudAppBusyTitleID = nil
                self?.cloudAppBusyIsUpload = false
                self?.cloudAppStatusText = nil
                self?.cloudAppProgress = nil
                switch result {
                case .success(let providerName):
                    self?.message = L.t(
                        "Uploaded to \(providerName) (Native Tactics/Apps). Background upload to cloud is handled by the cloud client.",
                        "Сохранено в \(providerName) (Native Tactics/Apps). Фоновая отправка в облако выполняется клиентом облака."
                    )
                    self?.refreshMetadata()
                case .failure(let error):
                    self?.message = FriendlyError.describe(error)
                }
            }
        }
        if uploadAll && allList.count >= 2 {
            CloudAppStore.uploadAppToAll(entry: entry, providers: allList, progress: onProgress, completion: onDone)
        } else {
            CloudAppStore.uploadApp(entry: entry, provider: chosen, progress: onProgress, completion: onDone)
        }
    }
    func downloadFromCloud(_ entry: LibraryEntry, provider: CloudProvider? = nil, replaceExisting: Bool = false) {
        guard let tid = entry.titleID else { return }
        let effectiveProvider = provider ?? cardCache[entry.path]?.cloudApp?.provider
        cloudAppBusyTitleID = tid
        cloudAppBusyIsUpload = false
        cloudAppProgress = 0.01
        cloudAppStatusText = L.t("Starting download…", "Начало загрузки…")
        let dest = replaceExisting
            ? entry.url.deletingLastPathComponent()
            : URL(fileURLWithPath: Prefs.outputDir ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path)
        CloudAppStore.downloadApp(entry: entry, destinationDir: dest, provider: effectiveProvider, replaceExisting: replaceExisting, progress: { [weak self] frac, status in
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
    func prepareTrashLocal(_ entry: LibraryEntry) {
        queue.async { [weak self] in
            let url = URL(fileURLWithPath: entry.path)
            let size = (try? FileManager.default.allocatedSizeOfDirectory(at: url)) ?? 0
            let text = ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
            DispatchQueue.main.async {
                self?.confirmTrashLocalSizeText = text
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
                var entries = try LibraryIndex.load()
                if let i = entries.firstIndex(where: { $0.path == entry.path }) {
                    entries[i].cloudSynced = true
                    try LibraryIndex.save(entries)
                }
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
                    self?.cloudAppBusyTitleID = nil
                    self?.message = L.t("Removed from \(providerLabel)", "Удалено из \(providerLabel)")
                    self?.refreshMetadata()
                }
            } catch {
                DispatchQueue.main.async {
                    self?.cloudAppBusyTitleID = nil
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
                let res = try SaveTransfer.importSave(from: srcURL, into: saveDir)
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
    func play(_ path: String, open: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) }, completion: (() -> Void)? = nil) {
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
                // Second verify only after a real pull.
                CloudSync.automatic(direction: "pull", title: syncTitle) { error in
                    if let error {
                        DispatchQueue.main.async { self.message = error; completion?() }
                        return
                    }
                    self.queue.async {
                        self.openAfterVerify(path: verified.path, expectedBundleID: verified.bundleID,
                                             expectedEngine: verified.engine, expectedTitleID: verified.titleID,
                                             titleID: syncTitle, reverify: true, open: open, completion: completion)
                    }
                }
            } else {
                // Cloud off — already verified once; do not check the bundle a second time.
                self.openAfterVerify(path: verified.path, expectedBundleID: verified.bundleID,
                                     expectedEngine: verified.engine, expectedTitleID: verified.titleID,
                                     titleID: syncTitle, reverify: false, open: open, completion: completion)
            }
        }
    }
    private func openAfterVerify(path: String, expectedBundleID: String?, expectedEngine: String?,
                                 expectedTitleID: String?, titleID: String?, reverify: Bool,
                                 open: @escaping (URL) -> Bool, completion: (() -> Void)?) {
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
            self.pending[pendingKey] = pendingTitle
            guard open(URL(fileURLWithPath: launchPath)) else {
                self.pending.removeValue(forKey: pendingKey)
                self.message = LibraryError.launchFailed.localizedDescription
                completion?()
                return
            }
            self.message = nil
            self.queue.async {
                let path = launchPath
                if let entries = try? LibraryIndex.load(), !entries.contains(where: { $0.path == path }) {
                    _ = try? LibraryIndex.add(path)
                }
                try? LibraryIndex.played(path)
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
    }
}
