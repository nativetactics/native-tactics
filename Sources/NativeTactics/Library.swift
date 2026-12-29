import Foundation
import AppKit
import Darwin
import ImageIO
import CoreServices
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
    /// Local row lifetime, independent of path reuse and whole-second dates.
    /// Older rows decode as nil and continue to use their existing metadata.
    var localCardID: UUID? = nil
    var id: String { path }
    var isFavorite: Bool { favorite == true }
    var missing: Bool { !FileManager.default.fileExists(atPath: path) }
    var url: URL { URL(fileURLWithPath: path) }
    var icon: NSImage { NSWorkspace.shared.icon(forFile: path) }

    // A session measures time in the app, including in-game menus. Never infer a save clock.
    mutating func addSession(seconds: TimeInterval, endedAt: Date) {
        guard seconds.isFinite, seconds >= 5 else { return }
        let total = (playTimeSeconds ?? 0) + seconds
        guard total.isFinite else { return }
        playTimeSeconds = total
        lastPlayed = max(lastPlayed ?? endedAt, endedAt)
    }

    fileprivate mutating func preserveShelfMetadata(from previous: LibraryEntry) {
        localCardID = previous.localCardID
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
        guard let seconds, seconds >= 60, seconds / 60 < Double(Int.max) else { return nil }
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
    case invalidApp, notListed, launchFailed, appChanged, ambiguousPath
    var errorDescription: String? {
        switch self {
        case .invalidApp: return L.t("Choose a game app built by Native Tactics.", "Выберите приложение игры, собранное в Native Tactics.")
        case .ambiguousPath: return L.t("Several cards point to the same folder. Check the library, including hidden games.",
                                        "Несколько карточек ведут к одной папке. Проверьте библиотеку, включая скрытые игры.")
        case .appChanged: return L.t("The app changed or is no longer available. Refresh the library and try again.",
                                    "Приложение изменилось или недоступно. Обновите библиотеку и повторите попытку.")
        case .notListed: return L.t("This app is not in the library.", "Этого приложения нет в библиотеке.")
        case .launchFailed: return L.t("The game could not be opened.", "Не удалось открыть игру.")
        }
    }
}

/// One main-queue stream for explicitly chosen local folders, only while the shelf is visible.
final class ShelfFolderMonitor {
    private var stream: FSEventStreamRef?
    private var pending: DispatchWorkItem?
    private var notify: (() -> Void)?

    static func localFolder(_ url: URL) -> Bool {
        guard url.isFileURL, url.path != "/", !url.lastPathComponent.hasPrefix("."),
              url.pathExtension.lowercased() != "app",
              let v = try? url.resourceValues(forKeys: [.volumeIsLocalKey, .isDirectoryKey, .isSymbolicLinkKey])
        else { return false }
        return v.volumeIsLocal == true && v.isDirectory == true && v.isSymbolicLink != true
    }

    private func schedule() {
        pending?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.notify?() }
        pending = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: item)
    }

    @discardableResult
    func start(_ urls: [URL], changed: @escaping ([URL]) -> Void) -> Bool {
        stop()
        let local = urls.filter(Self.localFolder)
        guard !local.isEmpty else { return false }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let flags = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagIgnoreSelf
        guard let s = FSEventStreamCreate(nil, { _, ptr, _, _, _, _ in
            if let ptr { Unmanaged<ShelfFolderMonitor>.fromOpaque(ptr).takeUnretainedValue().schedule() }
        }, &context, local.map(\.path) as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.35,
           FSEventStreamCreateFlags(flags)) else { return false }
        FSEventStreamSetDispatchQueue(s, .main)
        guard FSEventStreamStart(s) else {
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
            return false
        }
        stream = s
        notify = { changed(local) }
        schedule()
        return true
    }

    func stop() {
        pending?.cancel()
        pending = nil
        notify = nil
        if let s = stream {
            FSEventStreamStop(s)
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
            stream = nil
        }
    }

    deinit { stop() }
}

/// Captured when a library card is pressed. A direct launch from the build wizard
/// can be unlisted, so it deliberately has no shelf request.
final class ShelfRequest {
    let entry: LibraryEntry
    private let root: RootIdentity
    private let info: Stamp

    private struct Stamp: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let seconds: Int
        let nanos: Int

        init?(_ app: URL) {
            var st = stat()
            guard lstat(app.appendingPathComponent("Contents/Info.plist").path, &st) == 0,
                  (st.st_mode & S_IFMT) == S_IFREG else { return nil }
            device = st.st_dev
            inode = st.st_ino
            size = st.st_size
            seconds = st.st_ctimespec.tv_sec
            nanos = st.st_ctimespec.tv_nsec
        }
    }

    init?(_ pressed: LibraryEntry) {
        guard let id = try? RootIdentity.of(pressed.url), let info = Stamp(pressed.url) else { return nil }
        entry = pressed
        root = id
        self.info = info
    }

    func appMatches() -> Bool {
        (try? RootIdentity.of(entry.url)) == root && Stamp(entry.url) == info
    }

    static func sameCard(_ a: LibraryEntry, _ b: LibraryEntry) -> Bool {
        // library.json stores dates to whole seconds. Ignore favourites, ordering and play statistics.
        ShelfSnapshot.Target(a) == ShelfSnapshot.Target(b) && a.title == b.title && a.hidden == b.hidden &&
        a.addedAt.timeIntervalSince1970.rounded(.down) == b.addedAt.timeIntervalSince1970.rounded(.down) &&
        (a.cloudOriginUnverified == true) == (b.cloudOriginUnverified == true)
    }

    func matches(_ rows: [LibraryEntry]) -> Bool {
        guard let row = ShelfSnapshot.unique(entry.path, in: rows) else { return false }
        return Self.sameCard(entry, row)
    }

    /// Reject a second path to the same folder even if that card is hidden.
    func check(_ rows: [LibraryEntry], endingSession: Bool = false) throws {
        guard var current = ShelfSnapshot.unique(entry.path, in: rows) else { throw LibraryError.appChanged }
        // Hiding a running game must not erase the session. Only compare a copy,
        // never change the actual visibility or relax launch checks.
        if endingSession { current.hidden = entry.hidden }
        guard Self.sameCard(entry, current), appMatches() else { throw LibraryError.appChanged }
        for row in rows where row.path != entry.path && (try? RootIdentity.of(row.url.resolvingSymlinksInPath())) == root {
            throw LibraryError.ambiguousPath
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
    /// The chosen folder already exists. Resolve it before appending the new bundle name.
    static func canMoveBundle(_ source: URL, into folder: URL) throws -> Bool {
        var relationship = FileManager.URLRelationship.other
        try FileManager.default.getRelationship(&relationship, ofDirectoryAt: source.resolvingSymlinksInPath(),
                                                toItemAt: folder.resolvingSymlinksInPath())
        return relationship == .other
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
        let entry = LibraryEntry(path: path, title: title, bundleID: id, titleID: titleID, engine: "macnativegames")
        // A refresh or a Play action can race a copy before the observer fires.
        if let selected = UserDefaults.standard.stringArray(forKey: "shelf.selectedLocalFolders"), !selected.isEmpty {
            let folder = app.deletingLastPathComponent()
            if selected.contains(folder.path) || selected.contains(folder.deletingLastPathComponent().path) {
                guard readyForShelf(entry) else { return nil }
            }
        }
        return entry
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
    static func discover(in roots: [URL] = LibraryIndex.roots) -> [LibraryEntry] {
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
    /// Converts a path inside `root` into a portable relative path (e.g. `Games/Foo.app`).
    static func relativize(_ path: String, to root: URL) -> String {
        let stdPath = URL(fileURLWithPath: path).standardizedFileURL.path
        let stdRoot = root.standardizedFileURL.path
        let prefix = stdRoot.hasSuffix("/") ? stdRoot : stdRoot + "/"
        if stdPath.hasPrefix(prefix) {
            return String(stdPath.dropFirst(prefix.count))
        }
        return path
    }

    /// Resolves a stored relative path against `root`; absolute paths are returned unchanged.
    static func resolve(_ storedPath: String, relativeTo root: URL) -> String {
        if storedPath.hasPrefix("/") { return storedPath }
        return root.appendingPathComponent(storedPath).standardizedFileURL.path
    }

    private static func loadUnlocked() throws -> [LibraryEntry] {
        guard FileManager.default.fileExists(atPath: url.path) else {
            preservedLegacySyncTitles = []
            return []
        }
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let rootDir = Paths.support
        func resolvePaths(_ rows: [LibraryEntry]) -> [LibraryEntry] {
            rows.map { row in
                var copy = row
                copy.path = resolve(row.path, relativeTo: rootDir)
                return copy
            }
        }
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
            return resolvePaths(entries)
        }
        preservedLegacySyncTitles = []
        return resolvePaths(try decoder.decode([LibraryEntry].self, from: data))
    }
    private static func saveUnlocked(_ entries: [LibraryEntry]) throws {
        let rootDir = Paths.support
        let portableEntries: [LibraryEntry] = entries.map { row in
            var copy = row
            copy.path = relativize(row.path, to: rootDir)
            return copy
        }
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let entryData = try encoder.encode(portableEntries)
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
    /// Commit already validated incoming rows against current local activity.
    /// No I/O to the cloud provider, app lookup or UI callback under this lock.
    static func mergePulled(_ incoming: [LibraryEntry], preserving titles: Set<String>,
                            pass: CloudSync.LibraryPass? = nil) throws -> [LibraryEntry] {
        func matches(_ local: LibraryEntry, _ row: LibraryEntry) -> Bool {
            CloudSync.normalizedEngine(local.engine) == CloudSync.normalizedEngine(row.engine) &&
                (local.bundleID == row.bundleID || (row.titleID != nil && local.titleID == row.titleID))
        }
        func sameLifetime(_ a: LibraryEntry, _ b: LibraryEntry) -> Bool {
            guard a.localCardID == b.localCardID, a.bundleID == b.bundleID, a.titleID == b.titleID,
                  CloudSync.normalizedEngine(a.engine) == CloudSync.normalizedEngine(b.engine) else { return false }
            // Older indexes lack a UUID. A new local insertion always has one.
            return a.localCardID != nil || (a.path == b.path && a.addedAt == b.addedAt && a.title == b.title)
        }
        lock.lock(); defer { lock.unlock() }
        var entries = try loadUnlocked()
        // Check the whole batch before the first append. A stale push must not publish a partial index.
        let localCount = entries.count
        if let observed = pass?.observed, observed != entries {
            for row in incoming {
                let relevant: (LibraryEntry) -> Bool = { $0.path == row.path || matches($0, row) }
                guard observed.lazy.filter(relevant).elementsEqual(entries.lazy.filter(relevant), by: sameLifetime)
                else {
                    pass?.conflicted = true
                    throw CloudError.changed
                }
            }
        }
        for row in incoming {
            let engine = CloudSync.normalizedEngine(row.engine)
            if let i = entries.firstIndex(where: { matches($0, row) }) {
                entries[i].lastPlayed = [entries[i].lastPlayed, row.lastPlayed].compactMap { $0 }.max()
                entries[i].hidden = entries[i].hidden || row.hidden
                if entries[i].engine == nil { entries[i].engine = engine }
                entries[i].cloudSynced = true
            } else {
                entries.append(LibraryEntry(path: row.path, title: row.title, bundleID: row.bundleID,
                    titleID: row.titleID, engine: engine, lastPlayed: row.lastPlayed,
                    hidden: row.hidden, cloudSynced: true, localCardID: UUID()))
            }
        }
        let previous = preservedLegacySyncTitles
        for id in titles where id.count == 16 && id.allSatisfy(\.isHexDigit) {
            preservedLegacySyncTitles.insert(id.uppercased())
        }
        do { try saveUnlocked(entries) }
        catch {
            preservedLegacySyncTitles = previous
            throw error
        }
        // Only our own inserts extend the baseline. Adopting concurrent edits here
        // would hide a replacement from the next provider or the final bridge.
        if entries.count > localCount {
            pass?.observed?.append(contentsOf: entries.dropFirst(localCount))
        }
        return entries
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
            } else {
                entry.localCardID = UUID()
                entries.append(entry)
            }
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
    // Native hosts have already passed the module, launcher and image checks in detect().
    // Older launchers can be recognized by their plist before their runtime has been copied.
    static func readyForShelf(_ entry: LibraryEntry) -> Bool {
        if entry.engine == "nxnative" { return true }
        let app = URL(fileURLWithPath: entry.path)
        let plist = app.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              let exe = info["CFBundleExecutable"] as? String, ["NativeTactics","SwitchToMac"].contains(exe)
        else { return false }
        func ready(_ name: String) -> Bool {
            let item = app.appendingPathComponent("Contents/" + name)
            guard let v = try? item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                  v.isRegularFile == true, v.isSymbolicLink != true, (v.fileSize ?? 0) > 0 else { return false }
            return FileManager.default.isExecutableFile(atPath: item.path)
        }
        return ready("MacOS/" + exe) && ["Resources/runtime/build/stm-native", "Resources/totk/build/stm-native",
                                         "Resources/totk/build/totk-native"].contains(where: ready)
    }

    static func scan(watched: [URL]? = nil) throws -> [LibraryEntry] {
        let found = watched.map { discover(in: $0).filter(readyForShelf) } ?? discover()
        return try change { entries in
            // Missing apps on disconnected volumes still belong on the shelf, like cloud rows and tombstones.
            if watched == nil { entries.removeAll { !$0.hidden && $0.cloudSynced != true && $0.missing && !$0.isExternalVolumeOffline } }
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
                    entry.localCardID = UUID()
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
    @discardableResult
    static func updateActivity(for request: ShelfRequest, endingSession: Bool = false,
                               _ update: (inout LibraryEntry) -> Void) throws -> [LibraryEntry] {
        try change(reloadAfterSave: false) { rows in
            try request.check(rows, endingSession: endingSession)
            guard let index = rows.firstIndex(where: { $0.path == request.entry.path }) else {
                throw LibraryError.notListed
            }
            update(&rows[index])
        }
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
    var cloudBatchTargets: [BatchCloudTarget] = []
    var cloudStatusByProvider: [CloudProvider: CloudAppSyncStatus] = [:]
    var engineUpdate: EngineUpdateReport? = nil
    var romfsOverlayState: RomfsOverlayState = .empty
    var isExternalOffline: Bool = false
    var externalVolumeName: String? = nil
    var hasCustomCover = false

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
    var hasDifferentCloud: Bool {
        cloudStatusByProvider.values.contains { $0.isDifferent }
    }
    var hasUnverifiedCloud: Bool {
        cloudApps.contains { app in
            guard let st = cloudStatusByProvider[app.provider] else { return true }
            return st.isUnverified
        }
    }
    var differentCloudProviders: [CloudProvider] {
        cloudApps.map(\.provider).filter { cloudStatusByProvider[$0]?.isDifferent == true }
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
        case .mostPlayed: return L.t("Total session time", "По времени сеансов")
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

/// Evidence of an unused title in a readable File Provider directory, never inferred
/// from the absence of a parsed manifest. Recheck these identities at dispatch.
struct BatchCloudTarget: Equatable {
    struct Root: Equatable {
        let path: String
        let identity: RootIdentity
    }
    struct Listing {
        let provider: CloudProvider
        let roots: [Root]
        let names: [String]
    }
    let provider: CloudProvider
    let roots: [Root]
    let source: RootIdentity
    let titleID: String

    var approval: CloudAppStore.UploadApproval? {
        guard let root = roots.first else { return nil }
        return .init(path: root.path, anchorPath: root.path, anchor: root.identity,
                     source: source, transport: [], previous: nil)
    }

    static func scan() -> [Listing] {
        // A separate rclone remote is not represented by the local directory listing.
        guard RcloneCloudBackend.configuredRemote() == nil else { return [] }
        let dirs = CloudSync.appsDirectories()
        return CloudProvider.allCases.compactMap { provider in
            let paths = dirs.filter { $0.provider == provider }.map(\.dir)
            guard paths.first?.lastPathComponent == "Apps" else { return nil }
            var roots: [Root] = []
            var names: [String] = []
            do {
                for url in paths { // Include any legacy sibling exposed by appsDirectories().
                    try CloudGate.noLinks(url)
                    let identity = try RootIdentity.of(url)
                    let files = try FileManager.default.contentsOfDirectory(atPath: url.path)
                    guard try RootIdentity.of(url) == identity else { return nil }
                    roots.append(Root(path: url.path, identity: identity))
                    names += files.map { $0.uppercased() }
                }
            } catch { return nil }
            return Listing(provider: provider, roots: roots, names: names)
        }
    }

    static func vacant(for entry: LibraryEntry, in snapshot: [Listing]) -> [Self] {
        guard !entry.hidden, let tid = entry.titleID?.uppercased(), CloudGate.title(tid),
              !snapshot.isEmpty, let source = try? RootIdentity.of(entry.url) else { return [] }
        return snapshot.compactMap { item in
            // Icons are shared separately. Include malformed manifests, parts and placeholders.
            guard !item.names.contains(where: {
                $0.contains(tid) && $0 != "\(tid).ICON.PNG" && $0 != ".\(tid).ICON.PNG.ICLOUD"
            }) else { return nil }
            return Self(provider: item.provider, roots: item.roots, source: source, titleID: tid)
        }
    }
}

/// Bind an explicit upload to the routes shown in its confirmation dialog.
struct IndividualCloudTarget: Equatable {
    let provider: CloudProvider
    let path: String
    let anchor: BatchCloudTarget.Root
    let source: RootIdentity
    let archives: [CloudAppInfo]
    let transport: [String]

    var approval: CloudAppStore.UploadApproval {
        let current = archives.first { URL(fileURLWithPath: $0.archivePath).deletingLastPathComponent().path == path }
        return .init(path: path, anchorPath: anchor.path, anchor: anchor.identity,
                     source: source, transport: transport, previous: current)
    }

    static func scan(for entry: LibraryEntry) -> [Self] {
        guard let tid = entry.titleID?.uppercased(), CloudGate.title(tid),
              let source = try? RootIdentity.of(entry.url) else { return [] }
        let dirs = CloudSync.appsDirectories()
        let archives = CloudAppStore.inspectAllApps(titleID: tid)
        let transfer = RcloneCloudBackend.configuredTransfer()
        var seen = Set<CloudProvider>()
        return dirs.compactMap { provider, dir in
            // uploadTargets uses only the first directory of each provider.
            guard seen.insert(provider).inserted else { return nil }
            // A first upload can create Apps. Pin the nearest existing parent in that case.
            var anchor = dir
            var st = stat()
            while lstat(anchor.path, &st) != 0 {
                guard errno == ENOENT, anchor.path != "/" else { return nil }
                anchor.deleteLastPathComponent()
            }
            guard anchor.path != "/", (try? CloudGate.noLinks(dir)) != nil,
                  let id = try? RootIdentity.of(anchor) else { return nil }
            var transport: [String] = []
            if let t = transfer, RcloneCloudBackend.shouldUseRclone(for: provider, backendType: t.backendType) {
                transport = [t.binaryPath, t.backendType, t.remote]
            }
            return Self(provider: provider, path: dir.path,
                        anchor: .init(path: anchor.path, identity: id), source: source,
                        archives: archives.filter { $0.provider == provider }, transport: transport)
        }
    }
}

struct QueuedCloudUpload {
    let entry: LibraryEntry
    var batchTargets: [BatchCloudTarget]? = nil
    var individualTargets: [IndividualCloudTarget] = []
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
    private var openingCard: ShelfRequest?
    @Published var entries: [LibraryEntry] = [] {
        didSet {
            // Once lost, a card cannot reclaim an older click, even if it reappears.
            if let openingCard, !openingCard.matches(entries) { self.openingCard = nil }
            if let remembered = searchSelection, remembered.resolve(in: entries, showHidden: showHidden, filter: platformFilter) == nil {
                searchSelection = nil
            }
            if let back = clippedDown, ShelfSnapshot.resolve(back.from, in: entries) == nil {
                clippedDown = nil
            }
            if selection != nil && ShelfSnapshot.restored(selection, from: oldValue, to: entries) == nil {
                selection = nil
            }
            if hoveredPath != nil && ShelfSnapshot.restored(hoveredPath, from: oldValue, to: entries) == nil {
                hoveredPath = nil
            }
        }
    }
    @Published var cardCache: [String: LibraryCardCache] = [:]
    @Published var icons: [String: NSImage] = [:]
    @Published var message: String?
    @Published var cloudMessage: String?
    // Only a clipped Down needs memory. Explicit selection (including a repeated click) clears it.
    private var clippedDown: (from: ShelfSnapshot.Target, to: ShelfSnapshot.Target, index: Int, count: Int)?
    // A temporary query can hide an item. Never retarget it by row or path alone.
    private struct SearchSelection {
        let target: ShelfSnapshot.Target
        let name: String

        init(_ entry: LibraryEntry) {
            target = ShelfSnapshot.Target(entry)
            name = entry.title
        }

        func resolve(in entries: [LibraryEntry], showHidden: Bool, filter: LibraryPlatformFilter) -> LibraryEntry? {
            guard let item = ShelfSnapshot.unique(target.path, in: entries),
                  ShelfSnapshot.Target(item) == target, item.title == name,
                  showHidden || !item.hidden, filter.matches(item) else { return nil }
            return item
        }
    }
    private var searchSelection: SearchSelection?
    @Published var selection: String? {
        didSet {
            clippedDown = nil
            searchSelection = nil
        }
    }
    @Published var hoveredPath: String? = nil
    @Published var gridWidth: CGFloat = 0 {
        didSet {
            if clippedDown != nil, ShelfGridNav.columnsCount(forWidth: oldValue) != ShelfGridNav.columnsCount(forWidth: gridWidth) {
                clippedDown = nil
            }
        }
    }
    let shelfInput = ShelfInputController()
    @Published var showHidden = false {
        didSet { if showHidden != oldValue { reconcileSelection() } }
    }
    // Input can arrive before SwiftUI delivers a view's onChange callback.
    @Published var shelfSearch = "" {
        didSet { if shelfSearch != oldValue { reconcileSelection() } }
    }
    @Published var sortOrder: LibrarySortOrder = LibrarySortOrder(rawValue: Prefs.librarySortOrder ?? "") ?? .nameAsc {
        didSet { Prefs.librarySortOrder = sortOrder.rawValue }
    }
    @Published var platformFilter: LibraryPlatformFilter = LibraryPlatformFilter(
        rawValue: UserDefaults.standard.string(forKey: "libraryPlatformFilter") ?? ""
    ) ?? .all {
        didSet {
            UserDefaults.standard.set(platformFilter.rawValue, forKey: "libraryPlatformFilter")
            if platformFilter != oldValue { reconcileSelection() }
        }
    }
    @Published var dockEntry: LibraryEntry?
    @Published var confirmDock = false
    @Published var achievementsTitle: String?
    @Published var engineUpdateEntry: LibraryEntry? = nil
    @Published var cheatsEntry: LibraryEntry? = nil
    @Published var offlineCustomRoot: (path: String, volumeName: String)? = Paths.offlineCustomRoot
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
    @Published var confirmUploadEntry: LibraryEntry? = nil {
        didSet { if confirmUploadEntry == nil { confirmUploadTargets = [] } }
    }
    private var confirmUploadTargets: [IndividualCloudTarget] = []
    @Published var confirmUploadProviderName: String = ""
    @Published var confirmUploadSizeText: String = ""
    @Published var confirmUploadNote: String = ""
    @Published var confirmBatchUploads: [QueuedCloudUpload] = []
    @Published var confirmBatchProviderName: String = ""
    @Published var confirmDeleteCloudAppEntry: LibraryEntry? = nil
    @Published var confirmDeleteCloudAppProvider: CloudProvider? = nil
    @Published var confirmDeleteCloudAppProviderName: String = ""
    private var trashLocalIdentity: RootIdentity?
    @Published var confirmTrashLocalEntry: LibraryEntry? = nil {
        didSet { if confirmTrashLocalEntry == nil { trashLocalIdentity = nil } }
    }
    @Published var confirmTrashLocalSizeText: String = ""
    @Published var confirmTrashLocalHasCloudBackup: Bool = true
    @Published var scanning = false
    @Published var movingAppPath: String? = nil
    private var observers: [NSObjectProtocol] = []
    private struct LaunchSession {
        let startedUptime: TimeInterval
        let endedAt: Date?
        let endedUptime: TimeInterval?
        let game: (title: String, path: String)?
    }
    var pendingCountForTest: Int { InstalledRunningGames.shared.pendingCount }
    init() {
        let nc = NSWorkspace.shared.notificationCenter
        observers.append(nc.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            let wasOffline = self.offlineCustomRoot != nil
            self.offlineCustomRoot = Paths.offlineCustomRoot
            if wasOffline && self.offlineCustomRoot == nil {
                self.reload(syncCloud: false)
            } else {
                self.refreshMetadata(reloadIndex: false)
            }
        })
        observers.append(nc.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.offlineCustomRoot = Paths.offlineCustomRoot
            self.refreshMetadata(reloadIndex: false)
        })
        observers.append(NotificationCenter.default.addObserver(forName: .stmLibraryMetadataRefresh, object: nil, queue: .main) { [weak self] _ in
            self?.refreshMetadata(reloadIndex: true)
        })
        observers.append(NotificationCenter.default.addObserver(forName: .stmLibraryChanged, object: nil, queue: .main) { [weak self] _ in
            // Reload shelf from disk only — do not re-enter CloudSync (would loop).
            self?.reload(syncCloud: false)
        })
        // Do not overwrite an edit made while the initial index was being read.
        let initialRows = entries
        queue.async { [weak self] in
            do {
                let loaded = try LibraryIndex.load()
                let built = LibraryStore.buildCardCache(for: loaded)
                DispatchQueue.main.async {
                    guard let self, self.entries == initialRows else { return }
                    self.entries = loaded
                    self.cardCache = built.cache
                    self.icons = built.icons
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

    private func finishSession(_ session: LaunchSession, request: ShelfRequest?) {
        guard let game = session.game, let end = session.endedUptime else { return }
        // Wall-clock adjustments and sleeping Macs must not add hours to the shelf.
        let elapsed = ShelfSnapshot.elapsed(start: session.startedUptime, end: end)
        if elapsed >= 5 {
            recordPlayTime(path: game.path, seconds: elapsed, endedAt: session.endedAt ?? Date(), request: request)
        }
        // recordPlayTime enqueues the local write on this serial queue. A push
        // must never race ahead of it, even when the main thread is busy.
        let title = game.title.isEmpty ? nil : game.title
        queue.async { [weak self] in
            CloudSync.automatic(direction: "push", title: title) { [weak self] _ in
                self?.refreshMetadata()
            }
        }
    }

    func recordPlayTime(path: String, seconds: Double, endedAt: Date = Date(), request: ShelfRequest? = nil) {
        guard seconds.isFinite, seconds >= 5 else { return }
        queue.async { [weak self] in
            let add: (inout LibraryEntry) -> Void = { $0.addSession(seconds: seconds, endedAt: endedAt) }
            let list: [LibraryEntry]
            do {
                if let request {
                    guard request.entry.path == path else { return }
                    list = try LibraryIndex.updateActivity(for: request, endingSession: true, add)
                } else {
                    list = try LibraryIndex.editEntry(at: path, add)
                }
            } catch { return }
            let built = LibraryStore.buildCardCache(for: list)
            DispatchQueue.main.async {
                self?.entries = list
                self?.cardCache = built.cache
                self?.icons = built.icons
            }
        }
    }

    func setShelfCover(_ entry: LibraryEntry, from source: URL?) {
        guard ShelfSnapshot.validTarget(entry, in: entries) else { return }
        queue.async { [weak self] in
            do {
                try ShelfCover(entry).replace(with: source)
                let updated = LibraryStore.buildCardCache(for: [entry])
                DispatchQueue.main.async {
                    guard let self, ShelfSnapshot.validTarget(entry, in: self.entries) else { return }
                    self.cardCache[entry.path]?.hasCustomCover = updated.cache[entry.path]?.hasCustomCover ?? false
                    self.icons[entry.path] = updated.icons[entry.path]
                }
            } catch {
                DispatchQueue.main.async {
                    self?.message = L.t("Couldn’t update the cover. ", "Не удалось изменить обложку. ") + error.localizedDescription
                }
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
        do {
            guard try LibraryIndex.canMoveBundle(entry.url, into: destDir) else {
                message = L.t("Choose a folder outside the game app.",
                              "Выберите папку за пределами приложения игры.")
                return
            }
        } catch {
            message = FriendlyError.describe(error)
            return
        }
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
        let query = shelfSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = entries.filter {
            (showHidden || !$0.hidden) && platformFilter.matches($0) &&
            (query.isEmpty || $0.title.localizedStandardContains(query))
        }
        return sortOrder.sorted(filtered, cardCache: cardCache)
    }

    /// Reconcile by identity, never by row number. Removing the active entry must
    /// not transfer the next Return or controller press to its neighbour.
    func reconcileSelection() {
        let query = shelfSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        if let selected = selection {
            guard let item = ShelfSnapshot.unique(selected, in: entries),
                  showHidden || !item.hidden, platformFilter.matches(item) else {
                selection = nil
                return
            }
            if !query.isEmpty && !item.title.localizedStandardContains(query) {
                selection = nil
                searchSelection = SearchSelection(item)
            }
        } else if let remembered = searchSelection {
            guard let item = remembered.resolve(in: entries, showHidden: showHidden, filter: platformFilter) else {
                searchSelection = nil
                return
            }
            if query.isEmpty { selection = item.path }
        }
    }

    func refreshLocalShelf() {
        hasScanned = true
        perform({ _ = try LibraryIndex.scan() })
    }

    func moveSelection(_ direction: ShelfNavDirection) {
        let rows = visibleEntries()
        let ids = rows.map(\.path)
        let cols = ShelfGridNav.columnsCount(forWidth: gridWidth)
        if let back = clippedDown, direction == .up || direction == .down,
           rows.count == back.count, rows.indices.contains(back.index), let last = rows.last,
           selection == last.path, ShelfSnapshot.Target(last) == back.to,
           ShelfSnapshot.Target(rows[back.index]) == back.from {
            if direction == .up { selection = back.from.path }
            return  // Repeated Down at the bottom keeps the original column.
        }
        clippedDown = nil
        let previous = selection
        guard let next = ShelfGridNav.nextSelection(current: previous, ids: ids, direction: direction, columns: cols)
        else { return }
        selection = next
        if direction == .down, let previous, let i = ids.firstIndex(of: previous),
           let last = rows.last, next == last.path, i % cols > (rows.count - 1) % cols {
            clippedDown = (ShelfSnapshot.Target(rows[i]), ShelfSnapshot.Target(last), i, rows.count)
        }
    }

    func activateSelection() { routeSelection(activateShelfEntry) }

    func routeSelection(_ accept: (LibraryEntry) -> Void) {
        let list = visibleEntries()
        guard let sel = selection else {
            if let first = list.first, checkedCard(first) != nil { selection = first.path }
            return
        }
        guard let row = list.first(where: { $0.path == sel }), let entry = checkedCard(row) else { return }
        accept(entry)
    }

    // Rendering reads the cache only. Check the selected path again at dispatch.
    func canUseLocalShelfApp(_ entry: LibraryEntry) -> Bool {
        guard movingAppPath != entry.path, let card = cardCache[entry.path] else { return false }
        return !card.missing && !card.isCloudOnly
    }

    func isShelfTransferActive(_ entry: LibraryEntry) -> Bool {
        guard let busy = cloudAppBusyTitleID else { return false }
        return busy == entry.titleID
    }

    /// A filtered list can conceal a conflicting cloud or hidden row.
    func checkedCard(_ pressed: LibraryEntry) -> LibraryEntry? {
        guard let current = ShelfSnapshot.unique(pressed.path, in: entries) else {
            message = entries.contains(where: { $0.path == pressed.path })
                ? LibraryError.ambiguousPath.localizedDescription : LibraryError.appChanged.localizedDescription
            return nil
        }
        guard ShelfRequest.sameCard(pressed, current) else {
            message = LibraryError.appChanged.localizedDescription
            return nil
        }
        return current
    }

    func confirmLocalShelfApp(_ entry: LibraryEntry) -> Bool {
        guard checkedCard(entry) != nil, canUseLocalShelfApp(entry) else { return false }
        guard !entry.missing else {
            refreshMetadata()
            return false
        }
        return true
    }

    func activateShelfEntry(_ pressed: LibraryEntry) {
        guard let entry = checkedCard(pressed) else { return }
        let cache = cardCache[entry.path]
        let isBusy = isShelfTransferActive(entry)
        let isDownloading = isBusy && !cloudAppBusyIsUpload
        let isCloudOnly = cache?.isCloudOnly == true
        let hasCloudArchive = isCloudOnly && cache?.cloudApp != nil
        if !isDownloading && confirmLocalShelfApp(entry) {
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
                if reloadIndex {
                    self.entries = target
                    self.reconcileSelection()
                } else if self.entries != current {
                    // This snapshot was taken before a scan or edit replaced the rows.
                    return
                }
                self.cardCache = built.cache
                self.icons = built.icons
            }
        }
    }

    /// The menu and download both select the first readable archive per provider.
    static func firstCloudArchives(_ archives: [CloudAppInfo]) -> [CloudAppInfo] {
        var seen = Set<CloudProvider>()
        return archives.filter { seen.insert($0.provider).inserted }
    }

    static func buildCardCache(for entries: [LibraryEntry]) -> (cache: [String: LibraryCardCache], icons: [String: NSImage]) {
        var cache: [String: LibraryCardCache] = [:]
        var icons: [String: NSImage] = [:]
        let batchSnapshot = entries.isEmpty ? [] : BatchCloudTarget.scan()
        let updateSession = EngineUpdateBatchSession()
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
            let primary = firstCloudArchives(cloudApps)
            let cloudApp = primary.max { a, b in
                let da = CloudAppStore.parseISO8601(a.hostModifiedAt) ?? CloudAppStore.parseISO8601(a.uploadedAt) ?? .distantPast
                let db = CloudAppStore.parseISO8601(b.hostModifiedAt) ?? CloudAppStore.parseISO8601(b.uploadedAt) ?? .distantPast
                return da < db
            }
            var statusByProvider: [CloudProvider: CloudAppSyncStatus] = [:]
            if !missing && !cloudApps.isEmpty {
                let stamp = CloudAppStore.localBuildStamp(forAppPath: entry.path)
                for info in primary {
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
                cloudBatchTargets: missing ? [] : BatchCloudTarget.vacant(for: entry, in: batchSnapshot),
                cloudStatusByProvider: statusByProvider,
                engineUpdate: missing ? nil : EngineUpdateChecker.inspect(entry: entry, session: updateSession),
                romfsOverlayState: (missing || entry.engine != "nxnative") ? .empty : RomfsOverlayManager.state(of: entry.url),
                isExternalOffline: externalOffline,
                externalVolumeName: entry.externalVolumeName
            )
            if let cover = ShelfCover(entry).read() {
                cache[entry.path]?.hasCustomCover = true
                icons[entry.path] = cover
            } else if !missing {
                icons[entry.path] = localShelfIcon(entry)
            } else if let tid = entry.titleID, let cloudIcon = CloudAppStore.loadCloudIcon(titleID: tid) {
                icons[entry.path] = normalizedIcon(cloudIcon)
            }
        }
        return (cache, icons)
    }

    /// Avoid a Launch Services request for unfinished bundles. For a standard
    /// nxnative app, read its own icon without waiting on the system icon service.
    /// User-selected covers have already taken precedence in buildCardCache.
    static func localShelfIcon(_ entry: LibraryEntry) -> NSImage? {
        let fm = FileManager.default
        let contents = entry.url.appendingPathComponent("Contents")
        let macOS = contents.appendingPathComponent("MacOS")
        guard ["nxnative", "NativeTactics", "SwitchToMac"].contains(where: {
            fm.isExecutableFile(atPath: macOS.appendingPathComponent($0).path)
        }) else { return nil }
        if entry.engine == "nxnative",
           !fm.fileExists(atPath: entry.url.appendingPathComponent("Icon\r").path) {
            let icon = contents.appendingPathComponent("Resources/AppIcon.icns")
            let root = entry.url.resolvingSymlinksInPath()
            let expected = root.appendingPathComponent("Contents/Resources/AppIcon.icns")
            if icon.resolvingSymlinksInPath().path == expected.path,
               let info = try? icon.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
               info.isRegularFile == true, let size = info.fileSize, size > 0, size <= 16 * 1024 * 1024,
               let source = CGImageSourceCreateWithURL(icon as CFURL, nil),
               let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                   kCGImageSourceCreateThumbnailFromImageAlways: true,
                   kCGImageSourceThumbnailMaxPixelSize: 256
               ] as CFDictionary) {
                return normalizedIcon(NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height)))
            }
        }
        return normalizedIcon(NSWorkspace.shared.icon(forFile: entry.path))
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

    func perform(_ work: @escaping () throws -> Void, successMessage: String? = nil,
                 completion: (() -> Void)? = nil) {
        queue.async {
            let result = Result { try work(); let entries = try LibraryIndex.load(); Achievements.refresh(entries); return entries }
            let built: (cache: [String: LibraryCardCache], icons: [String: NSImage])?
            if case .success(let entries) = result { built = LibraryStore.buildCardCache(for: entries) } else { built = nil }
            var seen = Set<CloudProvider>()
            let providers = CloudSync.appsDirectories().map(\.provider).filter { seen.insert($0).inserted }
            DispatchQueue.main.async {
                self.availableCloudProviders = providers
                switch result {
                case .success(let entries):
                    self.entries = entries
                    if let built { self.cardCache = built.cache; self.icons = built.icons }
                    self.reconcileSelection()
                    if let successMessage { self.message = successMessage }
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
    func prepareUpload(_ entry: LibraryEntry, provider: CloudProvider? = nil, allProviders: Bool = false) {
        queue.async { [weak self] in
            let size = (try? FileManager.default.allocatedSizeOfDirectory(at: entry.url)) ?? 0
            let text = ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
            let routes = IndividualCloudTarget.scan(for: entry)
            let requested = routes.filter { allProviders || $0.provider == (provider ?? routes.first?.provider) }
            let targets = requested.filter { $0.transport.isEmpty || $0.approval.previous != nil }
            let excluded = requested.filter { !$0.transport.isEmpty && $0.approval.previous == nil }
                .map { $0.provider.displayName }.joined(separator: " + ")
            let replacements = targets.filter { $0.approval.previous != nil }
                .map { $0.provider.displayName }.joined(separator: " + ")
            let skipped = excluded.isEmpty ? "" : L.t(
                "Skipped \(excluded). Direct remote transfer cannot create an archive without risking replacement. Use the local sync folder for a first upload.",
                "Пропущено \(excluded). Прямая передача может заменить существующий архив. Для первой выгрузки используйте локальную папку синхронизации.")
            DispatchQueue.main.async {
                guard let self, self.confirmUploadEntry == nil else { return }
                guard !targets.isEmpty else {
                    self.message = skipped.isEmpty ? CloudAppStore.StoreError.unavailable.localizedDescription : skipped
                    return
                }
                let update = replacements.isEmpty ? "" : L.t("Existing archives in \(replacements) will be replaced.",
                                                               "Архивы в \(replacements) будут заменены.")
                self.confirmUploadNote = [update, skipped].filter { !$0.isEmpty }.map { "\n\n" + $0 }.joined()
                self.confirmUploadSizeText = text
                self.confirmUploadTargets = targets
                self.confirmUploadProviderName = targets.map { $0.provider.displayName }.joined(separator: " + ")
                self.confirmUploadEntry = entry
            }
        }
    }
    func prepareUploadAll(_ entry: LibraryEntry) {
        prepareUpload(entry, allProviders: true)
    }
    func isQueuedForUpload(_ titleID: String?) -> Bool {
        guard let tid = titleID else { return false }
        return cloudUploadQueue.contains { $0.entry.titleID == tid }
    }

    private func batchTargets(for entry: LibraryEntry, providers: [CloudProvider]) -> [BatchCloudTarget] {
        guard let tid = entry.titleID?.uppercased(), !entry.hidden,
              let cache = cardCache[entry.path], !cache.missing, !cache.isCloudOnly, !cache.isExternalOffline else { return [] }
        // Different local variants share a single cloud manifest. Ask for an individual choice.
        let rows = entries.filter { !$0.hidden && $0.titleID?.uppercased() == tid }
        guard rows.count == 1, let row = rows.first, row.path == entry.path,
              row.bundleID == entry.bundleID, row.engine == entry.engine else { return [] }
        return cache.cloudBatchTargets.filter { target in
            let p = target.provider
            return target.titleID == tid && providers.contains(p) && availableCloudProviders.contains(p)
                && cache.cloudStatusByProvider[p] == nil && !cache.cloudApps.contains { $0.provider == p }
        }
    }

    func pendingUploadCandidates(for providers: [CloudProvider]) -> [LibraryEntry] {
        let targets = providers.isEmpty ? availableCloudProviders : providers
        return entries.filter { entry in
            guard let tid = entry.titleID, cloudAppBusyTitleID != tid, !isQueuedForUpload(tid) else { return false }
            return !batchTargets(for: entry, providers: targets).isEmpty
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    func prepareBatchUpload(provider: CloudProvider? = nil, allProviders: Bool = false) {
        let targets = allProviders ? availableCloudProviders : [provider ?? availableCloudProviders.first].compactMap { $0 }
        let jobs = pendingUploadCandidates(for: targets).map { entry in
            QueuedCloudUpload(entry: entry, batchTargets: batchTargets(for: entry, providers: targets))
        }
        let used = Set(jobs.flatMap { $0.batchTargets ?? [] }.map(\.provider))
        confirmBatchProviderName = CloudProvider.allCases.filter { used.contains($0) }.map(\.displayName).joined(separator: " + ")
        confirmBatchUploads = jobs
        if jobs.isEmpty { message = CloudAppStore.StoreError.unavailable.localizedDescription }
    }

    private func rechecked(_ job: QueuedCloudUpload) -> [BatchCloudTarget] {
        let approved = job.batchTargets ?? []
        let current = batchTargets(for: job.entry, providers: approved.map(\.provider))
        return approved.filter { current.contains($0) }
    }

    func startConfirmedBatchUpload() {
        let jobs = confirmBatchUploads
        confirmBatchUploads = []
        confirmBatchProviderName = ""
        for job in jobs {
            let targets = rechecked(job)
            guard !targets.isEmpty else {
                message = CloudAppStore.StoreError.unavailable.localizedDescription
                continue
            }
            enqueueUpload(QueuedCloudUpload(entry: job.entry, batchTargets: targets))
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

    func uploadToCloud(_ entry: LibraryEntry) {
        guard confirmUploadEntry == entry, !confirmUploadTargets.isEmpty else { return }
        let job = QueuedCloudUpload(entry: entry, individualTargets: confirmUploadTargets)
        confirmUploadEntry = nil
        enqueueUpload(job)
    }

    private func enqueueUpload(_ job: QueuedCloudUpload) {
        guard let tid = job.entry.titleID else { return }
        if cloudAppBusyTitleID == tid || isQueuedForUpload(tid) { return }
        if cloudAppBusyTitleID != nil {
            guard cloudAppBusyIsUpload else { return }
            cloudUploadQueue.append(job)
            cloudBatchTotal += 1
            return
        }
        if cloudBatchTotal == 0 {
            cloudBatchTotal = 1
            cloudBatchDone = 0
            cloudBatchFailed = 0
            cloudBatchPending = 0
        }
        startSingleUpload(job)
    }

    private func startSingleUpload(_ job: QueuedCloudUpload) {
        guard let tid = job.entry.titleID else {
            advanceUploadQueue(lastUpload: nil, lastError: nil)
            return
        }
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
        CloudAppStore.resetUploadCancel()
        queue.async {
            let freshBatch = job.batchTargets == nil ? [] : BatchCloudTarget.vacant(for: job.entry, in: BatchCloudTarget.scan())
            let freshIndividual = job.batchTargets == nil ? IndividualCloudTarget.scan(for: job.entry) : []
            DispatchQueue.main.async {
                guard !CloudAppStore.isUploadCancelled() else {
                    onDone(.failure(CloudAppStore.StoreError.cancelled))
                    return
                }
                var selected: [CloudProvider] = []
                var approvals: [CloudProvider: CloudAppStore.UploadApproval] = [:]
                if job.batchTargets != nil {
                    for target in self.rechecked(job) where freshBatch.contains(target) {
                        guard let approval = target.approval else { continue }
                        approvals[target.provider] = approval
                        selected.append(target.provider)
                    }
                } else {
                    for target in job.individualTargets where self.availableCloudProviders.contains(target.provider)
                        && freshIndividual.contains(target) {
                        approvals[target.provider] = target.approval
                        selected.append(target.provider)
                    }
                }
                // An empty array would broadcast and a nil preference would pick a default.
                guard !selected.isEmpty else {
                    onDone(.failure(CloudAppStore.StoreError.unavailable))
                    return
                }
                CloudAppStore.uploadAppToAll(entry: job.entry, providers: selected, approvals: approvals,
                                             progress: onProgress, completion: onDone)
            }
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

    struct OfflinePlan {
        var ask = false
        var protect: (title: String, nxNative: Bool)?
        var participates = true
    }

    /// On the library queue. A local-only file can make a game playable without
    /// telling us whether the last synced slot survived. Check those separately.
    static func offlinePlan(_ entry: LibraryEntry, pullFailed: Bool,
                            profiles: (LibraryEntry) throws -> ManualSaveProfiles = ManualSaveProfiles.load(for:),
                            titleRoot: (String) -> URL = CloudSync.nxNativeTitleRoot) -> OfflinePlan {
        let skip = OfflinePlan(participates: false)
        guard pullFailed else { return skip }
        guard let id = entry.titleID?.uppercased(), CloudGate.title(id) else { return OfflinePlan(ask: true) }
        if GameDataPaths.engine(of: entry) != .nxnative {
            guard CloudSync.shouldSyncLegacySaves(id) else { return skip }
            let local = try? CloudSync.snapshot(CloudSync.titleRoot(id))
            if local?.0.files.keys.contains(where: { $0.hasSuffix(".SAVE") }) == true { return OfflinePlan() }
            return OfflinePlan(ask: true, protect: (id, false))
        }
        let uncertain = OfflinePlan(ask: true, protect: (id, true))
        guard let users = try? profiles(entry),
              let first = users.slots.first(where: { $0.number == 1 }) else { return uncertain }
        let save = first.directory.standardizedFileURL
        guard save.path == titleRoot(id).appendingPathComponent("save").standardizedFileURL.path else { return skip }
        guard let selected = users.preferred else { return uncertain }
        guard selected == 1 else { return skip }

        // Do not open payloads or materialize placeholders.
        var localOnly = false
        func hasSyncedData(_ fd: Int32, parts: [String]) throws -> Bool {
            for item in try CloudGate.listDirFD(fd) {
                let name = item.name.lowercased()
                guard !name.hasPrefix("."), !name.hasSuffix(".work"), !name.hasSuffix(".lock"),
                      !name.hasSuffix(".icloud"), item.st.st_flags & UInt32(SF_DATALESS) == 0 else { continue }
                let path = parts + [item.name]
                if item.type == S_IFREG && item.st.st_size > 0 {
                    if CloudGate.nxSaveName(path.joined(separator: "/")) { return true }
                    localOnly = true
                }
                if item.type == S_IFDIR, path.count <= 8, !["logs", "cache", "temp", "shader-cache", "__macosx"].contains(name) {
                    let child = try CloudGate.openDirRelative(rootFD: fd, components: [item.name])
                    defer { close(child) }
                    if try hasSyncedData(child, parts: path) { return true }
                }
            }
            return false
        }
        do {
            try CloudGate.noLinks(save)
            let fd = Darwin.open(save.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard fd >= 0 else { return uncertain }
            defer { close(fd) }
            if try hasSyncedData(fd, parts: ["save"]) { return OfflinePlan() }
            return OfflinePlan(ask: !localOnly, protect: (id, true))
        } catch { return uncertain }
    }

    private static func offlineLaunchAlert(conflict: Bool) -> NSApplication.ModalResponse {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L.t("Couldn’t check your cloud save", "Не удалось проверить облачное сохранение")
        alert.informativeText = conflict ? CloudError.recoveryConflict.localizedDescription : L.t(
            "No local progress could be verified. Launching offline may start a new game. Cancel to retry syncing before you play.",
            "Не удалось подтвердить локальный прогресс. При автономном запуске игра может начаться заново. Отмените запуск, чтобы повторить синхронизацию.")
        alert.addButton(withTitle: L.t("Cancel", "Отмена")).keyEquivalent = "\r"
        alert.addButton(withTitle: L.t("Launch Anyway", "Всё равно запустить")).keyEquivalent = ""
        return alert.runModal()
    }

    static func allowOfflineLaunch(ifNeeded required: Bool, ask: () -> NSApplication.ModalResponse) -> Bool {
        !required || ask() == .alertSecondButtonReturn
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
            guard let identity = try? RootIdentity.of(url) else {
                DispatchQueue.main.async { self?.message = LibraryError.appChanged.localizedDescription }
                return
            }
            let size = (try? FileManager.default.allocatedSizeOfDirectory(at: url)) ?? 0
            let text = ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
            let hasBackup = entry.titleID.map { !CloudAppStore.inspectAllApps(titleID: $0).isEmpty } ?? false
            DispatchQueue.main.async {
                guard let self, self.confirmTrashLocalEntry == nil else { return }
                self.trashLocalIdentity = identity
                self.confirmTrashLocalSizeText = text
                self.confirmTrashLocalHasCloudBackup = hasBackup
                self.confirmTrashLocalEntry = entry
            }
        }
    }
    func trashLocalApp(_ entry: LibraryEntry) {
        guard confirmTrashLocalEntry == entry, let identity = trashLocalIdentity else { return }
        confirmTrashLocalEntry = nil
        perform({
            // A build can replace the bundle at this path while the dialog is open.
            guard LibraryIndex.verifiedEntry(for: entry.path, expectedBundleID: entry.bundleID,
                                             expectedEngine: entry.engine, expectedTitleID: entry.titleID)?.path == entry.path,
                  (try? RootIdentity.of(entry.url)) == identity else { throw LibraryError.appChanged }
            try FileManager.default.trashItem(at: entry.url, resultingItemURL: nil)
            // If the game is synced/uploaded to cloud, keep it on the shelf as cloud-only (Steam-style).
            let hasCloudArchive = entry.titleID.map { !CloudAppStore.inspectAllApps(titleID: $0).isEmpty } ?? false
            if entry.cloudSynced == true || hasCloudArchive {
                do { try LibraryIndex.editEntry(at: entry.path) { $0.cloudSynced = true } }
                catch LibraryError.notListed {}
            }
            _ = try LibraryIndex.scan()
        }, successMessage: L.t("Moved \(entry.title) to Trash (saves kept).", "«\(entry.title)» перемещена в Корзину (сохранения не затронуты)."))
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
    private let folderMonitor = ShelfFolderMonitor()
    @Published private(set) var watchedFolders = UserDefaults.standard.stringArray(forKey: "shelf.selectedLocalFolders") ?? []

    func changeWatch(_ folder: URL?, remove: String? = nil) {
        if let remove { watchedFolders.removeAll { $0 == remove } }
        if let url = folder?.standardizedFileURL {
            guard ShelfFolderMonitor.localFolder(url) else {
                message = L.t("Choose a local games folder. Use Refresh for network folders.",
                              "Выберите локальную папку игр. Для сетевых папок используйте «Обновить».")
                return
            }
            if !watchedFolders.contains(url.path) { watchedFolders.append(url.path) }
        }
        UserDefaults.standard.set(watchedFolders, forKey: "shelf.selectedLocalFolders")
        watchSelectedFolders()
    }

    func watchSelectedFolders() {
        let urls = watchedFolders.map { URL(fileURLWithPath: $0, isDirectory: true) }
        folderMonitor.start(urls) { [weak self] folders in
            self?.perform {
                let roots = folders.filter(ShelfFolderMonitor.localFolder)
                guard !roots.isEmpty else { return }
                _ = try LibraryIndex.scan(watched: roots)
            }
        }
    }

    func stopWatchingFolders() { folderMonitor.stop() }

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
        do {
            let profiles = try ManualSaveProfiles.load(for: entry)
            guard let slot = profiles.choose(for: entry) else { return }
            let saveDir = try profiles.checked(slot, current: ManualSaveProfiles.load(for: entry))
            try FileManager.default.createDirectory(at: saveDir, withIntermediateDirectories: true)
            NSWorkspace.shared.activateFileViewerSelecting([saveDir])
        } catch { message = error.localizedDescription }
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
        let profiles: ManualSaveProfiles
        do { profiles = try ManualSaveProfiles.load(for: entry) }
        catch { message = error.localizedDescription; return }
        guard let slot = profiles.choose(for: entry) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        panel.canCreateDirectories = true
        let fileName = SaveTransfer.defaultExportFileName(for: entry)
        panel.nameFieldStringValue = slot.number > 0 ? "\(fileName.dropLast(4)) — P\(slot.number).zip" : fileName
        panel.title = L.t("Export Save", "Экспорт сохранения")
        panel.message = L.t("Save a ZIP backup of «\(entry.title)».", "Сохранить ZIP-копию прогресса «\(entry.title)».") + "\n\(slot.label) · \(slot.directory.path)"
        guard panel.runModal() == .OK, let dstURL = panel.url else { return }
        queue.async { [weak self] in
            do {
                let saveDir = try profiles.checked(slot, current: ManualSaveProfiles.load(for: entry))
                try profiles.validateExport(to: dstURL)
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
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.title = L.t("Import Save", "Импорт сохранения")
        panel.message = L.t("Choose a save folder or .zip archive (Switch / JKSV / Checkpoint / Ryujinx). Your current save is backed up automatically.",
                            "Выберите папку сохранения или .zip-архив (Switch / JKSV / Checkpoint / Ryujinx). Текущее сохранение автоматически сохранится в резервную копию.")
        guard panel.runModal() == .OK, let srcURL = panel.url else { return }
        let profiles: ManualSaveProfiles
        do { profiles = try ManualSaveProfiles.load(for: entry) }
        catch { message = error.localizedDescription; return }
        guard let slot = profiles.choose(for: entry),
              profiles.confirmImport(from: srcURL, for: entry, into: slot) else { return }
        queue.async { [weak self] in
            do {
                let saveDir = try profiles.checked(slot, current: ManualSaveProfiles.load(for: entry))
                let res = try SaveTransfer.importSave(from: srcURL, into: saveDir, entry: entry,
                    validatePaths: ManualSaveProfiles.singleProfile, beforePublish: {
                        _ = try profiles.checked(slot, current: ManualSaveProfiles.load(for: entry))
                    })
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
                // Automatic sync only owns the standard save tree, not adjacent user slots.
                if (slot.number == 0 || (slot.number == 1 && entry.titleID.map {
                    CloudSync.nxNativeTitleRoot($0).appendingPathComponent("save").standardizedFileURL.path
                } == saveDir.standardizedFileURL.path)), CloudSync.status().enabled {
                    CloudSync.automatic(direction: "push", title: entry.titleID) { err in
                        if let err { DispatchQueue.main.async { self?.cloudMessage = err } }
                    }
                }
            } catch {
                DispatchQueue.main.async { self?.message = FriendlyError.describe(error) }
            }
        }
    }
    func play(_ entry: LibraryEntry, open: ((URL) -> Bool)? = nil,
              activateExisting: ((URL) -> Bool)? = nil, confirmUnverified: (() -> Bool)? = nil,
              completion: (() -> Void)? = nil) {
        guard let row = checkedCard(entry) else { completion?(); return }
        guard let request = ShelfRequest(row), movingAppPath != row.path,
              !isShelfTransferActive(row) || cloudAppBusyIsUpload else {
            message = LibraryError.appChanged.localizedDescription
            completion?()
            return
        }
        openingCard = request
        beginPlay(row.path, request: request, open: open, activateExisting: activateExisting,
                  confirmUnverified: confirmUnverified) { [weak self] in
            if self?.openingCard === request { self?.openingCard = nil }
            completion?()
        }
    }

    func play(_ path: String, open: ((URL) -> Bool)? = nil, activateExisting: ((URL) -> Bool)? = nil,
              confirmUnverified: (() -> Bool)? = nil,
              completion: (() -> Void)? = nil) {
        openingCard = nil
        beginPlay(path, request: nil, open: open, activateExisting: activateExisting,
                  confirmUnverified: confirmUnverified, completion: completion)
    }

    private func beginPlay(_ path: String, request: ShelfRequest?, open: ((URL) -> Bool)?,
                           activateExisting: ((URL) -> Bool)?, confirmUnverified: (() -> Bool)?,
                           completion: (() -> Void)?) {
        // Capture listed metadata by path equality on main; symlink resolve happens on the library queue.
        let entriesSnap = entries
        queue.async { [weak self] in
            guard let self else { return }
            if let request {
                do {
                    try request.check(entriesSnap)
                    try request.check(LibraryIndex.load())
                } catch {
                    DispatchQueue.main.async { self.message = FriendlyError.describe(error); completion?() }
                    return
                }
            }
            let norm = LibraryIndex.normalized(path)
            let listedSnapshot = request?.entry ?? entriesSnap.first(where: { LibraryIndex.normalized($0.path) == norm || $0.path == path })
            let expectedBundle = listedSnapshot?.bundleID
            let expectedEngine = listedSnapshot?.engine
            let expectedTitle = listedSnapshot?.titleID
            // Pin before the first verification, including any cloud pull.
            guard let pin=try? InstalledPlayLease(reading:norm) else {
                DispatchQueue.main.async { self.message=LibraryError.appChanged.localizedDescription; completion?() }
                return
            }
            // Bundle verification off the main thread (detect already covers nxnative staticCheck).
            guard let verified = LibraryIndex.verifiedEntry(for: pin.url.path, expectedBundleID: expectedBundle,
                                                            expectedEngine: expectedEngine,
                                                            expectedTitleID: expectedTitle), pin.matches(verified.path) else {
                let issue = NxNativeVerify.componentIssue(app: path, knownEngine: expectedEngine)
                DispatchQueue.main.async { self.message = issue ?? LibraryError.invalidApp.localizedDescription; completion?() }
                return
            }
            if let request, !request.appMatches() {
                DispatchQueue.main.async { self.message = LibraryError.appChanged.localizedDescription; completion?() }
                return
            }
            let syncTitle = verified.titleID ?? expectedTitle
            let cloudOn = CloudSync.status().enabled
            if cloudOn {
                // Reverify after the pull. A saved game remains playable offline.
                CloudSync.automaticResult(direction: "pull", title: syncTitle) { error in
                    if let error { self.cloudMessage = error.localizedDescription }
                    self.queue.async {
                        self.openAfterVerify(request: request, pin: pin, path: verified.path, expectedBundleID: verified.bundleID,
                                             expectedEngine: verified.engine, expectedTitleID: syncTitle,
                                             titleID: syncTitle, reverify: true,
                                             pullError: error, open: open,
                                             activateExisting: activateExisting, confirmUnverified: confirmUnverified,
                                             completion: completion)
                    }
                }
            } else {
                // Cloud off — already verified once; do not check the bundle a second time.
                self.openAfterVerify(request: request, pin: pin, path: verified.path, expectedBundleID: verified.bundleID,
                                     expectedEngine: verified.engine, expectedTitleID: syncTitle,
                                     titleID: syncTitle, reverify: false, open: open,
                                     activateExisting: activateExisting, confirmUnverified: confirmUnverified,
                                     completion: completion)
            }
        }
    }
    static func openWithRegistrationRecovery(
        open: @escaping (@escaping (Bool, Error?) -> Void) -> Void,
        register: @escaping (@escaping (Bool) -> Void) -> Void,
        finish: @escaping (Bool) -> Void
    ) {
        open { opened, error in
            if opened {
                finish(true)
                return
            }
            // The retry addresses the -10810 failure observed after ad-hoc re-signing.
            guard let status = error as NSError?, status.domain == NSOSStatusErrorDomain,
                  status.code == Int(kLSUnknownErr) else {
                finish(false)
                return
            }
            register { registered in
                guard registered else {
                    finish(false)
                    return
                }
                open { reopened, _ in finish(reopened) }
            }
        }
    }

    private func openAfterVerify(request: ShelfRequest?, pin: InstalledPlayLease, path: String, expectedBundleID: String?, expectedEngine: String?,
                                 expectedTitleID: String?, titleID: String?, reverify: Bool, pullError: CloudError? = nil,
                                 open: ((URL) -> Bool)?, activateExisting: ((URL) -> Bool)?,
                                 confirmUnverified: (() -> Bool)?, completion: (() -> Void)?) {
        // Still on library queue; open itself must run on main.
        guard pin.matches(path) else {
            DispatchQueue.main.async { self.message=LibraryError.appChanged.localizedDescription; completion?() }
            return
        }
        let launchPath: String
        let launchTitleID: String?
        let offline: OfflinePlan
        if reverify {
            guard let still = LibraryIndex.verifiedEntry(for: path, expectedBundleID: expectedBundleID,
                                                         expectedEngine: expectedEngine,
                                                         expectedTitleID: expectedTitleID) else {
                let issue = NxNativeVerify.componentIssue(app: path, knownEngine: expectedEngine)
                DispatchQueue.main.async { self.message = issue ?? LibraryError.invalidApp.localizedDescription; completion?() }
                return
            }
            launchPath = still.path
            launchTitleID = titleID ?? still.titleID
            offline = Self.offlinePlan(still, pullFailed: pullError != nil)
        } else {
            // First-phase verify already succeeded; skip a redundant detect when cloud pull did not run.
            launchPath = path
            launchTitleID = titleID ?? expectedTitleID
            offline = OfflinePlan(participates: false)
        }
        let pendingKey = LibraryIndex.normalized(launchPath)
        let pendingTitle = launchTitleID ?? ""
        DispatchQueue.main.async {
            guard pin.matches(launchPath) else {
                self.message=LibraryError.appChanged.localizedDescription
                completion?()
                return
            }
            let lockFD: Int32
            do {
                lockFD = try CloudSync.acquireSyncLock(blocking: false)
            } catch {
                self.message = FriendlyError.describe(error)
                completion?()
                return
            }
            let url = URL(fileURLWithPath: launchPath)
            let holds=InstalledRunningGames.shared
            let reservation=holds.acquiredSyncLock()
            // A sheet may run a nested event loop. Recheck the request after each prompt
            // and before both workspace attempts. A wizard launch does not require a card.
            var changed = false
            func current() -> Bool {
                guard pin.matches(launchPath) else { changed = true; return false }
                guard let request else { return true }
                let row = request.entry
                guard self.openingCard === request, self.movingAppPath != row.path,
                      !self.isShelfTransferActive(row) || self.cloudAppBusyIsUpload else {
                    changed = true
                    return false
                }
                do {
                    try request.check(self.entries)
                    try request.check(LibraryIndex.load())
                    return true
                } catch {
                    changed = true
                    return false
                }
            }
            func abandon(_ error: Error? = nil) {
                guard holds.releaseSyncLock(reservation,fd:lockFD) else { return }
                if let error {
                    self.message = FriendlyError.describe(error)
                } else if changed && (self.openingCard == nil || self.openingCard === request) {
                    self.message = LibraryError.appChanged.localizedDescription
                }
                completion?()
            }
            guard current() else { abandon(); return }
            let listedOrigin = request?.entry.cloudOriginUnverified ??
                (try? LibraryIndex.load())?.first { $0.path == pendingKey }?.cloudOriginUnverified
            if listedOrigin == true || CloudAppStore.hasUnverifiedOrigin(at: url) {
                guard confirmUnverified?() ?? Self.confirmUnverifiedCloudApp(installing: false) else {
                    abandon()
                    return
                }
                guard current() else { abandon(); return }
            }
            let finish: (Bool, (() -> Bool)?) -> Void = { success, resolve in
                guard holds.releaseSyncLock(reservation,fd:lockFD) else { return }
                // A very short game can already have exited. Resolve its
                // ticket after releasing the cloud lock, including on failure.
                let accepted=resolve?() ?? true
                guard success, accepted, pin.matches(launchPath) else {
                    if !changed || self.openingCard == nil || self.openingCard === request {
                        self.message = (changed ? LibraryError.appChanged : .launchFailed).localizedDescription
                    }
                    completion?()
                    return
                }
                self.message = nil
                self.queue.async {
                    if let request {
                        // Do not re-add a card the user removed while the app was opening.
                        try? LibraryIndex.updateActivity(for: request) { $0.lastPlayed = Date() }
                    } else {
                        if let rows = try? LibraryIndex.load(), !rows.contains(where: { $0.path == launchPath }) {
                            _ = try? LibraryIndex.add(launchPath)
                        }
                        try? LibraryIndex.played(launchPath)
                    }
                    guard let entries = try? LibraryIndex.load() else {
                        DispatchQueue.main.async { completion?() }
                        return
                    }
                    let built = LibraryStore.buildCardCache(for: entries)
                    DispatchQueue.main.async {
                        self.entries = entries
                        self.cardCache = built.cache
                        self.icons = built.icons
                        completion?()
                    }
                }
            }
            if let activateExisting {
                guard pin.matches(launchPath) else { finish(false,nil); return }
                if activateExisting(url) {
                    finish(true,nil)
                    return
                }
            } else if open == nil {
                let targetStd = url.standardizedFileURL
                if let running = NSWorkspace.shared.runningApplications.first(where: { !$0.isTerminated && $0.bundleURL?.standardizedFileURL == targetStd }) {
                    guard let path=running.bundleURL?.path, pin.matches(path) else { finish(false,nil); return }
                    let ticket=holds.begin(pin)
                    finish(running.activate(options: []),{ holds.end(ticket,pin:pin,with:running) })
                    return
                }
            }
            let conflict = offline.participates && pullError == .recoveryConflict
            guard Self.allowOfflineLaunch(ifNeeded: offline.ask || conflict, ask: {
                Self.offlineLaunchAlert(conflict: conflict)
            }) else {
                abandon()
                return
            }
            guard current() else { abandon(); return }
            if let slot = offline.protect {
                do {
                    try CloudSaveHistory.protectOfflineStart(title: slot.title, nxNative: slot.nxNative)
                } catch {
                    abandon(error)
                    return
                }
            }
            guard current() else { finish(false,nil); return }
            if let open {
                finish(open(url),nil)
            } else {
                let cfg = NSWorkspace.OpenConfiguration()
                let portableEnv = Self.portableLaunchEnvironment(titleID: launchTitleID, engine: expectedEngine, appPath: launchPath)
                if !portableEnv.isEmpty {
                    cfg.environment = portableEnv
                }
                let ticket=holds.begin(pin) { [weak owner=self] interval in
                    owner?.finishSession(LaunchSession(startedUptime:interval.start,endedAt:interval.date,
                                                       endedUptime:interval.end,game:(pendingTitle,pendingKey)),
                                         request: request)
                }
                var response:NSRunningApplication?
                Self.openWithRegistrationRecovery(open: { complete in
                    DispatchQueue.main.async {
                        guard current() else { complete(false,nil); return }
                        NSWorkspace.shared.openApplication(at: url, configuration: cfg) { app, error in
                            DispatchQueue.main.async {
                                if let app {
                                    response=app
                                    let matches=app.bundleURL.map { pin.matches($0.path) } ?? false
                                    complete(matches,nil)
                                } else {
                                    complete(false,error)
                                }
                            }
                        }
                    }
                }, register: { complete in
                    DispatchQueue.global(qos: .userInitiated).async {
                        let lsreg = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
                        let valid = pin.matches(launchPath) && (request?.appMatches() ?? true)
                        complete(valid && Sh.ok([lsreg, "-f", url.path]))
                    }
                }, finish: { success in
                    DispatchQueue.main.async {
                        finish(success,{ holds.end(ticket,pin:pin,with:response) })
                    }
                })
            }
        }
    }

    /// Environment overrides injected into launched game `.app` bundles when Portable or Custom Data Root is active.
    /// Ensures saves, cheats, temp files, and system data stay on the external SSD / portable root across Macs.
    static func portableLaunchEnvironment(
        titleID: String?,
        engine: String?,
        appPath: String,
        mode: DataRootMode = Paths.mode
    ) -> [String: String] {
        guard mode.isPortableOrCustom, let tid = titleID, tid.count == 16 else { return [:] }
        let root = mode.activeURL
        let isNx = (engine == "nxnative") || (engine == nil && NxNativeVerify.isNxNativeApp(appPath))
        if isNx {
            let nxRoot = root.appendingPathComponent("nxnative", isDirectory: true)
            let titleDir = nxRoot.appendingPathComponent(tid, isDirectory: true)
            return [
                "DM_SUPPORT_ROOT": nxRoot.path,
                "DM_ROOT": titleDir.path,
                "DM_PORTABLE_PREFS": titleDir.appendingPathComponent("launcher-prefs.plist").path,
                "DM_SAVE": titleDir.appendingPathComponent("save", isDirectory: true).path,
                "DM_CHEATS": titleDir.appendingPathComponent("cheats", isDirectory: true).path,
                "DM_TEMP": titleDir.appendingPathComponent("temp", isDirectory: true).path,
                "DM_SYSTEM_DIR": nxRoot.appendingPathComponent("system", isDirectory: true).path,
                "DM_ALBUM_DIR": root.appendingPathComponent("Pictures/\(tid)", isDirectory: true).path
            ]
        } else {
            return [
                "MACNATIVE_DATA_DIR": root.appendingPathComponent("games/\(tid)", isDirectory: true).path
            ]
        }
    }

    func switchToLocalLibrary() {
        Prefs.customDataDir = nil
        offlineCustomRoot = Paths.offlineCustomRoot
        reload(syncCloud: false)
    }
}
