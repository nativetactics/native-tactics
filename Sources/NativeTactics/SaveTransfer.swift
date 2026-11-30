import Foundation

/// Safe import/export of game saves (folder or .zip from Switch / JKSV / Checkpoint / Ryujinx)
/// with automatic backup of any existing local save before overwriting.
enum SaveTransfer {
    enum TransferError: LocalizedError {
        case unsupportedGame
        case noSavesToExport
        case emptySource
        case unsafeFile(String)
        case tooLarge
        case archiveFailed

        var errorDescription: String? {
            switch self {
            case .unsupportedGame:
                return L.t("Save folder is unavailable for this game.", "Папка сохранений недоступна для этой игры.")
            case .noSavesToExport:
                return L.t("This game has no save files yet.", "У этой игры пока нет файлов сохранений.")
            case .emptySource:
                return L.t("The selected folder or archive contains no save files.", "Выбранная папка или архив не содержит файлов сохранений.")
            case .unsafeFile(let name):
                return L.t("Skipped unsafe file in save import: \(name)", "Импорт отклонён: небезопасный файл «\(name)».")
            case .tooLarge:
                return L.t("Save data exceeds the 256 MB safety limit.", "Размер сохранения превышает лимит безопасности 256 МБ.")
            case .archiveFailed:
                return L.t("Could not pack or unpack the save archive.", "Не удалось упаковать или распаковать архив сохранения.")
            }
        }
    }

    private static let fm = FileManager.default
    private static let maxBytes: Int64 = 256 * 1024 * 1024

    static func defaultExportFileName(for entry: LibraryEntry) -> String {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        let cleanTitle = entry.title
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let base = cleanTitle.isEmpty ? (entry.titleID ?? "Game") : cleanTitle
        return "\(base) — Save \(df.string(from: Date())).zip"
    }

    static func exportSave(saveDir: URL, to zipURL: URL) throws -> Int {
        guard fm.fileExists(atPath: saveDir.path) else { throw TransferError.noSavesToExport }
        let files = try collectRegularFiles(in: saveDir)
        guard !files.isEmpty else { throw TransferError.noSavesToExport }

        let stageDir = fm.temporaryDirectory.appendingPathComponent("nt-save-export-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: stageDir) }
        try SecureStore.privateDir(stageDir)
        let stageZip = stageDir.appendingPathComponent("save.zip")

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        proc.arguments = ["-c", "-k", "--norsrc", saveDir.path, stageZip.path]
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0, fm.fileExists(atPath: stageZip.path) else {
            throw TransferError.archiveFailed
        }

        if fm.fileExists(atPath: zipURL.path) {
            try fm.removeItem(at: zipURL)
        }
        try fm.moveItem(at: stageZip, to: zipURL)
        return files.count
    }

    static func importSave(from sourceURL: URL, into saveDir: URL) throws -> (importedFiles: Int, backupURL: URL?) {
        let stageDir = fm.temporaryDirectory.appendingPathComponent("nt-save-import-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: stageDir) }
        try SecureStore.privateDir(stageDir)

        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: sourceURL.path, isDirectory: &isDir) else {
            throw TransferError.emptySource
        }

        let payloadRoot: URL
        if isDir.boolValue {
            payloadRoot = unwrapSingleRootDir(sourceURL)
        } else if sourceURL.pathExtension.lowercased() == "zip" {
            try validateZipEntries(zipURL: sourceURL)
            let unpacked = stageDir.appendingPathComponent("unpacked", isDirectory: true)
            try SecureStore.privateDir(unpacked)
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            proc.arguments = ["-x", "-k", sourceURL.path, unpacked.path]
            try proc.run()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { throw TransferError.archiveFailed }
            payloadRoot = unwrapSingleRootDir(unpacked)
        } else {
            // Single save file selected directly: wrap into a staging directory.
            let single = stageDir.appendingPathComponent("single", isDirectory: true)
            try SecureStore.privateDir(single)
            try fm.copyItem(at: sourceURL, to: single.appendingPathComponent(sourceURL.lastPathComponent))
            payloadRoot = single
        }

        let collected = try collectRegularFiles(in: payloadRoot)
        guard !collected.isEmpty else { throw TransferError.emptySource }

        // Build clean replacement folder in stage before touching real saveDir.
        let cleanDir = stageDir.appendingPathComponent("clean", isDirectory: true)
        try SecureStore.privateDir(cleanDir)
        var totalBytes: Int64 = 0
        for item in collected {
            let data = try Data(contentsOf: item.url)
            totalBytes += Int64(data.count)
            guard totalBytes <= maxBytes else { throw TransferError.tooLarge }
            guard CloudGate.nxPayload(data, relative: "save/" + item.relative) else {
                throw TransferError.unsafeFile(item.relative)
            }
            let dst = cleanDir.appendingPathComponent(item.relative)
            try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: dst, options: .atomic)
        }

        // Back up existing non-empty save directory automatically.
        var backupURL: URL? = nil
        if fm.fileExists(atPath: saveDir.path),
           let existing = try? collectRegularFiles(in: saveDir), !existing.isEmpty {
            let df = DateFormatter()
            df.dateFormat = "yyyyMMdd-HHmmss"
            let backupsParent = saveDir.deletingLastPathComponent().appendingPathComponent("save-backups", isDirectory: true)
            try fm.createDirectory(at: backupsParent, withIntermediateDirectories: true)
            let suffix = UUID().uuidString.prefix(6).lowercased()
            let dstBackup = backupsParent.appendingPathComponent("before-import-\(df.string(from: Date()))-\(suffix)", isDirectory: true)
            try fm.copyItem(at: saveDir, to: dstBackup)
            backupURL = dstBackup
        }

        // Replace saveDir contents atomically when it already exists.
        try fm.createDirectory(at: saveDir.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: saveDir.path) {
            _ = try fm.replaceItemAt(saveDir, withItemAt: cleanDir)
        } else {
            try fm.moveItem(at: cleanDir, to: saveDir)
        }
        // Clear any stale transactional nxnative `save.work` sibling so the next launch loads the imported save.
        if saveDir.lastPathComponent == "save" {
            let workDir = saveDir.deletingLastPathComponent().appendingPathComponent("save.work", isDirectory: true)
            if fm.fileExists(atPath: workDir.path) {
                try? fm.removeItem(at: workDir)
            }
        }
        return (collected.count, backupURL)
    }

    private static func validateZipEntries(zipURL: URL) throws {
        let proc = Process()
        let pipe = Pipe()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/zipinfo")
        proc.arguments = ["-1", zipURL.path]
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else { throw TransferError.archiveFailed }
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
        guard !lines.isEmpty else { throw TransferError.emptySource }
        for line in lines {
            if line.hasPrefix("/") || line.contains("\\") { throw TransferError.unsafeFile(line) }
            let parts = line.split(separator: "/").map(String.init)
            if parts.contains("..") || parts.contains(".") { throw TransferError.unsafeFile(line) }
        }
    }

    /// If a folder/ZIP contains a single top-level directory (e.g. `010067300059A000/` or `save/`),
    /// unwrap one level so imported files land directly inside the game's `save/` folder.
    private static func unwrapSingleRootDir(_ dir: URL) -> URL {
        let children = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])) ?? [])
            .filter { $0.lastPathComponent != "__MACOSX" && $0.lastPathComponent != ".DS_Store" }
        guard children.count == 1 else { return dir }
        let only = children[0]
        let vals = try? only.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        if vals?.isDirectory == true && vals?.isSymbolicLink != true {
            return only
        }
        return dir
    }

    private static func collectRegularFiles(in root: URL) throws -> [(relative: String, url: URL)] {
        let base = root.standardizedFileURL.path
        var out: [(String, URL)] = []
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        for case let url as URL in enumerator {
            let name = url.lastPathComponent
            if name == "__MACOSX" || name == ".DS_Store" {
                if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    enumerator.skipDescendants()
                }
                continue
            }
            let vals = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if vals.isSymbolicLink == true {
                throw TransferError.unsafeFile(name)
            }
            if vals.isRegularFile == true {
                let full = url.standardizedFileURL.path
                let rel = full.hasPrefix(base + "/") ? String(full.dropFirst(base.count + 1)) : name
                out.append((rel, url))
            }
        }
        return out
    }
}
