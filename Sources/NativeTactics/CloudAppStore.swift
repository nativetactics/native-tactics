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
}

/// Fast local fingerprint of a built `.app` (hashes only the engine binary, ~5 ms).
struct LocalBuildStamp: Equatable {
    var hostBinarySHA256: String
    var modifiedAt: Date
}

/// Freshness comparison between a local `.app` and its cloud archive.
enum CloudAppSyncStatus: Equatable {
    case upToDate(cloudDate: Date?)
    case localNewer(localDate: Date?, cloudDate: Date?)
    case cloudNewer(localDate: Date?, cloudDate: Date?)

    var isOutdatedCloud: Bool {
        if case .localNewer = self { return true }
        return false
    }
    var isNewerInCloud: Bool {
        if case .cloudNewer = self { return true }
        return false
    }
    var cloudDate: Date? {
        switch self {
        case .upToDate(let d), .localNewer(_, let d), .cloudNewer(_, let d): return d
        }
    }
}

enum CloudAppStore {
    enum StoreError: LocalizedError {
        case unavailable
        case invalid
        case placeholder
        case exists
        case hashMismatch
        case busy
        case io(String)
        var errorDescription: String? {
            switch self {
            case .unavailable: return L.t("Cloud apps folder is unavailable.", "Папка облачных приложений недоступна.")
            case .invalid: return L.t("Cloud app archive is invalid.", "Архив облачного приложения повреждён.")
            case .placeholder: return L.t("Cloud app archive is still downloading. Wait for iCloud/Google Drive to finish, then try again.",
                                          "Архив ещё скачивается. Дождитесь завершения загрузки iCloud/Google Drive и повторите.")
            case .exists: return L.t("An app with this name already exists at the destination.", "Приложение с таким именем уже есть в папке назначения.")
            case .hashMismatch: return L.t("Cloud app archive failed the integrity check.", "Архив не прошёл проверку целостности.")
            case .busy: return L.t("Another cloud app transfer is in progress.", "Уже идёт другая передача облачного приложения.")
            case .io(let s): return s
            }
        }
    }

    private static let fm = FileManager.default
    private static let schema = 1
    private static let maxMetaBytes = 64 * 1024
    private static let maxIconBytes = 512 * 1024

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
              !name.contains(".."), !name.contains("/"),
              name.lowercased().hasSuffix(".zip") else { return false }
        let upper = titleID.uppercased()
        return name == "\(upper).zip" || name.hasPrefix("\(upper)-")
    }

    private static func metaName(titleID: String) -> String { "\(titleID.uppercased()).json" }

    /// Open a directory pinned by `O_NOFOLLOW` after checking no symlinks on the path.
    private static func openDirPinned(_ dir: URL) throws -> Int32 {
        try CloudGate.noLinks(dir)
        let fd = open(dir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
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

    /// Stream-copy a regular file from a pinned `dirFD` into a private destination file while computing SHA-256 on the exact bytes copied (TOCTOU-free).
    /// Allows File Provider (iCloud / Google Drive) to materialize cloud-only `.zip` files on demand and reports byte progress.
    private static func copyAndHashFromPinned(dirFD: Int32, dirURL: URL, name: String, expectedSize: Int64, providerName: String, progress: ((Double?, String) -> Void)?, to dstURL: URL) throws -> (sha256: String, sizeBytes: Int64) {
        var preSt = stat()
        guard fstatat(dirFD, name, &preSt, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { throw StoreError.unavailable }
            throw StoreError.invalid
        }
        guard (preSt.st_mode & S_IFMT) == S_IFREG else { throw StoreError.invalid }
        if preSt.st_size > 0 && preSt.st_blocks == 0 && (preSt.st_flags & UInt32(SF_DATALESS)) != 0 {
            progress?(0.02, L.t("Downloading archive from \(providerName)…", "Скачивание архива из \(providerName)…"))
            try? fm.startDownloadingUbiquitousItem(at: dirURL.appendingPathComponent(name))
        }
        let srcFD = openat(dirFD, name, O_RDONLY | O_NOFOLLOW)
        guard srcFD >= 0 else {
            if errno == ENOENT { throw StoreError.unavailable }
            if errno == EAGAIN || errno == ETIMEDOUT { throw StoreError.placeholder }
            throw StoreError.invalid
        }
        defer { close(srcFD) }
        var st = stat()
        guard fstat(srcFD, &st) == 0 else { throw StoreError.unavailable }
        guard (st.st_mode & S_IFMT) == S_IFREG else { throw StoreError.invalid }
        let totalExpected = expectedSize > 0 ? expectedSize : Int64(st.st_size)
        let dstFD = open(dstURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard dstFD >= 0 else { throw StoreError.io("cannot create temp copy") }
        defer { close(dstFD) }

        var hasher = SHA256()
        var total: Int64 = 0
        var lastReported: Int64 = 0
        var buffer = [UInt8](repeating: 0, count: 1024 * 1024)
        while true {
            let n = buffer.withUnsafeMutableBytes { read(srcFD, $0.baseAddress, $0.count) }
            if n < 0 { throw StoreError.io("read failed") }
            if n == 0 { break }
            hasher.update(data: Data(buffer.prefix(n)))
            var written = 0
            while written < n {
                let w = buffer.withUnsafeBytes { ptr in
                    write(dstFD, ptr.baseAddress!.advanced(by: written), n - written)
                }
                if w <= 0 { throw StoreError.io("write failed") }
                written += w
            }
            total += Int64(n)
            if total - lastReported >= 8 * 1024 * 1024 || (totalExpected > 0 && total >= totalExpected) {
                lastReported = total
                let denom = max(total, totalExpected)
                let frac = denom > 0 ? min(0.80, 0.80 * Double(total) / Double(denom)) : nil
                let doneText = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
                let allText = ByteCountFormatter.string(fromByteCount: denom, countStyle: .file)
                progress?(frac, L.t("Downloading from \(providerName): \(doneText) / \(allText)…", "Загрузка из \(providerName): \(doneText) / \(allText)…"))
            }
        }
        let sha = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (sha, total)
    }

    private static func streamingSHA256(of file: URL, onProgress: ((Double) -> Void)? = nil) throws -> (sha256: String, sizeBytes: Int64) {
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
            let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if n < 0 { throw StoreError.io("read failed") }
            if n == 0 { break }
            hasher.update(data: Data(buffer.prefix(n)))
            total += Int64(n)
            if let onProgress, total - lastReported >= 16 * 1024 * 1024 || total >= fileSize {
                lastReported = total
                onProgress(min(1.0, Double(total) / Double(fileSize)))
            }
        }
        return (hasher.finalize().map { String(format: "%02x", $0) }.joined(), total)
    }

    private static func readInfo(dirFD: Int32, dirURL: URL, titleID: String, provider: CloudProvider) -> CloudAppInfo? {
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
        // Confirm zip entry exists and is a regular file (not symlink) inside the pinned dirFD.
        var st = stat()
        guard fstatat(dirFD, zipName, &st, AT_SYMLINK_NOFOLLOW) == 0,
              (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        let hostSHA = (obj["hostBinarySHA256"] as? String).flatMap { ($0.count == 64 && $0.allSatisfy(\.isHexDigit)) ? $0.lowercased() : nil }
        let hostMod = obj["hostModifiedAt"] as? String
        return CloudAppInfo(
            titleID: tid, title: title, appFileName: appFileName, zipFileName: zipName,
            bundleID: bundleID, engine: engine, sizeBytes: size, sha256: sha,
            uploadedAt: uploadedAt, device: device, provider: provider,
            providerName: provider.displayName,
            archivePath: dirURL.appendingPathComponent(zipName).path,
            hostBinarySHA256: hostSHA,
            hostModifiedAt: hostMod
        )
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
        return LocalBuildStamp(hostBinarySHA256: sha, modifiedAt: mod)
    }

    /// Compare a local `.app` build stamp against a cloud archive's metadata.
    static func compare(local: LocalBuildStamp?, cloud: CloudAppInfo) -> CloudAppSyncStatus {
        let cloudDate = parseISO8601(cloud.hostModifiedAt) ?? parseISO8601(cloud.uploadedAt)
        guard let local else { return .upToDate(cloudDate: cloudDate) }
        if let cloudSHA = cloud.hostBinarySHA256 {
            if cloudSHA == local.hostBinarySHA256 {
                return .upToDate(cloudDate: cloudDate)
            }
            if let cloudDate {
                return local.modifiedAt.timeIntervalSince(cloudDate) > 2
                    ? .localNewer(localDate: local.modifiedAt, cloudDate: cloudDate)
                    : .cloudNewer(localDate: local.modifiedAt, cloudDate: cloudDate)
            }
            return .localNewer(localDate: local.modifiedAt, cloudDate: nil)
        }
        // Fallback for older cloud archives uploaded before `hostBinarySHA256` existed.
        guard let cloudDate else { return .upToDate(cloudDate: nil) }
        let delta = local.modifiedAt.timeIntervalSince(cloudDate)
        if delta > 120 { return .localNewer(localDate: local.modifiedAt, cloudDate: cloudDate) }
        if delta < -120 { return .cloudNewer(localDate: local.modifiedAt, cloudDate: cloudDate) }
        return .upToDate(cloudDate: cloudDate)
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

    static func deleteApp(titleID: String, provider: CloudProvider? = nil) throws {
        let tid = titleID.uppercased()
        guard CloudGate.title(tid) else { throw StoreError.invalid }
        let targets = CloudSync.appsDirectories().filter { provider == nil || $0.provider == provider }
        var removed = false
        for target in targets {
            guard let dirFD = try? openDirPinned(target.dir) else { continue }
            defer { close(dirFD) }
            let info = readInfo(dirFD: dirFD, dirURL: target.dir, titleID: tid, provider: target.provider)
            let mName = metaName(titleID: tid)
            if unlinkat(dirFD, mName, 0) == 0 { removed = true }
            if let zName = info?.zipFileName, validateZipFileName(zName, titleID: tid) {
                if unlinkat(dirFD, zName, 0) == 0 { removed = true }
            }
            let legacyZip = "\(tid).zip"
            if legacyZip != info?.zipFileName, unlinkat(dirFD, legacyZip, 0) == 0 { removed = true }
        }
        guard removed else { throw StoreError.unavailable }
    }

    static func uploadApp(entry: LibraryEntry, provider: CloudProvider? = nil, progress: ((Double?, String) -> Void)? = nil, completion: @escaping (Result<String, Error>) -> Void) {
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

    static func uploadAppToAll(entry: LibraryEntry, providers: [CloudProvider], progress: ((Double?, String) -> Void)? = nil, completion: @escaping (Result<String, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let providerNames = try uploadAppSync(entry: entry, preferredProviders: providers, progress: progress)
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

    private static func uploadAppSync(entry: LibraryEntry, preferredProviders: [CloudProvider]? = nil, progress: ((Double?, String) -> Void)? = nil) throws -> String {
        guard let tid = entry.titleID?.uppercased(), CloudGate.title(tid) else { throw StoreError.invalid }
        guard let detected = LibraryIndex.detect(entry.path),
              detected.titleID?.uppercased() == tid else {
            throw StoreError.invalid
        }
        let targets = try uploadTargets(preferredProviders: preferredProviders, directories: CloudSync.appsDirectories())
        let primary = targets[0]
        let namesLabel = targets.map(\.provider.displayName).joined(separator: " + ")

        // Prepare and pin all destination directories up front.
        var openTargets: [(provider: CloudProvider, dir: URL, dirFD: Int32, oldZipName: String?)] = []
        defer { for t in openTargets { close(t.dirFD) } }
        for t in targets {
            try CloudGate.noLinks(t.dir.deletingLastPathComponent())
            try SecureStore.privateDir(t.dir)
            let fd = try openDirPinned(t.dir)
            let oldZip = readInfo(dirFD: fd, dirURL: t.dir, titleID: tid, provider: t.provider)?.zipFileName
            openTargets.append((t.provider, t.dir, fd, oldZip))
        }

        let primaryFD = openTargets[0].dirFD
        let appURL = URL(fileURLWithPath: entry.path)
        guard validateAppFileName(appURL.lastPathComponent) else { throw StoreError.invalid }

        // Publish under a versioned zip filename; archive & hash ONCE, then publish to every selected cloud.
        let versionTag = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12)
        let newZipName = "\(tid)-\(versionTag).zip"
        let stageName = ".upload-\(UUID().uuidString).zip"
        let stageZip = primary.dir.appendingPathComponent(stageName)
        var publishedPrimary = false
        defer {
            _ = unlinkat(primaryFD, stageName, 0)
            if !publishedPrimary { _ = unlinkat(primaryFD, newZipName, 0) }
        }

        let estimatedSrcBytes = max(1, directorySize(at: appURL))
        let multi = openTargets.count > 1
        let archiveCap = multi ? 0.70 : 0.78
        progress?(0.02, L.t("Archiving app for \(namesLabel)…", "Упаковка игры для \(namesLabel)…"))
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        proc.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", appURL.path, stageZip.path]
        try proc.run()
        while proc.isRunning {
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

        let hashStart = archiveCap + 0.02
        let hashSpan = multi ? 0.14 : 0.15
        progress?(hashStart, L.t("Verifying integrity (SHA-256)…", "Проверка целостности (SHA-256)…"))
        let (sha, size) = try streamingSHA256(of: stageZip) { frac in
            progress?(hashStart + hashSpan * frac, L.t("Verifying integrity (SHA-256)…", "Проверка целостности (SHA-256)…"))
        }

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
        if let stamp = localBuildStamp(forAppPath: entry.path) {
            meta["hostBinarySHA256"] = stamp.hostBinarySHA256
            meta["hostModifiedAt"] = formatISO8601(stamp.modifiedAt)
        }
        let metaData = try JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted, .sortedKeys])

        // Copy the already-verified ZIP to any secondary cloud providers BEFORE moving primary stageZip.
        if openTargets.count > 1 {
            let copyStart = hashStart + hashSpan + 0.01
            let copySpan = 0.96 - copyStart
            for idx in 1..<openTargets.count {
                let sec = openTargets[idx]
                let stepFrac = copyStart + copySpan * Double(idx - 1) / Double(openTargets.count - 1)
                progress?(stepFrac, L.t("Copying archive to \(sec.provider.displayName)…", "Копирование архива в \(sec.provider.displayName)…"))
                let secStageName = ".upload-\(UUID().uuidString).zip"
                let secStageURL = sec.dir.appendingPathComponent(secStageName)
                var secPublished = false
                defer {
                    _ = unlinkat(sec.dirFD, secStageName, 0)
                    if !secPublished { _ = unlinkat(sec.dirFD, newZipName, 0) }
                }
                try fm.copyItem(at: stageZip, to: secStageURL)
                guard renameat(sec.dirFD, secStageName, sec.dirFD, newZipName) == 0 else {
                    throw StoreError.io("publish zip failed (\(sec.provider.displayName))")
                }
                let secMetaStage = ".meta-\(UUID().uuidString).json"
                let secMetaURL = sec.dir.appendingPathComponent(secMetaStage)
                defer { _ = unlinkat(sec.dirFD, secMetaStage, 0) }
                try metaData.write(to: secMetaURL, options: .atomic)
                guard renameat(sec.dirFD, secMetaStage, sec.dirFD, metaName(titleID: tid)) == 0 else {
                    throw StoreError.io("publish metadata failed (\(sec.provider.displayName))")
                }
                secPublished = true
                if let old = sec.oldZipName, old != newZipName, validateZipFileName(old, titleID: tid) {
                    _ = unlinkat(sec.dirFD, old, 0)
                }
            }
        }

        progress?(0.96, L.t("Saving to \(primary.provider.displayName)…", "Сохранение в \(primary.provider.displayName)…"))
        guard renameat(primaryFD, stageName, primaryFD, newZipName) == 0 else {
            throw StoreError.io("publish zip failed")
        }
        let metaStage = ".meta-\(UUID().uuidString).json"
        let metaStageURL = primary.dir.appendingPathComponent(metaStage)
        defer { _ = unlinkat(primaryFD, metaStage, 0) }
        try metaData.write(to: metaStageURL, options: .atomic)
        guard renameat(primaryFD, metaStage, primaryFD, metaName(titleID: tid)) == 0 else {
            throw StoreError.io("publish metadata failed")
        }
        publishedPrimary = true

        if let old = openTargets[0].oldZipName, old != newZipName, validateZipFileName(old, titleID: tid) {
            _ = unlinkat(primaryFD, old, 0)
        }
        saveCloudIcon(forAppPath: entry.path, titleID: tid, overwrite: true)
        return namesLabel
    }

    static func downloadApp(entry: LibraryEntry, destinationDir: URL, provider: CloudProvider? = nil, replaceExisting: Bool = false, progress: ((Double?, String) -> Void)? = nil, completion: @escaping (Result<URL, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let url = try downloadAppSync(entry: entry, destinationDir: destinationDir, provider: provider, replaceExisting: replaceExisting, progress: progress)
                completion(.success(url))
            } catch {
                completion(.failure(error))
            }
        }
    }

    /// Pre-flight check of ZIP entries before extraction: reject `..`, absolute paths, or multiple non-__MACOSX top-level roots.
    private static func validateZipEntries(zipURL: URL, expectedAppName: String) throws {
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
        guard topRoots.count == 1, let root = topRoots.first,
              root.lowercased() == expectedAppName.lowercased() else {
            throw StoreError.invalid
        }
    }

    private static func downloadAppSync(entry: LibraryEntry, destinationDir: URL, provider: CloudProvider? = nil, replaceExisting: Bool = false, progress: ((Double?, String) -> Void)? = nil) throws -> URL {
        guard let tid = entry.titleID?.uppercased(), CloudGate.title(tid) else { throw StoreError.invalid }
        var found: (dir: URL, info: CloudAppInfo)?
        for target in CloudSync.appsDirectories() {
            if let provider, target.provider != provider { continue }
            guard let dirFD = try? openDirPinned(target.dir) else { continue }
            let info = readInfo(dirFD: dirFD, dirURL: target.dir, titleID: tid, provider: target.provider)
            close(dirFD)
            if let info {
                found = (target.dir, info)
                break
            }
        }
        guard let found else { throw StoreError.unavailable }
        guard CloudSync.normalizedEngine(found.info.engine) == CloudSync.normalizedEngine(entry.engine) else {
            throw StoreError.invalid
        }

        // Prepare staging on the destination volume (never changing destinationDir's own permissions).
        try CloudGate.noLinks(destinationDir)
        if !fm.fileExists(atPath: destinationDir.path) {
            try fm.createDirectory(at: destinationDir, withIntermediateDirectories: true)
        }
        let stageDir = destinationDir.appendingPathComponent(".nt-install-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: stageDir) }
        try SecureStore.privateDir(stageDir)

        // TOCTOU-free: copy from pinned cloud dirFD into private local copy while computing SHA-256.
        progress?(0.02, L.t("Copying and verifying from \(found.info.providerName)…", "Чтение и проверка SHA-256 из \(found.info.providerName)…"))
        let privateZip = stageDir.appendingPathComponent("archive.zip")
        let dirFD = try openDirPinned(found.dir)
        let (sha, _) = try {
            defer { close(dirFD) }
            return try copyAndHashFromPinned(
                dirFD: dirFD,
                dirURL: found.dir,
                name: found.info.zipFileName,
                expectedSize: found.info.sizeBytes,
                providerName: found.info.providerName,
                progress: progress,
                to: privateZip
            )
        }()
        guard sha == found.info.sha256 else { throw StoreError.hashMismatch }

        // Validate archive entries BEFORE extraction.
        progress?(0.84, L.t("Checking archive…", "Проверка архива…"))
        try validateZipEntries(zipURL: privateZip, expectedAppName: found.info.appFileName)

        progress?(0.88, L.t("Extracting app…", "Распаковка приложения…"))
        let extractDir = stageDir.appendingPathComponent("extracted", isDirectory: true)
        try SecureStore.privateDir(extractDir)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        proc.arguments = ["-x", "-k", privateZip.path, extractDir.path]
        try proc.run(); proc.waitUntilExit()
        guard proc.terminationStatus == 0 else { throw StoreError.io("ditto extract failed") }

        let apps = ((try? fm.contentsOfDirectory(at: extractDir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? [])
            .filter { $0.pathExtension.lowercased() == "app" }
        guard apps.count == 1 else { throw StoreError.invalid }
        let extracted = apps[0]
        try assertNoEscapeSymlinks(in: extracted)

        guard let detected = LibraryIndex.detect(extracted.path),
              detected.titleID?.uppercased() == tid,
              detected.bundleID == entry.bundleID,
              CloudSync.normalizedEngine(detected.engine) == CloudSync.normalizedEngine(entry.engine) else {
            throw StoreError.invalid
        }

        let finalName = found.info.appFileName
        guard validateAppFileName(finalName) else { throw StoreError.invalid }
        let finalURL = destinationDir.appendingPathComponent(finalName)
        if fm.fileExists(atPath: finalURL.path) {
            if replaceExisting {
                try fm.trashItem(at: finalURL, resultingItemURL: nil)
            } else {
                throw StoreError.exists
            }
        }
        try fm.moveItem(at: extracted, to: finalURL)
        do {
            _ = try LibraryIndex.add(finalURL.path)
        } catch {
            try? fm.removeItem(at: finalURL)
            throw error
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
