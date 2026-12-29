import Foundation
import AppKit
import CryptoKit
import Darwin
import UniformTypeIdentifiers

/// Metadata for an optional `.app` archive stored beside the CloudSync root in `NativeTacticsApps/`.
struct CloudAppInfo: Equatable {
    var titleID: String
    var title: String
    var appFileName: String
    var zipFileName: String
    var bundleID: String
    var engine: String
    var sizeBytes: Int64
    var sha256: String
    var uploadedAt: String
    var device: String
    var provider: CloudProvider
    var providerName: String
    var archivePath: String
    /// SHA-256 of the core engine binary inside the `.app` (e.g. `Contents/MacOS/dmhost`), for instant freshness checks.
    var hostBinarySHA256: String? = nil
    /// ISO-8601 modification timestamp of that engine binary when archived.
    var hostModifiedAt: String? = nil
    /// Optional verified BuildReceipt schema version & canonical SHA-256 captured from the exact archived `.app`.
    var receiptSchemaVersion: Int? = nil
    var receiptSHA256: String? = nil
    var receiptCompleteness: String? = nil
    /// Ordered ZIP segments. A legacy manifest points to one complete ZIP.
    var parts: [String] = []
    var origin: CloudAppStore.ManifestOrigin = .unverified

    var archiveFileNames: [String] { parts.isEmpty ? [zipFileName] : parts }
}

/// Compact local build fingerprint: engine binary SHA-256 plus verified `BuildReceipt` state (never reads multi-GB assets).
struct LocalBuildStamp: Equatable {
    enum ReceiptState: Equatable {
        case verified(schemaVersion: Int, sha256: String, completeness: String)
        case legacyMissing
        case unsupportedSchema(Int)
        case corrupt(String)
        case mismatch([String])
    }

    var hostBinarySHA256: String
    var modifiedAt: Date
    var receiptState: ReceiptState = .legacyMissing
    var receiptTitleID: String? = nil
}

/// Composition comparison between a local `.app` and its cloud archive.
/// Note: `.upToDate` confirms matching verified `BuildReceipt` composition (not full-byte ROM/archive equality).
enum CloudAppSyncStatus: Equatable {
    case upToDate(cloudDate: Date?)
    case localNewer(localDate: Date?, cloudDate: Date?)
    case cloudNewer(localDate: Date?, cloudDate: Date?)
    case different(localDate: Date?, cloudDate: Date?)
    case unverified(reason: String, cloudDate: Date?)

    var isOutdatedCloud: Bool {
        if case .localNewer = self { return true }
        return false
    }
    var isNewerInCloud: Bool {
        if case .cloudNewer = self { return true }
        return false
    }
    var isDifferent: Bool {
        if case .different = self { return true }
        return false
    }
    var isUnverified: Bool {
        if case .unverified = self { return true }
        return false
    }
    var cloudDate: Date? {
        switch self {
        case .upToDate(let d), .localNewer(_, let d), .cloudNewer(_, let d), .different(_, let d), .unverified(_, let d):
            return d
        }
    }
}

enum CloudAppStore {
    enum ManifestOrigin: Equatable {
        case verified, unverified, invalid
    }

    enum CloudUploadFileState: Equatable {
        case uploading
        case uploaded
        case unconfirmed
        case failed(String)
    }

    /// One destination explicitly shown in the UI. A missing manifest allows creation only.
    struct UploadApproval {
        let path: String
        let anchorPath: String
        let anchor: RootIdentity
        let source: RootIdentity
        let transport: [String]
        let previous: CloudAppInfo?
    }

    struct UploadResult {
        let providerNames: String
        let confirmed: Bool
    }

    enum StoreError: LocalizedError {
        case unavailable
        case invalid
        case placeholder
        case exists
        case hashMismatch
        case invalidOrigin
        case unverifiedOrigin
        case busy
        case cancelled
        case io(String)
        var errorDescription: String? {
            switch self {
            case .unavailable: return L.t("Cloud apps folder is unavailable.", "Папка облачных приложений недоступна.")
            case .invalid: return L.t("Cloud app archive is invalid.", "Архив облачного приложения повреждён.")
            case .placeholder: return L.t("Cloud app archive is still downloading. Wait for iCloud/Google Drive to finish, then try again.",
                                          "Архив ещё скачивается. Дождитесь завершения загрузки iCloud/Google Drive и повторите.")
            case .exists: return L.t("An app with this name already exists at the destination.", "Приложение с таким именем уже есть в папке назначения.")
            case .hashMismatch: return L.t("Cloud app archive failed the integrity check.", "Архив не прошёл проверку целостности.")
            case .invalidOrigin: return L.t("Cloud app manifest failed authentication.", "Подлинность манифеста облачного приложения не подтверждена.")
            case .unverifiedOrigin: return L.t("Installation cancelled because the cloud app’s origin is unverified.", "Установка отменена: происхождение облачного приложения не подтверждено.")
            case .busy: return L.t("Another cloud app transfer is in progress.", "Уже идёт другая передача облачного приложения.")
            case .cancelled: return L.t("Upload stopped. Progress is saved and will resume next time.", "Выгрузка остановлена. Прогресс сохранён и продолжится при следующем запуске.")
            case .io(let s): return s
            }
        }
    }

    private static let fm = FileManager.default
    private static let schema = 1
    private static let maxMetaBytes = 64 * 1024
    private static let maxIconBytes = 512 * 1024
    static let chunkSizeBytes: Int64 = 64 * 1024 * 1024
    private static let maxParts = 999
    private static let manifestLock = NSLock()
    private static let unverifiedOriginAttribute = "local.nativetactics.cloud-origin-unverified"
    private static let uploadConfirmAttempts = 3

    static var uploadConfirmPollInterval: TimeInterval = 1.0
    static var uploadConfirmTimeoutPerPart: TimeInterval = 900.0
    static var uploadPipelineDepth: Int = 1
    private static let cancelLock = NSLock()
    private static var uploadCancelRequested = false

    static func resetUploadCancel() {
        cancelLock.withLock { uploadCancelRequested = false }
    }

    static func cancelActiveUpload() {
        cancelLock.withLock { uploadCancelRequested = true }
    }

    static func isUploadCancelled() -> Bool {
        cancelLock.withLock { uploadCancelRequested }
    }
    static var uploadStageBaseURL: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent("NativeTactics/upload-stage", isDirectory: true)
    }()

    private struct UploadCheckpoint: Codable {
        let appSignature: String
        let versionTag: String
        let sha256: String
        let size: Int64
        let chunkSizeBytes: Int64
        let hostBinarySHA256: String?
        let hostModifiedAt: String?
        let receiptSchemaVersion: Int?
        let receiptSHA256: String?
        let receiptCompleteness: String?
    }

    /// Fingerprint the entire bundle without reading GB-sized resources. lstat captures inode,
    /// mode, size and nanosecond mtime/ctime (including same-size writes and metadata changes).
    /// Do not traverse resource symlinks: ditto archives them as links, not their targets.
    static func uploadSourceSignature(at appURL: URL) throws -> String {
        let source = appURL.standardizedFileURL
        var rootStat = stat()
        guard lstat(source.path, &rootStat) == 0, (rootStat.st_mode & S_IFMT) == S_IFDIR else {
            throw StoreError.invalid
        }
        let root = source.resolvingSymlinksInPath()
        var records: [(String, [String])] = []
        func record(_ url: URL, relative: String) throws -> Bool {
            var st = stat()
            guard lstat(url.path, &st) == 0 else { throw StoreError.unavailable }
            let kind = st.st_mode & S_IFMT
            guard kind == S_IFREG || kind == S_IFDIR || kind == S_IFLNK else { throw StoreError.invalid }
            let link = kind == S_IFLNK ? try fm.destinationOfSymbolicLink(atPath: url.path) : ""
            records.append((relative, [
                relative, String(st.st_dev), String(st.st_ino), String(st.st_mode), String(st.st_uid),
                String(st.st_gid), String(st.st_flags), String(st.st_size),
                String(st.st_mtimespec.tv_sec), String(st.st_mtimespec.tv_nsec),
                String(st.st_ctimespec.tv_sec), String(st.st_ctimespec.tv_nsec), link
            ]))
            return kind == S_IFDIR
        }
        _ = try record(root, relative: root.lastPathComponent)
        var directories: [(URL, String)] = [(root, "")]
        while let (directory, parent) = directories.popLast() {
            for child in try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: []) {
                let name = child.lastPathComponent
                let relative = parent.isEmpty ? name : parent + "/" + name
                if try record(child, relative: relative) { directories.append((child, relative)) }
            }
        }
        var digest = SHA256()
        for (_, fields) in records.sorted(by: { $0.0 < $1.0 }) {
            // Length-prefix each value to cover arbitrary legal file names and link targets.
            for field in fields {
                let bytes = Data(field.utf8)
                digest.update(data: Data("\(bytes.count):".utf8))
                digest.update(data: bytes)
            }
        }
        return "tree-v1:" + digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Reject corrupt staging files, including changes that preserve the stored size.
    static func matchesUploadArchive(_ file: URL, expectedSHA256: String, expectedSize: Int64,
                                     progress: ((Double) -> Void)? = nil) throws -> Bool {
        var st = stat()
        guard expectedSize > 0, lstat(file.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG,
              Int64(st.st_size) == expectedSize else { return false }
        let computed = try streamingSHA256(of: file, onProgress: progress, checkCancellation: true)
        return computed.sizeBytes == expectedSize && computed.sha256 == expectedSHA256
    }

    private static func formatElapsed(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }

    private static func formatUploadStatus(
        providerName: String, confirmed: Int, total: Int, inFlight: Int,
        confirmedBytes: Int64, elapsed: TimeInterval
    ) -> String {
        let elapsedText = formatElapsed(elapsed)
        if total == 1 {
            if elapsed < 2.0 {
                return L.t("Uploading archive to \(providerName)…", "Отправка архива в \(providerName)…")
            }
            return L.t("Uploading archive to \(providerName) (\(elapsedText))…",
                       "Отправка архива в \(providerName) (\(elapsedText))…")
        }
        var speedText = ""
        if confirmedBytes > 0 && elapsed >= 1.0 {
            let mbps = Double(confirmedBytes) / (1024.0 * 1024.0) / elapsed
            speedText = String(format: " · %.1f MB/s", mbps)
        }
        if inFlight == 1 && elapsed < 2.0 {
            let partNumber = min(total, confirmed + 1)
            return L.t("Uploading part \(partNumber) of \(total) to \(providerName)…",
                       "Отправка части \(partNumber) из \(total) в \(providerName)…")
        }
        if inFlight > 1 {
            return L.t("Uploaded \(confirmed)/\(total) to \(providerName) (\(inFlight) in flight\(speedText), \(elapsedText))",
                       "Подтверждено \(confirmed)/\(total) в \(providerName) (в очереди \(inFlight)\(speedText), \(elapsedText))")
        }
        return L.t("Uploaded \(confirmed)/\(total) to \(providerName)\(speedText) (\(elapsedText))",
                   "Подтверждено \(confirmed)/\(total) в \(providerName)\(speedText) (\(elapsedText))")
    }
    static var checkCloudUploadState: (URL) -> CloudUploadFileState = { url in
        var file = stat()
        guard lstat(url.path, &file) == 0 else {
            return .failed(NSError(domain: NSPOSIXErrorDomain, code: Int(errno)).localizedDescription)
        }
        guard file.st_mode & S_IFMT == S_IFREG else { return .failed(StoreError.invalid.localizedDescription) }
        var url = url
        url.removeAllCachedResourceValues()
        do {
            let values = try url.resourceValues(forKeys: [
                .isUbiquitousItemKey, .ubiquitousItemIsUploadedKey,
                .ubiquitousItemIsUploadingKey, .ubiquitousItemUploadingErrorKey
            ])
            guard values.isUbiquitousItem == true else { return .unconfirmed }
            if let error = values.ubiquitousItemUploadingError { return .failed(error.localizedDescription) }
            return values.ubiquitousItemIsUploaded == true && values.ubiquitousItemIsUploading != true
                ? .uploaded : .uploading
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    private static func manifestKey(create: Bool = false) -> SymmetricKey? {
        guard let storageKey = try? SecureStore.key(create: create) else { return nil }
        return HKDF<SHA256>.deriveKey(inputKeyMaterial: storageKey,
                                     info: Data("Native Tactics cloud app manifest v1".utf8),
                                     outputByteCount: 32)
    }

    private static func manifestKeyID(_ key: SymmetricKey) -> String {
        key.withUnsafeBytes { Data(SHA256.hash(data: Data($0))).base64EncodedString() }
    }

    private static func manifestOrigin(_ manifest: [String: Any], titleID: String) -> ManifestOrigin {
        guard let raw = manifest["originHMAC"] else { return .unverified }
        guard let auth = raw as? [String: String],
              let keyID = auth["keyID"], Data(base64Encoded: keyID)?.count == 32,
              let encoded = auth["tag"], let tag = Data(base64Encoded: encoded), tag.count == 32,
              manifest["titleID"] as? String == titleID else { return .invalid }
        guard let key = manifestKey(), manifestKeyID(key) == keyID else { return .unverified }
        var payload = manifest
        payload.removeValue(forKey: "originHMAC")
        guard let bytes = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
              HMAC<SHA256>.isValidAuthenticationCode(tag, authenticating: bytes, using: key) else { return .invalid }
        return .verified
    }

    // Keep the launch warning with the installed bundle even if its library index is lost.
    static func hasUnverifiedOrigin(at url: URL) -> Bool {
        let size = getxattr(url.path, unverifiedOriginAttribute, nil, 0, 0, XATTR_NOFOLLOW)
        return size >= 0 || (errno != ENOATTR && errno != ENOTSUP)
    }

    private static func recordOrigin(on fd: Int32, unverified: Bool) throws {
        let result: Int32
        if unverified {
            var value: UInt8 = 1
            result = fsetxattr(fd, unverifiedOriginAttribute, &value, 1, 0, 0)
        } else {
            result = fremovexattr(fd, unverifiedOriginAttribute, 0)
            if result != 0 && (errno == ENOATTR || errno == ENOTSUP) { return }
        }
        guard result == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    }

    static func cleanupStaleStagingDirs(in temporaryDirectory: URL = FileManager.default.temporaryDirectory) {
        let cutoff = Date().addingTimeInterval(-10 * 60)
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]
        guard let contents = try? fm.contentsOfDirectory(at: temporaryDirectory, includingPropertiesForKeys: Array(keys)) else { return }
        for dir in contents where dir.lastPathComponent.hasPrefix("nt-upload-") {
            guard let values = try? dir.resourceValues(forKeys: keys),
                  values.isDirectory == true, values.isSymbolicLink != true,
                  let modified = values.contentModificationDate, modified < cutoff else { continue }
            let fd = open(dir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { continue }
            defer { close(fd) }
            // An upload from another running instance may have an old staging directory.
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { continue }
            try? fm.removeItem(at: dir)
        }
    }

    private static func iconName(titleID: String) -> String { "\(titleID.uppercased()).icon.png" }

    /// Save a compact 256×256 PNG of a local `.app` icon into `Native Tactics/Apps/<TID>.icon.png` so other Macs see game icons before downloading.
    static func saveCloudIcon(forAppPath appPath: String, titleID: String, overwrite: Bool = false) {
        let tid = titleID.uppercased()
        guard CloudGate.title(tid), fm.fileExists(atPath: appPath) else { return }
        let targets = CloudSync.appsDirectories().filter { $0.dir.lastPathComponent == "Apps" }
        guard !targets.isEmpty else { return }
        var pngData: Data?
        for target in targets {
            let iconURL = target.dir.appendingPathComponent(iconName(titleID: tid))
            if !overwrite && fm.fileExists(atPath: iconURL.path) { continue }
            if pngData == nil {
                pngData = renderIconPNG(forAppPath: appPath)
                guard pngData != nil else { return }
            }
            guard let data = pngData, data.count <= maxIconBytes else { return }
            do {
                try CloudGate.noLinks(target.dir.deletingLastPathComponent())
                try SecureStore.privateDir(target.dir)
                let dirFD = try openDirPinned(target.dir)
                defer { close(dirFD) }
                let stage = ".icon-\(UUID().uuidString).png"
                let stageURL = target.dir.appendingPathComponent(stage)
                defer { _ = unlinkat(dirFD, stage, 0) }
                try data.write(to: stageURL, options: .atomic)
                _ = renameat(dirFD, stage, dirFD, iconName(titleID: tid))
            } catch {
                continue
            }
        }
    }

    private static func renderIconPNG(forAppPath appPath: String) -> Data? {
        let icon = NSWorkspace.shared.icon(forFile: appPath)
        let size = NSSize(width: 256, height: 256)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 256, pixelsHigh: 256,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        icon.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .copy, fraction: 1.0)
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    /// Safely load a cached cloud icon (`Apps/<TID>.icon.png`), materializing small placeholders on a second Mac.
    static func loadCloudIcon(titleID: String) -> NSImage? {
        let tid = titleID.uppercased()
        guard CloudGate.title(tid) else { return nil }
        let name = iconName(titleID: tid)
        for target in CloudSync.appsDirectories() {
            guard let dirFD = try? openDirPinned(target.dir) else { continue }
            defer { close(dirFD) }
            var preSt = stat()
            guard fstatat(dirFD, name, &preSt, AT_SYMLINK_NOFOLLOW) == 0,
                  (preSt.st_mode & S_IFMT) == S_IFREG,
                  preSt.st_size > 0, preSt.st_size <= maxIconBytes else { continue }
            if preSt.st_blocks == 0 && (preSt.st_flags & UInt32(SF_DATALESS)) != 0 {
                try? fm.startDownloadingUbiquitousItem(at: target.dir.appendingPathComponent(name))
            }
            let fd = openat(dirFD, name, O_RDONLY | O_NOFOLLOW)
            guard fd >= 0 else { continue }
            defer { close(fd) }
            var st = stat()
            guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG,
                  st.st_size > 0, st.st_size <= maxIconBytes else { continue }
            var data = Data()
            data.reserveCapacity(Int(st.st_size))
            var buf = [UInt8](repeating: 0, count: 32 * 1024)
            var ok = true
            while true {
                let n = buf.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
                if n < 0 { ok = false; break }
                if n == 0 { break }
                data.append(buf, count: n)
                if data.count > maxIconBytes { ok = false; break }
            }
            if ok, let img = NSImage(data: data) { return img }
        }
        return nil
    }

    static func directorySize(at url: URL) -> Int64 {
        var total: Int64 = 0
        guard let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey], options: [.skipsHiddenFiles]) else { return 0 }
        for case let fileURL as URL in enumerator {
            guard let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  vals.isRegularFile == true else { continue }
            total += Int64(vals.fileSize ?? 0)
        }
        return total
    }

    private static func validateAppFileName(_ name: String) -> Bool {
        name == (name as NSString).lastPathComponent
            && !name.contains("..")
            && !name.contains("/")
            && name.lowercased().hasSuffix(".app")
            && name.count > 4
    }

    private static func validateZipFileName(_ name: String, titleID: String) -> Bool {
        guard name == (name as NSString).lastPathComponent,
              !name.contains(".."), !name.contains("/"), !name.contains("\0"),
              name.lowercased().hasSuffix(".zip") else { return false }
        let upper = titleID.uppercased()
        return name == "\(upper).zip" || name.hasPrefix("\(upper)-")
    }

    private static func partFileName(zipName: String, number: Int) -> String {
        zipName + String(format: ".%03d", number)
    }

    private static func validatePartFileName(_ name: String, zipName: String, number: Int) -> Bool {
        (1...maxParts).contains(number) && name == partFileName(zipName: zipName, number: number)
    }

    private static func metaName(titleID: String) -> String { "\(titleID.uppercased()).json" }

    /// Open a directory pinned by `O_NOFOLLOW` after checking no symlinks on the path.
    private static func openDirPinned(_ dir: URL) throws -> Int32 {
        try CloudGate.noLinks(dir)
        let fd = open(dir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else {
            throw (errno == ELOOP || errno == ENOTDIR ? StoreError.invalid : StoreError.unavailable)
        }
        return fd
    }

    /// Read a small regular JSON file via `openat(..., O_NOFOLLOW)` + `fstat` (bounded to 64 KiB).
    /// Allows File Provider (iCloud / Google Drive) to materialize tiny metadata files on a second Mac.
    private static func readSmallRegular(dirFD: Int32, dirURL: URL, name: String) throws -> Data {
        var preSt = stat()
        guard fstatat(dirFD, name, &preSt, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { throw StoreError.unavailable }
            throw StoreError.invalid
        }
        guard (preSt.st_mode & S_IFMT) == S_IFREG,
              preSt.st_size >= 0 && preSt.st_size <= maxMetaBytes else {
            throw StoreError.invalid
        }
        if preSt.st_size > 0 && preSt.st_blocks == 0 && (preSt.st_flags & UInt32(SF_DATALESS)) != 0 {
            try? fm.startDownloadingUbiquitousItem(at: dirURL.appendingPathComponent(name))
        }
        let fd = openat(dirFD, name, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else {
            if errno == ENOENT { throw StoreError.unavailable }
            if errno == EAGAIN || errno == ETIMEDOUT { throw StoreError.placeholder }
            throw StoreError.invalid
        }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0 else { throw StoreError.unavailable }
        guard (st.st_mode & S_IFMT) == S_IFREG else { throw StoreError.invalid }
        guard st.st_size >= 0 && st.st_size <= maxMetaBytes else { throw StoreError.invalid }
        var out = Data()
        out.reserveCapacity(Int(st.st_size))
        var buf = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let n = buf.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if n < 0 { throw StoreError.io("read failed") }
            if n == 0 { break }
            out.append(buf, count: n)
            if out.count > maxMetaBytes { throw StoreError.invalid }
        }
        return out
    }

    private static func archiveFileStat(dirFD: Int32, name: String) throws -> stat {
        var preSt = stat()
        guard fstatat(dirFD, name, &preSt, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { throw StoreError.unavailable }
            throw StoreError.invalid
        }
        guard (preSt.st_mode & S_IFMT) == S_IFREG else { throw StoreError.invalid }
        return preSt
    }

    private static func writeAll(_ bytes: UnsafeRawBufferPointer, to fd: Int32) throws {
        guard let base = bytes.baseAddress else { return }
        var written = 0
        while written < bytes.count {
            let n = write(fd, base.advanced(by: written), bytes.count - written)
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { throw StoreError.io("write failed") }
            written += n
        }
    }

    private static func openArchiveFile(dirFD: Int32, dirURL: URL, name: String, onMaterialize: () -> Void) throws -> Int32 {
        let st = try archiveFileStat(dirFD: dirFD, name: name)
        if (st.st_flags & UInt32(SF_DATALESS)) != 0 {
            onMaterialize()
            try? fm.startDownloadingUbiquitousItem(at: dirURL.appendingPathComponent(name))
        }
        // Opening and reading the data fork also triggers third-party File Providers such as Google Drive.
        let srcFD = openat(dirFD, name, O_RDONLY | O_NOFOLLOW)
        guard srcFD >= 0 else {
            if errno == ENOENT { throw StoreError.unavailable }
            if errno == EAGAIN || errno == ETIMEDOUT { throw StoreError.placeholder }
            throw StoreError.invalid
        }
        return srcFD
    }

    /// Reassemble the archive from pinned, regular files and hash the same bytes that will be extracted.
    private static func copyAndHashFromPinned(dirFD: Int32, dirURL: URL, info: CloudAppInfo, progress: ((Double?, String) -> Void)?, to dstURL: URL) throws -> String {
        let dstFD = open(dstURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard dstFD >= 0 else { throw StoreError.io("cannot create temp copy") }
        defer { close(dstFD) }

        let providerName = info.providerName
        let multipart = !info.parts.isEmpty
        var totalExpected = info.sizeBytes
        var hasher = SHA256()
        var total: Int64 = 0
        var lastReported: Int64 = 0
        var buffer = [UInt8](repeating: 0, count: 1024 * 1024)
        for name in info.archiveFileNames {
            let srcFD = try openArchiveFile(dirFD: dirFD, dirURL: dirURL, name: name) {
                progress?(nil, L.t("Downloading archive from \(providerName)…", "Скачивание архива из \(providerName)…"))
            }
            defer { close(srcFD) }
            var st = stat()
            guard fstat(srcFD, &st) == 0 else { throw StoreError.unavailable }
            guard (st.st_mode & S_IFMT) == S_IFREG else { throw StoreError.invalid }
            if totalExpected <= 0 { totalExpected = st.st_size }
            while true {
                let n = buffer.withUnsafeMutableBytes { read(srcFD, $0.baseAddress, $0.count) }
                if n < 0 {
                    if errno == EINTR { continue }
                    if errno == EAGAIN || errno == ETIMEDOUT { throw StoreError.placeholder }
                    throw StoreError.io("read failed")
                }
                if n == 0 { break }
                total += Int64(n)
                if multipart && total > totalExpected { throw StoreError.hashMismatch }
                try buffer.withUnsafeBytes { ptr in
                    let bytes = UnsafeRawBufferPointer(rebasing: ptr[..<n])
                    try writeAll(bytes, to: dstFD)
                    hasher.update(bufferPointer: bytes)
                }
                if total - lastReported >= 8 * 1024 * 1024 || (totalExpected > 0 && total >= totalExpected) {
                    lastReported = total
                    let denom = max(total, totalExpected)
                    let frac = 0.80 * Double(total) / Double(denom)
                    let doneText = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
                    let allText = ByteCountFormatter.string(fromByteCount: denom, countStyle: .file)
                    progress?(frac, L.t("Downloading from \(providerName): \(doneText) / \(allText)…", "Загрузка из \(providerName): \(doneText) / \(allText)…"))
                }
            }
        }
        if multipart && total != totalExpected { throw StoreError.hashMismatch }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func streamingSHA256(of file: URL, onProgress: ((Double) -> Void)? = nil,
                                        checkCancellation: Bool = false) throws -> (sha256: String, sizeBytes: Int64) {
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { throw StoreError.unavailable }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { throw StoreError.invalid }
        let fileSize = max(1, Int64(st.st_size))
        var hasher = SHA256()
        var total: Int64 = 0
        var lastReported: Int64 = 0
        var buffer = [UInt8](repeating: 0, count: 1024 * 1024)
        while true {
            if checkCancellation && isUploadCancelled() { throw StoreError.cancelled }
            let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if n < 0 {
                if errno == EINTR { continue }
                throw StoreError.io("read failed")
            }
            if n == 0 { break }
            buffer.withUnsafeBytes { hasher.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0[..<n])) }
            total += Int64(n)
            if let onProgress, total - lastReported >= 16 * 1024 * 1024 || total >= fileSize {
                lastReported = total
                onProgress(min(1.0, Double(total) / Double(fileSize)))
            }
        }
        return (hasher.finalize().map { String(format: "%02x", $0) }.joined(), total)
    }

    private static func readManifest(dirFD: Int32, dirURL: URL, titleID: String, provider: CloudProvider) -> CloudAppInfo? {
        let tid = titleID.uppercased()
        guard CloudGate.title(tid) else { return nil }
        guard let data = try? readSmallRegular(dirFD: dirFD, dirURL: dirURL, name: metaName(titleID: tid)),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (obj["schema"] as? Int) == schema,
              let title = obj["title"] as? String,
              let appFileName = obj["appFileName"] as? String, validateAppFileName(appFileName),
              let bundleID = obj["bundleID"] as? String,
              let engine = obj["engine"] as? String,
              let sha = obj["sha256"] as? String, sha.count == 64, sha.allSatisfy(\.isHexDigit),
              let uploadedAt = obj["uploadedAt"] as? String,
              let device = obj["device"] as? String else { return nil }
        let zipName = (obj["zipFileName"] as? String) ?? "\(tid).zip"
        guard validateZipFileName(zipName, titleID: tid) else { return nil }
        let size: Int64
        if let n = obj["sizeBytes"] as? Int64 { size = n }
        else if let n = obj["sizeBytes"] as? Int { size = Int64(n) }
        else { return nil }
        var parts: [String] = []
        if let rawParts = obj["parts"] {
            guard let names = rawParts as? [String], names.count <= maxParts,
                  names.enumerated().allSatisfy({ validatePartFileName($0.element, zipName: zipName, number: $0.offset + 1) }),
                  names.isEmpty || size > 0 else { return nil }
            parts = names
        }
        let hostSHA = (obj["hostBinarySHA256"] as? String).flatMap { ($0.count == 64 && $0.allSatisfy(\.isHexDigit)) ? $0.lowercased() : nil }
        let hostMod = obj["hostModifiedAt"] as? String
        let receiptSchema: Int?
        if let n = obj["buildReceiptSchema"] as? Int { receiptSchema = n }
        else if let n = obj["buildReceiptSchema"] as? Int64 { receiptSchema = Int(n) }
        else { receiptSchema = nil }
        let receiptSHA = (obj["buildReceiptSHA256"] as? String).flatMap { ($0.count == 64 && $0.allSatisfy(\.isHexDigit)) ? $0.lowercased() : nil }
        let receiptComp = obj["buildReceiptCompleteness"] as? String
        return CloudAppInfo(
            titleID: tid, title: title, appFileName: appFileName, zipFileName: zipName,
            bundleID: bundleID, engine: engine, sizeBytes: size, sha256: sha,
            uploadedAt: uploadedAt, device: device, provider: provider,
            providerName: provider.displayName,
            archivePath: dirURL.appendingPathComponent(parts.first ?? zipName).path,
            hostBinarySHA256: hostSHA,
            hostModifiedAt: hostMod,
            receiptSchemaVersion: receiptSchema,
            receiptSHA256: receiptSHA,
            receiptCompleteness: receiptComp,
            parts: parts,
            origin: manifestOrigin(obj, titleID: tid)
        )
    }

    private static func readInfo(dirFD: Int32, dirURL: URL, titleID: String, provider: CloudProvider) -> CloudAppInfo? {
        guard let info = readManifest(dirFD: dirFD, dirURL: dirURL, titleID: titleID, provider: provider),
              info.archiveFileNames.allSatisfy({ (try? archiveFileStat(dirFD: dirFD, name: $0)) != nil }) else { return nil }
        return info
    }

    static func parseISO8601(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        let f1 = ISO8601DateFormatter()
        f1.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f1.date(from: raw) { return d }
        let f2 = ISO8601DateFormatter()
        f2.formatOptions = [.withInternetDateTime]
        return f2.date(from: raw)
    }

    static func formatISO8601(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: date)
    }

    /// Compute a fast fingerprint of the engine binary inside a local `.app`.
    static func localBuildStamp(forAppPath appPath: String) -> LocalBuildStamp? {
        let appURL = URL(fileURLWithPath: appPath)
        let candidates = [
            "Contents/MacOS/dmhost",
            "Contents/Resources/totk/build/stm-native",
            "Contents/Resources/runtime/build/stm-native",
            "Contents/MacOS/NativeTactics",
            "Contents/MacOS/SwitchToMac",
            "Contents/MacOS/nxnative"
        ]
        var target: URL?
        for rel in candidates {
            let u = appURL.appendingPathComponent(rel)
            if fm.fileExists(atPath: u.path) {
                target = u
                break
            }
        }
        guard let bin = target,
              let (sha, _) = try? streamingSHA256(of: bin),
              let vals = try? bin.resourceValues(forKeys: [.contentModificationDateKey]),
              let mod = vals.contentModificationDate else { return nil }
        var receiptTitleID: String?
        let rState: LocalBuildStamp.ReceiptState
        switch BuildReceiptStore.readAndVerify(app: appURL) {
        case .valid(let receipt):
            receiptTitleID = receipt.titleID
            if let canonical = try? BuildReceiptStore.encode(receipt) {
                let rsha = SHA256.hash(data: canonical).map { String(format: "%02x", $0) }.joined()
                rState = .verified(schemaVersion: receipt.schemaVersion, sha256: rsha, completeness: receipt.completeness)
            } else {
                rState = .corrupt("canonical_encode_failed")
            }
        case .legacyMissing:
            rState = .legacyMissing
        case .unsupportedSchema(let v):
            rState = .unsupportedSchema(v)
        case .corrupt(let msg):
            rState = .corrupt(msg)
        case .mismatch(let reasons):
            rState = .mismatch(reasons)
        }
        return LocalBuildStamp(hostBinarySHA256: sha, modifiedAt: mod, receiptState: rState,
                               receiptTitleID: receiptTitleID)
    }

    /// Compare only authenticated metadata. An identical receipt is not a checksum of the game's large files.
    /// A mismatch never authorizes selecting the upload/download direction by date.
    static func compare(local: LocalBuildStamp?, cloud: CloudAppInfo) -> CloudAppSyncStatus {
        let cloudDate = parseISO8601(cloud.hostModifiedAt) ?? parseISO8601(cloud.uploadedAt)
        func unknown(_ reason: String) -> CloudAppSyncStatus { .unverified(reason: reason, cloudDate: cloudDate) }
        func digest(_ value: String?) -> String? {
            guard let s = value, s.utf8.count == 64,
                  s.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) || (65...70).contains($0) })
                  else { return nil }
            return s.lowercased()
        }
        guard cloud.origin == .verified else { return unknown("unconfirmed_origin") }
        guard let local else { return unknown("local_missing") }
        guard let lh = digest(local.hostBinarySHA256), let ch = digest(cloud.hostBinarySHA256)
              else { return unknown("host_digest_missing") }
        let different = CloudAppSyncStatus.different(localDate: local.modifiedAt, cloudDate: cloudDate)
        switch local.receiptState {
        case .corrupt, .mismatch, .unsupportedSchema:
            return unknown("local_receipt_invalid")
        case .legacyMissing:
            return lh == ch ? unknown("local_legacy") : different
        case let .verified(version, value, scope):
            guard local.receiptTitleID == cloud.titleID else { return unknown("title_mismatch") }
            guard version == BuildReceipt.currentSchemaVersion, let localDigest = digest(value)
                  else { return unknown("local_receipt_invalid") }
            if let remoteSchema = cloud.receiptSchemaVersion, remoteSchema != version {
                return unknown("receipt_schema_mismatch")
            }
            if lh != ch {
                // Receipt contains the host digest. The same receipt with a different host is contradictory.
                return digest(cloud.receiptSHA256) == localDigest ? unknown("host_receipt_disagreement") : different
            }
            let full = ["metadata_only", "metadata_only_host_refresh"]
            guard cloud.receiptSchemaVersion == version, let remoteDigest = digest(cloud.receiptSHA256),
                  let remoteScope = cloud.receiptCompleteness, full.contains(scope), full.contains(remoteScope)
                  else { return unknown("incomplete_or_unknown_receipt") }
            guard localDigest == remoteDigest else { return different }
            guard scope == remoteScope else { return unknown("receipt_scope_disagreement") }
            return .upToDate(cloudDate: cloudDate)
        }
    }

    static func inspectAllApps(titleID: String) -> [CloudAppInfo] {
        let tid = titleID.uppercased()
        guard CloudGate.title(tid) else { return [] }
        var out: [CloudAppInfo] = []
        for target in CloudSync.appsDirectories() {
            guard let dirFD = try? openDirPinned(target.dir) else { continue }
            defer { close(dirFD) }
            if let info = readInfo(dirFD: dirFD, dirURL: target.dir, titleID: tid, provider: target.provider) {
                out.append(info)
            }
        }
        return out
    }

    static func inspectApp(titleID: String) -> CloudAppInfo? {
        inspectAllApps(titleID: titleID).first
    }

    /// Identifies the first archive file that is still absent from the provider.
    static func diagnoseMissingArchive(titleID: String) -> String {
        let tid = titleID.uppercased()
        guard CloudGate.title(tid) else {
            return L.t("Archive not found in cloud.", "Архив игры не найден в облаке.")
        }
        let targets = CloudSync.appsDirectories()
        guard !targets.isEmpty else {
            return L.t("No cloud folder is currently available.", "Ни одна папка облака сейчас недоступна.")
        }
        for target in targets {
            guard let dirFD = try? openDirPinned(target.dir) else { continue }
            defer { close(dirFD) }
            guard let info = readManifest(dirFD: dirFD, dirURL: target.dir, titleID: tid, provider: target.provider) else { continue }
            for (index, name) in info.archiveFileNames.enumerated() {
                do {
                    _ = try archiveFileStat(dirFD: dirFD, name: name)
                } catch StoreError.unavailable {
                    if !info.parts.isEmpty {
                        return L.t(
                            "Metadata found in \(info.providerName), but part \(index + 1) of \(info.parts.count) is missing: \(name). Check the cloud client or upload the game again.",
                            "Метаданные найдены в \(info.providerName), но отсутствует часть \(index + 1) из \(info.parts.count): \(name). Проверьте клиент облака или выгрузите игру заново."
                        )
                    }
                    return L.t(
                        "Metadata found in \(info.providerName), but archive \(name) is missing. Check the cloud client or upload the game again.",
                        "Метаданные найдены в \(info.providerName), но файл архива \(name) отсутствует. Проверьте клиент облака или выгрузите игру заново."
                    )
                } catch {
                    return error.localizedDescription
                }
            }
        }
        return L.t(
            "No archive found in connected clouds yet. Upload the game from the Mac where it is installed, or wait for cloud sync.",
            "Архив игры пока не найден в подключённых облаках. Выгрузите игру с Mac, где она установлена, или дождитесь синхронизации."
        )
    }

    static func deleteApp(titleID: String, provider: CloudProvider? = nil) throws {
        let tid = titleID.uppercased()
        guard CloudGate.title(tid) else { throw StoreError.invalid }
        let targets = CloudSync.appsDirectories().filter { provider == nil || $0.provider == provider }
        try manifestLock.withLock {
            var removed = false
            var archiveRemovalFailed = false
            for target in targets {
                guard let dirFD = try? openDirPinned(target.dir) else { continue }
                defer { close(dirFD) }
                // Read filenames without requiring every part to be present.
                let info = readManifest(dirFD: dirFD, dirURL: target.dir, titleID: tid, provider: target.provider)
                var targetRemovalFailed = false
                for name in info?.archiveFileNames ?? [] {
                    if unlinkat(dirFD, name, 0) != 0 && errno != ENOENT { targetRemovalFailed = true }
                }
                if targetRemovalFailed {
                    // Keep the manifest so a retry still knows the remaining archive filenames.
                    archiveRemovalFailed = true
                    continue
                }
                guard unlinkat(dirFD, metaName(titleID: tid), 0) == 0 else {
                    if errno == ENOENT { continue }
                    throw StoreError.unavailable
                }
                removed = true
            }
            guard removed, !archiveRemovalFailed else { throw StoreError.unavailable }
        }
    }

    static func uploadApp(entry: LibraryEntry, provider: CloudProvider? = nil, progress: ((Double?, String) -> Void)? = nil, completion: @escaping (Result<UploadResult, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let providers: [CloudProvider]? = provider.map { [$0] }
                let providerName = try uploadAppSync(entry: entry, preferredProviders: providers, progress: progress)
                completion(.success(providerName))
            } catch {
                completion(.failure(error))
            }
        }
    }

    static func uploadAppToAll(entry: LibraryEntry, providers: [CloudProvider],
                               approvals: [CloudProvider: UploadApproval], progress: ((Double?, String) -> Void)? = nil, completion: @escaping (Result<UploadResult, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                guard !providers.isEmpty, Set(providers) == Set(approvals.keys) else { throw StoreError.unavailable }
                let providerNames = try uploadAppSync(entry: entry, preferredProviders: providers,
                                                       approvals: approvals, progress: progress)
                completion(.success(providerNames))
            } catch {
                completion(.failure(error))
            }
        }
    }

    static func uploadTarget(preferredProvider: CloudProvider?, directories: [(provider: CloudProvider, dir: URL)]) throws -> (provider: CloudProvider, dir: URL) {
        let target = preferredProvider == nil ? directories.first : directories.first { $0.provider == preferredProvider }
        guard let target else { throw StoreError.unavailable }
        return target
    }

    static func uploadTargets(preferredProviders: [CloudProvider]?, directories: [(provider: CloudProvider, dir: URL)]) throws -> [(provider: CloudProvider, dir: URL)] {
        guard let preferredProviders else {
            return [try uploadTarget(preferredProvider: nil, directories: directories)]
        }
        if preferredProviders.isEmpty {
            guard !directories.isEmpty else { throw StoreError.unavailable }
            return directories
        }
        var out: [(provider: CloudProvider, dir: URL)] = []
        for p in preferredProviders {
            guard let found = directories.first(where: { $0.provider == p }) else { throw StoreError.unavailable }
            if !out.contains(where: { $0.provider == p }) { out.append(found) }
        }
        guard !out.isEmpty else { throw StoreError.unavailable }
        return out
    }

    /// Finish a cloud copy before exposing its final name. All writes stay inside the pinned folder.
    private static func publishCloudFile(dirFD: Int32, name: String, replacingExisting: Bool = false, contents: (Int32) throws -> Void) throws {
        let stage = ".upload-\(UUID().uuidString).tmp"
        let fd = openat(dirFD, stage, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw StoreError.io("cannot stage \(name)") }
        defer { _ = unlinkat(dirFD, stage, 0) }
        do {
            try contents(fd)
        } catch {
            close(fd)
            throw error
        }
        guard close(fd) == 0 else { throw StoreError.io("cannot finish \(name)") }
        let result = replacingExisting
            ? renameat(dirFD, stage, dirFD, name)
            : renameatx_np(dirFD, stage, dirFD, name, UInt32(RENAME_EXCL))
        if result != 0 && !replacingExisting && errno == EEXIST { throw StoreError.exists }
        guard result == 0 else { throw StoreError.io("cannot publish \(name)") }
    }

    private static func waitForCloudUpload(url: URL) -> CloudUploadFileState {
        let deadline = ProcessInfo.processInfo.systemUptime + uploadConfirmTimeoutPerPart
        while true {
            let state = checkCloudUploadState(url)
            guard state == .uploading else { return state }
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else {
                return .failed(L.t("Timed out waiting for upload confirmation.", "Истекло время ожидания подтверждения выгрузки."))
            }
            Thread.sleep(forTimeInterval: min(uploadConfirmPollInterval, remaining))
        }
    }

    // Both checks read the same open ZIP. Restrict extraction to one literal member and
    // cap output independently of the uncompressed size declared by the archive.
    private static func archivedMember(_ fd: Int32, member: String, limit: Int, consume: (Data) -> Void) throws {
        let pattern = member.reduce(into: "") { result, c in
            if "\\[]*?".contains(c) { result.append("\\") }
            result.append(c)
        }
        func read(_ listing: Bool) throws {
            guard lseek(fd, 0, SEEK_SET) == 0 else { throw StoreError.invalid }
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: listing ? "/usr/bin/zipinfo" : "/usr/bin/unzip")
            process.environment = ["PATH": "/usr/bin:/bin", "LC_ALL": "en_US.UTF-8"]
            process.arguments = [listing ? "-1" : "-p", "/dev/fd/0", pattern]
            process.standardInput = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
            process.standardError = FileHandle.nullDevice
            process.standardOutput = pipe
            try process.run()
            defer {
                try? pipe.fileHandleForReading.close()
                if process.isRunning { process.terminate() }
                process.waitUntilExit()
            }
            var names = Data(), count = 0
            while let block = try pipe.fileHandleForReading.read(upToCount: 65536), !block.isEmpty {
                if isUploadCancelled() { throw StoreError.cancelled }
                count += block.count
                guard count <= (listing ? 4096 : limit) else { throw StoreError.invalid }
                if listing { names.append(block) } else { consume(block) }
            }
            process.waitUntilExit()
            guard process.terminationStatus == 0, count > 0 else { throw StoreError.invalid }
            // zipinfo displays some UTF-8 bytes as '?' even after an exact literal match.
            // The escaped pattern selects the full name. Check one result and the exact ASCII suffix.
            if listing {
                let suffix = member.drop(while: { $0 != "/" }) + "\n"
                guard names.last == 10, !names.dropLast().contains(10),
                      names.drop(while: { $0 != 47 }).elementsEqual(suffix.utf8) else { throw StoreError.invalid }
            }
        }
        try read(true)
        try read(false)
    }

    private struct UploadProof {
        let sha256: String
        let size: Int64
        let parts: [Data]
    }

    // Derive the part proofs in the existing whole-ZIP pass. Never trust a stored part list.
    private static func uploadProof(_ zip: URL, appName: String, titleID: String,
                                    stamp: LocalBuildStamp?, chunk: Int64,
                                    progress: (Double) -> Void) throws -> UploadProof {
        let fd = open(zip.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw StoreError.unavailable }
        defer { close(fd) }
        var first = stat(), last = stat()
        guard fstat(fd, &first) == 0, first.st_mode & S_IFMT == S_IFREG,
              first.st_size > 0, chunk > 0, (first.st_size - 1) / chunk < maxParts else { throw StoreError.invalid }
        if case .verified(let schema, let digest, let scope) = stamp?.receiptState {
            var receiptData = Data()
            try archivedMember(fd, member: appName + "/" + BuildReceipt.relativePath, limit: 2 << 20) { receiptData.append($0) }
            let receipt = try JSONDecoder().decode(BuildReceipt.self, from: receiptData)
            let canonical = try BuildReceiptStore.encode(receipt)
            guard receipt.schemaVersion == schema, receipt.completeness == scope, receipt.titleID == titleID,
                  receipt.host.dmhostSHA256 == stamp?.hostBinarySHA256,
                  SHA256.hash(data: canonical).map({ String(format: "%02x", $0) }).joined() == digest
            else { throw StoreError.hashMismatch }
            var host = SHA256()
            try archivedMember(fd, member: appName + "/Contents/MacOS/dmhost", limit: 256 << 20) { host.update(data: $0) }
            guard host.finalize().map({ String(format: "%02x", $0) }).joined() == stamp?.hostBinarySHA256
            else { throw StoreError.hashMismatch }
        }
        var buffer = [UInt8](repeating: 0, count: 1024 * 1024)
        var hash = SHA256(), parts = [Data](), offset: Int64 = 0, reported: Int64 = 0
        while offset < first.st_size {
            var segment = SHA256()
            let end = offset + min(first.st_size - offset, chunk)
            while offset < end {
                if isUploadCancelled() { throw StoreError.cancelled }
                let n = buffer.withUnsafeMutableBytes {
                    pread(fd, $0.baseAddress, min($0.count, Int(end - offset)), offset)
                }
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw StoreError.hashMismatch }
                buffer.withUnsafeBytes {
                    let block = UnsafeRawBufferPointer(rebasing: $0[..<n])
                    hash.update(bufferPointer: block)
                    segment.update(bufferPointer: block)
                }
                offset += Int64(n)
                if offset - reported >= 4 << 20 || offset == first.st_size {
                    reported = offset
                    progress(Double(offset) / Double(first.st_size))
                }
            }
            parts.append(Data(segment.finalize()))
        }
        guard fstat(fd, &last) == 0, first.st_size == last.st_size,
              first.st_ctimespec.tv_sec == last.st_ctimespec.tv_sec,
              first.st_ctimespec.tv_nsec == last.st_ctimespec.tv_nsec else { throw StoreError.hashMismatch }
        return UploadProof(sha256: hash.finalize().map { String(format: "%02x", $0) }.joined(),
                           size: offset, parts: parts)
    }

    // Detect later replacements without rereading all parts on every successful upload.
    private static func samePart(_ a: stat, _ b: stat, afterRename: Bool = false) -> Bool {
        a.st_dev == b.st_dev && a.st_ino == b.st_ino && a.st_size == b.st_size &&
        a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec && a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec &&
        (afterRename || (a.st_ctimespec.tv_sec == b.st_ctimespec.tv_sec && a.st_ctimespec.tv_nsec == b.st_ctimespec.tv_nsec))
    }

    private static func writeArchivePart(
        sourceFD: Int32, dirFD: Int32, name: String, start: Int64, end: Int64,
        replacingExisting: Bool, expected: Data, buffer: inout [UInt8]
    ) throws -> stat {
        var written = stat()
        try publishCloudFile(dirFD: dirFD, name: name, replacingExisting: replacingExisting) { fd in
            var digest = SHA256()
            var offset = start
            while offset < end {
                if isUploadCancelled() { throw StoreError.cancelled }
                let n = buffer.withUnsafeMutableBytes {
                    pread(sourceFD, $0.baseAddress, Int(min(end - offset, Int64($0.count))), off_t(offset))
                }
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw StoreError.io("read failed") }
                try buffer.withUnsafeBytes {
                    let block = UnsafeRawBufferPointer(rebasing: $0[..<n])
                    try writeAll(block, to: fd)
                    digest.update(bufferPointer: block)
                }
                offset += Int64(n)
            }
            guard Data(digest.finalize()) == expected,
                  fstat(fd, &written) == 0, written.st_size == end - start else { throw StoreError.hashMismatch }
        }
        let visible = try archiveFileStat(dirFD: dirFD, name: name)
        guard samePart(written, visible, afterRename: true) else { throw StoreError.hashMismatch }
        return visible
    }

    private static func checkedPart(dirFD: Int32, dirURL: URL?, name: String,
                                    expected: Data, expectedSize: Int64) -> stat? {
        var st = stat()
        guard fstatat(dirFD, name, &st, AT_SYMLINK_NOFOLLOW) == 0,
              st.st_mode & S_IFMT == S_IFREG,
              Int64(st.st_size) == expectedSize else {
            return nil
        }
        if let dirURL, checkCloudUploadState(dirURL.appendingPathComponent(name)) != .uploaded { return nil }
        let partFD = openat(dirFD, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard partFD >= 0 else { return nil }
        defer { close(partFD) }
        var opened = stat()
        guard fstat(partFD, &opened) == 0, samePart(st, opened) else { return nil }
        var partHash = SHA256()
        var buf = [UInt8](repeating: 0, count: 256 * 1024)
        var offset: Int64 = 0
        while offset < expectedSize {
            if isUploadCancelled() { return nil }
            let want = Int(min(Int64(buf.count), expectedSize - offset))
            let n1 = buf.withUnsafeMutableBytes { pread(partFD, $0.baseAddress, want, off_t(offset)) }
            guard n1 == want else { return nil }
            partHash.update(data: buf[..<n1])
            offset += Int64(want)
        }
        guard !isUploadCancelled(), Data(partHash.finalize()) == expected,
              let current = try? archiveFileStat(dirFD: dirFD, name: name), samePart(st, current) else { return nil }
        return current
    }

    private static func publishArchiveToTarget(
        _ target: (provider: CloudProvider, dir: URL, dirFD: Int32),
        stageZip: URL, titleID: String, archiveNames: [String], size: Int64, chunkSizeBytes: Int64,
        previous: CloudAppInfo?, resuming: Bool, metaData: Data, partDigests: [Data], progress: (Int64, String) -> Void
    ) throws -> Bool {
        guard partDigests.count == archiveNames.count else { throw StoreError.invalid }
        let providerName = target.provider.displayName
        let copyingStatus = L.t("Copying archive to \(providerName)…", "Копирование архива в \(providerName)…")
        progress(0, copyingStatus)
        let sourceFD = open(stageZip.path, O_RDONLY | O_NOFOLLOW)
        guard sourceFD >= 0 else { throw StoreError.unavailable }
        defer { close(sourceFD) }

        // A failed confirmation can leave the very same checkpoint live on this provider.
        // Never retire its files on retry, even when the provider subsequently times out.
        let published = Set(previous?.archiveFileNames ?? [])
        guard published.isDisjoint(with: archiveNames) || previous?.archiveFileNames == archiveNames else {
            throw StoreError.invalid
        }
        // A provider can temporarily hide the manifest after a lost acknowledgement.
        // On resume, pre-existing parts may already be visible to another client.
        var retained = published
        if resuming {
            for name in archiveNames where (try? archiveFileStat(dirFD: target.dirFD, name: name)) != nil {
                retained.insert(name)
            }
        }
        var pendingFiles: [String] = []
        func discard(_ name: String, sent: [String: stat]) {
            guard !retained.contains(name), let before = sent[name],
                  let after = try? archiveFileStat(dirFD: target.dirFD, name: name),
                  before.st_dev == after.st_dev, before.st_ino == after.st_ino else { return }
            _ = unlinkat(target.dirFD, name, 0)
        }
        var sent: [String: stat] = [:]
        var preserveOnExit = false
        defer {
            if !preserveOnExit {
                for name in pendingFiles { discard(name, sent: sent) }
            }
        }

        struct InFlightPart {
            let index: Int
            let name: String
            let url: URL
            let start: Int64
            let end: Int64
            var attempt: Int
            var deadline: TimeInterval
        }

        let partCount = archiveNames.count
        let maxPipeline = max(1, min(6, uploadPipelineDepth))
        var buffer = [UInt8](repeating: 0, count: 1024 * 1024)
        var allPartsConfirmed = true
        var confirmedCount = 0
        var confirmedBytes: Int64 = 0
        var resumedBytes: Int64 = 0
        var nextIndex = 0
        var inFlight: [InFlightPart] = []
        let uploadStart = ProcessInfo.processInfo.systemUptime

        func enqueueNextParts() throws {
            while inFlight.count < maxPipeline && nextIndex < partCount {
                if isUploadCancelled() {
                    preserveOnExit = true
                    throw StoreError.cancelled
                }
                let idx = nextIndex
                nextIndex += 1
                let name = archiveNames[idx]
                let start = Int64(idx) * chunkSizeBytes
                let partLen = min(chunkSizeBytes, size - start)
                let end = start + partLen
                let url = target.dir.appendingPathComponent(name)

                // Resume: skip parts that are already confirmed uploaded with exact expected size AND SHA-256 match.
                let live = published.contains(name)
                if let existing = checkedPart(dirFD: target.dirFD, dirURL: live ? nil : target.dir,
                                              name: name, expected: partDigests[idx], expectedSize: partLen) {
                    // Preserve identical, published bytes even if a provider has lost its acknowledgement.
                    if live {
                        switch waitForCloudUpload(url: url) {
                        case .uploaded: break
                        case .unconfirmed: allPartsConfirmed = false
                        case .failed(let reason): throw StoreError.io(reason)
                        case .uploading: throw StoreError.unavailable
                        }
                    }
                    sent[name] = existing
                    confirmedCount += 1
                    confirmedBytes += partLen
                    resumedBytes += partLen
                    let status = formatUploadStatus(
                        providerName: providerName, confirmed: confirmedCount, total: partCount,
                        inFlight: inFlight.count, confirmedBytes: confirmedBytes - resumedBytes,
                        elapsed: ProcessInfo.processInfo.systemUptime - uploadStart
                    )
                    progress(confirmedBytes, status)
                    continue
                }

                sent[name] = try writeArchivePart(
                    sourceFD: sourceFD, dirFD: target.dirFD, name: name,
                    start: start, end: end, replacingExisting: retained.contains(name) || previous != nil,
                    expected: partDigests[idx], buffer: &buffer
                )
                pendingFiles.append(name)
                inFlight.append(InFlightPart(
                    index: idx, name: name, url: url, start: start, end: end,
                    attempt: 1, deadline: ProcessInfo.processInfo.systemUptime + uploadConfirmTimeoutPerPart
                ))
                let status = formatUploadStatus(
                    providerName: providerName, confirmed: confirmedCount, total: partCount,
                    inFlight: inFlight.count, confirmedBytes: confirmedBytes - resumedBytes,
                    elapsed: ProcessInfo.processInfo.systemUptime - uploadStart
                )
                progress(confirmedBytes, status)
            }
        }

        try enqueueNextParts()
        while !inFlight.isEmpty {
            if isUploadCancelled() {
                preserveOnExit = true
                throw StoreError.cancelled
            }
            var remaining: [InFlightPart] = []
            var madeProgress = false
            for var part in inFlight {
                let state = checkCloudUploadState(part.url)
                switch state {
                case .uploaded:
                    confirmedCount += 1
                    confirmedBytes += (part.end - part.start)
                    madeProgress = true
                case .unconfirmed:
                    allPartsConfirmed = false
                    confirmedCount += 1
                    confirmedBytes += (part.end - part.start)
                    madeProgress = true
                case .uploading:
                    if ProcessInfo.processInfo.systemUptime >= part.deadline {
                        if part.attempt < uploadConfirmAttempts {
                            part.attempt += 1
                            sent[part.name] = try writeArchivePart(
                                sourceFD: sourceFD, dirFD: target.dirFD, name: part.name,
                                start: part.start, end: part.end, replacingExisting: true, expected: partDigests[part.index], buffer: &buffer
                            )
                            part.deadline = ProcessInfo.processInfo.systemUptime + uploadConfirmTimeoutPerPart
                            remaining.append(part)
                        } else {
                            // Timeout: keep already-confirmed parts in cloud so next run resumes cleanly.
                            preserveOnExit = true
                            discard(part.name, sent: sent)
                            throw StoreError.io(L.t(
                                "Timed out uploading \(part.name) to \(providerName). Re-run Upload to resume.",
                                "Истекло время отправки \(part.name) в \(providerName). Повторите выгрузку для продолжения."
                            ))
                        }
                    } else {
                        remaining.append(part)
                    }
                case .failed(let reason):
                    if part.attempt < uploadConfirmAttempts {
                        part.attempt += 1
                        sent[part.name] = try writeArchivePart(
                            sourceFD: sourceFD, dirFD: target.dirFD, name: part.name,
                            start: part.start, end: part.end, replacingExisting: true, expected: partDigests[part.index], buffer: &buffer
                        )
                        part.deadline = ProcessInfo.processInfo.systemUptime + uploadConfirmTimeoutPerPart
                        remaining.append(part)
                        Thread.sleep(forTimeInterval: uploadConfirmPollInterval)
                    } else {
                        throw StoreError.io(L.t(
                            "Could not upload \(part.name) to \(providerName): \(reason)",
                            "Не удалось выгрузить \(part.name) в \(providerName): \(reason)"
                        ))
                    }
                }
            }
            inFlight = remaining
            try enqueueNextParts()
            let status = formatUploadStatus(
                providerName: providerName, confirmed: confirmedCount, total: partCount,
                inFlight: inFlight.count, confirmedBytes: confirmedBytes - resumedBytes,
                elapsed: ProcessInfo.processInfo.systemUptime - uploadStart
            )
            progress(confirmedBytes, status)
            if !inFlight.isEmpty && !madeProgress {
                Thread.sleep(forTimeInterval: uploadConfirmPollInterval)
            }
        }

        return try manifestLock.withLock {
            for (index, name) in archiveNames.enumerated() {
                if isUploadCancelled() { throw StoreError.cancelled }
                let part = try archiveFileStat(dirFD: target.dirFD, name: name)
                guard let prior = sent[name],
                      samePart(prior, part) || checkedPart(dirFD: target.dirFD, dirURL: nil, name: name,
                          expected: partDigests[index], expectedSize: prior.st_size) != nil else { throw StoreError.hashMismatch }
            }
            let manifestName = metaName(titleID: titleID)
            // The archive may have appeared while the ZIP was being built. Never downgrade
            // an exclusive publish to a replacing rename if the file system lacks RENAME_EXCL.
            guard try RootIdentity.ofFD(target.dirFD) == RootIdentity.of(target.dir) else { throw StoreError.unavailable }
            if let previous {
                guard readManifest(dirFD: target.dirFD, dirURL: target.dir, titleID: titleID,
                                   provider: target.provider) == previous else { throw StoreError.exists }
            } else {
                var placeholder = stat()
                guard fstatat(target.dirFD, "." + manifestName + ".icloud", &placeholder, AT_SYMLINK_NOFOLLOW) != 0,
                      errno == ENOENT else { throw StoreError.exists }
            }
            try publishCloudFile(dirFD: target.dirFD, name: manifestName, replacingExisting: previous != nil) { fd in
                try metaData.withUnsafeBytes { try writeAll($0, to: fd) }
            }
            // Once the manifest is visible, the provider may deliver it at any time.
            // Keep its archive even if confirmation fails.
            pendingFiles.removeAll()
            preserveOnExit = true
            progress(size, L.t("Waiting for manifest delivery to \(providerName)…", "Ожидаем доставки манифеста в \(providerName)…"))
            switch waitForCloudUpload(url: target.dir.appendingPathComponent(manifestName)) {
            case .failed(let reason):
                throw StoreError.io(L.t("Could not confirm manifest delivery to \(providerName): \(reason)",
                                        "Не удалось подтвердить доставку манифеста в \(providerName): \(reason)"))
            case .unconfirmed, .uploading:
                return false
            case .uploaded:
                break
            }
            guard allPartsConfirmed,
                  try readSmallRegular(dirFD: target.dirFD, dirURL: target.dir, name: manifestName) == metaData else { return false }
            // Only a previously authenticated manifest can authorize automatic deletion.
            if let previous, previous.origin == .verified {
                for name in previous.archiveFileNames where !archiveNames.contains(name) {
                    _ = unlinkat(target.dirFD, name, 0)
                }
            }
            return true
        }
    }

    // Only canonical app folders get automatic cleanup. Custom paths still upload normally.
    private static func rcloneCleanupTarget(remote: String, backendType: String, provider: CloudProvider) -> String? {
        guard RcloneCloudBackend.validateRemote(remote) == remote, let colon = remote.firstIndex(of: ":"),
              String(remote[remote.index(after: colon)...]) == "Native Tactics/Apps",
              RcloneCloudBackend.shouldUseRclone(for: provider, backendType: backendType)
        else { return nil }
        return CloudSync.hash(Data("rclone-generation-v1:\(backendType):\(remote)".utf8))
    }

    /// Check ownership, immutable generations, byte-for-byte readback, and exact old object names.
    static func rcloneCleanupNames(previous: [String: Any], previousVerified: Bool,
                                   current: [String: Any], published: Data, readBack: Data?,
                                   titleID: String, target: String) -> [String] {
        guard previousVerified, readBack == published,
              previous["schema"] as? Int == schema, current["schema"] as? Int == schema,
              previous["titleID"] as? String == titleID, current["titleID"] as? String == titleID,
              previous["rcloneGenerationTarget"] as? String == target,
              current["rcloneGenerationTarget"] as? String == target,
              let bundleID = current["bundleID"] as? String, previous["bundleID"] as? String == bundleID,
              let engine = current["engine"] as? String, previous["engine"] as? String == engine
        else { return [] }
        func names(_ manifest: [String: Any]) -> [String]? {
            guard let generation = manifest["rcloneGeneration"] as? String,
                  generation.count == 32, generation.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  let zip = manifest["zipFileName"] as? String, zip == "\(titleID)-\(generation).zip" else { return nil }
            guard let raw = manifest["parts"] else { return [zip] }
            guard let parts = raw as? [String], !parts.isEmpty, parts.count <= maxParts,
                  parts.enumerated().allSatisfy({ validatePartFileName($0.element, zipName: zip, number: $0.offset + 1) })
            else { return nil }
            return parts
        }
        guard let old = names(previous), let fresh = names(current), Set(old).isDisjoint(with: fresh) else { return [] }
        return old
    }

    private static func rcloneMetadataCommand(binaryPath: String, arguments: [String], capture: Bool) -> Data? {
        let p = Process()
        let pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: binaryPath)
        p.arguments = arguments + ["--contimeout", "5s", "--timeout", "15s", "--retries", "1", "--low-level-retries", "1"]
        p.standardOutput = capture ? pipe : FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            let data = capture ? pipe.fileHandleForReading.readDataToEndOfFile() : Data()
            p.waitUntilExit()
            guard p.terminationStatus == 0, data.count <= maxMetaBytes else { return nil }
            return data
        } catch { return nil }
    }

    private static func rcloneManifestData(binaryPath: String, remote: String, name: String) -> Data? {
        rcloneMetadataCommand(binaryPath: binaryPath,
                              arguments: ["cat", remote + "/" + name, "--count", String(maxMetaBytes + 1)], capture: true)
    }

    private static func authenticatedUploadManifest(_ fields: [String: Any]) throws -> Data {
        var meta = fields
        if let key = manifestKey(create: true) {
            let payload = try JSONSerialization.data(withJSONObject: meta, options: [.sortedKeys])
            meta["originHMAC"] = [
                "keyID": manifestKeyID(key),
                "tag": Data(HMAC<SHA256>.authenticationCode(for: payload, using: key)).base64EncodedString()
            ]
        }
        let bytes = try JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted, .sortedKeys])
        guard bytes.count <= maxMetaBytes else { throw StoreError.invalid }
        return bytes
    }

    private static func publishArchiveViaRclone(
        binaryPath: String, remote: String, backendType: String, provider: CloudProvider, stageDir: URL, stageZip: URL,
        titleID: String, size: Int64, chunkSizeBytes: Int64, manifest: [String: Any], partDigests: [Data],
        progress: @escaping (Int64, String) -> Void
    ) throws -> Bool {
        // A retry can reuse its local ZIP, but it never republishes a generation that
        // another device may have retired. Each remote publication has new names.
        let generation = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let zipName = "\(titleID)-\(generation).zip"
        let partCount = (size - 1) / chunkSizeBytes + 1
        guard partCount <= maxParts else { throw StoreError.invalid }
        let parts = partCount > 1 ? (1...Int(partCount)).map { partFileName(zipName: zipName, number: $0) } : []
        let archiveNames = parts.isEmpty ? [zipName] : parts
        guard partDigests.count == archiveNames.count else { throw StoreError.invalid }
        var fields = manifest
        fields["zipFileName"] = zipName
        fields["parts"] = parts.isEmpty ? nil : parts
        let cleanupTarget = rcloneCleanupTarget(remote: remote, backendType: backendType, provider: provider)
        if let cleanupTarget {
            fields["rcloneGenerationTarget"] = cleanupTarget
            fields["rcloneGeneration"] = generation
        }
        let metaData = try authenticatedUploadManifest(fields)
        let partsStage = stageDir.appendingPathComponent("rclone-parts", isDirectory: true)
        try? fm.removeItem(at: partsStage)
        try SecureStore.privateDir(partsStage)
        defer { try? fm.removeItem(at: partsStage) }

        let partsDirFD = try openDirPinned(partsStage)
        defer { close(partsDirFD) }
        let sourceFD = open(stageZip.path, O_RDONLY | O_NOFOLLOW)
        guard sourceFD >= 0 else { throw StoreError.unavailable }
        defer { close(sourceFD) }

        var buffer = [UInt8](repeating: 0, count: 1024 * 1024)
        var staged: [stat] = []
        for (index, name) in archiveNames.enumerated() {
            let start = Int64(index) * chunkSizeBytes
            let end = start + min(chunkSizeBytes, size - start)
            staged.append(try writeArchivePart(sourceFD: sourceFD, dirFD: partsDirFD, name: name, start: start, end: end,
                                 replacingExisting: true, expected: partDigests[index], buffer: &buffer))
        }
        try RcloneCloudBackend.uploadFiles(
            binaryPath: binaryPath, sourceDir: partsStage, fileNames: archiveNames, remote: remote,
            backendType: backendType, totalBytes: size
        ) { frac, status in
            let done = Int64(Double(size) * (frac ?? 0))
            progress(done, status)
        }

        let manifestName = metaName(titleID: titleID)
        let previous = cleanupTarget.flatMap { _ in
            rcloneManifestData(binaryPath: binaryPath, remote: remote, name: manifestName)
        }.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
        for (index, name) in archiveNames.enumerated() {
            if isUploadCancelled() { throw StoreError.cancelled }
            guard samePart(staged[index], try archiveFileStat(dirFD: partsDirFD, name: name))
            else { throw StoreError.hashMismatch }
        }
        try publishCloudFile(dirFD: partsDirFD, name: manifestName, replacingExisting: true) { fd in
            try metaData.withUnsafeBytes { try writeAll($0, to: fd) }
        }
        try RcloneCloudBackend.uploadFiles(
            binaryPath: binaryPath, sourceDir: partsStage, fileNames: [manifestName], remote: remote,
            backendType: backendType, totalBytes: Int64(metaData.count)
        ) { _, status in
            progress(size, status)
        }
        if let cleanupTarget, let previous, !isUploadCancelled(),
           manifestOrigin(previous, titleID: titleID) == .verified,
           let current = (try? JSONSerialization.jsonObject(with: metaData)) as? [String: Any],
           manifestOrigin(current, titleID: titleID) == .verified,
           RcloneCloudBackend.configuredRemote() == remote,
           RcloneCloudBackend.detectBackendType(binaryPath: binaryPath, remote: remote) == backendType {
            let readBack = rcloneManifestData(binaryPath: binaryPath, remote: remote, name: manifestName)
            let retired = rcloneCleanupNames(previous: previous, previousVerified: true, current: current,
                                             published: metaData, readBack: readBack, titleID: titleID, target: cleanupTarget)
            for name in retired {
                guard !isUploadCancelled(), RcloneCloudBackend.configuredRemote() == remote,
                      rcloneMetadataCommand(binaryPath: binaryPath, arguments: ["deletefile", remote + "/" + name],
                                            capture: false) != nil else { break }
            }
        }
        return true
    }

    static func uploadAppSync(entry: LibraryEntry, preferredProviders: [CloudProvider]? = nil,
                              approvals: [CloudProvider: UploadApproval]? = nil, chunkSizeBytes: Int64 = CloudAppStore.chunkSizeBytes, progress: ((Double?, String) -> Void)? = nil) throws -> UploadResult {
        resetUploadCancel()
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.idleSystemSleepDisabled, .suddenTerminationDisabled, .automaticTerminationDisabled],
            reason: "Native Tactics cloud archive upload"
        )
        defer { ProcessInfo.processInfo.endActivity(activity) }

        guard let tid = entry.titleID?.uppercased(), CloudGate.title(tid) else { throw StoreError.invalid }
        guard let detected = LibraryIndex.detect(entry.path),
              detected.titleID?.uppercased() == tid, chunkSizeBytes > 0 else {
            throw StoreError.invalid
        }
        let targets = try uploadTargets(preferredProviders: preferredProviders, directories: CloudSync.appsDirectories())
        let namesLabel = targets.map(\.provider.displayName).joined(separator: " + ")

        // Prepare and pin all destination directories up front.
        let transfer = RcloneCloudBackend.configuredTransfer()
        var prior: [CloudProvider: CloudAppInfo] = [:]
        var openTargets: [(provider: CloudProvider, dir: URL, dirFD: Int32)] = []
        defer { for t in openTargets { close(t.dirFD) } }
        for t in targets {
            var transport: [String] = []
            if let transfer, RcloneCloudBackend.shouldUseRclone(for: t.provider, backendType: transfer.backendType) {
                transport = [transfer.binaryPath, transfer.backendType, transfer.remote]
            }
            if let approvals {
                guard let route = approvals[t.provider], route.path == t.dir.path, route.transport == transport,
                      try RootIdentity.of(URL(fileURLWithPath: entry.path)) == route.source,
                      try RootIdentity.of(URL(fileURLWithPath: route.anchorPath)) == route.anchor
                else { throw StoreError.unavailable }
            }
            try CloudGate.noLinks(t.dir.deletingLastPathComponent())
            try SecureStore.privateDir(t.dir)
            let fd = try openDirPinned(t.dir)
            openTargets.append((t.provider, t.dir, fd))
            let existing = readManifest(dirFD: fd, dirURL: t.dir, titleID: tid, provider: t.provider)
            if let route = approvals?[t.provider] {
                guard route.previous == existing else { throw StoreError.exists }
                if route.anchorPath == route.path {
                    guard try RootIdentity.ofFD(fd) == route.anchor else { throw StoreError.unavailable }
                }
            }
            // Direct remote copy has no conditional create. Only an explicitly approved
            // update to an already visible destination may use this transport.
            guard transport.isEmpty || (existing != nil && approvals?[t.provider]?.previous != nil)
                else { throw StoreError.unavailable }
            prior[t.provider] = existing
        }

        let appURL = URL(fileURLWithPath: entry.path)
        guard validateAppFileName(appURL.lastPathComponent) else { throw StoreError.invalid }

        // Persistent resumable staging per titleID: survives interruptions so next upload skips re-archiving & already-uploaded parts.
        let stageDir = uploadStageBaseURL.appendingPathComponent(tid, isDirectory: true)
        var stageFD: Int32 = -1
        var uploadCompleted = false
        defer {
            if uploadCompleted { try? fm.removeItem(at: stageDir) }
            if stageFD >= 0 { close(stageFD) }
        }
        try SecureStore.privateDir(stageDir)
        stageFD = open(stageDir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard stageFD >= 0, flock(stageFD, LOCK_EX | LOCK_NB) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }

        let stageZip = stageDir.appendingPathComponent("archive.zip")
        let checkpointURL = stageDir.appendingPathComponent("checkpoint.json")
        let sig = try uploadSourceSignature(at: appURL)
        let archiveCap = 0.70
        let hashStart = archiveCap + 0.02
        let hashSpan = 0.10

        let preStamp = localBuildStamp(forAppPath: appURL.path)
        let snapHostSHA = preStamp?.hostBinarySHA256
        let snapHostMod = preStamp.map { formatISO8601($0.modifiedAt) }
        var proof: UploadProof?
        var resuming = false
        var versionTag = ""
        var snapReceiptSchema: Int? = nil
        var snapReceiptSHA: String? = nil
        var snapReceiptComp: String? = nil
        if case .verified(let rsv, let rsha, let rcomp) = preStamp?.receiptState {
            snapReceiptSchema = rsv
            snapReceiptSHA = rsha
            snapReceiptComp = rcomp
        }
        func inspectZIP() throws -> UploadProof {
            let result = try uploadProof(stageZip, appName: appURL.lastPathComponent, titleID: tid,
                                         stamp: preStamp, chunk: chunkSizeBytes) { frac in
                progress?(hashStart + hashSpan * frac, L.t("Verifying integrity (SHA-256)…", "Проверка целостности (SHA-256)…"))
            }
            guard try uploadSourceSignature(at: appURL) == sig else { throw StoreError.invalid }
            return result
        }

        if let cpData = try? readSmallRegular(dirFD: stageFD, dirURL: stageDir, name: "checkpoint.json"),
           let cp = try? JSONDecoder().decode(UploadCheckpoint.self, from: cpData),
           cp.appSignature == sig, cp.chunkSizeBytes == chunkSizeBytes, cp.size > 0,
           cp.versionTag.count == 12, cp.versionTag.allSatisfy(\.isHexDigit),
           cp.hostBinarySHA256 == snapHostSHA, cp.hostModifiedAt == snapHostMod,
           cp.receiptSchemaVersion == snapReceiptSchema, cp.receiptSHA256 == snapReceiptSHA,
           cp.receiptCompleteness == snapReceiptComp {
            progress?(hashStart, L.t("Verifying integrity (SHA-256)…", "Проверка целостности (SHA-256)…"))
            do {
                let checked = try inspectZIP()
                if checked.sha256 == cp.sha256, checked.size == cp.size {
                    proof = checked
                    versionTag = cp.versionTag
                    resuming = true
                    progress?(hashStart + hashSpan, L.t("Resuming previous upload for \(namesLabel)…", "Продолжение прошлой выгрузки в \(namesLabel)…"))
                }
            } catch StoreError.cancelled {
                throw StoreError.cancelled
            } catch {
                // Incomplete or unreadable staging is not reusable; build a fresh archive.
            }
        }

        if proof == nil {
            try? fm.removeItem(at: stageZip)
            try? fm.removeItem(at: checkpointURL)
            versionTag = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12))

            let estimatedSrcBytes = max(1, directorySize(at: appURL))
            progress?(0.02, L.t("Archiving app for \(namesLabel)…", "Упаковка игры для \(namesLabel)…"))
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            proc.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", appURL.path, stageZip.path]
            try proc.run()
            while proc.isRunning {
                if isUploadCancelled() {
                    proc.terminate()
                    proc.waitUntilExit()
                    throw StoreError.cancelled
                }
                var st = stat()
                if lstat(stageZip.path, &st) == 0, st.st_size > 0 {
                    let ratio = min(archiveCap, archiveCap * Double(st.st_size) / max(1.0, Double(estimatedSrcBytes) * 0.85))
                    let doneText = ByteCountFormatter.string(fromByteCount: Int64(st.st_size), countStyle: .file)
                    progress?(max(0.03, ratio), L.t("Archiving for \(namesLabel) (\(doneText))…", "Упаковка для \(namesLabel) (\(doneText))…"))
                }
                Thread.sleep(forTimeInterval: 0.25)
            }
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { throw StoreError.io("ditto failed") }

            progress?(hashStart, L.t("Verifying integrity (SHA-256)…", "Проверка целостности (SHA-256)…"))
            let checked = try inspectZIP()
            proof = checked

            let cp = UploadCheckpoint(
                appSignature: sig, versionTag: versionTag, sha256: checked.sha256, size: checked.size, chunkSizeBytes: chunkSizeBytes,
                hostBinarySHA256: snapHostSHA, hostModifiedAt: snapHostMod,
                receiptSchemaVersion: snapReceiptSchema, receiptSHA256: snapReceiptSHA, receiptCompleteness: snapReceiptComp
            )
            if let cpData = try? JSONEncoder().encode(cp) {
                try? cpData.write(to: checkpointURL, options: .atomic)
            }
        }

        guard let proof else { throw StoreError.invalid }
        let sha = proof.sha256, size = proof.size
        let newZipName = "\(tid)-\(versionTag).zip"
        let partCount = (size - 1) / chunkSizeBytes + 1
        guard partCount <= maxParts else { throw StoreError.invalid }
        let parts = partCount > 1 ? (1...Int(partCount)).map { partFileName(zipName: newZipName, number: $0) } : []
        let archiveNames = parts.isEmpty ? [newZipName] : parts

        var meta: [String: Any] = [
            "schema": schema,
            "titleID": tid,
            "title": entry.title,
            "appFileName": appURL.lastPathComponent,
            "zipFileName": newZipName,
            "bundleID": detected.bundleID,
            "engine": CloudSync.normalizedEngine(detected.engine),
            "sizeBytes": size,
            "sha256": sha,
            "uploadedAt": CloudSync.now(),
            "device": CloudSync.device
        ]
        if !parts.isEmpty { meta["parts"] = parts }
        if let hsha = snapHostSHA { meta["hostBinarySHA256"] = hsha }
        if let hmod = snapHostMod { meta["hostModifiedAt"] = hmod }
        if let rsv = snapReceiptSchema, let rsha = snapReceiptSHA {
            meta["buildReceiptSchema"] = rsv
            meta["buildReceiptSHA256"] = rsha
            if let rcomp = snapReceiptComp { meta["buildReceiptCompleteness"] = rcomp }
        }
        let metaData = try authenticatedUploadManifest(meta)

        let copyStart = hashStart + hashSpan
        let copySpan = 0.96 - copyStart
        var confirmed = true

        for (index, target) in openTargets.enumerated() {
            let delivered: Bool
            let previous = prior[target.provider]
            if let previous, !Set(previous.archiveFileNames).isDisjoint(with: archiveNames) {
                guard previous.sha256 == sha, previous.sizeBytes == size else { throw StoreError.hashMismatch }
            }
            if let transfer, RcloneCloudBackend.shouldUseRclone(for: target.provider, backendType: transfer.backendType) {
                guard let previous, readManifest(dirFD: target.dirFD, dirURL: target.dir,
                    titleID: tid, provider: target.provider) == previous else { throw StoreError.exists }
                delivered = try publishArchiveViaRclone(
                    binaryPath: transfer.binaryPath, remote: transfer.remote, backendType: transfer.backendType,
                    provider: target.provider, stageDir: stageDir, stageZip: stageZip,
                    titleID: tid, size: size, chunkSizeBytes: chunkSizeBytes, manifest: meta, partDigests: proof.parts
                ) { copied, status in
                    let fraction = (Double(index) + Double(copied) / Double(size)) / Double(openTargets.count)
                    progress?(copyStart + copySpan * fraction, status)
                }
            } else {
                delivered = try publishArchiveToTarget(
                    target, stageZip: stageZip, titleID: tid, archiveNames: archiveNames,
                    size: size, chunkSizeBytes: chunkSizeBytes, previous: previous, resuming: resuming,
                    metaData: metaData, partDigests: proof.parts
                ) { copied, status in
                    let fraction = (Double(index) + Double(copied) / Double(size)) / Double(openTargets.count)
                    progress?(copyStart + copySpan * fraction, status)
                }
            }
            confirmed = confirmed && delivered
        }
        uploadCompleted = true
        saveCloudIcon(forAppPath: entry.path, titleID: tid, overwrite: true)
        return UploadResult(providerNames: namesLabel, confirmed: confirmed)
    }

    static func downloadApp(entry: LibraryEntry, destinationDir: URL, provider: CloudProvider? = nil, replaceExisting: Bool = false,
                            approveUnverified: (() -> Bool)? = nil, progress: ((Double?, String) -> Void)? = nil,
                            completion: @escaping (Result<URL, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let url = try downloadAppSync(entry: entry, destinationDir: destinationDir, provider: provider,
                                              replaceExisting: replaceExisting, approveUnverified: approveUnverified, progress: progress)
                completion(.success(url))
            } catch {
                completion(.failure(error))
            }
        }
    }

    /// Pre-flight check of ZIP entries before extraction: reject `..`, absolute paths, or multiple non-__MACOSX top-level roots.
    private static func validateZipEntries(zipURL: URL, expectedAppName: String) throws -> String {
        let proc = Process()
        let pipe = Pipe()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/zipinfo")
        proc.arguments = ["-1", zipURL.path]
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else { throw StoreError.invalid }
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
        guard !lines.isEmpty else { throw StoreError.invalid }
        var topRoots = Set<String>()
        for line in lines {
            if line.hasPrefix("/") || line.contains("\\") { throw StoreError.invalid }
            let parts = line.split(separator: "/").map(String.init)
            if parts.contains("..") || parts.contains(".") { throw StoreError.invalid }
            if let first = parts.first, first != "__MACOSX" {
                topRoots.insert(first)
            }
        }
        guard topRoots.count == 1, let root = topRoots.first, validateAppFileName(root),
              !root.hasPrefix("."), !root.utf8.contains(0),
              root.lowercased() == expectedAppName.lowercased() else {
            throw StoreError.invalid
        }
        return root
    }

    private static func matchesBundle(at url: URL, entry: LibraryEntry, titleID: String) -> Bool {
        guard (try? CloudGate.noLinks(url.appendingPathComponent("Contents/Info.plist"))) != nil,
              let found = LibraryIndex.detect(url.path) else { return false }
        return found.titleID?.uppercased() == titleID && found.bundleID == entry.bundleID
            && CloudSync.normalizedEngine(found.engine) == CloudSync.normalizedEngine(entry.engine)
    }

    private static func downloadAppSync(entry: LibraryEntry, destinationDir: URL, provider: CloudProvider?, replaceExisting: Bool,
                                        approveUnverified: (() -> Bool)?, progress: ((Double?, String) -> Void)?) throws -> URL {
        resetUploadCancel()
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.idleSystemSleepDisabled, .suddenTerminationDisabled, .automaticTerminationDisabled],
            reason: "Native Tactics cloud archive download"
        )
        defer { ProcessInfo.processInfo.endActivity(activity) }
        guard let tid = entry.titleID?.uppercased(), CloudGate.title(tid) else { throw StoreError.invalid }
        let destinationDir = replaceExisting ? entry.url.deletingLastPathComponent() : destinationDir
        typealias ID = BuildHints.DirectoryID
        // Pin the selection through the download. Take no game lock during network I/O.
        var destinationFD = fm.fileExists(atPath: destinationDir.path) ? try openDirPinned(destinationDir) : -1
        defer { if destinationFD >= 0 { close(destinationFD) } }
        let previousFD = replaceExisting ? try openDirPinned(entry.url) : -1
        defer { if previousFD >= 0 { close(previousFD) } }
        let previous = replaceExisting ? try ID(previousFD, ".") : nil
        if let previous {
            guard try ID(destinationFD, entry.url.lastPathComponent) == previous,
                  matchesBundle(at: entry.url, entry: entry, titleID: tid) else { throw StoreError.invalid }
        }
        var found: (dir: URL, dirFD: Int32, info: CloudAppInfo)?
        for target in CloudSync.appsDirectories() {
            if let provider, target.provider != provider { continue }
            guard let dirFD = try? openDirPinned(target.dir) else { continue }
            if let info = readInfo(dirFD: dirFD, dirURL: target.dir, titleID: tid, provider: target.provider) {
                found = (target.dir, dirFD, info)
                break
            }
            close(dirFD)
        }
        guard let found else { throw StoreError.unavailable }
        defer { close(found.dirFD) }
        guard found.info.bundleID == entry.bundleID,
              CloudSync.normalizedEngine(found.info.engine) == CloudSync.normalizedEngine(entry.engine) else {
            throw StoreError.invalid
        }
        let unverifiedOrigin = found.info.origin != .verified
        if found.info.origin == .invalid { throw StoreError.invalidOrigin }
        if unverifiedOrigin, approveUnverified?() != true { throw StoreError.unverifiedOrigin }

        // Keep the assembled ZIP local even if the destination is on a different volume.
        try CloudGate.noLinks(destinationDir)
        let archiveDir = fm.temporaryDirectory.appendingPathComponent("nt-download-\(UUID().uuidString)", isDirectory: true)
        try SecureStore.privateDir(archiveDir)
        let archiveFD = try openDirPinned(archiveDir)
        defer { close(archiveFD) }
        let archive = try ID(archiveFD, ".")
        defer { _ = archive.removeIfUnchanged(AT_FDCWD, archiveDir.path) }

        progress?(0.02, L.t("Copying and verifying from \(found.info.providerName)…", "Чтение и проверка SHA-256 из \(found.info.providerName)…"))
        let privateZip = archiveDir.appendingPathComponent("archive.zip")
        let sha: String
        if let transfer = RcloneCloudBackend.configuredTransfer(),
           RcloneCloudBackend.shouldUseRclone(for: found.info.provider, backendType: transfer.backendType) {
            let rcloneParts = archiveDir.appendingPathComponent("rclone-parts", isDirectory: true)
            try SecureStore.privateDir(rcloneParts)
            try RcloneCloudBackend.downloadFiles(
                binaryPath: transfer.binaryPath,
                remote: transfer.remote,
                backendType: transfer.backendType,
                fileNames: found.info.archiveFileNames,
                destinationDir: rcloneParts,
                totalBytes: found.info.sizeBytes
            ) { frac, status in
                let scaled = 0.02 + 0.72 * (frac ?? 0)
                progress?(scaled, status)
            }
            progress?(0.76, L.t("Verifying integrity (SHA-256)…", "Проверка целостности (SHA-256)…"))
            let rcloneFD = try openDirPinned(rcloneParts)
            defer { close(rcloneFD) }
            sha = try copyAndHashFromPinned(dirFD: rcloneFD, dirURL: rcloneParts, info: found.info, progress: nil, to: privateZip)
        } else {
            sha = try copyAndHashFromPinned(dirFD: found.dirFD, dirURL: found.dir, info: found.info, progress: progress, to: privateZip)
        }
        guard sha == found.info.sha256 else { throw StoreError.hashMismatch }

        // Validate archive entries BEFORE extraction.
        progress?(0.84, L.t("Checking archive…", "Проверка архива…"))
        let extractedName = try validateZipEntries(zipURL: privateZip, expectedAppName: found.info.appFileName)

        // Stage extraction on the destination volume for the final move into place.
        if destinationFD < 0 {
            try CloudGate.noLinks(destinationDir)
            try fm.createDirectory(at: destinationDir.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.createDirectory(at: destinationDir, withIntermediateDirectories: false)
            destinationFD = try openDirPinned(destinationDir)
        }
        let parent = try ID(destinationFD, ".")
        let extractDir = destinationDir.appendingPathComponent(".nt-install-\(UUID().uuidString)", isDirectory: true)
        let leaf = extractDir.lastPathComponent
        guard try ID(AT_FDCWD, destinationDir.path) == parent,
              mkdirat(destinationFD, leaf, 0o700) == 0 else { throw StoreError.unavailable }
        let extractionFD = openat(destinationFD, leaf, O_DIRECTORY | O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard extractionFD >= 0 else { throw StoreError.unavailable }
        defer { close(extractionFD) }
        let stage = try ID(extractionFD, ".")
        func checkParents() throws {
            try CloudGate.noLinks(extractDir)
            guard try ID(AT_FDCWD, destinationDir.path) == parent,
                  try ID(destinationFD, leaf) == stage, try ID(AT_FDCWD, extractDir.path) == stage
            else { throw StoreError.invalid }
        }
        defer {
            // Only remove an empty directory we created. Never recurse from a pathname.
            if (try? checkParents()) == nil || unlinkat(destinationFD, leaf, AT_REMOVEDIR) != 0 {
                progress?(nil, L.t("Check the temporary folder before removing it.",
                                   "Проверьте временную папку перед удалением.") + "\n" + extractDir.path)
            }
        }
        progress?(0.88, L.t("Extracting app…", "Распаковка приложения…"))
        try checkParents()
        guard try fm.contentsOfDirectory(atPath: extractDir.path).isEmpty else { throw StoreError.invalid }
        // ditto merges into an existing directory. Own that exact directory
        // before any writes so a partial extraction can be retired safely.
        let extracted = extractDir.appendingPathComponent(extractedName, isDirectory: true)
        // A name that cannot pass the cleanup gate must never receive a payload.
        guard (try? InstalledExchangeBarrier.leaf(for: extracted)) != nil else { throw StoreError.invalid }
        guard mkdirat(extractionFD, extractedName, 0o700) == 0 else { throw StoreError.unavailable }
        let incomingFD = try openDirPinned(extracted)
        defer { close(incomingFD) }
        let incoming = try ID(incomingFD, ".")
        guard incoming != previous else { throw StoreError.invalid }
        let finalURL = replaceExisting ? entry.url : destinationDir.appendingPathComponent(found.info.appFileName)
        let finalName = finalURL.lastPathComponent

        func verify(_ swapped: Bool) throws {
            try checkParents()
            if swapped {
                try BuildHints.verifyExchange(from: extracted, folder: extractionFD, to: finalURL,
                    parent: destinationFD, ready: incoming, replaced: previous)
            } else {
                try BuildHints.verifyExchange(from: finalURL, folder: destinationFD, to: extracted,
                    parent: extractionFD, ready: incoming, replaced: previous)
            }
        }
        // nil means neither generation can safely be discarded. Both descriptors
        // outlive registration, any rollback and cleanup, including failed exchanges.
        var discard: ID? = incoming
        defer {
            if let discard, (try? checkParents()) != nil,
               discard == incoming || (try? verify(true)) != nil,
               flock(discard == incoming ? incomingFD : previousFD, LOCK_EX | LOCK_NB) == 0,
               (try? ID(extractionFD, extractedName)) == discard,
               let path = try? InstalledPlayLease.canonical(extracted.path),
               (try? InstalledExchangeSeal.requirePublicParent(path.deletingLastPathComponent())) != nil,
               (try? InstalledExchangeBarrier.requireAvailable(path)) != nil {
                _ = discard.removeIfUnchanged(extractionFD, extractedName)
            }
        }

        func checkExtracted() throws {
            try checkParents()
            guard try ID(extractionFD, extractedName) == incoming, try ID(AT_FDCWD, extracted.path) == incoming,
                  try fm.contentsOfDirectory(atPath: extractDir.path) == [extractedName] else {
                throw StoreError.invalid
            }
        }
        try checkExtracted()
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        proc.arguments = ["-x", "-k", privateZip.path, extractDir.path]
        try proc.run(); proc.waitUntilExit()
        guard proc.terminationStatus == 0 else { throw StoreError.io("ditto extract failed") }
        try checkExtracted()
        try assertNoEscapeSymlinks(in: extracted)
        guard matchesBundle(at: extracted, entry: entry, titleID: tid) else { throw StoreError.invalid }
        try CloudSync.withSyncLock(blocking: false) {
            guard flock(incomingFD, LOCK_EX | LOCK_NB) == 0,
                  previousFD < 0 || flock(previousFD, LOCK_EX | LOCK_NB) == 0 else {
                throw StoreError.io(L.t("The app is busy or cannot be locked for replacement.",
                                        "Игра занята или недоступна для безопасной замены."))
            }
            if !replaceExisting && fm.fileExists(atPath: finalURL.path) { throw StoreError.exists }
            try verify(false)
            guard !replaceExisting || matchesBundle(at: finalURL, entry: entry, titleID: tid),
                  matchesBundle(at: extracted, entry: entry, titleID: tid) else { throw StoreError.invalid }
            try recordOrigin(on: incomingFD, unverified: unverifiedOrigin)
            try verify(false)
            let flags = UInt32(replaceExisting ? RENAME_SWAP : RENAME_EXCL)
            guard renameatx_np(extractionFD, extractedName, destinationFD, finalName, flags) == 0 else {
                if !replaceExisting && errno == EEXIST { throw StoreError.exists }
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            discard = nil
            do {
                try verify(true)
                _ = try LibraryIndex.add(finalURL.path, cloudOriginUnverified: unverifiedOrigin)
            } catch {
                // A failed index write never authorizes exchanging an unknown directory.
                guard (try? verify(true)) != nil,
                      renameatx_np(destinationFD, finalName, extractionFD, extractedName, flags) == 0,
                      (try? verify(false)) != nil else {
                    throw StoreError.io(L.t("Cannot confirm rollback. Check both app locations.",
                                            "Откат не подтверждён. Проверьте обе папки приложения.")
                                        + "\n" + finalURL.path + "\n" + extracted.path)
                }
                discard = incoming
                throw error
            }
            // Registration committed. Never reverse it on a later location error.
            try verify(true)
            discard = previous
        }
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .stmLibraryChanged, object: nil)
        }
        return finalURL
    }

    private static func assertNoEscapeSymlinks(in app: URL) throws {
        let root = app.resolvingSymlinksInPath().standardizedFileURL.path
        var enumError = false
        guard let enumerator = fm.enumerator(
            at: app,
            includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: [],
            errorHandler: { _, _ in enumError = true; return false }
        ) else { throw StoreError.invalid }
        for case let fileURL as URL in enumerator {
            let vals = try fileURL.resourceValues(forKeys: [.isSymbolicLinkKey])
            if vals.isSymbolicLink == true {
                let dest = try fm.destinationOfSymbolicLink(atPath: fileURL.path)
                let target = URL(fileURLWithPath: dest, relativeTo: fileURL.deletingLastPathComponent()).resolvingSymlinksInPath().standardizedFileURL.path
                if !target.hasPrefix(root + "/") && target != root {
                    throw StoreError.invalid
                }
            }
        }
        if enumError { throw StoreError.invalid }
    }
}

extension FileManager {
    func allocatedSizeOfDirectory(at url: URL) throws -> UInt64 {
        UInt64(CloudAppStore.directorySize(at: url))
    }
}
