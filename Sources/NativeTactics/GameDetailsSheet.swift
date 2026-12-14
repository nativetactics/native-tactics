import Foundation
import SwiftUI
import AppKit
import Darwin

/// Safe per-game runtime shader-cache cleaner (inspired by fxgl/steamac PR #186/#189, implemented from scratch):
/// refuses to clear while the game is running so live Metal archives stay intact, and reports every removal failure explicitly.
enum ShaderCacheCleaner {
    struct Failure: Equatable, Sendable {
        let name: String
        let reason: String
    }

    struct Result: Equatable, Sendable {
        let removedCount: Int
        let freedBytes: Int64
        let failures: [Failure]
    }

    enum ClearError: LocalizedError, Equatable {
        case gameRunning
        case noDataFolder

        var errorDescription: String? {
            switch self {
            case .gameRunning:
                return L.t("Close the game before clearing its shader cache.",
                           "Закройте игру перед очисткой кэша шейдеров.")
            case .noDataFolder:
                return L.t("No shader cache folder found for this game.",
                           "Папка кэша шейдеров для этой игры не найдена.")
            }
        }
    }

    static func cacheTargets(for entry: LibraryEntry, nxRoot: URL = Paths.nxNativeDataRoot, legacyRoot: URL = Paths.support) -> [URL] {
        guard let tid = entry.titleID, tid.count == 16 else { return [] }
        let fm = FileManager.default
        if GameDataPaths.engine(of: entry) == .nxnative {
            let titleDir = nxRoot.appendingPathComponent(tid, isDirectory: true)
            guard let items = try? fm.contentsOfDirectory(at: titleDir, includingPropertiesForKeys: nil, options: []) else {
                return []
            }
            return items.filter { u in
                let name = u.lastPathComponent
                return name == "temp"
                    || name == "shader_missing.txt"
                    || name.hasPrefix("pso_archive")
                    || name.hasSuffix(".metallib.cache")
            }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        } else {
            let dir = legacyRoot.appendingPathComponent("games/\(tid)/shader-cache", isDirectory: true)
            return fm.fileExists(atPath: dir.path) ? [dir] : []
        }
    }

    static func isGameRunning(_ entry: LibraryEntry) -> Bool {
        let std = entry.url.standardizedFileURL
        return NSWorkspace.shared.runningApplications.contains { app in
            if let u = app.bundleURL?.standardizedFileURL, u == std { return true }
            if !entry.bundleID.isEmpty, app.bundleIdentifier == entry.bundleID { return true }
            return false
        }
    }

    static func clear(
        for entry: LibraryEntry,
        nxRoot: URL = Paths.nxNativeDataRoot,
        legacyRoot: URL = Paths.support,
        isRunning: (() -> Bool)? = nil,
        removeItem: ((URL) throws -> Void)? = nil
    ) throws -> Result {
        if (isRunning ?? { isGameRunning(entry) })() {
            throw ClearError.gameRunning
        }
        let targets = cacheTargets(for: entry, nxRoot: nxRoot, legacyRoot: legacyRoot)
        let remover = removeItem ?? { try FileManager.default.removeItem(at: $0) }
        var removed = 0
        var freed: Int64 = 0
        var failures: [Failure] = []
        for url in targets {
            let bytes = (try? ManagedStorageReport.selectedDirectoryBytes(url))
                ?? ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0)
            do {
                try remover(url)
                removed += 1
                freed += bytes
            } catch {
                failures.append(Failure(name: url.lastPathComponent, reason: error.localizedDescription))
            }
        }
        return Result(removedCount: removed, freedBytes: freed, failures: failures)
    }
}

/// Only inspect a selected local game. The launcher's CFBundle version and UI
/// language are not reliable sources for the game's version or language list.
struct ShelfGameDetails: Sendable {
    var version: String?
    var languages: [String] = []
    var engine: String?
    var applicationBytes: Int64?
    var saveBytes: Int64?
    var saveFolderModified: Date?
    var player: String?
    var backups: [Date]?

    static func load(_ entry: LibraryEntry) throws -> Self {
        guard let profiles = try? ManualSaveProfiles.load(for: entry),
              let slot = profiles.slots.first(where: { $0.number == profiles.preferred }) else {
            return try read(app: entry.url, save: nil)
        }
        var result = try read(app: entry.url, save: slot.directory)
        result.player = slot.label
        result.backups = try? SaveTransfer.backupDates(for: slot.directory)
        try Task.checkCancellation()
        guard profiles == (try? ManualSaveProfiles.load(for: entry)) else {
            result.player = nil
            result.backups = nil
            result.saveBytes = nil
            result.saveFolderModified = nil
            return result
        }
        return result
    }
    static let languagesByBit = ["en-US", "en-GB", "ja", "fr", "de", "es-419", "es", "it",
                                 "nl", "fr-CA", "pt", "ru", "ko", "zh-Hant", "zh-Hans", "pt-BR", "pl", "th"]

    private static func regular(_ url: URL, maxBytes: Int) -> Data? {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG,
              st.st_size > 0, st.st_size <= maxBytes else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        guard let data = try? file.read(upToCount: Int(st.st_size)), data.count == st.st_size else { return nil }
        return data
    }

    static func read(app: URL, save: URL?) throws -> Self {
        var item = Self()
        guard app.pathExtension.lowercased() == "app" else { return item }
        let contents = app.appendingPathComponent("Contents")
        if let data = regular(contents.appendingPathComponent("Info.plist"), maxBytes: 2 << 20),
           let fields = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            for key in [EngineBuildProvenance.hostCommit, "DMUpstreamCommit", "DMCommit"] {
                guard let revision = fields[key] as? String, revision.count >= 7,
                      revision.prefix(7).allSatisfy({ $0.isHexDigit }) else { continue }
                item.engine = String(revision.prefix(12))
                break
            }
        }
        let control = contents.appendingPathComponent("Resources/control.nacp")
        if let data = regular(control, maxBytes: 1 << 20), data.count >= 0x3070 {
            let bytes = data[0x3060..<0x3070].prefix(while: { $0 != 0 })
            if !bytes.isEmpty, bytes.allSatisfy({ 32...126 ~= $0 }) {
                let display = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
                if !display.isEmpty { item.version = display }
            }
            item.languages = languagesByBit.enumerated().compactMap { i, lang in
                data[0x302c + i / 8] & (1 << (i % 8)) == 0 ? nil : lang
            }
        }
        item.applicationBytes = try ManagedStorageReport.selectedDirectoryBytes(app)
        if let save {
            item.saveBytes = try ManagedStorageReport.selectedDirectoryBytes(save)
            if item.saveBytes != nil {
                item.saveFolderModified = try? save.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            }
        }
        return item
    }
}

struct GameDetailRequests {
    private(set) var id = UUID()
    private(set) var result: ShelfGameDetails?
    mutating func refresh() { id = UUID(); result = nil }
    mutating func finish(_ request: UUID, _ value: ShelfGameDetails) {
        guard request == id else { return }
        result = value
    }
}

struct GameDetailsSheet: View {
    let entry: LibraryEntry
    @Environment(\.dismiss) private var dismiss
    @State private var requests = GameDetailRequests()
    @State private var cacheStatus: String?
    @State private var cacheStatusIsError = false
    @State private var confirmClearCache = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(entry.title).font(.title2.bold()).lineLimit(2)
            if let d = requests.result {
                let unknown = L.t("Unknown", "Неизвестно")
                Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 10) {
                    row(L.t("Game version", "Версия игры"), d.version ?? unknown)
                    row(L.t("Supported languages", "Поддерживаемые языки"), d.languages.isEmpty ? unknown : d.languages.joined(separator: ", "))
                    row(L.t("Engine revision", "Ревизия движка"), d.engine ?? unknown)
                    row(L.t("Application on disk", "Приложение на диске"), size(d.applicationBytes) ?? unknown)
                    row(L.t("Save profile", "Профиль сохранений"), d.player ?? unknown)
                    row(L.t("Saves on disk", "Сохранения на диске"), size(d.saveBytes) ?? unknown)
                    row(L.t("Session time including menus", "Время сеансов с учётом меню"), LibraryEntry.formatPlayTime(entry.playTimeSeconds) ?? unknown)
                    row(L.t("Save folder modified", "Изменение папки сохранений"),
                        d.saveFolderModified?.formatted(date: .abbreviated, time: .shortened) ?? unknown)
                    row(L.t("Backups tagged for this profile", "Копии с меткой профиля"), d.backups.map { String($0.count) } ?? unknown)
                }.textSelection(.enabled)
                if let dates = d.backups, !dates.isEmpty {
                    ScrollView {
                        LazyVStack(alignment: .leading) {
                            ForEach(dates.indices, id: \.self) { i in
                                Text(dates[i].formatted(date: .abbreviated, time: .standard))
                            }
                        }
                    }.frame(maxHeight: 88)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 140)
            }
            if let cacheStatus {
                Text(cacheStatus)
                    .font(.caption)
                    .foregroundStyle(cacheStatusIsError ? .red : .secondary)
                    .textSelection(.enabled)
            }
            HStack {
                Button(L.t("Refresh", "Обновить")) { requests.refresh() }
                if entry.titleID?.count == 16 {
                    Button(L.t("Clear Shader Cache…", "Очистить кэш шейдеров…")) {
                        confirmClearCache = true
                    }
                }
                Spacer()
                Button(L.t("Done", "Готово")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .confirmationDialog(
            L.t("Clear shader cache for «\(entry.title)»?", "Очистить кэш шейдеров для «\(entry.title)»?"),
            isPresented: $confirmClearCache,
            titleVisibility: .visible
        ) {
            Button(L.t("Clear Cache", "Очистить кэш"), role: .destructive) {
                clearShaderCache()
            }
            Button(L.t("Cancel", "Отмена"), role: .cancel) {}
        } message: {
            Text(L.t("Removes temporary runtime shader caches and Metal archives (saves and cheats are kept). The game must be closed.",
                     "Удаляет временный кэш шейдеров и архивы Metal (сохранения и читы не затрагиваются). Игра должна быть закрыта."))
        }
        .padding(24).frame(width: 530)
        .task(id: requests.id) {
            let key = requests.id
            let item = entry
            let job = Task.detached(priority: .utility) { try ShelfGameDetails.load(item) }
            let result = await withTaskCancellationHandler(operation: { try? await job.value }, onCancel: { job.cancel() })
            if !Task.isCancelled { requests.finish(key, result ?? ShelfGameDetails()) }
        }
    }

    private func size(_ bytes: Int64?) -> String? {
        bytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
    }

    private func clearShaderCache() {
        do {
            let res = try ShaderCacheCleaner.clear(for: entry)
            if !res.failures.isEmpty {
                cacheStatusIsError = true
                let list = res.failures.map { "\($0.name): \($0.reason)" }.joined(separator: "; ")
                cacheStatus = L.t("Cleared \(res.removedCount) item(s), \(res.failures.count) failed: \(list)",
                                  "Удалено: \(res.removedCount), ошибок: \(res.failures.count): \(list)")
            } else if res.removedCount == 0 {
                cacheStatusIsError = false
                cacheStatus = L.t("Shader cache is already empty.", "Кэш шейдеров уже пуст.")
            } else {
                cacheStatusIsError = false
                let freed = ByteCountFormatter.string(fromByteCount: res.freedBytes, countStyle: .file)
                cacheStatus = L.t("Cleared \(res.removedCount) cache item(s) (\(freed) freed).",
                                  "Очищено элементов кэша: \(res.removedCount) (освобождено \(freed)).")
                requests.refresh()
            }
        } catch {
            cacheStatusIsError = true
            cacheStatus = error.localizedDescription
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(value).fixedSize(horizontal: false, vertical: true)
        }
    }
}

extension ShelfGameDetails {
    static func testDetails(in tmp: URL) throws -> Bool {
        let fm = FileManager.default
        // Foundation can abbreviate /private/var to /var. Only canonicalize the fixture parent.
        guard let parent = realpath(tmp.path, nil) else { return false }
        defer { free(parent) }
        let root = URL(fileURLWithPath: String(cString: parent), isDirectory: true).appendingPathComponent("shelf-\(UUID().uuidString)")
        let app = root.appendingPathComponent("Test.app")
        let contents = app.appendingPathComponent("Contents")
        let save = root.appendingPathComponent("save")
        try fm.createDirectory(at: contents.appendingPathComponent("Resources"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: save, withIntermediateDirectories: true)
        let info = try PropertyListSerialization.data(fromPropertyList: ["CFBundleVersion":"999", "DMUpstreamCommit":"123abc456def7890"], format: .binary, options: 0)
        try info.write(to: contents.appendingPathComponent("Info.plist"))
        let old = try read(app: app, save: nil)
        guard old.version == nil, old.languages.isEmpty, old.saveBytes == nil, old.engine == "123abc456def" else { return false }
        var control = Data(count: 0x4000)
        control[0x302c] = 1
        control[0x302d] = 8
        control.replaceSubrange(0x3060..<0x3065, with: "1.2.3".utf8)
        try control.write(to: contents.appendingPathComponent("Resources/control.nacp"))
        let first = try read(app: app, save: save)
        try Data(repeating: 5, count: 65536).write(to: save.appendingPathComponent("slot"))
        let last = try read(app: app, save: save)
        return last.version == "1.2.3" && last.languages == ["en-US", "ru"]
            && last.saveFolderModified != nil && (last.saveBytes ?? 0) > (first.saveBytes ?? 0)
            && last.applicationBytes == first.applicationBytes && (last.applicationBytes ?? 0) > 0
    }
}
