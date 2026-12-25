import Foundation
import AppKit
import Darwin
import SaveArchive
import CryptoKit

/// Safe import/export of game saves (folder or .zip from Switch / JKSV / Checkpoint / Ryujinx)
/// with automatic backup of any existing local save before overwriting.
enum SaveTransfer {
    // Slots share the same parent. Keep a stable per-directory tag on new
    // backup names. Never infer ownership of unlabelled legacy directories.
    static func backupTag(_ save: URL) -> String {
        SHA256.hash(data: Data(save.lastPathComponent.utf8)).prefix(16)
            .map { String(format: "%02x", $0) }.joined()
    }

    static func backupDates(for save: URL) throws -> [Date] {
        let parent = save.deletingLastPathComponent().appendingPathComponent("save-backups", isDirectory: true)
        try CloudGate.noLinks(parent)
        let children: [URL]
        do {
            children = try FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        } catch CocoaError.fileReadNoSuchFile { return [] }
        let end = "-" + backupTag(save)
        let formatter = backupDateFormatter()
        return try children.compactMap { url -> Date? in
            try Task.checkCancellation()
            let name = url.lastPathComponent
            guard name.hasSuffix(end),
                  name.range(of: #"\Abefore-import-[0-9]{8}-[0-9]{6}-[0-9a-f]{6}-[0-9a-f]{32}\z"#, options: .regularExpression) != nil
            else { return nil }
            let attrs = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard attrs.isDirectory == true, attrs.isSymbolicLink == false else { return nil }
            return formatter.date(from: String(name.dropFirst("before-import-".count).prefix(15)))
        }.sorted(by: >)
    }

    private static func backupDateFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter
    }

    enum TransferError: LocalizedError {
        case unsupportedGame
        case noSavesToExport
        case emptySource
        case unsafeFile(String)
        case tooLarge
        case archiveFailed
        case gameRunning
        case backupUnverified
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
            case .backupUnverified:
                return L.t("Could not verify the backup of the current save. Import stopped.",
                           "Не удалось проверить резервную копию текущего сохранения. Импорт остановлен.")
            case .rollbackFailed(let path):
                return L.t("Could not roll back save import. Recovery files are in \(path).",
                           "Не удалось откатить импорт сохранения. Файлы для восстановления находятся в \(path).")
            }
        }
    }

    private static let fm = FileManager.default
    private static let maxBytes: Int64 = 256 * 1024 * 1024
    private static let maxFileBytes: Int64 = 64 * 1024 * 1024 // CloudGate.nxPayload already enforces this.
    private static let maxArchiveBytes = maxBytes + 16 * 1024 * 1024 // Allow ZIP headers and compression overhead.
    private static let maxArchiveEntries = 16_384
    private static let zipRootMarker = ".native-tactics-save-v1"
    private static let ioChunk = 64 * 1024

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
        try CloudGate.noLinks(saveDir)
        try CloudGate.noLinks(zipURL)
        guard fm.fileExists(atPath: saveDir.path) else { throw TransferError.noSavesToExport }
        let files = try collectRegularFiles(in: saveDir)
        guard !files.isEmpty else { throw TransferError.noSavesToExport }
        var markerInfo = stat()
        guard lstat(saveDir.appendingPathComponent(zipRootMarker).path, &markerInfo) != 0,
              errno == ENOENT else { throw TransferError.unsafeFile(zipRootMarker) }
        var total: Int64 = 0
        for item in files {
            var st = stat()
            guard lstat(item.url.path, &st) == 0, st.st_mode & S_IFMT == S_IFREG else {
                throw TransferError.unsafeFile(item.relative)
            }
            let sz = Int64(st.st_size)
            guard sz <= maxFileBytes else { throw TransferError.unsafeFile(item.relative) }
            total += sz
            guard total <= maxBytes else { throw TransferError.tooLarge }
        }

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

        // Record that the ZIP root is the actual game save layout.
        try Data().write(to: stageDir.appendingPathComponent(zipRootMarker))
        let addMarker = Process()
        addMarker.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        addMarker.currentDirectoryURL = stageDir
        addMarker.arguments = ["-q", "-g", stageZip.path, zipRootMarker]
        try addMarker.run()
        addMarker.waitUntilExit()
        guard addMarker.terminationStatus == 0 else { throw TransferError.archiveFailed }

        try CloudGate.noLinks(zipURL)
        guard Darwin.rename(stageZip.path, zipURL.path) == 0 else { throw posixError() }
        return files.count
    }

    static func importSave(from sourceURL: URL, into saveDir: URL, entry: LibraryEntry? = nil,
                           byteLimit: Int64 = maxBytes, validatePaths: (([String]) throws -> Void)? = nil,
                           beforeBackupCheck: (() throws -> Void)? = nil,
                           beforePublish: (() throws -> Void)? = nil) throws -> (importedFiles: Int, backupURL: URL?) {
        func checkGameStopped() throws {
            if CloudSync.running { throw TransferError.gameRunning }
            if let entry, NSRunningApplication.runningApplications(withBundleIdentifier: entry.bundleID)
                .contains(where: { !$0.isTerminated }) {
                throw TransferError.gameRunning
            }
        }
        try checkGameStopped()
        // O_NOFOLLOW on the last component does not cover a selected file's ancestors.
        try CloudGate.noLinks(sourceURL)
        let stageDir = fm.temporaryDirectory.appendingPathComponent("nt-save-import-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: stageDir) }
        try SecureStore.privateDir(stageDir)

        let budget = min(maxBytes, max(0, byteLimit))
        var sourceInfo = stat()
        guard lstat(sourceURL.path, &sourceInfo) == 0 else {
            if errno == ENOENT { throw TransferError.emptySource }
            throw posixError()
        }

        let collected: [(relative: String, url: URL)]
        switch sourceInfo.st_mode & S_IFMT {
        case S_IFDIR:
            collected = try collectRegularFiles(in: unwrapSingleRootDir(sourceURL))
        case S_IFREG where sourceURL.pathExtension.lowercased() == "zip":
            let unpacked = stageDir.appendingPathComponent("unpacked", isDirectory: true)
            try SecureStore.privateDir(unpacked)
            let preservesRoot = try extractZip(sourceURL, to: unpacked, budget: budget)
            collected = try collectRegularFiles(in: preservesRoot ? unpacked : unwrapSingleRootDir(unpacked))
        case S_IFREG:
            // No intermediate unbounded copy for a directly selected save.
            collected = [(sourceURL.lastPathComponent, sourceURL)]
        default:
            throw TransferError.unsafeFile(sourceURL.lastPathComponent)
        }
        guard !collected.isEmpty else { throw TransferError.emptySource }
        try validatePaths?(collected.map(\.relative))

        // Build clean replacement folder in stage before touching real saveDir.
        let cleanDir = stageDir.appendingPathComponent("clean", isDirectory: true)
        try SecureStore.privateDir(cleanDir)
        var remaining = budget
        for item in collected {
            let data = try readSaveFile(item.url, remaining: remaining, relative: item.relative)
            remaining -= Int64(data.count)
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
                                   beforeBackupCheck: beforeBackupCheck, beforePublish: beforePublish)
        }
        return (collected.count, backupURL)
    }

    private static func replaceSave(at saveDir: URL, with cleanDir: URL, workName: String?, checkGameStopped: () throws -> Void,
                                    beforeBackupCheck: (() throws -> Void)?, beforePublish: (() throws -> Void)?) throws -> URL? {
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
        // Stage on the save volume so all publication and rollback operations are renames.
        let stageName = ".nt-save-import-\(UUID().uuidString).work"
        let stage = parent.appendingPathComponent(stageName, isDirectory: true)
        guard mkdirat(parentFD, stageName, 0o700) == 0 else { throw posixError() }
        var retainStage = false
        defer { if !retainStage { try? CloudGate.removeTreeRelative(parentFD: parentFD, name: stageName) } }
        let stageFD = try CloudGate.openDirRelative(rootFD: parentFD, components: [stageName])
        defer { close(stageFD) }
        var backupURL: URL? = nil
        // A recovery volume can differ from the live slot. Only rename *within*
        // each volume and expose the final backup name after byte verification.
        let backupsParent = parent.appendingPathComponent("save-backups", isDirectory: true)
        let scratchName = ".nt-save-copy-\(UUID().uuidString).work"
        let scratch = backupsParent.appendingPathComponent(scratchName, isDirectory: true)
        let stagedBackup = scratch.appendingPathComponent("prior", isDirectory: true)
        var backups: Int32 = -1
        var scratchFD: Int32 = -1
        var scratchIdentity: RootIdentity?
        var backupParentIdentity: RootIdentity?
        var backupIdentity: RootIdentity?
        defer {
            if let scratchIdentity {
                try? CloudGate.discardBackupScratch(parentFD: backups, name: scratchName, identity: scratchIdentity)
            }
            if scratchFD >= 0 { close(scratchFD) }
            if backups >= 0 { close(backups) }
        }
        if saveIdentity != nil, try !collectRegularFiles(in: saveDir, forBackup: true).isEmpty {
            try CloudGate.noLinks(backupsParent)
            backups = try CloudGate.openDirRelative(rootFD: parentFD, components: ["save-backups"], create: true)
            let rootID = try RootIdentity.ofFD(backups)
            try CloudGate.verifyRootFD(backups, url: backupsParent, expected: rootID)
            backupParentIdentity = rootID
            guard mkdirat(backups, scratchName, 0o700) == 0 else { throw posixError() }
            scratchFD = try CloudGate.openDirRelative(rootFD: backups, components: [scratchName])
            let owned = try RootIdentity.ofFD(scratchFD)
            scratchIdentity = owned
            try CloudGate.verifyRootFD(scratchFD, url: scratch, expected: owned)
            try fm.copyItem(at: saveDir, to: stagedBackup)
            backupIdentity = try RootIdentity.of(stagedBackup)
            let df = backupDateFormatter()
            let suffix = UUID().uuidString.prefix(6).lowercased()
            backupURL = backupsParent.appendingPathComponent("before-import-\(df.string(from: Date()))-\(suffix)-\(backupTag(saveDir))", isDirectory: true)
        }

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
            try beforeBackupCheck?()   // fault injection only, never the final account check
            try checkGameStopped()
            if let saveIdentity {
                do {
                    if let backupURL, let backupIdentity, let backupParentIdentity, let scratchIdentity {
                        let source = try CloudGate.openDirRelative(rootFD: parentFD, components: [saveName])
                        defer { close(source) }
                        let backup = try CloudGate.openDirRelative(rootFD: scratchFD, components: ["prior"])
                        defer { close(backup) }
                        guard try RootIdentity.ofFD(source) == saveIdentity,
                              try RootIdentity.ofFD(backup) == backupIdentity else { throw CloudError.changed }
                        try verifyBackupTree(source, backup)
                        try CloudGate.verifyRootFD(backup, url: stagedBackup, expected: backupIdentity)
                        try CloudGate.verifyRootFD(backups, url: backupsParent, expected: backupParentIdentity)
                        try CloudGate.verifyRootFD(scratchFD, url: scratch, expected: scratchIdentity)
                        guard renameatx_np(scratchFD, "prior", backups, backupURL.lastPathComponent, UInt32(RENAME_EXCL)) == 0
                        else { throw posixError() }
                        try CloudGate.noLinks(backupURL)
                        try CloudGate.verifyRootFD(backup, url: backupURL, expected: backupIdentity)
                    } else {
                        // An initially empty slot must not gain unprotected files before the swap.
                        guard backupURL == nil, backupIdentity == nil, backupParentIdentity == nil, scratchIdentity == nil,
                              try collectRegularFiles(in: saveDir, forBackup: true).isEmpty else { throw CloudError.changed }
                    }
                } catch { throw TransferError.backupUnverified }
            }
            // Validate the active user after the (potentially long) byte comparison.
            // A valid backup remains available even when the caller rejects the new slot.
            try beforePublish?()
            try checkGameStopped()
            guard try RootIdentity.of(parent) == parentIdentity,
                  try directoryIdentity(saveName) == saveIdentity,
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

    // Both roots are pinned. Check every entry, including hidden files and empty directories.
    // Use the size of the existing save, independent of the importer's size budget.
    private static func verifyBackupTree(_ source: Int32, _ backup: Int32) throws {
        func check(_ fd: Int32, _ expected: stat) throws {
            var actual = stat()
            guard fstat(fd, &actual) == 0, actual.st_dev == expected.st_dev, actual.st_ino == expected.st_ino,
                  actual.st_mode == expected.st_mode, actual.st_size == expected.st_size,
                  actual.st_mtimespec.tv_sec == expected.st_mtimespec.tv_sec,
                  actual.st_mtimespec.tv_nsec == expected.st_mtimespec.tv_nsec,
                  actual.st_ctimespec.tv_sec == expected.st_ctimespec.tv_sec,
                  actual.st_ctimespec.tv_nsec == expected.st_ctimespec.tv_nsec else { throw CloudError.changed }
        }
        func fill(_ fd: Int32, _ bytes: inout [UInt8], _ count: Int) throws {
            try bytes.withUnsafeMutableBytes { raw in
                var offset = 0
                while offset < count {
                    let n = Darwin.read(fd, raw.baseAddress!.advanced(by: offset), count - offset)
                    if n < 0 && errno == EINTR { continue }
                    guard n > 0 else { throw CloudError.changed }
                    offset += n
                }
            }
        }
        var left = [UInt8](repeating: 0, count: ioChunk)
        var right = left
        func compare(_ original: Int32, _ copy: Int32) throws {
            var old = stat(), saved = stat()
            guard fstat(original, &old) == 0, fstat(copy, &saved) == 0 else { throw CloudError.changed }
            let files = try CloudGate.listDirFD(original)
            let copies = try CloudGate.listDirFD(copy)
            guard files.count == copies.count else { throw CloudError.changed }
            for (a, b) in zip(files, copies) {
                guard a.name.utf8.elementsEqual(b.name.utf8), a.type == b.type else { throw CloudError.changed }
                let flags = O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW | (a.type == S_IFDIR ? O_DIRECTORY : 0)
                let l = openat(original, a.name, flags)
                guard l >= 0 else { throw CloudError.changed }
                defer { close(l) }
                let r = openat(copy, b.name, flags)
                guard r >= 0 else { throw CloudError.changed }
                defer { close(r) }
                try check(l, a.st)
                try check(r, b.st)
                if a.type == S_IFDIR {
                    try compare(l, r)
                } else {
                    guard a.type == S_IFREG, a.st.st_size >= 0, a.st.st_size == b.st.st_size,
                          b.st.st_nlink == 1 else { throw CloudError.changed }
                    var remaining = a.st.st_size
                    while remaining > 0 {
                        let n = Int(min(off_t(ioChunk), remaining))
                        try fill(l, &left, n)
                        try fill(r, &right, n)
                        guard left.prefix(n).elementsEqual(right.prefix(n)) else { throw CloudError.changed }
                        remaining -= off_t(n)
                    }
                }
                try check(l, a.st)
                try check(r, b.st)
            }
            try check(original, old)
            try check(copy, saved)
        }
        try compare(source, backup)
    }

    private static func posixError() -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }

    /// Open and inspect the same descriptor that supplies the data. A growing file still cannot
    /// exceed the budget during reads; a swapped symlink/FIFO cannot be read as a save file.
    private static func openRegular(_ url: URL) throws -> (fd: Int32, size: Int64) {
        try CloudGate.noLinks(url)
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw posixError() }
        var keep = false
        defer { if !keep { close(fd) } }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw posixError() }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0 else {
            throw TransferError.unsafeFile(url.lastPathComponent)
        }
        keep = true
        return (fd, info.st_size)
    }

    private static func readSaveFile(_ url: URL, remaining: Int64, relative: String) throws -> Data {
        let (fd, size) = try openRegular(url)
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        guard size <= remaining else { throw TransferError.tooLarge }
        guard size <= maxFileBytes else { throw TransferError.unsafeFile(relative) }
        let limit = min(remaining, maxFileBytes)
        var data = Data()
        while let chunk = try handle.read(upToCount: min(ioChunk, Int(limit) - data.count + 1)), !chunk.isEmpty {
            let count = Int64(data.count + chunk.count)
            guard count <= remaining else { throw TransferError.tooLarge }
            guard count <= maxFileBytes else { throw TransferError.unsafeFile(relative) }
            data.append(chunk)
        }
        return data
    }

    /// Extract only regular files/directories. Do not rely on declared sizes: check each
    /// decompressed chunk before writing it, including bytes in subsequently ignored entries.
    private static func extractZip(_ source: URL, to root: URL, budget: Int64) throws -> Bool {
        let (fd, size) = try openRegular(source)
        defer { close(fd) }
        guard size <= maxArchiveBytes else { throw TransferError.tooLarge }
        guard let reader = archive_read_new() else { throw TransferError.archiveFailed }
        defer { _ = archive_read_free(reader) }
        guard archive_read_support_filter_none(reader) == 0,
              archive_read_support_format_zip_seekable(reader) == 0,
              archive_read_open_fd(reader, fd, ioChunk) == 0 else { throw TransferError.archiveFailed }

        var entry: OpaquePointer?
        var count = 0
        var preservesRoot = false
        var remaining = budget
        var buffer = [UInt8](repeating: 0, count: ioChunk)
        while true {
            let status = archive_read_next_header(reader, &entry)
            if status == 1 { break } // ARCHIVE_EOF
            guard status == 0, let entry, let path = archive_entry_pathname_utf8(entry),
                  let name = String(validatingUTF8: path) else { throw TransferError.archiveFailed }
            let kind = archive_entry_filetype(entry)
            let isDir = kind == S_IFDIR
            guard (isDir || kind == S_IFREG), archive_entry_symlink(entry) == nil,
                  archive_entry_hardlink(entry) == nil else { throw TransferError.unsafeFile(name) }
            let trimmed = isDir && name.hasSuffix("/") ? String(name.dropLast()) : name
            let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false)
            guard name.utf8.count <= 1024, !name.contains("\\"),
                  !name.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }),
                  !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
                throw TransferError.unsafeFile(name)
            }
            let dst = parts.reduce(root) { $0.appendingPathComponent(String($1), isDirectory: false) }
            let declared = archive_entry_size(entry)
            guard declared >= 0 else { throw TransferError.archiveFailed }
            if name == zipRootMarker && !isDir && declared == 0 {
                guard !preservesRoot else { throw TransferError.unsafeFile(name) }
                preservesRoot = true
            } else {
                count += 1
                guard count <= maxArchiveEntries else { throw TransferError.tooLarge }
            }
            if isDir {
                guard declared == 0 else { throw TransferError.archiveFailed }
                try fm.createDirectory(at: dst, withIntermediateDirectories: true)
                continue
            }
            guard declared <= remaining else { throw TransferError.tooLarge }
            guard declared <= maxFileBytes else { throw TransferError.unsafeFile(name) }

            try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            let output = open(dst.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard output >= 0 else { throw posixError() }
            let handle = FileHandle(fileDescriptor: output, closeOnDealloc: true)
            defer { try? handle.close() }
            var written: Int64 = 0
            while true {
                let request = min(ioChunk, Int(min(declared - written, remaining)) + 1)
                let n = buffer.withUnsafeMutableBytes { archive_read_data(reader, $0.baseAddress, request) }
                guard n >= 0 else { throw TransferError.archiveFailed }
                if n == 0 { break }
                guard Int64(n) <= remaining else { throw TransferError.tooLarge }
                guard Int64(n) <= declared - written else { throw TransferError.archiveFailed }
                try buffer.withUnsafeBytes { bytes in
                    try handle.write(contentsOf: Data(bytes: bytes.baseAddress!, count: n))
                }
                written += Int64(n)
                remaining -= Int64(n)
            }
            guard written == declared else { throw TransferError.archiveFailed }
            try handle.close()
        }
        guard count > 0 else { throw TransferError.emptySource }
        return preservesRoot
    }

    /// If a folder/ZIP contains a single top-level wrapper directory (e.g. `010067300059A000/`,
    /// `save/`, `saves/`, or a JKSV/backup wrapper), unwrap one level so imported files land directly
    /// inside the game's `save/` folder, while preserving game-internal subdirectories like `slot1/`.
    private static func isWrapperDirName(_ name: String) -> Bool {
        let low = name.lowercased()
        if low == "save" || low == "saves" { return true }
        if name.count == 16 && name.allSatisfy(\.isHexDigit) { return true }
        if low.contains("jksv") || low.contains("backup") || low.contains("export") { return true }
        return false
    }

    private static func unwrapSingleRootDir(_ dir: URL) -> URL {
        let children = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])) ?? [])
            .filter { $0.lastPathComponent != "__MACOSX" && $0.lastPathComponent != ".DS_Store" }
        guard children.count == 1 else { return dir }
        let only = children[0]
        let vals = try? only.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        if vals?.isDirectory == true && vals?.isSymbolicLink != true && isWrapperDirName(only.lastPathComponent) {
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
