import Foundation
import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Atmosphère-format cheat entry parsed from `<BUILD_ID>.txt`.
struct CheatItem: Identifiable, Hashable, Sendable {
    enum Kind: String, Sendable { case cheat, master, label }

    let id: String          // Unique key persisted in `<BUILD_ID>.enabled` ("Name", "Name #2", ...)
    let name: String
    let section: String?
    let kind: Kind
    let lineCount: Int
    var enabled: Bool

    var isToggleable: Bool { kind == .cheat }
}

struct CheatFile: Identifiable, Hashable, Sendable {
    let id: String
    let buildID: String     // Uppercase filename stem (expected 16-hex build ID)
    let fileURL: URL
    let enabledURL: URL
    let items: [CheatItem]
    let matchesInstalledBuild: Bool?
}

struct CheatsSnapshot: Equatable, Sendable {
    let folderURL: URL
    let titleID: String
    let expectedBuildID: String?
    let masterDisabled: Bool
    let safeModeActive: Bool
    let files: [CheatFile]

    var activeCount: Int {
        files.reduce(0) { acc, f in acc + f.items.filter { $0.isToggleable && $0.enabled }.count }
    }
    var totalToggleable: Int {
        files.reduce(0) { acc, f in acc + f.items.filter(\.isToggleable).count }
    }
}

/// Pure Foundation store speaking the `nxnative` Atmosphère cheats contract (`docs/frontends.md`).
/// Changes written here are picked up live (~0.5 s) by a running `dmhost` via `watch_tick`.
enum CheatsManager {
    static func load(cheatsFolder: URL, titleID: String, expectedBuildID: String? = nil) -> CheatsSnapshot {
        let root = cheatsFolder.standardizedFileURL
        let upperTID = titleID.uppercased()
        let lowerTID = titleID.lowercased()
        let expected = expectedBuildID?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let fm = FileManager.default

        let masterDisabled = fm.fileExists(atPath: root.appendingPathComponent(".cheats-off-\(upperTID)").path)
        let safeModeActive = fm.fileExists(atPath: root.appendingPathComponent(".cheats-running-\(upperTID)").path)

        let searchDirs: [URL] = [
            root,
            root.appendingPathComponent("atmosphere/contents/\(upperTID)/cheats", isDirectory: true),
            root.appendingPathComponent("atmosphere/contents/\(lowerTID)/cheats", isDirectory: true),
            root.appendingPathComponent("contents/\(upperTID)/cheats", isDirectory: true),
            root.appendingPathComponent("contents/\(lowerTID)/cheats", isDirectory: true)
        ]

        var seenDirs = Set<String>()
        var seenBuilds = Set<String>()
        var picked: [(stem: String, url: URL)] = []

        for dir in searchDirs {
            let key = dir.standardizedFileURL.path
            guard seenDirs.insert(key).inserted,
                  let contents = try? fm.contentsOfDirectory(
                    at: dir,
                    includingPropertiesForKeys: nil,
                    options: [.skipsHiddenFiles]
                  ) else { continue }
            let txts = contents
                .filter { $0.pathExtension.lowercased() == "txt" }
                .sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
            for item in txts {
                let stem = item.deletingPathExtension().lastPathComponent.uppercased()
                if seenBuilds.insert(stem).inserted {
                    picked.append((stem, item))
                }
            }
        }

        let files: [CheatFile] = picked
            .sorted { lhs, rhs in
                if let expected, (lhs.stem == expected) != (rhs.stem == expected) {
                    return lhs.stem == expected
                }
                return lhs.stem.localizedCaseInsensitiveCompare(rhs.stem) == .orderedAscending
            }
            .compactMap { pair in
                guard let text = try? String(contentsOf: pair.url, encoding: .utf8) else { return nil }
                let enabledURL = root.appendingPathComponent("\(pair.stem).enabled")
                let enabledKeys = readEnabled(at: enabledURL)
                let items = parse(text, enabledKeys: enabledKeys)
                let matches = expected.map { pair.stem == $0 }
                return CheatFile(
                    id: pair.url.standardizedFileURL.path,
                    buildID: pair.stem,
                    fileURL: pair.url,
                    enabledURL: enabledURL,
                    items: items,
                    matchesInstalledBuild: matches
                )
            }

        return CheatsSnapshot(
            folderURL: root,
            titleID: upperTID,
            expectedBuildID: expected,
            masterDisabled: masterDisabled,
            safeModeActive: safeModeActive,
            files: files
        )
    }

    /// Parses an Atmosphère `.txt` cheat file with EdiZon section headers and duplicate-name keys (`Name #2`).
    static func parse(_ text: String, enabledKeys: [String]) -> [CheatItem] {
        struct Raw {
            let name: String
            let isMaster: Bool
            let section: String?
            var lines: Int
        }

        var rawList: [Raw] = []
        var section: String?

        for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }

            if line.hasPrefix("[--SectionStart:"), line.hasSuffix("--]") {
                let start = line.index(line.startIndex, offsetBy: "[--SectionStart:".count)
                let end = line.index(line.endIndex, offsetBy: -3)
                if start < end {
                    let s = String(line[start..<end]).trimmingCharacters(in: .whitespaces)
                    section = s.isEmpty ? nil : s
                }
                continue
            }
            if line.hasPrefix("[--SectionEnd:") {
                section = nil
                continue
            }

            if line.hasPrefix("[") || line.hasPrefix("{") {
                let isMaster = line.hasPrefix("{")
                let closer: Character = isMaster ? "}" : "]"
                if let closeIdx = line.firstIndex(of: closer) {
                    let nameStart = line.index(after: line.startIndex)
                    let name = String(line[nameStart..<closeIdx]).trimmingCharacters(in: .whitespaces)
                    let rest = String(line[line.index(after: closeIdx)...]).trimmingCharacters(in: .whitespaces)
                    let trailingCode = !rest.isEmpty && hasHexWord(rest)
                    rawList.append(Raw(name: name, isMaster: isMaster, section: section, lines: trailingCode ? 1 : 0))
                    continue
                }
            }

            if !rawList.isEmpty, hasHexWord(line) {
                rawList[rawList.count - 1].lines += 1
            }
        }

        var counts: [String: Int] = [:]
        var items: [CheatItem] = rawList.map { r in
            let n = (counts[r.name] ?? 0) + 1
            counts[r.name] = n
            let key = n == 1 ? r.name : "\(r.name) #\(n)"
            let kind: CheatItem.Kind = r.lines == 0 ? .label : (r.isMaster ? .master : .cheat)
            return CheatItem(
                id: key,
                name: r.name,
                section: r.section,
                kind: kind,
                lineCount: r.lines,
                enabled: kind == .master
            )
        }

        for key in enabledKeys {
            if let idx = items.firstIndex(where: { $0.kind == .cheat && !$0.enabled && $0.id == key }) {
                items[idx].enabled = true
            } else if let idx = items.firstIndex(where: { $0.kind == .cheat && !$0.enabled && $0.name == key }) {
                items[idx].enabled = true
            }
        }
        return items
    }

    static func readEnabled(at url: URL) -> [String] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text
            .split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    static func writeEnabled(_ keys: [String], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let body = keys.isEmpty ? "" : keys.joined(separator: "\n") + "\n"
        try body.write(to: url, atomically: true, encoding: .utf8)
    }

    static func setMasterDisabled(_ disabled: Bool, in cheatsFolder: URL, titleID: String) throws {
        let fm = FileManager.default
        let flag = cheatsFolder.appendingPathComponent(".cheats-off-\(titleID.uppercased())")
        if disabled {
            try fm.createDirectory(at: cheatsFolder, withIntermediateDirectories: true)
            try Data().write(to: flag, options: .atomic)
        } else if fm.fileExists(atPath: flag.path) {
            try fm.removeItem(at: flag)
        }
    }

    /// True if `stem` looks like a 16-hex Atmosphere build ID.
    static func isHexBuildID(_ stem: String) -> Bool {
        stem.count == 16 && stem.allSatisfy(\.isHexDigit)
    }

    /// Copies an Atmosphère `.txt` file into `cheatsFolder`, atomically replacing any existing copy (preserving `.bak`).
    @discardableResult
    static func importFile(from sourceURL: URL, into cheatsFolder: URL, buildIDOverride: String? = nil) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: cheatsFolder, withIntermediateDirectories: true)
        let targetName: String
        if let raw = buildIDOverride?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            let up = raw.uppercased()
            targetName = up.hasSuffix(".TXT") ? String(up.dropLast(4)) + ".txt" : "\(up).txt"
        } else {
            let stem = sourceURL.deletingPathExtension().lastPathComponent
            targetName = isHexBuildID(stem) ? "\(stem.uppercased()).txt" : sourceURL.lastPathComponent
        }
        let dest = cheatsFolder.appendingPathComponent(targetName)
        let src = sourceURL.resolvingSymlinksInPath()
        let destExists = fm.fileExists(atPath: dest.path)
        if destExists && isSameFile(src, dest) { return dest }

        let stage = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: cheatsFolder, create: true)
        defer { try? fm.removeItem(at: stage) }
        let staged = stage.appendingPathComponent(targetName)
        try fm.copyItem(at: src, to: staged)
        if destExists {
            _ = try fm.replaceItemAt(dest, withItemAt: staged, backupItemName: targetName + ".bak", options: .withoutDeletingBackupItem)
        } else {
            try fm.moveItem(at: staged, to: dest)
        }
        return dest
    }

    private static func isSameFile(_ a: URL, _ b: URL) -> Bool {
        let ra = a.resolvingSymlinksInPath()
        let rb = b.resolvingSymlinksInPath()
        if let ia = try? ra.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier as? NSObject,
           let ib = try? rb.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier as? NSObject {
            return ia.isEqual(ib)
        }
        return ra.standardizedFileURL == rb.standardizedFileURL
    }

    private static func hasHexWord(_ s: String) -> Bool {
        for tok in s.split(whereSeparator: \.isWhitespace) {
            if tok.count >= 8, tok.allSatisfy(\.isHexDigit) { return true }
        }
        return false
    }
}

/// Library sheet for managing Atmosphère cheats (`<BUILD_ID>.txt`) per `nxnative` game.
struct CheatsSheet: View {
    let entry: LibraryEntry
    @Environment(\.dismiss) private var dismiss

    @State private var snapshot: CheatsSnapshot?
    @State private var search = ""
    @State private var copiedBuildID = false
    @State private var errorText: String?
    @State private var isDropTargeted = false

    private var cheatsDir: URL? { GameDataPaths.cheatsDirectory(for: entry) }
    private var expectedBuildID: String? { GameDataPaths.mainBuildID(forAppPath: entry.path) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            Divider()
            if let snap = snapshot {
                if snap.safeModeActive {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(L.t("Safe mode active: the last session exited while cheats were running. Re-enable cheats to resume.",
                                 "Безопасный режим: прошлая сессия завершилась с активными читами. Включите читы снова для продолжения."))
                            .font(.caption)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                }

                HStack(spacing: 12) {
                    Toggle(L.t("Enable Cheats", "Включить читы"), isOn: Binding(
                        get: { !snap.masterDisabled },
                        set: { enabled in toggleMaster(enabled) }
                    ))
                    .toggleStyle(.switch)
                    Spacer()
                    if snap.totalToggleable > 0 {
                        Text(L.t("\(snap.activeCount) / \(snap.totalToggleable) active",
                                 "Активно: \(snap.activeCount) из \(snap.totalToggleable)"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if snap.files.isEmpty {
                    emptyState
                } else {
                    TextField(L.t("Search cheats…", "Поиск читов…"), text: $search)
                        .textFieldStyle(.roundedBorder)
                    cheatsList(snap)
                }
            } else {
                emptyState
            }

            if let errorText {
                Text(errorText).font(.caption).foregroundStyle(.red)
            }

            Divider()
            footer
        }
        .padding(18)
        .frame(minWidth: 540, idealWidth: 620, minHeight: 420, idealHeight: 540)
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6]))
                    .padding(6)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
        }
        .onAppear { reload() }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L.t("Atmosphère Cheats — \(entry.title)", "Читы Atmosphère — \(entry.title)"))
                    .font(.headline)
                HStack(spacing: 8) {
                    if let tid = entry.titleID {
                        Text("Title ID: \(tid)")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    if let bid = expectedBuildID {
                        Text("Build ID: \(bid)")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(bid, forType: .string)
                            copiedBuildID = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copiedBuildID = false }
                        } label: {
                            Text(copiedBuildID ? L.t("Copied", "Скопировано") : L.t("Copy", "Копировать"))
                                .font(.caption2)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }
            }
            Spacer()
            Button {
                reload()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .help(L.t("Reload cheats", "Обновить список читов"))
            .buttonStyle(.borderless)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "wand.and.stars")
                .font(.system(size: 32))
                .foregroundStyle(.secondary)
            Text(L.t("No Atmosphère cheat files found", "Файлы читов Atmosphère не найдены"))
                .font(.subheadline.weight(.medium))
            if let bid = expectedBuildID {
                Text(L.t("Drop \(bid).txt here or click Import .txt… (Atmosphère contents/<TitleID>/cheats/ layout is also supported).",
                         "Перетащите сюда \(bid).txt или нажмите «Импорт .txt…» (структура Atmosphère contents/<TitleID>/cheats/ тоже поддерживается)."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 440)
            } else {
                Text(L.t("Drop an Atmosphère .txt cheat file here or click Import .txt…",
                         "Перетащите сюда файл читов Atmosphère (.txt) или нажмите «Импорт .txt…»."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func cheatsList(_ snap: CheatsSnapshot) -> some View {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(snap.files) { file in
                    let filtered = q.isEmpty
                        ? file.items
                        : file.items.filter {
                            $0.name.lowercased().contains(q)
                            || ($0.section?.lowercased().contains(q) ?? false)
                        }
                    if !filtered.isEmpty || q.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                Text("\(file.buildID).txt")
                                    .font(.caption.monospaced().weight(.semibold))
                                if file.matchesInstalledBuild == true {
                                    Text(L.t("Matches build", "Совпадает с версией"))
                                        .font(.caption2)
                                        .padding(.horizontal, 6).padding(.vertical, 2)
                                        .background(Color.green.opacity(0.15), in: Capsule())
                                        .foregroundStyle(.green)
                                } else if file.matchesInstalledBuild == false {
                                    Text(L.t("Different Build ID", "Другой Build ID"))
                                        .font(.caption2)
                                        .padding(.horizontal, 6).padding(.vertical, 2)
                                        .background(Color.orange.opacity(0.18), in: Capsule())
                                        .foregroundStyle(.orange)
                                }
                                Spacer()
                            }

                            ForEach(Array(filtered.enumerated()), id: \.element.id) { idx, item in
                                if let sec = item.section,
                                   idx == 0 || filtered[idx - 1].section != sec {
                                    Text(sec)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .padding(.top, idx == 0 ? 2 : 6)
                                }
                                cheatRow(item, file: file, disabled: snap.masterDisabled)
                            }
                        }
                        .padding(10)
                        .background(Color(nsColor: .controlBackgroundColor).opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
        }
    }

    private func cheatRow(_ item: CheatItem, file: CheatFile, disabled: Bool) -> some View {
        HStack(spacing: 8) {
            switch item.kind {
            case .cheat:
                Toggle(isOn: Binding(
                    get: { item.enabled },
                    set: { on in toggleCheat(item, in: file, enabled: on) }
                )) {
                    Text(item.name)
                        .font(.callout)
                        .lineLimit(2)
                }
                .toggleStyle(.checkbox)
                .disabled(disabled)
            case .master:
                Image(systemName: "lock.shield.fill")
                    .foregroundStyle(.secondary)
                    .font(.caption)
                Text(item.name)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(L.t("Master", "Мастер"))
                    .font(.caption2)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Color.secondary.opacity(0.15), in: Capsule())
                    .foregroundStyle(.secondary)
            case .label:
                Text(item.name)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
            }
            Spacer(minLength: 0)
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Button(L.t("Import .txt…", "Импорт .txt…")) { importViaPanel() }
            Button(L.t("Open Folder", "Открыть папку")) { openFolder() }
                .disabled(cheatsDir == nil)
            Spacer()
            Text(L.t("In-game: ⌘⇧C", "В игре: ⌘⇧C"))
                .font(.caption)
                .foregroundStyle(.secondary)
            Button(L.t("Done", "Готово")) { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
    }

    private func reload() {
        errorText = nil
        guard let dir = cheatsDir, let tid = entry.titleID else {
            snapshot = nil
            return
        }
        snapshot = CheatsManager.load(cheatsFolder: dir, titleID: tid, expectedBuildID: expectedBuildID)
    }

    private func toggleMaster(_ enabled: Bool) {
        guard let dir = cheatsDir, let tid = entry.titleID else { return }
        do {
            try CheatsManager.setMasterDisabled(!enabled, in: dir, titleID: tid)
            reload()
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func toggleCheat(_ item: CheatItem, in file: CheatFile, enabled: Bool) {
        var keys = file.items.filter { $0.isToggleable && $0.enabled }.map(\.id)
        if enabled {
            if !keys.contains(item.id) { keys.append(item.id) }
        } else {
            keys.removeAll { $0 == item.id }
        }
        do {
            try CheatsManager.writeEnabled(keys, to: file.enabledURL)
            reload()
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func importViaPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK else { return }
        importURLs(panel.urls)
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var matched = false
        for p in providers where p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            matched = true
            p.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { data, _ in
                guard let urlData = data as? Data,
                      let url = URL(dataRepresentation: urlData, relativeTo: nil),
                      url.pathExtension.lowercased() == "txt" else { return }
                DispatchQueue.main.async { importURLs([url]) }
            }
        }
        return matched
    }

    private func importURLs(_ urls: [URL]) {
        guard let dir = cheatsDir else { return }
        do {
            for url in urls {
                let stem = url.deletingPathExtension().lastPathComponent
                let override: String? = (urls.count == 1 && !CheatsManager.isHexBuildID(stem)) ? expectedBuildID : nil
                try CheatsManager.importFile(from: url, into: dir, buildIDOverride: override)
            }
            reload()
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func openFolder() {
        guard let dir = cheatsDir else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([dir])
    }
}
