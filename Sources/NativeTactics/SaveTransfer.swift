import Foundation
import AppKit
import Darwin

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
        case gameRunning
        case rollbackFailed(String)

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
            case .gameRunning:
                return L.t("Close the game before importing a save.", "Закройте игру перед импортом сохранения.")
            case .rollbackFailed(let path):
                return L.t("Could not roll back save import. Recovery files are in \(path).",
                           "Не удалось откатить импорт сохранения. Файлы для восстановления находятся в \(path).")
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

        // Stage on the destination volume so publication is a single atomic rename.
        let stageDir = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                  appropriateFor: zipURL.deletingLastPathComponent(), create: true)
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

        guard Darwin.rename(stageZip.path, zipURL.path) == 0 else { throw posixError() }
        return files.count
    }

    static func importSave(from sourceURL: URL, into saveDir: URL, entry: LibraryEntry? = nil,
                           beforePublish: (() throws -> Void)? = nil) throws -> (importedFiles: Int, backupURL: URL?) {
        func checkGameStopped() throws {
            if CloudSync.running { throw TransferError.gameRunning }
            if let entry, NSRunningApplication.runningApplications(withBundleIdentifier: entry.bundleID)
                .contains(where: { !$0.isTerminated }) {
                throw TransferError.gameRunning
            }
        }
        try checkGameStopped()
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

        // Share the advisory lock used by cloud restore and by library launch.
        let backupURL = try CloudSync.withSyncLock(blocking: false) {
            try checkGameStopped()
            let saveName = saveDir.lastPathComponent
            let hasWorkDirectory = saveName == "save" || entry.map(GameDataPaths.engine(of:)) == .nxnative
            let workName = hasWorkDirectory ? saveName + ".work" : nil
            return try replaceSave(at: saveDir, with: cleanDir, workName: workName, checkGameStopped: checkGameStopped,
                                   beforePublish: beforePublish)
        }
        return (collected.count, backupURL)
    }

    private static func replaceSave(at saveDir: URL, with cleanDir: URL, workName: String?, checkGameStopped: () throws -> Void,
                                    beforePublish: (() throws -> Void)?) throws -> URL? {
        let parent = saveDir.deletingLastPathComponent()
        try CloudGate.noLinks(parent)
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let parentFD = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parentFD >= 0 else { throw posixError() }
        defer { close(parentFD) }
        let parentIdentity = try RootIdentity.ofFD(parentFD)

        func directoryIdentity(_ name: String) throws -> RootIdentity? {
            var info = stat()
            if fstatat(parentFD, name, &info, AT_SYMLINK_NOFOLLOW) == 0 {
                guard info.st_mode & S_IFMT == S_IFDIR else { throw TransferError.unsafeFile(name) }
                return RootIdentity(dev: info.st_dev, ino: info.st_ino)
            }
            if errno == ENOENT { return nil }
            throw posixError()
        }

        let saveName = saveDir.lastPathComponent
        let saveIdentity = try directoryIdentity(saveName)
        let workIdentity = try workName.flatMap(directoryIdentity)
        var backupURL: URL? = nil
        if saveIdentity != nil, try !collectRegularFiles(in: saveDir, forBackup: true).isEmpty {
            let df = DateFormatter()
            df.dateFormat = "yyyyMMdd-HHmmss"
            let backupsParent = parent.appendingPathComponent("save-backups", isDirectory: true)
            try CloudGate.noLinks(backupsParent)
            try fm.createDirectory(at: backupsParent, withIntermediateDirectories: true)
            let suffix = UUID().uuidString.prefix(6).lowercased()
            let dstBackup = backupsParent.appendingPathComponent("before-import-\(df.string(from: Date()))-\(suffix)", isDirectory: true)
            do {
                try fm.copyItem(at: saveDir, to: dstBackup)
            } catch {
                try? fm.removeItem(at: dstBackup)
                throw error
            }
            backupURL = dstBackup
        }

        // Stage on the save volume so all publication and rollback operations are renames.
        let stageName = ".nt-save-import-\(UUID().uuidString).work"
        let stage = parent.appendingPathComponent(stageName, isDirectory: true)
        guard mkdirat(parentFD, stageName, 0o700) == 0 else { throw posixError() }
        var retainStage = false
        defer { if !retainStage { try? CloudGate.removeTreeRelative(parentFD: parentFD, name: stageName) } }
        let stageFD = try CloudGate.openDirRelative(rootFD: parentFD, components: [stageName])
        defer { close(stageFD) }
        try fm.copyItem(at: cleanDir, to: stage.appendingPathComponent("clean"))

        try checkGameStopped()
        guard try RootIdentity.of(parent) == parentIdentity,
              try workName.flatMap(directoryIdentity) == workIdentity else { throw CloudError.changed }
        if let workName, workIdentity != nil {
            guard renameatx_np(parentFD, workName, stageFD, "save.work", UInt32(RENAME_EXCL)) == 0 else {
                throw posixError()
            }
        }
        do {
            try beforePublish?()
            try checkGameStopped()
            guard try directoryIdentity(saveName) == saveIdentity,
                  try workName.flatMap(directoryIdentity) == nil else { throw CloudError.changed }
            let flags = UInt32(saveIdentity == nil ? RENAME_EXCL : RENAME_SWAP)
            guard renameatx_np(stageFD, "clean", parentFD, saveName, flags) == 0 else { throw posixError() }
        } catch {
            if let workName, workIdentity != nil,
               renameatx_np(stageFD, "save.work", parentFD, workName, UInt32(RENAME_EXCL)) != 0 {
                retainStage = true
                throw TransferError.rollbackFailed(stage.path)
            }
            throw error
        }
        return backupURL
    }

    private static func posixError() -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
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

    private static func collectRegularFiles(in root: URL, forBackup: Bool = false) throws -> [(relative: String, url: URL)] {
        let base = root.standardizedFileURL.path
        var out: [(String, URL)] = []
        var enumerationError: Error?
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey],
            options: forBackup ? [] : [.skipsHiddenFiles],
            errorHandler: { _, error in enumerationError = error; return false }
        ) else { throw TransferError.unsafeFile(root.lastPathComponent) }
        for case let url as URL in enumerator {
            let name = url.lastPathComponent
            if !forBackup && (name == "__MACOSX" || name == ".DS_Store") {
                if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    enumerator.skipDescendants()
                }
                continue
            }
            let vals = try url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
            if vals.isSymbolicLink == true {
                throw TransferError.unsafeFile(name)
            }
            if vals.isRegularFile == true {
                let full = url.standardizedFileURL.path
                let rel = full.hasPrefix(base + "/") ? String(full.dropFirst(base.count + 1)) : name
                out.append((rel, url))
            } else if forBackup && vals.isDirectory != true {
                throw TransferError.unsafeFile(name)
            }
        }
        if let enumerationError { throw enumerationError }
        return out
    }
}
