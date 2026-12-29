import Foundation
import AppKit
import CryptoKit
import Darwin

enum CloudProvider: String, Codable, CaseIterable, Equatable {
    case icloud
    case googleDrive

    var displayName: String {
        switch self {
        case .icloud: return "iCloud Drive"
        case .googleDrive: return L.t("Google Drive", "Google Диск")
        }
    }
}

enum CloudError: LocalizedError {
    case invalid, unavailable, running, busy, placeholder, changed, localOnlyConflict, recoveryConflict, injected
    var errorDescription: String? {
        let p = CloudSync.status().provider.displayName
        switch self {
        case .invalid: return L.t("Cloud safety check failed: forbidden file or invalid metadata.", "Проверка безопасности облака: запрещённый файл или неверные данные.")
        case .unavailable: return L.t("\(p) is not available", "\(p) недоступен")
        case .running: return L.t("Close all games before syncing.", "Закройте все игры перед синхронизацией.")
        case .busy: return L.t("Another sync is in progress.", "Синхронизация уже выполняется.")
        case .placeholder: return L.t("Files are not downloaded yet; retry later.", "Файлы ещё не загружены; повторите позже.")
        case .changed: return L.t("Files changed during sync; retry later.", "Файлы изменились во время синхронизации; повторите позже.")
        case .recoveryConflict:
            return L.t("Your restored save differs from another cloud copy. Sync both ways to keep both versions before playing.",
                       "Восстановленное сохранение отличается от другой облачной копии. Перед игрой выполните двустороннюю синхронизацию, чтобы сохранить обе версии.")
        case .localOnlyConflict:
            return L.t("The cloud save could not be restored while preserving local-only files. The local save was kept.",
                       "Облачное сохранение нельзя восстановить с сохранением всех локальных файлов. Локальное сохранение сохранено.")
        case .injected: return "[stm-cloud] injected staging failure"
        }
    }
}

enum CloudInternalError: Error {
    case concurrentRemoteChange
}

/// Every byte written into cloud storage passes through CloudGate, using FD-relative operations
/// rooted at one verified directory descriptor (`rootFD`).
enum CloudGate {
    static let fm = FileManager.default
    static func title(_ s: String) -> Bool { s.count == 16 && s.utf8.allSatisfy { (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) } }
    static func safeComponents(_ path: String) -> [String]? {
        let c = path.components(separatedBy: "/")
        guard !c.isEmpty, !path.hasPrefix("/"), c.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\\") && !$0.contains(":") && !$0.contains("\0") }) else { return nil }
        let denied: Set<String> = ["keys", "firmware", "switchtomac", "nativetactics", "application support", "library", "romfs", "exefs"]
        for v in c {
            let n = v.lowercased(), ext = (n as NSString).pathExtension
            if denied.contains(n) || n.hasPrefix("firmware") || ["keys","nca","nsp","xci","nsz","xcz","enc","tik","cert","exe","dylib","so","bin","app"].contains(ext) || n.split(separator: ".").contains(where: { ["keys","nca","nsp","xci","nsz","xcz","enc","tik","cert","romfs","exefs"].contains(String($0)) }) || n.hasSuffix(".work") { return nil }
        }
        return c
    }
    static func saveName(_ relative: String) -> Bool {
        guard let c = safeComponents(relative) else { return false }
        if c == ["profile", "account.uid"] { return true }
        return c.count == 5 && c[0] == "profile" && c[1] == "save" && c[2].count == 32 && c[2].allSatisfy(\.isHexDigit) && c[3] == "user" && c[4].hasSuffix(".SAVE") && !c[4].hasPrefix(".")
    }
    /// Relative path under an nxnative title root (`save/...`). Allows JSON and binary Switch saves.
    static func nxSaveName(_ relative: String) -> Bool {
        guard let c = safeComponents(relative), c.count >= 2, c.count <= 8, c[0] == "save" else { return false }
        let bannedNames: Set<String> = ["temp", "cache", "logs", "shader-cache"]
        let bannedExt: Set<String> = [
            "dylib", "so", "app", "sh", "command", "plist", "pkg", "dmg",
            "metal", "air", "metallib", "keys", "nca", "nsp", "xci", "zip", "ipa"
        ]
        for part in c {
            if part.hasPrefix(".") { return false }
            if part.hasSuffix(".work") || part.hasSuffix(".lock") { return false }
            if bannedNames.contains(part.lowercased()) { return false }
            let ext = (part as NSString).pathExtension.lowercased()
            if bannedExt.contains(ext) { return false }
        }
        return true
    }
    static func allowed(_ path: String) -> Bool {
        guard let c = safeComponents(path) else { return false }
        if c == ["library.json"] || c == ["device.json"] { return true }
        if c.count == 2 && c[0] == "achievements" { return c[1].hasSuffix(".json") && title(String(c[1].dropLast(5))) }
        if c.count >= 3 && c[0] == "saves" && title(c[1]) { return Array(c.dropFirst(2)) == ["manifest.json"] || saveName(c.dropFirst(2).joined(separator: "/")) }
        if c.count >= 4 && c[0] == "conflicts" && title(c[1]) && c[2].range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil {
            return Array(c.dropFirst(3)) == ["manifest.json"] || saveName(c.dropFirst(3).joined(separator: "/"))
        }
        if c.count >= 3 && c[0] == "nxnative-saves" && title(c[1]) {
            let rest = Array(c.dropFirst(2))
            return rest == ["manifest.json"] || nxSaveName(rest.joined(separator: "/"))
        }
        if c.count >= 4 && c[0] == "nxnative-conflicts" && title(c[1]) && c[2].range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil {
            let rest = Array(c.dropFirst(3))
            return rest == ["manifest.json"] || nxSaveName(rest.joined(separator: "/"))
        }
        return false
    }
    static func sniff(_ data: Data) -> Bool {
        guard data.count <= 64 * 1024 * 1024 else { return false }
        let text = String(decoding: data, as: UTF8.self)
        return text.range(of: "(?im)^\\s*[a-z0-9_]*(?:key|kek)[a-z0-9_]*\\s*=\\s*[0-9a-f]{2,}", options: .regularExpression) == nil
    }
    /// nxnative save payload: size + sniff + reject Mach-O / shell scripts; JSON and binary Switch saves allowed.
    static func nxPayload(_ data: Data, relative: String) -> Bool {
        guard data.count <= 64 * 1024 * 1024, sniff(data), nxSaveName(relative) else { return false }
        if data.count >= 4 {
            let magics: [UInt32] = [0xFEEDFACF, 0xFEEDFACE, 0xCEFAEDFE, 0xCFFAEDFE, 0xCAFEBABE, 0xBEBAFECA]
            let magic = data.prefix(4).withUnsafeBytes { $0.load(as: UInt32.self) }
            if magics.contains(magic) { return false }
        }
        if data.count >= 2 && data[0] == 0x23 && data[1] == 0x21 { return false } // #!
        return true
    }
    /// Supported runtime saves are JSON namespace documents; account.uid is exactly 16 raw bytes.
    /// Fail closed for unsupported/binary save formats, including containers renamed to .SAVE.
    /// nxnative paths under `nxnative-saves/` / `nxnative-conflicts/` accept binary via `nxPayload`.
    static func payload(_ data: Data, relative: String) -> Bool {
        guard allowed(relative) else { return false }
        if let c = safeComponents(relative), c.count >= 3,
           c[0] == "nxnative-saves" || c[0] == "nxnative-conflicts" {
            let rest = Array(c.dropFirst(c[0] == "nxnative-saves" ? 2 : 3))
            if rest == ["manifest.json"] {
                guard sniff(data), let obj = try? JSONSerialization.jsonObject(with: data) else { return false }
                return obj is [String: Any]
            }
            return nxPayload(data, relative: rest.joined(separator: "/"))
        }
        guard sniff(data) else { return false }
        if relative.hasSuffix("/account.uid") { return data.count == 16 }
        guard let obj = try? JSONSerialization.jsonObject(with: data) else { return false }
        if relative.hasSuffix(".SAVE") {
            guard let dict = obj as? [String: Any], let elements = dict["myElements"] as? [[String: Any]] else { return false }
            return elements.allSatisfy { $0["myNamespace"] is String && $0["myData"] is [String: Any] }
        }
        return relative == "library.json" ? obj is [[String: Any]] : obj is [String: Any]
    }
    static func noLinks(_ u: URL) throws {
        var p = u.standardizedFileURL
        while p.path != "/" {
            var info = stat()
            if lstat(p.path, &info) == 0, info.st_mode & S_IFMT == S_IFLNK {
                // Foundation standardizes /private/var back to /var. Permit only macOS-owned root aliases.
                let aliases = ["/var": "private/var", "/tmp": "private/tmp", "/etc": "private/etc"]
                let target = try fm.destinationOfSymbolicLink(atPath: p.path)
                guard let expected = aliases[p.path], target == expected || target == "/" + expected else { throw CloudError.invalid }
            }
            p.deleteLastPathComponent()
        }
    }
    /// Trigger on-demand download for a small FileProvider (iCloud FPFS / Google Drive) dataless placeholder.
    static func materializeIfDataless(dirFD: Int32, name: String, url: URL) {
        var st = stat()
        guard fstatat(dirFD, name, &st, AT_SYMLINK_NOFOLLOW) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_size > 0, st.st_size <= 64 * 1024 * 1024,
              st.st_blocks == 0, (st.st_flags & UInt32(SF_DATALESS)) != 0 else { return }
        try? fm.startDownloadingUbiquitousItem(at: url)
        let fd = openat(dirFD, name, O_RDONLY | O_NOFOLLOW)
        if fd >= 0 {
            var byte: UInt8 = 0
            _ = Darwin.read(fd, &byte, 1)
            close(fd)
        }
    }
    /// Check if a file is an unmaterialized / evicted cloud placeholder (iCloud or FileProvider like Google Drive).
    static func checkDownloaded(_ u: URL) throws {
        if u.lastPathComponent.hasSuffix(".icloud") {
            try? fm.startDownloadingUbiquitousItem(at: u)
            throw CloudError.placeholder
        }
        if let vals = try? u.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey, .isUbiquitousItemKey]),
           vals.isUbiquitousItem == true,
           vals.ubiquitousItemDownloadingStatus == .notDownloaded {
            try? fm.startDownloadingUbiquitousItem(at: u)
            var st = stat()
            if lstat(u.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG,
               st.st_size > 0, st.st_size <= 64 * 1024 * 1024 {
                let fd = open(u.path, O_RDONLY | O_NOFOLLOW)
                if fd >= 0 {
                    var byte: UInt8 = 0
                    _ = Darwin.read(fd, &byte, 1)
                    close(fd)
                }
            }
            if let after = try? u.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]),
               after.ubiquitousItemDownloadingStatus == .notDownloaded {
                throw CloudError.placeholder
            }
        }
    }
    static func verifyRootFD(_ fd: Int32, url: URL, expected: RootIdentity) throws {
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFDIR,
              st.st_dev == expected.dev, st.st_ino == expected.ino else { throw CloudError.changed }
        var lst = stat()
        guard lstat(url.path, &lst) == 0, lst.st_mode & S_IFMT == S_IFDIR,
              lst.st_dev == expected.dev, lst.st_ino == expected.ino else { throw CloudError.changed }
    }
    /// List direct children of an open directory FD via an independent open file description
    /// (`openat(dirFD, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW)`) so repeated enumerations on the same
    /// `dirFD` never share a directory stream offset or observe premature EOF.
    /// Rejects symlinks, FIFOs, sockets, and devices immediately so only regular files and directories exist in the tree.
    static func listDirFD(_ dirFD: Int32) throws -> [(name: String, type: mode_t, st: stat)] {
        try enumerateEntries(dirFD, forDiscard: false)
    }

    // Only the owner of an abandoned, identity-pinned import scratch may unlink
    // a symlink as a leaf. Normal validation and cloud paths still reject it.
    private static func enumerateEntries(_ dirFD: Int32, forDiscard: Bool) throws -> [(name: String, type: mode_t, st: stat)] {
        var origSt = stat()
        guard fstat(dirFD, &origSt) == 0, origSt.st_mode & S_IFMT == S_IFDIR else { throw CloudError.unavailable }
        let scanFD = openat(dirFD, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard scanFD >= 0 else { throw CloudError.unavailable }
        var scanSt = stat()
        guard fstat(scanFD, &scanSt) == 0, scanSt.st_dev == origSt.st_dev, scanSt.st_ino == origSt.st_ino else {
            close(scanFD); throw CloudError.changed
        }
        guard let dir = fdopendir(scanFD) else { close(scanFD); throw CloudError.unavailable }
        defer { closedir(dir) }
        var out: [(String, mode_t, stat)] = []
        while true {
            errno = 0
            guard let ent = readdir(dir) else {
                if errno != 0 { throw CloudError.unavailable }
                break
            }
            let name = withUnsafePointer(to: ent.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(ent.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if name == "." || name == ".." { continue }
            var st = stat()
            guard fstatat(dirFD, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
                throw (errno == ENOENT ? CloudError.changed : CloudError.unavailable)
            }
            let ftype = st.st_mode & S_IFMT
            guard ftype == S_IFDIR || ftype == S_IFREG || (forDiscard && ftype == S_IFLNK) else { throw CloudError.invalid }
            out.append((name, ftype, st))
        }
        return out.sorted { $0.0 < $1.0 }
    }
    /// Open (or create) a subdirectory component-by-component strictly relative to `rootFD` with `O_NOFOLLOW`.
    static func openDirRelative(rootFD: Int32, components: [String], create: Bool = false, mode: mode_t = 0o700) throws -> Int32 {
        for part in components {
            guard !part.isEmpty, part != ".", part != "..", !part.contains("/"), !part.contains("\0") else { throw CloudError.invalid }
        }
        var curFD = dup(rootFD)
        guard curFD >= 0 else { throw CloudError.unavailable }
        for part in components {
            var next = openat(curFD, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            if next < 0 && create && errno == ENOENT {
                if mkdirat(curFD, part, mode) != 0 && errno != EEXIST {
                    let e = errno; close(curFD)
                    throw (e == EACCES || e == EROFS ? CloudError.unavailable : CloudError.invalid)
                }
                next = openat(curFD, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                if next >= 0 { _ = fchmod(next, mode) }
            }
            if next < 0 {
                let e = errno; close(curFD)
                if e == ELOOP || e == ENOTDIR { throw CloudError.invalid }
                if e == ENOENT { throw CloudError.unavailable }
                throw CloudError.unavailable
            }
            close(curFD)
            curFD = next
        }
        return curFD
    }
    /// Open an optional subdirectory relative to `rootFD`. Returns `nil` ONLY on genuine `ENOENT`.
    static func openOptionalDirRelative(rootFD: Int32, components: [String]) throws -> Int32? {
        for part in components {
            guard !part.isEmpty, part != ".", part != "..", !part.contains("/"), !part.contains("\0") else { throw CloudError.invalid }
        }
        var curFD = dup(rootFD)
        guard curFD >= 0 else { throw CloudError.unavailable }
        for part in components {
            let next = openat(curFD, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            if next < 0 {
                let e = errno; close(curFD)
                if e == ENOENT { return nil }
                if e == ELOOP || e == ENOTDIR { throw CloudError.invalid }
                throw CloudError.unavailable
            }
            close(curFD)
            curFD = next
        }
        return curFD
    }
    /// Narrowly permit macOS Finder `.DS_Store` only after verifying regular, non-symlink, non-exec, <= 1 MiB via `openat`.
    static func isBenignDSStoreFD(dirFD: Int32, name: String) throws -> Bool {
        guard name == ".DS_Store" else { return false }
        let fd = openat(dirFD, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw CloudError.invalid }; defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG,
              st.st_nlink == 1, st.st_mode & 0o111 == 0,
              st.st_size >= 0, st.st_size <= 1024 * 1024 else { throw CloudError.invalid }
        return true
    }
    /// Read a regular file descriptor while validating metadata, dataless flags, and stability across read.
    static func readFD(_ fd: Int32, statOut: UnsafeMutablePointer<stat>? = nil) throws -> Data {
        var before = stat()
        guard fstat(fd, &before) == 0, before.st_mode & S_IFMT == S_IFREG,
              before.st_nlink == 1, before.st_mode & 0o111 == 0,
              before.st_size >= 0, before.st_size <= 64 * 1024 * 1024 else { throw CloudError.invalid }
        // Evicted / dataless FileProvider file (e.g. Google Drive streaming placeholder).
        if before.st_size > 0 && before.st_blocks == 0 && (before.st_flags & UInt32(SF_DATALESS)) != 0 {
            throw CloudError.placeholder
        }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n < 0 {
                if errno == EINTR { continue }
                throw (errno == EAGAIN || errno == ETIMEDOUT ? CloudError.placeholder : CloudError.invalid)
            }
            if n == 0 { break }
            data.append(contentsOf: buffer.prefix(n)); guard data.count <= 64 * 1024 * 1024 else { throw CloudError.invalid }
        }
        var after = stat()
        guard fstat(fd, &after) == 0, after.st_nlink == 1, before.st_size == after.st_size,
              before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
              before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
              before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec,
              data.count == after.st_size, sniff(data) else { throw CloudError.changed }
        statOut?.pointee = after
        return data
    }
    static func read(_ u: URL) throws -> Data {
        try noLinks(u)
        try checkDownloaded(u)
        let fd = open(u.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw (errno == EAGAIN || errno == ETIMEDOUT ? CloudError.placeholder : CloudError.invalid) }
        defer { close(fd) }
        return try readFD(fd)
    }
    /// Open and read a relative file path from a verified directory FD using `openat` + `O_NOFOLLOW`.
    static func readRelative(rootFD: Int32, relative: String, urlBase: URL? = nil) throws -> Data {
        guard let parts = safeComponents(relative) else { throw CloudError.invalid }
        guard let data = try readOptionalParts(rootFD: rootFD, parts: parts, urlBase: urlBase) else {
            throw CloudError.placeholder
        }
        return data
    }
    static func readOptionalRelative(rootFD: Int32, relative: String, urlBase: URL? = nil) throws -> Data? {
        guard let parts = safeComponents(relative) else { throw CloudError.invalid }
        return try readOptionalParts(rootFD: rootFD, parts: parts, urlBase: urlBase)
    }
    static func readOptionalParts(rootFD: Int32, parts: [String], urlBase: URL? = nil) throws -> Data? {
        guard let last = parts.last else { throw CloudError.invalid }
        guard let parentFD = try openOptionalDirRelative(rootFD: rootFD, components: Array(parts.dropLast())) else { return nil }
        defer { close(parentFD) }
        var st = stat()
        if fstatat(parentFD, last, &st, AT_SYMLINK_NOFOLLOW) != 0 {
            let e = errno
            if e == ENOENT { return nil }
            if e == ELOOP || e == ENOTDIR { throw CloudError.invalid }
            throw CloudError.unavailable
        }
        guard st.st_mode & S_IFMT == S_IFREG else { throw CloudError.invalid }
        if let base = urlBase {
            let full = parts.reduce(base) { $0.appendingPathComponent($1) }
            try checkDownloaded(full)
            materializeIfDataless(dirFD: parentFD, name: last, url: full)
        }
        let fd = openat(parentFD, last, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        if fd < 0 {
            let e = errno
            if e == ENOENT { return nil }
            if e == EAGAIN || e == ETIMEDOUT { throw CloudError.placeholder }
            if e == ELOOP || e == EISDIR { throw CloudError.invalid }
            throw CloudError.unavailable
        }
        defer { close(fd) }
        return try readFD(fd)
    }
    /// Atomic write strictly relative to a verified directory FD (`openat` + `O_NOFOLLOW` + `renameat`).
    static func atomicWriteRelative(rootFD: Int32, components: [String], data: Data, mode: mode_t = 0o600, mtime: Date? = nil) throws {
        guard let finalName = components.last, !finalName.isEmpty, finalName != ".", finalName != "..", !finalName.contains("/") else { throw CloudError.invalid }
        let parentFD = try openDirRelative(rootFD: rootFD, components: Array(components.dropLast()), create: true)
        defer { close(parentFD) }
        var existingSt = stat()
        if fstatat(parentFD, finalName, &existingSt, AT_SYMLINK_NOFOLLOW) == 0 {
            // Never overwrite a symlink, directory, FIFO, or special file.
            guard existingSt.st_mode & S_IFMT == S_IFREG else { throw CloudError.invalid }
        } else if errno != ENOENT {
            throw CloudError.unavailable
        }
        let tmpName = ".stm-\(UUID().uuidString).tmp"
        let fd = openat(parentFD, tmpName, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, mode)
        guard fd >= 0 else { throw (errno == EACCES || errno == EROFS ? CloudError.unavailable : CloudError.invalid) }
        var committed = false
        defer {
            close(fd)
            if !committed { _ = unlinkat(parentFD, tmpName, 0) }
        }
        try data.withUnsafeBytes { ptr in
            var n = 0
            while n < ptr.count {
                let k = Darwin.write(fd, ptr.baseAddress!.advanced(by: n), ptr.count - n)
                guard k > 0 else { throw CloudError.invalid }
                n += k
            }
        }
        if let mtime {
            let secs = mtime.timeIntervalSince1970
            let sec = Int(floor(secs))
            let nsec = max(0, min(999_999_999, Int((secs - Double(sec)) * 1_000_000_000)))
            var ts = [timespec(tv_sec: sec, tv_nsec: nsec), timespec(tv_sec: sec, tv_nsec: nsec)]
            _ = futimens(fd, &ts)
        }
        guard fsync(fd) == 0 else { throw CloudError.invalid }
        if fstatat(parentFD, finalName, &existingSt, AT_SYMLINK_NOFOLLOW) == 0 {
            guard existingSt.st_mode & S_IFMT == S_IFREG else { throw CloudError.invalid }
        } else if errno != ENOENT {
            throw CloudError.unavailable
        }
        guard renameat(parentFD, tmpName, parentFD, finalName) == 0 else { throw CloudError.invalid }
        committed = true
        _ = fsync(parentFD)
    }
    /// Recursively remove all children strictly inside an already-opened directory FD.
    private static func removeChildrenFD(_ dirFD: Int32) throws {
        for child in try listDirFD(dirFD) {
            if child.type == S_IFDIR {
                try removeTreeRelative(parentFD: dirFD, name: child.name)
            } else {
                guard unlinkat(dirFD, child.name, 0) == 0 || errno == ENOENT else { throw CloudError.invalid }
            }
        }
    }
    /// Recursively remove a directory tree strictly relative to `parentFD` using `openat(O_NOFOLLOW)` + `unlinkat`.
    static func removeTreeRelative(parentFD: Int32, name: String) throws {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else { throw CloudError.invalid }
        var st = stat()
        guard fstatat(parentFD, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return }
            throw CloudError.unavailable
        }
        let ftype = st.st_mode & S_IFMT
        if ftype == S_IFREG {
            guard unlinkat(parentFD, name, 0) == 0 || errno == ENOENT else { throw CloudError.invalid }
            return
        }
        guard ftype == S_IFDIR else { throw CloudError.invalid }
        let dirFD = openat(parentFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard dirFD >= 0 else {
            if errno == ENOENT { return }
            throw CloudError.invalid
        }
        defer { close(dirFD) }
        try removeChildrenFD(dirFD)
        guard unlinkat(parentFD, name, AT_REMOVEDIR) == 0 || errno == ENOENT else { throw CloudError.invalid }
    }
    /// Remove a directory ONLY if its opened FD matches `expectedIdentity` (`dev`/`ino`), emptying children
    /// through that pinned FD and re-checking `fstatat` while `dirFD` is still pinned before `AT_REMOVEDIR`.
    /// Returns `false` without deleting anything if `name` no longer refers to `expectedIdentity`.
    static func removeTreeMatchingIdentity(parentFD: Int32, name: String, expectedIdentity: RootIdentity) throws -> Bool {
        try removePinnedTree(parentFD: parentFD, name: name, expectedIdentity: expectedIdentity, discard: false)
    }

    static func discardBackupScratch(parentFD: Int32, name: String, identity: RootIdentity) throws {
        guard name.hasPrefix(".nt-save-copy-"), name.hasSuffix(".work") else { throw CloudError.invalid }
        guard try removePinnedTree(parentFD: parentFD, name: name, expectedIdentity: identity, discard: true)
        else { throw CloudError.changed }
    }

    private static func removePinnedTree(parentFD: Int32, name: String, expectedIdentity: RootIdentity, discard: Bool) throws -> Bool {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else { throw CloudError.invalid }
        let dirFD = openat(parentFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        if dirFD < 0 {
            if errno == ENOENT { return false }
            throw CloudError.invalid
        }
        defer { close(dirFD) }
        var st = stat()
        guard fstat(dirFD, &st) == 0, st.st_mode & S_IFMT == S_IFDIR,
              st.st_dev == expectedIdentity.dev, st.st_ino == expectedIdentity.ino else {
            return false
        }
        if discard {
            for item in try enumerateEntries(dirFD, forDiscard: true) {
                guard item.st.st_dev == st.st_dev else { throw CloudError.changed }
                if item.type == S_IFDIR {
                    let child = RootIdentity(dev: item.st.st_dev, ino: item.st.st_ino)
                    guard try removePinnedTree(parentFD: dirFD, name: item.name, expectedIdentity: child, discard: true)
                    else { throw CloudError.changed }
                } else {
                    // unlinkat with zero flags removes the link itself, never its target.
                    guard unlinkat(dirFD, item.name, 0) == 0 || errno == ENOENT else { throw CloudError.invalid }
                }
            }
        } else {
            try removeChildrenFD(dirFD)
        }
        var checkSt = stat()
        guard fstatat(parentFD, name, &checkSt, AT_SYMLINK_NOFOLLOW) == 0,
              checkSt.st_mode & S_IFMT == S_IFDIR,
              checkSt.st_dev == expectedIdentity.dev, checkSt.st_ino == expectedIdentity.ino else {
            return false
        }
        return unlinkat(parentFD, name, AT_REMOVEDIR) == 0
    }
    enum EmptyDirRemoveResult { case removed, notEmpty, mismatchOrError }
    /// Remove an EMPTY directory ONLY if its opened FD matches `expectedIdentity` (`dev`/`ino`),
    /// `listDirFD` succeeds and confirms zero entries (never treating a read error as empty),
    /// and a fresh `fstatat` while `dirFD` is still pinned confirms `expectedIdentity` right before
    /// non-recursive `unlinkat(parentFD, name, AT_REMOVEDIR)`.
    /// NEVER removes any child entries: if a file appears concurrently before `unlinkat`, the kernel
    /// returns `ENOTEMPTY` (mapped to `.notEmpty`) and leaves the directory and all files intact.
    static func removeEmptyDirMatchingIdentity(parentFD: Int32, name: String, expectedIdentity: RootIdentity) -> EmptyDirRemoveResult {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else { return .mismatchOrError }
        let dirFD = openat(parentFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard dirFD >= 0 else { return .mismatchOrError }
        defer { close(dirFD) }
        var st = stat()
        guard fstat(dirFD, &st) == 0, st.st_mode & S_IFMT == S_IFDIR,
              st.st_dev == expectedIdentity.dev, st.st_ino == expectedIdentity.ino else {
            return .mismatchOrError
        }
        guard let entries = try? listDirFD(dirFD) else { return .mismatchOrError }
        guard entries.isEmpty else { return .notEmpty }
        // Test-only hook (sandbox + fake cloud): writes a file AFTER emptiness check and BEFORE `unlinkat(AT_REMOVEDIR)`
        // to prove non-recursive `unlinkat(AT_REMOVEDIR)` fails with `ENOTEMPTY` and preserves the file's bytes.
        let env = ProcessInfo.processInfo.environment
        if Paths.envSupport != nil && CloudSync.envCloudDir != nil,
           let latePayload = env["NATIVETACTICS_TEST_SIMULATE_STUB_WRITE_BEFORE_RMDIR"], !latePayload.isEmpty {
            unsetenv("NATIVETACTICS_TEST_SIMULATE_STUB_WRITE_BEFORE_RMDIR")
            try? atomicWriteRelative(rootFD: dirFD, components: ["profile", "save", "00112233445566778899aabbccddeeff", "user", "late.SAVE"], data: Data(latePayload.utf8))
        }
        var checkSt = stat()
        guard fstatat(parentFD, name, &checkSt, AT_SYMLINK_NOFOLLOW) == 0,
              checkSt.st_mode & S_IFMT == S_IFDIR,
              checkSt.st_dev == expectedIdentity.dev, checkSt.st_ino == expectedIdentity.ino else {
            return .mismatchOrError
        }
        if unlinkat(parentFD, name, AT_REMOVEDIR) == 0 {
            return .removed
        }
        return (errno == ENOTEMPTY || errno == EEXIST) ? .notEmpty : .mismatchOrError
    }
    static func writeRelative(_ data: Data, relative: String, ctx: CloudSync.SyncContext, stageDirFD: Int32? = nil, stageName: String? = nil, stageRelative: String? = nil, mtime: Date? = nil) throws {
        guard payload(data, relative: relative) else { throw CloudError.invalid }
        guard !CloudSync.running else { throw CloudError.running }
        try ctx.verifyRoot()
        if let stageDirFD, let stageName, let stageRelative {
            let relParts = relative.components(separatedBy: "/")
            let conflictPrefix = relative.hasPrefix("conflicts/") || relative.hasPrefix("nxnative-conflicts/")
            let expectedStageRel = relParts.dropFirst(conflictPrefix ? 3 : 2).joined(separator: "/")
            guard let stageParts = safeComponents(stageRelative),
                  expectedStageRel == stageRelative,
                  stageName.hasPrefix(".stm-stage-" + relParts[1] + "-") else { throw CloudError.invalid }
            try atomicWriteRelative(rootFD: stageDirFD, components: stageParts, data: data, mtime: mtime)
        } else {
            guard let parts = safeComponents(relative) else { throw CloudError.invalid }
            try atomicWriteRelative(rootFD: ctx.rootFD, components: parts, data: data, mtime: mtime)
        }
    }
    /// Top-level subfolders inside `Native Tactics/` that hold large app archives (`Apps/`) or E2E vault (`Vault/`).
    /// Skipped by CloudSync save scanning, placeholder checks, and stage recovery so 6 GB archives never slow down save sync.
    static let ignoredTopLevelDirs: Set<String> = ["Apps", "Vault"]

    static func scanFD(rootFD: Int32, rootURL: URL, expected: RootIdentity) throws {
        try verifyRootFD(rootFD, url: rootURL, expected: expected)
        func walk(dirFD: Int32, dirURL: URL, relPrefix: String) throws {
            for entry in try listDirFD(dirFD) {
                if relPrefix.isEmpty && entry.type == S_IFDIR && ignoredTopLevelDirs.contains(entry.name) { continue }
                let childURL = dirURL.appendingPathComponent(entry.name)
                try checkDownloaded(childURL)
                if entry.type == S_IFREG && entry.name == ".DS_Store" {
                    _ = try isBenignDSStoreFD(dirFD: dirFD, name: entry.name)
                    continue
                }
                let relative = relPrefix.isEmpty ? entry.name : (relPrefix + "/" + entry.name)
                guard safeComponents(relative) != nil else { throw CloudError.invalid }
                if entry.type == S_IFDIR {
                    let subFD = openat(dirFD, entry.name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                    guard subFD >= 0 else { throw CloudError.invalid }
                    defer { close(subFD) }
                    try walk(dirFD: subFD, dirURL: childURL, relPrefix: relative)
                } else if entry.type == S_IFREG {
                    guard allowed(relative) else { throw CloudError.invalid }
                    let fd = openat(dirFD, entry.name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
                    guard fd >= 0 else { throw (errno == EAGAIN || errno == ETIMEDOUT ? CloudError.placeholder : CloudError.invalid) }
                    defer { close(fd) }
                    let data = try readFD(fd)
                    guard payload(data, relative: relative) else { throw CloudError.invalid }
                } else {
                    throw CloudError.invalid
                }
            }
        }
        try walk(dirFD: rootFD, dirURL: rootURL, relPrefix: "")
        try verifyRootFD(rootFD, url: rootURL, expected: expected)
    }
    static func scan(_ root: URL) throws {
        try noLinks(root)
        let rootFD = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard rootFD >= 0 else { throw CloudError.unavailable }
        defer { close(rootFD) }
        let expected = try RootIdentity.ofFD(rootFD)
        try scanFD(rootFD: rootFD, rootURL: root.standardizedFileURL, expected: expected)
    }
}

struct CloudFile: Codable, Equatable {
    var size: Int; var mtime: Double; var sha256: String
}
struct CloudManifest: Codable {
    var schema = 1; var files: [String: CloudFile] = [:]; var device = ""; var timestamp = ""
    // Only the verified local baseline carries this field. Original schema-1
    // manifests and snapshots exchanged with a provider omit it.
    var localRecoveryID: UUID? = nil
    var newest: Double { files.values.map(\.mtime).max() ?? 0 }
    func same(_ other: CloudManifest) -> Bool {
        files.mapValues { "\($0.size):\($0.sha256)" } == other.files.mapValues { "\($0.size):\($0.sha256)" }
    }
}
struct CloudStatus: Codable {
    var enabled = false
    var provider: CloudProvider = .icloud
    /// Multi-cloud opt-in list. `nil` = legacy single-provider format (`enabled` + `provider`).
    var enabledProviders: [CloudProvider]? = nil
    var googleDriveAccount: String?
    var pinnedRoot: String?
    var settingsVersion = 0
    var lastSync: String?
    var result = ""
    var conflicts = 0

    enum CodingKeys: String, CodingKey {
        case enabled, provider, enabledProviders, googleDriveAccount, pinnedRoot, settingsVersion, lastSync, result, conflicts
    }
    init(enabled: Bool = false, provider: CloudProvider = .icloud, enabledProviders: [CloudProvider]? = nil, googleDriveAccount: String? = nil, pinnedRoot: String? = nil, settingsVersion: Int = 0, lastSync: String? = nil, result: String = "", conflicts: Int = 0) {
        self.enabled = enabled; self.provider = provider; self.enabledProviders = enabledProviders
        self.googleDriveAccount = googleDriveAccount
        self.pinnedRoot = pinnedRoot; self.settingsVersion = settingsVersion
        self.lastSync = lastSync; self.result = result; self.conflicts = conflicts
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        provider = try c.decodeIfPresent(CloudProvider.self, forKey: .provider) ?? .icloud
        enabledProviders = try c.decodeIfPresent([CloudProvider].self, forKey: .enabledProviders)
        googleDriveAccount = try c.decodeIfPresent(String.self, forKey: .googleDriveAccount)
        pinnedRoot = try c.decodeIfPresent(String.self, forKey: .pinnedRoot)
        settingsVersion = try c.decodeIfPresent(Int.self, forKey: .settingsVersion) ?? 0
        lastSync = try c.decodeIfPresent(String.self, forKey: .lastSync)
        result = try c.decodeIfPresent(String.self, forKey: .result) ?? ""
        conflicts = try c.decodeIfPresent(Int.self, forKey: .conflicts) ?? 0
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(provider, forKey: .provider)
        try c.encodeIfPresent(enabledProviders, forKey: .enabledProviders)
        try c.encodeIfPresent(googleDriveAccount, forKey: .googleDriveAccount)
        try c.encodeIfPresent(pinnedRoot, forKey: .pinnedRoot)
        try c.encode(settingsVersion, forKey: .settingsVersion)
        try c.encodeIfPresent(lastSync, forKey: .lastSync)
        try c.encode(result, forKey: .result)
        try c.encode(conflicts, forKey: .conflicts)
    }
}

struct GoogleDriveAccount: Identifiable, Equatable {
    let folderName: String   // e.g. "GoogleDrive-user@example.com"
    let myDriveURL: URL      // e.g. ".../My Drive" or ".../Мой диск"
    var id: String { folderName }
    var displayLabel: String {
        folderName.hasPrefix("GoogleDrive-") ? String(folderName.dropFirst("GoogleDrive-".count)) : folderName
    }
    var syncRoot: URL { myDriveURL.appendingPathComponent("Native Tactics", isDirectory: true).standardizedFileURL }
}

struct RootIdentity: Equatable {
    let dev: dev_t
    let ino: ino_t
    static func of(_ url: URL) throws -> RootIdentity {
        var st = stat()
        guard lstat(url.path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR else { throw CloudError.unavailable }
        return RootIdentity(dev: st.st_dev, ino: st.st_ino)
    }
    static func ofFD(_ fd: Int32) throws -> RootIdentity {
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFDIR else { throw CloudError.unavailable }
        return RootIdentity(dev: st.st_dev, ino: st.st_ino)
    }
}

enum CloudSync {
    static let fm = FileManager.default
    static let queue = DispatchQueue(label: "local.nativetactics.cloud", qos: .utility)
    static let busyNotification = Notification.Name("STMCloudBusyChanged")
    private static let activeLock = NSLock()
    private static var _activeSyncs = 0
    static var isSyncActive: Bool { activeLock.lock(); defer { activeLock.unlock() }; return _activeSyncs > 0 }

    /// Immutable snapshot of provider/root/descriptor held for the entire duration of one sync or recovery call.
    struct SyncContext {
        let status: CloudStatus
        let provider: CloudProvider
        let root: URL
        let rootFD: Int32
        let rootID: RootIdentity
        let scopeKey: String
        let isCanonicalDefaultICloud: Bool
        func verifyRoot() throws {
            try CloudGate.verifyRootFD(rootFD, url: root, expected: rootID)
        }
    }

    static var envCloudDir: String? {
        let e = ProcessInfo.processInfo.environment
        return e["NATIVETACTICS_CLOUD_DIR"] ?? e["SWITCHTOMAC_CLOUD_DIR"]
    }
    static var cloudStorageBase: URL {
        let e = ProcessInfo.processInfo.environment
        return (e["NATIVETACTICS_CLOUDSTORAGE_DIR"] ?? e["SWITCHTOMAC_CLOUDSTORAGE_DIR"]).map { URL(fileURLWithPath: $0).standardizedFileURL }
        ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/CloudStorage", isDirectory: true)
    }
    static var defaultICloudRoot: URL {
        fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/Native Tactics").standardizedFileURL
    }

    /// Strict list of localized Google Drive "My Drive" root folder names (never falls back to an arbitrary folder).
    private static let knownMyDriveNames = [
        "My Drive", "Мой диск", "Mon Drive", "Meine Ablage", "Mi unidad",
        "Il mio Drive", "Meu Drive", "マイドライブ", "내 드라이브", "我的云端硬盘", "我的雲端硬碟"
    ]

    static func googleDriveAccounts() -> [GoogleDriveAccount] {
        let base = cloudStorageBase
        guard (try? CloudGate.noLinks(base)) != nil,
              let entries = try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]) else { return [] }
        var out: [GoogleDriveAccount] = []
        for u in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let name = u.lastPathComponent
            guard name.hasPrefix("GoogleDrive-"),
                  let rv = try? u.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  rv.isDirectory == true, rv.isSymbolicLink != true else { continue }
            var driveRoot: URL?
            for candidate in knownMyDriveNames {
                let p = u.appendingPathComponent(candidate, isDirectory: true)
                if let pv = try? p.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                   pv.isDirectory == true, pv.isSymbolicLink != true { driveRoot = p.standardizedFileURL; break }
            }
            if let driveRoot { out.append(GoogleDriveAccount(folderName: name, myDriveURL: driveRoot)) }
        }
        return out
    }

    static func selectedGoogleAccount(_ s: CloudStatus? = nil) -> GoogleDriveAccount? {
        let st = s ?? status()
        let accounts = googleDriveAccounts()
        if let chosen = st.googleDriveAccount {
            return accounts.first { $0.folderName == chosen || $0.displayLabel == chosen }
        }
        return accounts.count == 1 ? accounts.first : nil
    }

    /// Resolve the cloud root URL and its availability in ONE pass so availability,
    /// `pinnedRoot`, and directory opening always refer to the exact same resolved path.
    static func resolveAvailability(for s: CloudStatus) -> (root: URL, available: Bool) {
        if let override = envCloudDir {
            let r = URL(fileURLWithPath: override).standardizedFileURL
            var d: ObjCBool = false
            return (r, fm.fileExists(atPath: r.path, isDirectory: &d) && d.boolValue)
        }
        switch s.provider {
        case .icloud:
            let r = defaultICloudRoot
            let parent = r.deletingLastPathComponent()
            var d: ObjCBool = false
            return (r, fm.fileExists(atPath: parent.path, isDirectory: &d) && d.boolValue)
        case .googleDrive:
            if let acc = selectedGoogleAccount(s) {
                var d: ObjCBool = false
                return (acc.syncRoot, fm.fileExists(atPath: acc.myDriveURL.path, isDirectory: &d) && d.boolValue)
            }
            let missing = cloudStorageBase.appendingPathComponent("GoogleDrive-missing/My Drive/Native Tactics").standardizedFileURL
            return (missing, false)
        }
    }

    static func resolveRoot(for s: CloudStatus) -> URL { resolveAvailability(for: s).root }

    static var root: URL { resolveRoot(for: status()) }

    static func isAvailable(for s: CloudStatus) -> Bool { resolveAvailability(for: s).available }

    static var available: Bool { isAvailable(for: status()) }

    /// Self-test only: force multi-dir vault targets (ignored outside `Paths.envSupport`).
    static var testing_vaultDirectoriesOverride: [(provider: CloudProvider, dir: URL)]?

    /// All available opt-in E2E vault folders (one per cloud provider when both are on).
    /// Override with `NATIVETACTICS_VAULT_DIR` only when a support sandbox is active
    /// (`NATIVETACTICS_SUPPORT` / `SWITCHTOMAC_SUPPORT`); reject paths inside CloudSync.
    static func vaultDirectories() -> [(provider: CloudProvider, dir: URL)] {
        if Paths.envSupport != nil, let override = testing_vaultDirectoriesOverride, !override.isEmpty {
            return override.filter { !vaultIntersectsCloudSync($0.dir) }
        }
        let env = ProcessInfo.processInfo.environment
        if let override = env["NATIVETACTICS_VAULT_DIR"], !override.isEmpty {
            guard Paths.envSupport != nil else { return [] }
            let url = URL(fileURLWithPath: override).standardizedFileURL
            if vaultIntersectsCloudSync(url) { return [] }
            return [(status().provider, url)]
        }
        let s = status()
        var active = effectiveEnabledProviders(s)
        if active.isEmpty { active = [.icloud, .googleDrive] }
        var out: [(provider: CloudProvider, dir: URL)] = []
        var seen = Set<String>()
        for p in active {
            var probe = s
            probe.provider = p
            let resolved = resolveAvailability(for: probe)
            guard resolved.available else { continue }
            let primary = resolved.root
                .appendingPathComponent("Vault", isDirectory: true)
                .standardizedFileURL
            if !vaultIntersectsCloudSync(primary) {
                let key = primary.path.lowercased()
                if seen.insert(key).inserted { out.append((p, primary)) }
            }
            // Backward-compatible fallback: discover an existing legacy sibling NativeTacticsVault if present.
            let legacy = resolved.root.deletingLastPathComponent()
                .appendingPathComponent("NativeTacticsVault", isDirectory: true)
                .standardizedFileURL
            if fm.fileExists(atPath: legacy.appendingPathComponent("setup-vault-v1.ntvault").path),
               !vaultIntersectsCloudSync(legacy) {
                let lkey = legacy.path.lowercased()
                if seen.insert(lkey).inserted { out.append((p, legacy)) }
            }
        }
        return out
    }

    /// First available vault directory (legacy single-target helper).
    static func vaultDirectory() -> URL? { vaultDirectories().first?.dir }

    /// True when `vault` equals or lies inside the CloudSync save tree (except the dedicated `Vault` / `Apps` subfolders), case-insensitive for APFS.
    static func vaultIntersectsCloudSync(_ vault: URL) -> Bool {
        let v = vault.standardizedFileURL.path.lowercased()
        let roots: [URL] = {
            var out: [URL] = [resolveRoot(for: status()).standardizedFileURL]
            if let cloud = envCloudDir { out.append(URL(fileURLWithPath: cloud).standardizedFileURL) }
            return out
        }()
        for root in roots {
            let r = root.path.lowercased()
            if v == r + "/vault" || v == r + "/apps" { continue }
            if v == r { return true }
            if v.hasPrefix(r + "/") { return true }
            if r.hasPrefix(v + "/") { return true }
        }
        return false
    }

    /// Steam-style conflict copy discovered under `conflicts/<titleID>/<label>/` or `nxnative-conflicts/…`.
    struct SaveConflict: Identifiable, Equatable {
        let id: String
        let titleID: String
        let providerName: String
        let conflictURL: URL
        let localSaveURL: URL
        let conflictDate: Date?
        let localDate: Date?
        let label: String
        var isNxNative: Bool = false
    }

    /// Safe scan of cloud `conflicts/` and `nxnative-conflicts/` trees. Call off the main thread.
    static func listConflicts() -> [SaveConflict] {
        var results: [SaveConflict] = []
        var seen = Set<String>()
        let s = status()
        for p in CloudProvider.allCases {
            var probe = s
            probe.provider = p
            let resolved = resolveAvailability(for: probe)
            guard resolved.available else { continue }
            let root = resolved.root.standardizedFileURL
            for (folder, isNx) in [("conflicts", false), ("nxnative-conflicts", true)] {
                let conflictsRoot = root.appendingPathComponent(folder, isDirectory: true)
                guard isRegularDirectory(conflictsRoot) else { continue }
                let titleDirs = (try? fm.contentsOfDirectory(at: conflictsRoot, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])) ?? []
                for titleURL in titleDirs {
                    guard isRegularDirectory(titleURL), CloudGate.title(titleURL.lastPathComponent) else { continue }
                    let titleID = titleURL.lastPathComponent
                    let tags = (try? fm.contentsOfDirectory(at: titleURL, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey], options: [.skipsHiddenFiles])) ?? []
                    for tagURL in tags {
                        guard isRegularDirectory(tagURL) else { continue }
                        let label = tagURL.lastPathComponent
                        guard label.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil else { continue }
                        if label.hasPrefix(".") { continue }
                        let key = tagURL.standardizedFileURL.path
                        guard seen.insert(key).inserted else { continue }
                        let local = isNx ? nxNativeTitleRoot(titleID) : titleRoot(titleID)
                        let conflictDate = modificationDate(of: tagURL)
                        let localDate = isRegularDirectory(local) ? modificationDate(of: local) : nil
                        results.append(SaveConflict(
                            id: key,
                            titleID: titleID,
                            providerName: p.displayName,
                            conflictURL: tagURL.standardizedFileURL,
                            localSaveURL: local.standardizedFileURL,
                            conflictDate: conflictDate,
                            localDate: localDate,
                            label: label,
                            isNxNative: isNx
                        ))
                    }
                }
            }
        }
        return results.sorted { $0.id < $1.id }
    }

    /// Resolve one conflict under the sync lock. `keepLocal == true` drops the cloud copy;
    /// `keepLocal == false` restores the conflict snapshot into the local save tree via staging+swap.
    static func resolveConflict(_ conflict: SaveConflict, keepLocal: Bool) throws {
        try withSyncLock(blocking: true) {
            guard !running else { throw CloudError.running }
            try assertSafeConflictURL(conflict.conflictURL)
            guard CloudGate.title(conflict.titleID) else { throw CloudError.invalid }
            let expectedLocal = conflict.isNxNative ? nxNativeTitleRoot(conflict.titleID) : titleRoot(conflict.titleID)
            guard conflict.localSaveURL.standardizedFileURL.path == expectedLocal.standardizedFileURL.path else {
                throw CloudError.invalid
            }
            if keepLocal {
                try removeConflictDirectory(conflict.conflictURL)
            } else if conflict.isNxNative {
                let parentURL = conflict.conflictURL.deletingLastPathComponent()
                let parentFD = open(parentURL.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                guard parentFD >= 0 else { throw CloudError.unavailable }
                defer { close(parentFD) }
                let verified = try verifyCloudDirWithIdentity(
                    parentFD: parentFD,
                    name: conflict.conflictURL.lastPathComponent,
                    dirURL: conflict.conflictURL,
                    nxNative: true
                )
                guard !verified.files.isEmpty else { throw CloudError.invalid }
                let local = try snapshotNxNative(nxNativeTitleRoot(conflict.titleID))
                if !local.1.isEmpty { try backupNxNative(conflict.titleID, local, tag: "-pre-resolve") }
                try localSetNxNative(conflict.titleID, (verified.manifest, verified.files), expectedLocal: local.0)
                try removeConflictDirectory(conflict.conflictURL)
            } else {
                let set = try snapshot(conflict.conflictURL)
                guard !set.1.isEmpty else { throw CloudError.invalid }
                let local = try snapshot(titleRoot(conflict.titleID))
                if !local.1.isEmpty { try backup(conflict.titleID, local, tag: "-pre-resolve") }
                try localSet(conflict.titleID, set)
                try removeConflictDirectory(conflict.conflictURL)
            }
            var latest = status()
            latest.conflicts = listConflicts().count
            saveStatus(latest)
        }
    }

    private static func isRegularDirectory(_ url: URL) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return false }
        return true
    }

    private static func modificationDate(of url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    private static func knownCloudRoots() -> [URL] {
        let s = status()
        var roots: [URL] = []
        var seen = Set<String>()
        for p in CloudProvider.allCases {
            var probe = s
            probe.provider = p
            let r = resolveAvailability(for: probe).root.standardizedFileURL
            if seen.insert(r.path.lowercased()).inserted { roots.append(r) }
        }
        if let cloud = envCloudDir {
            let r = URL(fileURLWithPath: cloud).standardizedFileURL
            if seen.insert(r.path.lowercased()).inserted { roots.append(r) }
        }
        return roots
    }

    private static func assertSafeConflictURL(_ url: URL) throws {
        try CloudGate.noLinks(url)
        guard isRegularDirectory(url) else { throw CloudError.invalid }
        let path = url.standardizedFileURL.path
        let parts = url.standardizedFileURL.pathComponents
        // .../conflicts/<titleID>/<label> or .../nxnative-conflicts/<titleID>/<label>
        let folder: String
        let confIdx: Int
        if let idx = parts.lastIndex(of: "nxnative-conflicts") {
            folder = "nxnative-conflicts"; confIdx = idx
        } else if let idx = parts.lastIndex(of: "conflicts") {
            folder = "conflicts"; confIdx = idx
        } else {
            throw CloudError.invalid
        }
        guard confIdx + 2 < parts.count,
              CloudGate.title(parts[confIdx + 1]),
              parts[confIdx + 2].range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil,
              confIdx + 2 == parts.count - 1 else { throw CloudError.invalid }
        let underKnown = knownCloudRoots().contains { root in
            let prefix = root.appendingPathComponent(folder, isDirectory: true).standardizedFileURL.path
            return path == prefix || path.hasPrefix(prefix + "/")
        }
        guard underKnown else { throw CloudError.invalid }
    }

    private static func removeConflictDirectory(_ url: URL) throws {
        try assertSafeConflictURL(url)
        let parent = url.deletingLastPathComponent()
        let name = url.lastPathComponent
        let parentFD = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard parentFD >= 0 else { throw CloudError.unavailable }
        defer { close(parentFD) }
        var st = stat()
        guard fstatat(parentFD, name, &st, AT_SYMLINK_NOFOLLOW) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { throw CloudError.invalid }
        try CloudGate.removeTreeRelative(parentFD: parentFD, name: name)
    }

    static var statusURL: URL { Paths.support.appendingPathComponent("cloud-settings.json") }
    static func status() -> CloudStatus { (try? JSONDecoder().decode(CloudStatus.self, from: Data(contentsOf: statusURL))) ?? CloudStatus() }
    static func saveStatus(_ s: CloudStatus) { try? SecureStore.atomic(JSONEncoder().encode(s), to: statusURL) }

    /// Serialize settings changes and syncs via the same advisory file lock.
    static func withSyncLock<T>(blocking: Bool, _ body: () throws -> T) throws -> T {
        let fd = try acquireSyncLock(blocking: blocking)
        defer { close(fd) }
        return try body()
    }

    // AppKit launch completes asynchronously. The caller owns the lock until it closes this fd.
    static func acquireSyncLock(blocking: Bool) throws -> Int32 {
        try CloudGate.noLinks(Paths.support)
        let lockPath = Paths.support.appendingPathComponent("cloud-sync.lock").path
        let fd = open(lockPath, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CloudError.busy }
        guard flock(fd, blocking ? LOCK_EX : (LOCK_EX | LOCK_NB)) == 0 else {
            close(fd)
            throw CloudError.busy
        }
        return fd
    }

    /// Deterministic unique list of enabled providers. Legacy (`enabledProviders == nil`) → `[provider]` iff `enabled`.
    static func effectiveEnabledProviders(_ s: CloudStatus) -> [CloudProvider] {
        if let list = s.enabledProviders {
            return [.icloud, .googleDrive].filter { list.contains($0) }
        }
        return s.enabled ? [s.provider] : []
    }

    static func isProviderEnabled(_ p: CloudProvider, in s: CloudStatus) -> Bool {
        effectiveEnabledProviders(s).contains(p)
    }

    /// Independent per-provider toggle. Enabling Google Drive does not clear iCloud and vice versa.
    @discardableResult
    static func setProviderEnabled(_ p: CloudProvider, _ on: Bool) -> CloudStatus {
        (try? withSyncLock(blocking: true) {
            var s = status()
            var set = Set(effectiveEnabledProviders(s))
            if on {
                var probe = s
                probe.provider = p
                if p == .googleDrive && probe.googleDriveAccount == nil,
                   let acc = selectedGoogleAccount(probe) ?? googleDriveAccounts().first {
                    probe.googleDriveAccount = acc.folderName
                    s.googleDriveAccount = acc.folderName
                }
                let resolved = resolveAvailability(for: probe)
                if resolved.available {
                    set.insert(p)
                    s.provider = p
                    if envCloudDir == nil {
                        s.pinnedRoot = resolved.root.standardizedFileURL.path
                    }
                    if s.lastSync == nil {
                        s.result = L.t("Enabled; review preview and click Sync now.", "Включено; проверьте предпросмотр и нажмите «Синхронизировать сейчас».")
                    }
                } else {
                    s.result = CloudError.unavailable.localizedDescription
                }
            } else {
                set.remove(p)
                if s.provider == p, let next = [.icloud, .googleDrive].first(where: { set.contains($0) }) {
                    s.provider = next
                }
            }
            s.enabledProviders = [.icloud, .googleDrive].filter { set.contains($0) }
            s.enabled = !set.isEmpty
            if !s.enabled {
                s.pinnedRoot = nil
            } else if envCloudDir == nil {
                let resolved = resolveAvailability(for: s)
                if resolved.available { s.pinnedRoot = resolved.root.standardizedFileURL.path }
            }
            s.settingsVersion += 1
            saveStatus(s)
            return s
        }) ?? status()
    }

    static func enable(_ on: Bool) {
        _ = try? withSyncLock(blocking: true) {
            var s = status()
            if on && s.provider == .googleDrive && s.googleDriveAccount == nil, let only = selectedGoogleAccount(s) {
                s.googleDriveAccount = only.folderName
            }
            let resolved = resolveAvailability(for: s)
            s.enabled = on && resolved.available
            if s.enabled {
                s.enabledProviders = [s.provider]
                s.pinnedRoot = envCloudDir == nil ? resolved.root.standardizedFileURL.path : nil
                if s.lastSync == nil {
                    s.result = L.t("Enabled; review preview and click Sync now.", "Включено; проверьте предпросмотр и нажмите «Синхронизировать сейчас».")
                }
            } else if on && !resolved.available {
                s.enabledProviders = []
                s.pinnedRoot = nil
                s.result = CloudError.unavailable.localizedDescription
            } else {
                // Legacy disable: clear multi-provider list so Stage4Tests / CLI stay compatible.
                s.enabledProviders = []
                s.pinnedRoot = nil
            }
            s.settingsVersion += 1
            saveStatus(s)
        }
    }
    /// Switching provider, Google account, or resolved root always disables sync until the user explicitly re-enables it.
    static func setProvider(_ provider: CloudProvider, googleAccount: String? = nil) {
        _ = try? withSyncLock(blocking: true) {
            var s = status()
            let prevRoot = resolveRoot(for: s).standardizedFileURL.path
            let nextAccount: String?
            if provider == .googleDrive {
                if let googleAccount {
                    nextAccount = googleAccount
                } else if let current = s.googleDriveAccount, googleDriveAccounts().contains(where: { $0.folderName == current || $0.displayLabel == current }) {
                    nextAccount = current
                } else {
                    nextAccount = googleDriveAccounts().first?.folderName
                }
            } else {
                nextAccount = s.googleDriveAccount
            }
            var candidate = s
            candidate.provider = provider
            candidate.googleDriveAccount = nextAccount
            let nextRoot = resolveRoot(for: candidate).standardizedFileURL.path
            let changed = s.provider != provider || (provider == .googleDrive && s.googleDriveAccount != nextAccount) || prevRoot != nextRoot
            s.provider = provider
            s.googleDriveAccount = nextAccount
            if changed {
                s.enabled = false
                s.enabledProviders = []
                s.pinnedRoot = nil
                s.lastSync = nil
                s.conflicts = 0
                s.result = L.t("Provider changed; enable sync to confirm.", "Облако изменено; включите синхронизацию для подтверждения.")
            }
            s.settingsVersion += 1
            saveStatus(s)
        }
    }

    /// Scope key isolating per-title base manifests to the active (provider, root) pair.
    static func scopeKey(_ r: URL = root, _ s: CloudStatus = status()) -> String {
        let tag = s.provider.rawValue + ":" + r.standardizedFileURL.path
        return String(hash(Data(tag.utf8)).prefix(16))
    }

    static var running: Bool {
        // Injection requires explicit sandbox AND fake-cloud overrides; production process checks cannot be disabled.
        let env = ProcessInfo.processInfo.environment
        if Paths.envSupport != nil && envCloudDir != nil && (env["NATIVETACTICS_TEST_RUNNING_GAME"] == "1" || env["SWITCHTOMAC_TEST_RUNNING_GAME"] == "1") { return true }
        return NSWorkspace.shared.runningApplications.contains { app in
            guard let id = app.bundleIdentifier else { return false }
            guard !app.isTerminated, id != Bundle.main.bundleIdentifier else { return false }
            if id.hasPrefix("local.switchtomac.") || id.hasPrefix("local.nativetactics.") { return true }
            // nxnative game apps only — ignore helpers like org.nxnative.helper (and non-bundle dmhost dirs).
            guard id.hasPrefix("org.nxnative."), let bundleURL = app.bundleURL else { return false }
            return NxNativeVerify.isNxNativeApp(bundleURL.path)
        }
    }
    static var device: String {
        let name = Host.current().localizedName ?? "Mac"
        let safe = name.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) && $0.isASCII ? String($0) : "-" }.joined()
        return String(safe.prefix(48))
    }
    static func now() -> String { ISO8601DateFormatter().string(from: Date()) }
    static func json(_ value: Any) throws -> Data { try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]) }
    static func hash(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }
    static func titleRoot(_ id: String) -> URL { Paths.support.appendingPathComponent("games/\(id)") }
    /// nxnative keeps saves under `~/Library/Application Support/nxnative/<TITLE_ID>/save`.
    /// CloudSync must not rewrite or delete that tree; skip title save sync when the library marks the game as nxnative.
    /// Title IDs whose cloud legacy portable row was skipped due to a path conflict with a local nxnative `.app`
    /// (R49/R51: still sync existing legacy saves; persisted via `LibraryIndex.preservedLegacySyncTitles`).
    static func rememberLegacySyncTitle(_ id: String) {
        LibraryIndex.rememberPreservedLegacySyncTitle(id)
    }

    static func shouldSyncLegacySaves(_ id: String) -> Bool {
        let upper = id.uppercased()
        if LibraryIndex.preservedLegacyTitles().contains(upper) { return true }
        guard let entries = try? LibraryIndex.load() else { return true }
        // Include hidden legacy entries so a visible nxnative neighbour does not drop legacy save sync.
        let matches = entries.filter { $0.titleID?.uppercased() == upper }
        guard !matches.isEmpty else { return true }
        return matches.contains { GameDataPaths.engine(of: $0) != .nxnative }
    }

    /// Normalize engine for merge/conflict (`nil` / legacy names → macnativegames).
    static func normalizedEngine(_ raw: String?) -> String {
        guard let raw else { return "macnativegames" }
        if raw == "nxnative" { return "nxnative" }
        return "macnativegames"
    }

    /// Open a verified SyncContext for one already-resolved root URL, opening/creating the leaf
    /// directory relative to its verified parent FD (`O_NOFOLLOW`) rather than string-path `privateDir`.
    private static func withOpenContext<T>(status s: CloudStatus, resolvedRoot: URL? = nil, createRoot: Bool, _ body: (SyncContext) throws -> T) throws -> T {
        let r = (resolvedRoot ?? resolveRoot(for: s)).standardizedFileURL
        let parent = r.deletingLastPathComponent()
        let leaf = r.lastPathComponent
        guard !leaf.isEmpty, leaf != ".", leaf != "..", !leaf.contains("/") else { throw CloudError.invalid }
        try CloudGate.noLinks(parent)
        let parentFD = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard parentFD >= 0 else { throw CloudError.unavailable }
        defer { close(parentFD) }

        var rootFD = openat(parentFD, leaf, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        if rootFD < 0 && createRoot && errno == ENOENT {
            if mkdirat(parentFD, leaf, 0o700) != 0 && errno != EEXIST {
                throw (errno == EACCES || errno == EROFS ? CloudError.unavailable : CloudError.invalid)
            }
            rootFD = openat(parentFD, leaf, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            if rootFD >= 0 { _ = fchmod(rootFD, 0o700) }
        }
        guard rootFD >= 0 else {
            throw (errno == ELOOP || errno == ENOTDIR ? CloudError.invalid : CloudError.unavailable)
        }
        defer { close(rootFD) }
        let rootID = try RootIdentity.ofFD(rootFD)
        try CloudGate.verifyRootFD(rootFD, url: r, expected: rootID)
        let canonicalICloud = s.provider == .icloud && envCloudDir == nil && r.path == defaultICloudRoot.path
        let ctx = SyncContext(status: s, provider: s.provider, root: r, rootFD: rootFD, rootID: rootID, scopeKey: scopeKey(r, s), isCanonicalDefaultICloud: canonicalICloud)
        return try body(ctx)
    }

    static func placeholders(_ dir: URL) throws {
        try CloudGate.noLinks(dir)
        let dirFD = open(dir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        if dirFD < 0 {
            if errno == ENOENT { return }
            throw (errno == ELOOP || errno == ENOTDIR ? CloudError.invalid : CloudError.unavailable)
        }
        defer { close(dirFD) }
        try placeholdersFD(dirFD: dirFD, dirURL: dir.standardizedFileURL)
    }

    private static func placeholdersFD(dirFD: Int32, dirURL: URL, isRoot: Bool = false) throws {
        for entry in try CloudGate.listDirFD(dirFD) {
            if isRoot && entry.type == S_IFDIR && CloudGate.ignoredTopLevelDirs.contains(entry.name) { continue }
            let childURL = dirURL.appendingPathComponent(entry.name)
            try CloudGate.checkDownloaded(childURL)
            if entry.type == S_IFDIR {
                let subFD = openat(dirFD, entry.name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                guard subFD >= 0 else { throw CloudError.invalid }
                defer { close(subFD) }
                try placeholdersFD(dirFD: subFD, dirURL: childURL, isRoot: false)
            } else if entry.type == S_IFREG {
                if entry.st.st_size > 0 && entry.st.st_blocks == 0 && (entry.st.st_flags & UInt32(SF_DATALESS)) != 0 {
                    CloudGate.materializeIfDataless(dirFD: dirFD, name: entry.name, url: childURL)
                    var reSt = stat()
                    if fstatat(dirFD, entry.name, &reSt, AT_SYMLINK_NOFOLLOW) != 0 ||
                       (reSt.st_size > 0 && reSt.st_blocks == 0 && (reSt.st_flags & UInt32(SF_DATALESS)) != 0) {
                        throw CloudError.placeholder
                    }
                }
            }
        }
    }

    static func snapshotFD(dirFD: Int32, dirURL: URL, isLocal: Bool) throws -> (CloudManifest, [String: Data]) {
        var manifest = CloudManifest(device: device, timestamp: now()), files: [String: Data] = [:]
        var paths = SavePathIndex()
        func walk(fd: Int32, url: URL, relPrefix: String) throws {
            for entry in try CloudGate.listDirFD(fd) {
                let childURL = url.appendingPathComponent(entry.name)
                try CloudGate.checkDownloaded(childURL)
                if entry.type == S_IFDIR {
                    // Work transactions, caches, temporary files and logs never enter the save set.
                    if isLocal && (entry.name.hasSuffix(".work") || ["cache", "logs", "shader-cache"].contains(entry.name)) { continue }
                    let subFD = openat(fd, entry.name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                    guard subFD >= 0 else { throw CloudError.invalid }
                    defer { close(subFD) }
                    let nextPrefix = relPrefix.isEmpty ? entry.name : (relPrefix + "/" + entry.name)
                    try walk(fd: subFD, url: childURL, relPrefix: nextPrefix)
                } else if entry.type == S_IFREG {
                    if entry.name == ".DS_Store" {
                        _ = try CloudGate.isBenignDSStoreFD(dirFD: fd, name: entry.name)
                        continue
                    }
                    let relative = relPrefix.isEmpty ? entry.name : (relPrefix + "/" + entry.name)
                    if !isLocal && relative == "manifest.json" { continue }
                    guard CloudGate.saveName(relative) else {
                        if !isLocal { throw CloudError.invalid }
                        continue
                    }
                    let fileFD = openat(fd, entry.name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
                    guard fileFD >= 0 else { throw (errno == EAGAIN || errno == ETIMEDOUT ? CloudError.placeholder : CloudError.invalid) }
                    defer { close(fileFD) }
                    var st = stat()
                    let data = try CloudGate.readFD(fileFD, statOut: &st)
                    guard CloudGate.payload(data, relative: "saves/0000000000000000/" + relative) else { throw CloudError.invalid }
                    try paths.insert(relative)
                    files[relative] = data
                    let mtime = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1_000_000_000.0
                    manifest.files[relative] = CloudFile(size: data.count, mtime: mtime, sha256: hash(data))
                }
            }
        }
        try walk(fd: dirFD, url: dirURL, relPrefix: "")
        return (manifest, files)
    }

    static func snapshot(_ dir: URL) throws -> (CloudManifest, [String: Data]) {
        try CloudGate.noLinks(dir)
        let dirFD = open(dir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        if dirFD < 0 {
            if errno == ENOENT { return (CloudManifest(device: device, timestamp: now()), [:]) }
            throw (errno == ELOOP || errno == ENOTDIR ? CloudError.invalid : CloudError.unavailable)
        }
        defer { close(dirFD) }
        return try snapshotFD(dirFD: dirFD, dirURL: dir.standardizedFileURL, isLocal: true)
    }

    static func verify(_ manifest: CloudManifest, _ files: [String: Data]) throws {
        guard manifest.schema == 1, manifest.files.count == files.count else { throw CloudError.invalid }
        try SavePathIndex.validate(files)
        for (name, f) in manifest.files {
            guard CloudGate.saveName(name), let d = files[name], d.count == f.size, hash(d) == f.sha256, f.mtime.isFinite else { throw CloudError.invalid }
        }
    }

    /// Verify that a cloud save/prev/stage directory under `parentFD` contains a valid `manifest.json`
    /// and matching save payloads, returning the verified `RootIdentity` of the exact `dirFD` checked.
    /// An empty directory without `manifest.json` fails closed.
    static func verifyCloudDirWithIdentity(parentFD: Int32, name: String, dirURL: URL, expected: CloudManifest? = nil, nxNative: Bool = false) throws -> (manifest: CloudManifest, files: [String: Data], identity: RootIdentity) {
        let dirFD = openat(parentFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard dirFD >= 0 else { throw (errno == ENOENT ? CloudError.unavailable : CloudError.invalid) }
        defer { close(dirFD) }
        let identity = try RootIdentity.ofFD(dirFD)
        let actual = nxNative
            ? try snapshotNxNativeFD(dirFD: dirFD, dirURL: dirURL, isLocal: false)
            : try snapshotFD(dirFD: dirFD, dirURL: dirURL, isLocal: false)
        guard let manifestData = try CloudGate.readOptionalParts(rootFD: dirFD, parts: ["manifest.json"], urlBase: dirURL) else {
            throw CloudError.invalid
        }
        let manifest = try JSONDecoder().decode(CloudManifest.self, from: manifestData)
        if nxNative {
            try verifyNxNative(manifest, actual.1)
        } else {
            try verify(manifest, actual.1)
        }
        if let expected, !manifest.same(expected) { throw CloudError.invalid }
        return (manifest, actual.1, identity)
    }

    static func verifyCloudDir(parentFD: Int32, name: String, dirURL: URL, expected: CloudManifest? = nil, nxNative: Bool = false) throws -> (CloudManifest, [String: Data]) {
        let v = try verifyCloudDirWithIdentity(parentFD: parentFD, name: name, dirURL: dirURL, expected: expected, nxNative: nxNative)
        return (v.manifest, v.files)
    }

    static func cloudSnapshot(_ id: String, ctx: SyncContext) throws -> (CloudManifest, [String: Data]) {
        try ctx.verifyRoot()
        guard let dirFD = try CloudGate.openOptionalDirRelative(rootFD: ctx.rootFD, components: ["saves", id]) else {
            return (CloudManifest(device: device, timestamp: now()), [:])
        }
        defer { close(dirFD) }
        let dirURL = ctx.root.appendingPathComponent("saves/\(id)")
        let actual = try snapshotFD(dirFD: dirFD, dirURL: dirURL, isLocal: false)
        // If saves/<id> directory exists, a valid manifest.json is mandatory (never accept an empty/partial dir).
        guard let manifestData = try CloudGate.readOptionalParts(rootFD: dirFD, parts: ["manifest.json"], urlBase: dirURL) else {
            throw CloudError.invalid
        }
        let manifest = try JSONDecoder().decode(CloudManifest.self, from: manifestData)
        try verify(manifest, actual.1)
        return (manifest, actual.1)
    }

    static func cloudSnapshot(_ id: String) throws -> (CloudManifest, [String: Data]) {
        let s = status()
        return try withOpenContext(status: s, createRoot: false) { ctx in
            try cloudSnapshot(id, ctx: ctx)
        }
    }

    static func union(_ winner: (CloudManifest, [String: Data]), _ other: (CloudManifest, [String: Data])) -> (CloudManifest, [String: Data]) {
        var m = winner.0, f = winner.1
        for (name, d) in other.1 where f[name] == nil { f[name] = d; m.files[name] = other.0.files[name] }
        m.device = device; m.timestamp = now(); return (m, f)
    }

    /// Atomic local `profile` directory exchange inside `Application Support/games/<id>/`.
    /// Separate from cloud swap policy: local profile swaps always back up first and never touch cloud storage.
    @discardableResult
    static func swapLocalProfile(parentFD: Int32, stageName: String, dstName: String, retainDisplaced: Bool = false) throws -> Bool {
        var dstSt = stat()
        let dstExists = fstatat(parentFD, dstName, &dstSt, AT_SYMLINK_NOFOLLOW) == 0
        if !dstExists && errno != ENOENT { throw CloudError.invalid }
        if dstExists {
            guard dstSt.st_mode & S_IFMT == S_IFDIR else { throw CloudError.invalid }
            guard renameatx_np(parentFD, stageName, parentFD, dstName, UInt32(RENAME_SWAP)) == 0 else { throw CloudError.invalid }
            if !retainDisplaced { try? CloudGate.removeTreeRelative(parentFD: parentFD, name: stageName) }
            return true
        } else {
            guard renameatx_np(parentFD, stageName, parentFD, dstName, UInt32(RENAME_EXCL)) == 0 else { throw CloudError.changed }
            return false
        }
    }

    private enum ExclusiveRenameResult {
        case ok
        case exists
        case unavailable
    }

    /// Strict atomic non-clobbering rename (`RENAME_EXCL` ONLY — never falls back to plain `renameat` after `ENOENT`).
    /// When `RENAME_EXCL` is unsupported or destination already exists, fails closed so source is preserved intact.
    private static func renameExclusive(srcParentFD: Int32, srcName: String, dstParentFD: Int32, dstName: String) -> ExclusiveRenameResult {
        let env = ProcessInfo.processInfo.environment
        if Paths.envSupport != nil && envCloudDir != nil && env["NATIVETACTICS_TEST_NO_RENAME_EXCL"] == "1" {
            return .unavailable
        }
        if renameatx_np(srcParentFD, srcName, dstParentFD, dstName, UInt32(RENAME_EXCL)) == 0 {
            return .ok
        }
        return errno == EEXIST ? .exists : .unavailable
    }

    /// Create-only atomic publication for cloud conflict snapshots (`conflicts/<id>/<unique-tag>`).
    /// Never overwrites or deletes an existing conflict directory; fails closed preserving the staged
    /// directory (`swapped = true` prevents defer cleanup) if `RENAME_EXCL` is unavailable or collides.
    static func publishNewConflictDir(parentFD: Int32, stageName: String, dstName: String, swapped: inout Bool) throws {
        switch renameExclusive(srcParentFD: parentFD, srcName: stageName, dstParentFD: parentFD, dstName: dstName) {
        case .ok:
            swapped = true
        case .exists, .unavailable:
            // Keep the validated `.stm-stage-*` intact on disk for recovery rather than deleting it in defer.
            swapped = true
            throw CloudError.changed
        }
    }

    /// FD-relative atomic exchange for `saves/<id>` with rollback-safe two-step fallback.
    /// `expectedRemote` is MANDATORY (non-optional): a displaced cloud save set is NEVER deleted unless
    /// `verifyCloudDirWithIdentity` succeeds AND matches `expectedRemote`, and deletion is bound to that
    /// exact verified `RootIdentity`. All conflict moves, restores, and first-publishes require atomic `RENAME_EXCL`.
    /// Post-swap verify failure rollback uses atomic `RENAME_SWAP` (never calling `unlinkat` on `saves/<id>`);
    /// if atomic swap rollback is unavailable, both `saves/<id>` and `.stm-prev-*` are preserved intact.
    @discardableResult
    static func swapCloudSet(parentFD: Int32, parentURL: URL, stageName: String, dstName: String, stageIdentity: RootIdentity, expectedManifest: CloudManifest, expectedRemote: CloudManifest, titleID: String, ctx: SyncContext, swapped: inout Bool, nxNative: Bool = false) throws -> (CloudManifest, [String: Data])? {
        let env = ProcessInfo.processInfo.environment
        let isTestSandbox = Paths.envSupport != nil && envCloudDir != nil
        let forceFallback = isTestSandbox && (env["NATIVETACTICS_TEST_FORCE_RENAME_FALLBACK"] == "1" || env["SWITCHTOMAC_TEST_FORCE_RENAME_FALLBACK"] == "1")
        let failSecondRename = isTestSandbox && (env["NATIVETACTICS_TEST_FAIL_SECOND_RENAME"] == "1" || env["SWITCHTOMAC_TEST_FAIL_SECOND_RENAME"] == "1")
        let failPostSwapVerify = isTestSandbox && (env["NATIVETACTICS_TEST_FAIL_POST_SWAP_VERIFY"] == "1" || env["SWITCHTOMAC_TEST_FAIL_POST_SWAP_VERIFY"] == "1")
        let failDisplacedVerify = isTestSandbox && (env["NATIVETACTICS_TEST_FAIL_DISPLACED_VERIFY"] == "1")
        let simulateConcurrentRollbackSwap = isTestSandbox && (env["NATIVETACTICS_TEST_SIMULATE_CONCURRENT_ROLLBACK_SWAP"] == "1")

        /// Park a displaced directory safely as `.stm-prev-<titleID>-<UUID>` using strict `RENAME_EXCL`.
        /// If renaming fails, keeps the original name intact (never deletes!) and throws `.changed`.
        func parkDisplacedSafely(_ displacedName: String) throws {
            if displacedName.hasPrefix(".stm-prev-") { return }
            let parked = ".stm-prev-\(titleID)-\(UUID().uuidString)"
            guard renameExclusive(srcParentFD: parentFD, srcName: displacedName, dstParentFD: parentFD, dstName: parked) == .ok else {
                print("[stm-cloud] failed to park displaced set \(displacedName); retained in place")
                throw CloudError.changed
            }
        }

        /// Restore `prevName` into `dstName` strictly via atomic `RENAME_EXCL` (no clobbering fallback).
        func restorePrevWithoutClobber(_ prevName: String) -> Bool {
            renameExclusive(srcParentFD: parentFD, srcName: prevName, dstParentFD: parentFD, dstName: dstName) == .ok
        }

        /// Move a directory into `conflicts/<id>/displaced-...` (or `nxnative-conflicts/`) via `RENAME_EXCL`.
        func moveToDisplacedConflict(_ srcName: String) throws {
            let confFD: Int32
            do {
                let parts = nxNative ? ["nxnative-conflicts", titleID] : ["conflicts", titleID]
                confFD = try CloudGate.openDirRelative(rootFD: ctx.rootFD, components: parts, create: true)
            } catch {
                try parkDisplacedSafely(srcName)
                throw CloudError.changed
            }
            defer { close(confFD) }
            let tag = "displaced-\(Int(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString)"
            guard renameExclusive(srcParentFD: parentFD, srcName: srcName, dstParentFD: confFD, dstName: tag) == .ok else {
                try parkDisplacedSafely(srcName)
                throw CloudError.changed
            }
        }

        /// Inspect a displaced directory (under `parentFD/displacedName`) against `expectedRemote`.
        /// Deletes `displacedName` ONLY when `verifyCloudDirWithIdentity` succeeds, matches `expectedRemote`,
        /// AND `removeTreeMatchingIdentity` confirms the exact verified `RootIdentity`.
        func preserveOrDiscardDisplaced(_ displacedName: String) throws -> (CloudManifest, [String: Data])? {
            let displacedURL = parentURL.appendingPathComponent(displacedName)
            let verified: (manifest: CloudManifest, files: [String: Data], identity: RootIdentity)
            do {
                if failDisplacedVerify { throw CloudError.placeholder }
                verified = try verifyCloudDirWithIdentity(parentFD: parentFD, name: displacedName, dirURL: displacedURL, nxNative: nxNative)
            } catch {
                try parkDisplacedSafely(displacedName)
                throw (error as? CloudError ?? CloudError.changed)
            }
            if !verified.manifest.same(expectedRemote) {
                try moveToDisplacedConflict(displacedName)
                if nxNative {
                    try backupNxNative(titleID, (verified.manifest, verified.files), tag: "-conflict")
                } else {
                    try backup(titleID, (verified.manifest, verified.files), tag: "-conflict")
                }
                return (verified.manifest, verified.files)
            }
            // Confirmed identical to `expectedRemote`: delete ONLY the exact verified identity!
            let removed = (try? CloudGate.removeTreeMatchingIdentity(parentFD: parentFD, name: displacedName, expectedIdentity: verified.identity)) ?? false
            guard removed else {
                print("[stm-cloud] displaced set identity changed before cleanup; preserved in place")
                throw CloudError.changed
            }
            return nil
        }

        var dstSt = stat()
        let dstExists = fstatat(parentFD, dstName, &dstSt, AT_SYMLINK_NOFOLLOW) == 0
        if !dstExists && errno != ENOENT { throw CloudError.invalid }

        if dstExists {
            if !forceFallback && renameatx_np(parentFD, stageName, parentFD, dstName, UInt32(RENAME_SWAP)) == 0 {
                // Destination is now committed and `stageName` holds the displaced old set — never let caller's defer delete it!
                swapped = true
                return try preserveOrDiscardDisplaced(stageName)
            }
            let err = errno
            guard forceFallback || (err == ENOTSUP || err == EOPNOTSUPP || err == EINVAL || err == EXDEV) else {
                throw CloudError.invalid
            }
            let prevName = ".stm-prev-\(titleID)-\(UUID().uuidString)"
            guard renameExclusive(srcParentFD: parentFD, srcName: dstName, dstParentFD: parentFD, dstName: prevName) == .ok else {
                throw CloudError.changed
            }
            if failSecondRename || renameExclusive(srcParentFD: parentFD, srcName: stageName, dstParentFD: parentFD, dstName: dstName) != .ok {
                if !restorePrevWithoutClobber(prevName) {
                    print("[stm-cloud] rollback rename failed; .stm-prev preserved for recovery")
                    throw CloudError.changed
                }
                throw CloudError.invalid
            }
            swapped = true
            // Verify destination is intact and matches expected manifest BEFORE inspecting/removing previous set.
            do {
                if failPostSwapVerify { throw CloudError.invalid }
                _ = try verifyCloudDir(parentFD: parentFD, name: dstName, dirURL: parentURL.appendingPathComponent(dstName), expected: expectedManifest, nxNative: nxNative)
            } catch {
                // Test-only hook simulating another Mac replacing `dstName` before rollback runs.
                if simulateConcurrentRollbackSwap {
                    unsetenv("NATIVETACTICS_TEST_SIMULATE_CONCURRENT_ROLLBACK_SWAP")
                    let otherName = ".stm-other-\(UUID().uuidString)"
                    if mkdirat(parentFD, otherName, 0o700) == 0 {
                        let mData = (try? JSONEncoder().encode(CloudManifest(device: "Other-Mac", timestamp: now()))) ?? Data()
                        try? CloudGate.atomicWriteRelative(rootFD: parentFD, components: [otherName, "manifest.json"], data: mData)
                        if renameatx_np(parentFD, otherName, parentFD, dstName, UInt32(RENAME_SWAP)) == 0 {
                            try? CloudGate.removeTreeRelative(parentFD: parentFD, name: otherName)
                        }
                    }
                }
                // Atomic rollback via `RENAME_SWAP` (NEVER calling `unlinkat` on shared `dstName`!):
                // swaps `prevName` back into `dstName` and moves whatever was at `dstName` into private `prevName`.
                // If `RENAME_SWAP` is unavailable, leave both `dstName` and `prevName` intact for recovery.
                guard renameatx_np(parentFD, prevName, parentFD, dstName, UInt32(RENAME_SWAP)) == 0 else {
                    print("[stm-cloud] atomic swap rollback unavailable; .stm-prev preserved for recovery")
                    throw CloudError.changed
                }
                // Inspect what we just swapped out into `prevName`: delete ONLY if BOTH its inode matches
                // `stageIdentity` AND its actual files/manifest still match `expectedManifest` (catching
                // in-place edits by another Mac inside the same inode!). Otherwise preserve in `conflicts/<id>/displaced-*`.
                let matchesExpected: Bool
                if let verifiedOut = try? verifyCloudDirWithIdentity(parentFD: parentFD, name: prevName, dirURL: parentURL.appendingPathComponent(prevName), nxNative: nxNative) {
                    matchesExpected = (verifiedOut.identity == stageIdentity && verifiedOut.manifest.same(expectedManifest))
                } else {
                    matchesExpected = false
                }
                if matchesExpected {
                    let removedOurStage = (try? CloudGate.removeTreeMatchingIdentity(parentFD: parentFD, name: prevName, expectedIdentity: stageIdentity)) ?? false
                    guard removedOurStage else {
                        print("[stm-cloud] rolled-back stage identity changed before cleanup; preserved in place")
                        throw CloudError.changed
                    }
                    throw CloudError.invalid
                } else {
                    // Another Mac replaced `dstName` or modified files in-place before rollback! Preserve under conflicts/<id>/displaced-*.
                    try moveToDisplacedConflict(prevName)
                    throw CloudError.changed
                }
            }
            return try preserveOrDiscardDisplaced(prevName)
        } else {
            // First publish for this title: strict create-only `RENAME_EXCL` (no clobbering fallback).
            switch renameExclusive(srcParentFD: parentFD, srcName: stageName, dstParentFD: parentFD, dstName: dstName) {
            case .ok:
                swapped = true
                return nil
            case .exists:
                // Keep `.stm-stage-*` intact on disk rather than deleting it in defer; caller retries conflict resolution.
                swapped = true
                throw CloudInternalError.concurrentRemoteChange
            case .unavailable:
                // Keep `.stm-stage-*` intact on disk for recovery when `RENAME_EXCL` is unsupported.
                swapped = true
                throw CloudError.changed
            }
        }
    }

    static func inject() throws {
        if Paths.envSupport != nil && envCloudDir != nil {
            let env = ProcessInfo.processInfo.environment
            if env["NATIVETACTICS_TEST_EXIT_AFTER_STAGE"] == "1" || env["SWITCHTOMAC_TEST_EXIT_AFTER_STAGE"] == "1" { _exit(86) }
            if env["NATIVETACTICS_TEST_FAIL_AFTER_STAGE"] == "1" || env["SWITCHTOMAC_TEST_FAIL_AFTER_STAGE"] == "1" { throw CloudError.injected }
        }
    }

    /// Test-only hook (sandbox + fake cloud) to simulate another Mac modifying remote saves either
    /// before pre-swap check (`NATIVETACTICS_TEST_SIMULATE_CONCURRENT_EDIT`) or in the exact window
    /// between pre-swap check and `swapRelative` (`NATIVETACTICS_TEST_SIMULATE_MID_SWAP_EDIT`).
    private static func maybeSimulateRemoteEdit(_ id: String, envKey: String, ctx: SyncContext) {
        guard Paths.envSupport != nil && envCloudDir != nil else { return }
        let env = ProcessInfo.processInfo.environment
        guard let marker = env[envKey], !marker.isEmpty else { return }
        unsetenv(envKey)
        guard let current = try? cloudSnapshot(id, ctx: ctx),
              let firstKey = current.1.keys.sorted().first(where: { $0.hasSuffix("/ok.SAVE") }) ?? current.1.keys.sorted().first(where: { $0.hasSuffix(".SAVE") }) else { return }
        let edited = (try? json(["myElements": [["myNamespace": "Synthetic", "myData": ["value": marker]]]])) ?? Data()
        var newFiles = current.1
        newFiles[firstKey] = edited
        var newManifest = current.0
        let nowSec = Date().timeIntervalSince1970 + 60
        newManifest.files[firstKey] = CloudFile(size: edited.count, mtime: nowSec, sha256: hash(edited))
        newManifest.device = "Other-Mac"
        newManifest.timestamp = now()
        if let dirFD = try? CloudGate.openDirRelative(rootFD: ctx.rootFD, components: ["saves", id], create: false) {
            defer { close(dirFD) }
            try? CloudGate.atomicWriteRelative(rootFD: dirFD, components: firstKey.components(separatedBy: "/"), data: edited, mtime: Date(timeIntervalSince1970: nowSec))
            if let md = try? JSONEncoder().encode(newManifest) {
                try? CloudGate.atomicWriteRelative(rootFD: dirFD, components: ["manifest.json"], data: md)
            }
        }
    }

    @discardableResult
    static func cloudSet(_ id: String, _ set: (CloudManifest, [String: Data]), conflict: String? = nil, expectedRemote: CloudManifest? = nil, ctx: SyncContext) throws -> (CloudManifest, [String: Data])? {
        try ctx.verifyRoot()
        try verify(set.0, set.1)
        let parentComponents = conflict != nil ? ["conflicts", id] : ["saves"]
        let dstName = conflict ?? id
        let relative = (parentComponents + [dstName]).joined(separator: "/")

        let parentFD = try CloudGate.openDirRelative(rootFD: ctx.rootFD, components: parentComponents, create: true)
        defer { close(parentFD) }
        let parentURL = parentComponents.reduce(ctx.root) { $0.appendingPathComponent($1) }

        let stageName = ".stm-stage-\(id)-\(UUID().uuidString)"
        guard mkdirat(parentFD, stageName, 0o700) == 0 else { throw CloudError.invalid }
        let stageFD = openat(parentFD, stageName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard stageFD >= 0 else {
            _ = unlinkat(parentFD, stageName, AT_REMOVEDIR)
            throw CloudError.invalid
        }
        var committed = false
        defer {
            close(stageFD)
            if !committed { try? CloudGate.removeTreeRelative(parentFD: parentFD, name: stageName) }
        }
        _ = fchmod(stageFD, 0o700)
        print("[stm-cloud] staging save set files=\(set.1.count)")
        for (name, data) in set.1 {
            let mtime = set.0.files[name].map { Date(timeIntervalSince1970: $0.mtime) }
            try CloudGate.writeRelative(data, relative: relative + "/" + name, ctx: ctx, stageDirFD: stageFD, stageName: stageName, stageRelative: name, mtime: mtime)
        }
        try CloudGate.writeRelative(JSONEncoder().encode(set.0), relative: relative + "/manifest.json", ctx: ctx, stageDirFD: stageFD, stageName: stageName, stageRelative: "manifest.json")
        let stageURL = parentURL.appendingPathComponent(stageName)
        let staged = try snapshotFD(dirFD: stageFD, dirURL: stageURL, isLocal: false)
        print("[stm-cloud] staged files=\(staged.1.count)")
        try verify(set.0, staged.1)
        try inject()
        guard !running else { throw CloudError.running }
        try ctx.verifyRoot()

        if conflict != nil {
            try publishNewConflictDir(parentFD: parentFD, stageName: stageName, dstName: dstName, swapped: &committed)
            return nil
        }

        // Re-check remote destination right before swap to catch concurrent writes from another Mac.
        guard let expectedRemote else { throw CloudError.invalid }
        maybeSimulateRemoteEdit(id, envKey: "NATIVETACTICS_TEST_SIMULATE_CONCURRENT_EDIT", ctx: ctx)
        let liveRemote = try cloudSnapshot(id, ctx: ctx)
        if !liveRemote.0.same(expectedRemote) {
            throw CloudInternalError.concurrentRemoteChange
        }
        // Test-only hook simulating a second Mac writing in the window AFTER the check and BEFORE swap.
        maybeSimulateRemoteEdit(id, envKey: "NATIVETACTICS_TEST_SIMULATE_MID_SWAP_EDIT", ctx: ctx)

        let stageIdentity = try RootIdentity.ofFD(stageFD)
        return try swapCloudSet(
            parentFD: parentFD,
            parentURL: parentURL,
            stageName: stageName,
            dstName: dstName,
            stageIdentity: stageIdentity,
            expectedManifest: set.0,
            expectedRemote: expectedRemote,
            titleID: id,
            ctx: ctx,
            swapped: &committed
        )
    }

    static func backup(_ id: String, _ set: (CloudManifest, [String: Data]), tag: String = "") throws {
        guard !set.1.isEmpty else { return }
        let parent = Paths.support.appendingPathComponent("cloud-backups/\(id)")
        let dst = parent.appendingPathComponent("\(Int(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString)\(tag)")
        for (name, data) in set.1 { try SecureStore.atomic(data, to: dst.appendingPathComponent(name)) }
        try SecureStore.atomic(JSONEncoder().encode(set.0), to: dst.appendingPathComponent("manifest.json"))
        let dirs = ((try? fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)) ?? []).sorted { $0.lastPathComponent > $1.lastPathComponent }
        for d in dirs.filter({ !$0.lastPathComponent.hasSuffix("-conflict") }).dropFirst(5) { try? fm.removeItem(at: d) }
    }

    static func localSet(_ id: String, _ set: (CloudManifest, [String: Data])) throws {
        try verify(set.0, set.1)
        let base = titleRoot(id); try CloudGate.noLinks(base); try SecureStore.privateDir(base)
        let baseFD = open(base.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard baseFD >= 0 else { throw CloudError.unavailable }
        defer { close(baseFD) }
        let dst = base.appendingPathComponent("profile")
        let stageName = ".stm-stage-\(UUID().uuidString)"
        let stage = base.appendingPathComponent(stageName)
        defer { try? CloudGate.removeTreeRelative(parentFD: baseFD, name: stageName) }
        // Preserve excluded local cache/work files; they are never uploaded or hashed into the manifest.
        if fm.fileExists(atPath: dst.path) { try placeholders(dst); try fm.copyItem(at: dst, to: stage) } else { try SecureStore.privateDir(stage) }
        for (name, data) in set.1 {
            let u = stage.appendingPathComponent(String(name.dropFirst("profile/".count)))
            try CloudGate.noLinks(u); try SecureStore.atomic(data, to: u)
            if let f = set.0.files[name] { try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: f.mtime)], ofItemAtPath: u.path) }
        }
        for (name, data) in set.1 { guard try CloudGate.read(stage.appendingPathComponent(String(name.dropFirst(8)))) == data else { throw CloudError.invalid } }
        try inject(); guard !running else { throw CloudError.running }
        try swapLocalProfile(parentFD: baseFD, stageName: stageName, dstName: "profile")
    }

    static func syncTitle(_ id: String, direction: String, ctx: SyncContext) throws -> Int {
        var history = try CloudSaveHistory(title: id, nxNative: false, context: ctx)

        var conflicts = 0
        for attempt in 0..<2 {
            let local = try snapshot(titleRoot(id))
            let cloud = try cloudSnapshot(id, ctx: ctx)
            let changes = try history.changes(local: local.0, remote: cloud.0, direction: direction)
            let lc = changes.local, cc = changes.remote
            do {
                var displaced: (CloudManifest, [String: Data])?
                if lc && cc && !local.0.same(cloud.0) {
                    // Resolve divergence only during bidirectional sync.
                    if direction == "pull" || direction == "push" { return conflicts }
                    let localWins = local.0.newest >= cloud.0.newest
                    let loser = localWins ? cloud : local
                    let tag = "\(Int(Date().timeIntervalSince1970 * 1000))-\(device)-\(UUID().uuidString)"
                    try cloudSet(id, loser, conflict: tag, ctx: ctx); try backup(id, loser, tag: "-conflict")
                    let winner = union(localWins ? local : cloud, loser)
                    try backup(id, local); try localSet(id, winner)
                    displaced = try cloudSet(id, winner, expectedRemote: cloud.0, ctx: ctx)
                    conflicts += 1
                } else if lc && !local.0.same(cloud.0) {
                    if direction == "pull" { return conflicts }
                    let merged = union(local, cloud)
                    displaced = try cloudSet(id, merged, expectedRemote: cloud.0, ctx: ctx)
                    if direction != "push" && !merged.0.same(local.0) {
                        try backup(id, local)
                        try localSet(id, merged)
                    }
                } else if cc && !local.0.same(cloud.0) {
                    if direction == "push" { return conflicts }
                    let merged = union(cloud, local)
                    try backup(id, local)
                    if changes.restoring { try history.beginRestore() }
                    try localSet(id, merged)
                    if direction != "pull" && !merged.0.same(cloud.0) { displaced = try cloudSet(id, merged, expectedRemote: cloud.0, ctx: ctx) }
                }
                if let displaced {
                    // The displaced set is already preserved under conflicts/<id>/displaced-*.
                    conflicts += 1
                    if direction != "push" {
                        let current = try snapshot(titleRoot(id))
                        let reconciled = union(current, displaced)
                        if !reconciled.0.same(current.0) {
                            try backup(id, current)
                            try localSet(id, reconciled)
                            _ = try cloudSet(id, reconciled, expectedRemote: current.0, ctx: ctx)
                        }
                    }
                }
                break
            } catch CloudInternalError.concurrentRemoteChange {
                // Another Mac wrote to cloud saves/<id> during our staging; re-snapshot and resolve as a conflict.
                if attempt == 0 { continue }
                throw CloudError.changed
            }
        }
        let final = try snapshot(titleRoot(id)), remote = try cloudSnapshot(id, ctx: ctx)
        try history.confirm(local: final.0, remote: remote.0)
        return conflicts
    }

    static func portable(_ e: LibraryEntry) -> [String: Any] {
        let home = fm.homeDirectoryForCurrentUser.path, path = e.path
        // Normalize `.APP` → `.app` so the next import's suffix check accepts the row.
        var appFile = e.url.lastPathComponent
        if appFile.lowercased().hasSuffix(".app") {
            appFile = String(appFile.dropLast(4)) + ".app"
        }
        var portablePath = path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : "~/Library/Application Support/NativeTactics/Games/" + appFile
        if portablePath.lowercased().hasSuffix(".app"), !portablePath.hasSuffix(".app") {
            portablePath = String(portablePath.dropLast(4)) + ".app"
        }
        let eng = normalizedEngine(e.engine)
        var row: [String: Any] = ["path": portablePath, "appFileName": appFile, "title": e.title, "bundleID": e.bundleID, "hidden": e.hidden, "addedAt": ISO8601DateFormatter().string(from: e.addedAt), "engine": eng]
        if let id = e.titleID, CloudGate.title(id) { row["titleID"] = id }
        if let d = e.lastPlayed { row["lastPlayed"] = ISO8601DateFormatter().string(from: d) }; return row
    }

    /// Accept legacy local.* and nxnative org.nxnative.* bundle IDs for portable library rows.
    static func acceptedBundleID(_ b: String) -> Bool {
        if b.hasPrefix("org.nxnative.") { return b != "org.nxnative" && b != "org.nxnative." }
        if b.hasPrefix("local.switchtomac.") || b.hasPrefix("local.nativetactics.") {
            return b != "local.nativetactics" && b != "local.switchtomac"
        }
        return false
    }

    /// Confined to a single serial sync, including the final bridge to the first provider.
    /// No local row identity leaves this process as part of the portable library.
    final class LibraryPass {
        var observed: [LibraryEntry]?
        var conflicted = false
    }

    static func library(direction: String, ctx: SyncContext, pass: LibraryPass = LibraryPass()) throws {
        guard !pass.conflicted else { throw CloudError.changed }
        if pass.observed == nil { pass.observed = try LibraryIndex.load() }
        try ctx.verifyRoot()
        var remote = [[String: Any]]()
        if let data = try CloudGate.readOptionalRelative(rootFD: ctx.rootFD, relative: "library.json", urlBase: ctx.root) {
            guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { throw CloudError.invalid }
            remote = rows
        }
        var incoming: [LibraryEntry] = []
        var preserve = Set<String>()
        for row in remote {
            guard let b = row["bundleID"] as? String,
                  acceptedBundleID(b),
                  let name = row["appFileName"] as? String,
                  name == (name as NSString).lastPathComponent,
                  name.lowercased().hasSuffix(".app"),
                  let title = row["title"] as? String else { throw CloudError.invalid }
            let tid = row["titleID"] as? String; if let tid, !CloudGate.title(tid) { throw CloudError.invalid }
            let eng = normalizedEngine(row["engine"] as? String)
            let path = row["path"] as? String ?? "~/Library/Application Support/NativeTactics/Games/" + name
            let pathParts = path.components(separatedBy: "/")
            guard !pathParts.contains(".."), !pathParts.contains("."),
                  (path as NSString).lastPathComponent.lowercased() == name.lowercased() else { throw CloudError.invalid }
            // Production: portable ~/… paths. Self-test (`NATIVETACTICS_CLOUD_DIR`): also absolute paths
            // under the isolated support parent (tilde expansion ignores $HOME on macOS).
            let expanded: String
            if path.hasPrefix("~/") {
                expanded = (path as NSString).expandingTildeInPath
            } else if envCloudDir != nil, path.hasPrefix("/") {
                let testRoot = Paths.support.deletingLastPathComponent().path
                guard path.hasPrefix(testRoot + "/") else { throw CloudError.invalid }
                expanded = path
            } else {
                throw CloudError.invalid
            }
            // Other-engine .app at the same portable path: skip this row (do not block whole import / legacy saves).
            if fm.fileExists(atPath: expanded) {
                if let existing = LibraryIndex.detect(expanded) {
                    if normalizedEngine(existing.engine) != eng || existing.bundleID != b {
                        // Cloud legacy row blocked by local nxnative (or vice versa): keep legacy save sync for the title.
                        if eng != "nxnative", normalizedEngine(existing.engine) == "nxnative",
                           let tid = tid, CloudGate.title(tid) {
                            preserve.insert(tid)
                        }
                        continue
                    }
                } else if LibraryIndex.verifiedEntry(for: expanded, expectedBundleID: b) == nil {
                    continue
                }
            }
            let date = (row["lastPlayed"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
            incoming.append(LibraryEntry(path: expanded, title: title, bundleID: b, titleID: tid,
                engine: eng, lastPlayed: date, hidden: row["hidden"] as? Bool ?? false))
        }
        let local = try LibraryIndex.mergePulled(incoming, preserving: preserve, pass: pass)
        if direction != "pull" {
            try CloudGate.writeRelative(json(local.map(portable)), relative: "library.json", ctx: ctx)
            for e in local where !e.missing && !e.hidden {
                if let tid = e.titleID, CloudGate.title(tid) {
                    CloudAppStore.saveCloudIcon(forAppPath: e.path, titleID: tid, overwrite: false)
                }
            }
        }
    }

    static func achievement(_ id: String, direction: String, ctx: SyncContext) throws {
        try ctx.verifyRoot()
        let local = Achievements.stateURL(id)
        func readLocal(_ u: URL) throws -> [String: Any] {
            if !fm.fileExists(atPath: u.path) { return [:] }
            guard let j = try JSONSerialization.jsonObject(with: CloudGate.read(u)) as? [String: Any] else { throw CloudError.invalid }; return j
        }
        func readCloud() throws -> [String: Any] {
            guard let data = try CloudGate.readOptionalRelative(rootFD: ctx.rootFD, relative: "achievements/\(id).json", urlBase: ctx.root) else { return [:] }
            guard let j = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw CloudError.invalid }; return j
        }
        try SecureStore.privateDir(local.deletingLastPathComponent())
        let fd = open(local.deletingPathExtension().appendingPathExtension("lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        // Ensure the state parent exists before acquiring the runtime-compatible lock.
        guard fd >= 0 else { throw CloudError.invalid }
        defer { flock(fd, LOCK_UN); close(fd) }; guard flock(fd, LOCK_EX) == 0 else { throw CloudError.busy }
        let a = try readLocal(local), b = try readCloud()
        guard !a.isEmpty || !b.isEmpty else { return }
        var unlocked: [String: String] = [:], progress: [String: [String: Int]] = [:]
        for obj in [a,b] {
            for (key, date) in obj["unlocked"] as? [String: String] ?? [:] {
                guard key.range(of: "^[a-z0-9_]+$", options: .regularExpression) != nil, ISO8601DateFormatter().date(from: date) != nil else { throw CloudError.invalid }
                unlocked[key] = min(unlocked[key] ?? date, date)
            }
            for (key, value) in obj["progress"] as? [String: [String: Int]] ?? [:] {
                guard key.range(of: "^[a-z0-9_]+$", options: .regularExpression) != nil else { throw CloudError.invalid }
                let old = progress[key] ?? [:]; progress[key] = ["current": max(old["current"] ?? 0, value["current"] ?? 0), "target": max(old["target"] ?? 0, value["target"] ?? 0)]
            }
        }
        var out: [String: Any] = ["schema": 1, "titleId": id, "rulesVersion": max(a["rulesVersion"] as? Int ?? 1,b["rulesVersion"] as? Int ?? 1), "unlocked": unlocked, "progress": progress]
        // Fingerprints are local evaluator cache state; never reuse a foreign save fingerprint.
        if let fp = a["saveFingerprint"] { out["saveFingerprint"] = fp }
        if let date = a["lastEvaluated"] { out["lastEvaluated"] = date }
        try SecureStore.atomic(json(out), to: local)
        out.removeValue(forKey: "saveFingerprint"); out.removeValue(forKey: "lastEvaluated")
        if direction != "pull" {
            try CloudGate.writeRelative(json(out), relative: "achievements/\(id).json", ctx: ctx)
        }
    }

    private struct ValidatedPrev {
        let titleID: String
        let name: String
        let manifest: CloudManifest
        let identity: RootIdentity
        let nxNative: Bool
    }
    private struct ValidatedStage {
        let titleID: String
        let parentComponents: [String]
        let name: String
        let tmpChildren: [[String]]
        let nxNative: Bool
    }
    private struct ValidatedTmp {
        let parentComponents: [String]
        let name: String
    }

    /// Two-phase FD-relative recovery:
    /// Phase 1 validates ALL paths, types, UUIDs, manifests, hashes and readiness without modifying anything.
    /// Phase 2 performs deterministic recovery only if Phase 1 succeeded completely.
    static func recoverStages(ctx: SyncContext) throws {
        try ctx.verifyRoot()
        var tmps: [ValidatedTmp] = []
        var prevs: [ValidatedPrev] = []
        var stages: [ValidatedStage] = []

        func isAllowedTmpParent(_ parts: [String]) -> Bool {
            if parts.isEmpty { return true }
            if parts == ["achievements"] || parts == ["saves"] || parts == ["nxnative-saves"] { return true }
            if parts.count >= 2 && (parts[0] == "saves" || parts[0] == "nxnative-saves") && CloudGate.title(parts[1]) { return true }
            if parts.count >= 3 && (parts[0] == "conflicts" || parts[0] == "nxnative-conflicts") && CloudGate.title(parts[1]) { return true }
            return false
        }

        func validateStageTree(stageFD: Int32, stageURL: URL, titleID: String, nxNative: Bool) throws -> (tmpChildren: [[String]], hasValidManifest: Bool) {
            var stageTmps: [[String]] = []
            var stageFiles: [String: Data] = [:]
            var paths = SavePathIndex()
            var stageManifestData: Data?
            func walk(fd: Int32, url: URL, relParts: [String]) throws {
                for entry in try CloudGate.listDirFD(fd) {
                    let childURL = url.appendingPathComponent(entry.name)
                    try CloudGate.checkDownloaded(childURL)
                    let nextParts = relParts + [entry.name]
                    if entry.type == S_IFDIR {
                        // Never allow a directory named `manifest.json` or an unexpected subtree inside a stage.
                        guard !(relParts.isEmpty && entry.name == "manifest.json") else { throw CloudError.invalid }
                        let validDirPrefix: Bool
                        if nxNative {
                            validDirPrefix = nextParts.count <= 7 && nextParts[0] == "save"
                                && nextParts.allSatisfy { !$0.hasPrefix(".") && !$0.hasSuffix(".work") && !$0.hasSuffix(".lock") }
                        } else {
                            switch nextParts.count {
                            case 1: validDirPrefix = nextParts == ["profile"]
                            case 2: validDirPrefix = nextParts == ["profile", "save"]
                            case 3: validDirPrefix = nextParts[0] == "profile" && nextParts[1] == "save" && nextParts[2].count == 32 && nextParts[2].allSatisfy(\.isHexDigit)
                            case 4: validDirPrefix = nextParts[0] == "profile" && nextParts[1] == "save" && nextParts[2].count == 32 && nextParts[2].allSatisfy(\.isHexDigit) && nextParts[3] == "user"
                            default: validDirPrefix = false
                            }
                        }
                        guard validDirPrefix else { throw CloudError.invalid }
                        let subFD = openat(fd, entry.name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                        guard subFD >= 0 else { throw CloudError.invalid }
                        defer { close(subFD) }
                        try walk(fd: subFD, url: childURL, relParts: nextParts)
                    } else if entry.type == S_IFREG {
                        if entry.name == ".DS_Store" {
                            _ = try CloudGate.isBenignDSStoreFD(dirFD: fd, name: entry.name)
                            continue
                        }
                        if entry.name.hasPrefix(".stm-") && entry.name.hasSuffix(".tmp") {
                            let stem = String(entry.name.dropFirst(".stm-".count).dropLast(".tmp".count))
                            guard UUID(uuidString: stem) != nil else { throw CloudError.invalid }
                            let fileFD = openat(fd, entry.name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
                            guard fileFD >= 0 else { throw CloudError.invalid }
                            defer { close(fileFD) }
                            _ = try CloudGate.readFD(fileFD)
                            stageTmps.append(nextParts)
                            continue
                        }
                        let rel = nextParts.joined(separator: "/")
                        let validName = nxNative ? (rel == "manifest.json" || CloudGate.nxSaveName(rel)) : (rel == "manifest.json" || CloudGate.saveName(rel))
                        guard validName else { throw CloudError.invalid }
                        let fileFD = openat(fd, entry.name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
                        guard fileFD >= 0 else { throw (errno == EAGAIN || errno == ETIMEDOUT ? CloudError.placeholder : CloudError.invalid) }
                        defer { close(fileFD) }
                        let data = try CloudGate.readFD(fileFD)
                        let prefix = nxNative ? "nxnative-saves/" : "saves/"
                        guard CloudGate.payload(data, relative: prefix + titleID + "/" + rel) else { throw CloudError.invalid }
                        if rel == "manifest.json" {
                            stageManifestData = data
                        } else {
                            try paths.insert(rel)
                            stageFiles[rel] = data
                        }
                    } else {
                        throw CloudError.invalid
                    }
                }
            }
            try walk(fd: stageFD, url: stageURL, relParts: [])
            if let md = stageManifestData {
                let decoded = try JSONDecoder().decode(CloudManifest.self, from: md)
                if nxNative {
                    try verifyNxNative(decoded, stageFiles)
                } else {
                    try verify(decoded, stageFiles)
                }
                return (stageTmps, true)
            }
            return (stageTmps, false)
        }

        // Phase 1: complete read-only scan and validation (ZERO mutations!).
        func scanTree(dirFD: Int32, dirURL: URL, relParts: [String]) throws {
            for entry in try CloudGate.listDirFD(dirFD) {
                if relParts.isEmpty && entry.type == S_IFDIR && CloudGate.ignoredTopLevelDirs.contains(entry.name) { continue }
                let childURL = dirURL.appendingPathComponent(entry.name)
                try CloudGate.checkDownloaded(childURL)
                let name = entry.name
                if name.hasPrefix(".stm-prev-") {
                    guard entry.type == S_IFDIR, (relParts == ["saves"] || relParts == ["nxnative-saves"]) else { throw CloudError.invalid }
                    let isNx = relParts == ["nxnative-saves"]
                    let tail = String(name.dropFirst(".stm-prev-".count))
                    let id = String(tail.prefix(16))
                    guard CloudGate.title(id), tail.dropFirst(16).hasPrefix("-") else { throw CloudError.invalid }
                    let uuidPart = String(tail.dropFirst(17))
                    guard UUID(uuidString: uuidPart) != nil else { throw CloudError.invalid }
                    let verified = try verifyCloudDirWithIdentity(parentFD: dirFD, name: name, dirURL: childURL, nxNative: isNx)
                    prevs.append(ValidatedPrev(titleID: id, name: name, manifest: verified.manifest, identity: verified.identity, nxNative: isNx))
                } else if name.hasPrefix(".stm-stage-") {
                    guard entry.type == S_IFDIR else { throw CloudError.invalid }
                    let tail = String(name.dropFirst(".stm-stage-".count))
                    let id = String(tail.prefix(16))
                    guard CloudGate.title(id), tail.dropFirst(16).hasPrefix("-") else { throw CloudError.invalid }
                    let uuidPart = String(tail.dropFirst(17))
                    guard UUID(uuidString: uuidPart) != nil else { throw CloudError.invalid }
                    let isLegacyParent = relParts == ["saves"] || relParts == ["conflicts", id]
                    let isNxParent = relParts == ["nxnative-saves"] || relParts == ["nxnative-conflicts", id]
                    guard isLegacyParent || isNxParent else { throw CloudError.invalid }
                    let stageFD = openat(dirFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                    guard stageFD >= 0 else { throw CloudError.invalid }
                    defer { close(stageFD) }
                    let validatedStage = try validateStageTree(stageFD: stageFD, stageURL: childURL, titleID: id, nxNative: isNxParent)
                    stages.append(ValidatedStage(titleID: id, parentComponents: relParts, name: name, tmpChildren: validatedStage.tmpChildren, nxNative: isNxParent))
                } else if name.hasPrefix(".stm-"), name.hasSuffix(".tmp") {
                    guard entry.type == S_IFREG, isAllowedTmpParent(relParts) else { throw CloudError.invalid }
                    let stem = String(name.dropFirst(".stm-".count).dropLast(".tmp".count))
                    guard UUID(uuidString: stem) != nil else { throw CloudError.invalid }
                    let fileFD = openat(dirFD, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
                    guard fileFD >= 0 else { throw CloudError.invalid }
                    defer { close(fileFD) }
                    _ = try CloudGate.readFD(fileFD)
                    tmps.append(ValidatedTmp(parentComponents: relParts, name: name))
                } else if name.hasPrefix(".stm-") {
                    throw CloudError.invalid
                } else if entry.type == S_IFDIR {
                    let subFD = openat(dirFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                    guard subFD >= 0 else { throw CloudError.invalid }
                    defer { close(subFD) }
                    try scanTree(dirFD: subFD, dirURL: childURL, relParts: relParts + [name])
                }
            }
        }
        try scanTree(dirFD: ctx.rootFD, dirURL: ctx.root, relParts: [])

        // Still in Phase 1 (BEFORE any deletion or rename): validate every destination affected by `.stm-prev-*`.
        enum PrevDestPlan { case missing, emptyStub(RootIdentity), validComplete }
        struct PrevKey: Hashable, Comparable {
            let nxNative: Bool
            let titleID: String
            static func < (lhs: PrevKey, rhs: PrevKey) -> Bool {
                if lhs.nxNative != rhs.nxNative { return !lhs.nxNative && rhs.nxNative }
                return lhs.titleID < rhs.titleID
            }
        }
        var prevDestPlans: [PrevKey: PrevDestPlan] = [:]
        let prevsByTitle = Dictionary(grouping: prevs) { PrevKey(nxNative: $0.nxNative, titleID: $0.titleID) }
        for key in prevsByTitle.keys.sorted() {
            let savesDirName = key.nxNative ? "nxnative-saves" : "saves"
            let savesFD = try CloudGate.openDirRelative(rootFD: ctx.rootFD, components: [savesDirName], create: false)
            defer { close(savesFD) }
            let savesURL = ctx.root.appendingPathComponent(savesDirName)
            let titleID = key.titleID
            let dstURL = savesURL.appendingPathComponent(titleID)
            var dstSt = stat()
            if fstatat(savesFD, titleID, &dstSt, AT_SYMLINK_NOFOLLOW) != 0 {
                guard errno == ENOENT else { throw CloudError.invalid }
                prevDestPlans[key] = .missing
                continue
            }
            guard dstSt.st_mode & S_IFMT == S_IFDIR else { throw CloudError.invalid }
            if (try? verifyCloudDirWithIdentity(parentFD: savesFD, name: titleID, dirURL: dstURL, nxNative: key.nxNative)) != nil {
                prevDestPlans[key] = .validComplete
                continue
            }
            let dstFD = openat(savesFD, titleID, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard dstFD >= 0 else { throw CloudError.invalid }
            let stubIdentity = try RootIdentity.ofFD(dstFD)
            let dstEntries = try CloudGate.listDirFD(dstFD)
            close(dstFD)
            if dstEntries.isEmpty {
                prevDestPlans[key] = .emptyStub(stubIdentity)
            } else {
                // Non-empty corrupt/partial destination: abort in Phase 1 BEFORE touching any .tmp or .stm-prev!
                throw CloudError.invalid
            }
        }
        try ctx.verifyRoot()

        // Phase 2: deterministic recovery (only reached after 100% of Phase 1 passed).
        for tmp in tmps.sorted(by: { ($0.parentComponents.joined(separator: "/"), $0.name) < ($1.parentComponents.joined(separator: "/"), $1.name) }) {
            let pFD = try CloudGate.openDirRelative(rootFD: ctx.rootFD, components: tmp.parentComponents, create: false)
            defer { close(pFD) }
            guard unlinkat(pFD, tmp.name, 0) == 0 || errno == ENOENT else { throw CloudError.invalid }
        }

        // Deterministic ordering of .stm-prev-* per (nxNative, titleID): newest manifest first, then name ascending.
        for key in prevsByTitle.keys.sorted() {
            let titleID = key.titleID
            let savesDirName = key.nxNative ? "nxnative-saves" : "saves"
            let confDirName = key.nxNative ? "nxnative-conflicts" : "conflicts"
            let ordered = (prevsByTitle[key] ?? []).sorted {
                if $0.manifest.newest != $1.manifest.newest { return $0.manifest.newest > $1.manifest.newest }
                return $0.name < $1.name
            }
            let savesFD = try CloudGate.openDirRelative(rootFD: ctx.rootFD, components: [savesDirName], create: false)
            defer { close(savesFD) }
            let savesURL = ctx.root.appendingPathComponent(savesDirName)
            let dstURL = savesURL.appendingPathComponent(titleID)
            let plan = prevDestPlans[key] ?? .missing

            switch plan {
            case .validComplete:
                let dstVerified = try verifyCloudDirWithIdentity(parentFD: savesFD, name: titleID, dirURL: dstURL, nxNative: key.nxNative)
                for prev in ordered {
                    if prev.manifest.same(dstVerified.manifest) {
                        let removed = (try? CloudGate.removeTreeMatchingIdentity(parentFD: savesFD, name: prev.name, expectedIdentity: prev.identity)) ?? false
                        guard removed else { throw CloudError.changed }
                    } else {
                        let confFD = try CloudGate.openDirRelative(rootFD: ctx.rootFD, components: [confDirName, titleID], create: true)
                        defer { close(confFD) }
                        let tag = "recovered-prev-" + UUID().uuidString
                        guard !running, renameExclusive(srcParentFD: savesFD, srcName: prev.name, dstParentFD: confFD, dstName: tag) == .ok else { throw CloudError.changed }
                    }
                }
            case .emptyStub(let stubIdentity):
                if let best = ordered.first {
                    guard !running, renameatx_np(savesFD, best.name, savesFD, titleID, UInt32(RENAME_SWAP)) == 0 else { throw CloudError.changed }
                    _ = try verifyCloudDirWithIdentity(parentFD: savesFD, name: titleID, dirURL: dstURL, expected: best.manifest, nxNative: key.nxNative)
                    switch CloudGate.removeEmptyDirMatchingIdentity(parentFD: savesFD, name: best.name, expectedIdentity: stubIdentity) {
                    case .removed:
                        break
                    case .notEmpty, .mismatchOrError:
                        let confFD = try CloudGate.openDirRelative(rootFD: ctx.rootFD, components: [confDirName, titleID], create: true)
                        defer { close(confFD) }
                        let tag = "displaced-stub-" + UUID().uuidString
                        guard renameExclusive(srcParentFD: savesFD, srcName: best.name, dstParentFD: confFD, dstName: tag) == .ok else { throw CloudError.changed }
                        throw CloudError.changed
                    }
                    for extra in ordered.dropFirst() {
                        let confFD = try CloudGate.openDirRelative(rootFD: ctx.rootFD, components: [confDirName, titleID], create: true)
                        defer { close(confFD) }
                        let tag = "recovered-prev-" + UUID().uuidString
                        guard !running, renameExclusive(srcParentFD: savesFD, srcName: extra.name, dstParentFD: confFD, dstName: tag) == .ok else { throw CloudError.changed }
                    }
                }
            case .missing:
                if let best = ordered.first {
                    guard !running, renameExclusive(srcParentFD: savesFD, srcName: best.name, dstParentFD: savesFD, dstName: titleID) == .ok else { throw CloudError.changed }
                    _ = try verifyCloudDirWithIdentity(parentFD: savesFD, name: titleID, dirURL: dstURL, expected: best.manifest, nxNative: key.nxNative)
                    for extra in ordered.dropFirst() {
                        let confFD = try CloudGate.openDirRelative(rootFD: ctx.rootFD, components: [confDirName, titleID], create: true)
                        defer { close(confFD) }
                        let tag = "recovered-prev-" + UUID().uuidString
                        guard !running, renameExclusive(srcParentFD: savesFD, srcName: extra.name, dstParentFD: confFD, dstName: tag) == .ok else { throw CloudError.changed }
                    }
                }
            }
        }

        for stage in stages.sorted(by: { ($0.parentComponents.joined(separator: "/"), $0.name) < ($1.parentComponents.joined(separator: "/"), $1.name) }) {
            let parentFD = try CloudGate.openDirRelative(rootFD: ctx.rootFD, components: stage.parentComponents, create: false)
            defer { close(parentFD) }
            let stageFD = openat(parentFD, stage.name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard stageFD >= 0 else { throw CloudError.invalid }
            defer { close(stageFD) }
            // Remove already-validated scratch tmps inside the stage.
            for relParts in stage.tmpChildren {
                guard let fileName = relParts.last else { continue }
                let subParentFD = try CloudGate.openDirRelative(rootFD: stageFD, components: Array(relParts.dropLast()), create: false)
                defer { close(subParentFD) }
                guard unlinkat(subParentFD, fileName, 0) == 0 || errno == ENOENT else { throw CloudError.invalid }
            }
            let parentURL = stage.parentComponents.reduce(ctx.root) { $0.appendingPathComponent($1) }
            let stageURL = parentURL.appendingPathComponent(stage.name)
            let set = stage.nxNative
                ? try snapshotNxNativeFD(dirFD: stageFD, dirURL: stageURL, isLocal: false)
                : try snapshotFD(dirFD: stageFD, dirURL: stageURL, isLocal: false)
            let confDirName = stage.nxNative ? "nxnative-conflicts" : "conflicts"
            let tag = "recovered-" + UUID().uuidString
            try CloudGate.writeRelative(JSONEncoder().encode(set.0), relative: confDirName + "/" + stage.titleID + "/" + tag + "/manifest.json", ctx: ctx, stageDirFD: stageFD, stageName: stage.name, stageRelative: "manifest.json")
            let confFD = try CloudGate.openDirRelative(rootFD: ctx.rootFD, components: [confDirName, stage.titleID], create: true)
            defer { close(confFD) }
            guard !running, renameExclusive(srcParentFD: parentFD, srcName: stage.name, dstParentFD: confFD, dstName: tag) == .ok else { throw CloudError.changed }
        }
        try ctx.verifyRoot()
    }

    static func recoverStages() throws {
        let s = status()
        try withOpenContext(status: s, createRoot: false) { ctx in
            try recoverStages(ctx: ctx)
        }
    }

    /// Read-only comparison preview for first-time sync confirmation (performs zero writes, FD-relative,
    /// distinguishes genuine `ENOENT` of the uncreated leaf from inaccessible parent/leaf errors).
    static func previewSummary() -> String {
        let s = status()
        let resolved = resolveAvailability(for: s)
        guard resolved.available else { return CloudError.unavailable.localizedDescription }
        do {
            var localIDs = try listValidLocalTitleIDs(in: Paths.support.appendingPathComponent("games"), jsonSuffix: false)
            localIDs.formUnion(try listValidLocalTitleIDs(in: nxNativeSavesBase(), jsonSuffix: false))
            let r = resolved.root.standardizedFileURL
            let parent = r.deletingLastPathComponent()
            let leaf = r.lastPathComponent
            guard !leaf.isEmpty, leaf != ".", leaf != "..", !leaf.contains("/") else { throw CloudError.invalid }
            try CloudGate.noLinks(parent)
            let parentFD = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard parentFD >= 0 else { throw CloudError.unavailable }
            defer { close(parentFD) }
            let leafFD = openat(parentFD, leaf, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            var cloudIDs: Set<String>
            if leafFD < 0 {
                if errno == ENOENT {
                    cloudIDs = []
                } else {
                    throw (errno == ELOOP || errno == ENOTDIR ? CloudError.invalid : CloudError.unavailable)
                }
            } else {
                defer { close(leafFD) }
                cloudIDs = try listValidTitleIDsInDir(rootFD: leafFD, dirName: "saves", jsonSuffix: false)
                cloudIDs.formUnion(try listValidTitleIDsInDir(rootFD: leafFD, dirName: "nxnative-saves", jsonSuffix: false))
            }
            let shared = localIDs.intersection(cloudIDs).count
            return L.t(
                "Preview (\(s.provider.displayName)): \(localIDs.count) local, \(cloudIDs.count) cloud (\(shared) on both). Click Sync now to merge.",
                "Предпросмотр (\(s.provider.displayName)): локально \(localIDs.count), в облаке \(cloudIDs.count) (общих: \(shared)). Нажмите «Синхронизировать сейчас»."
            )
        } catch {
            let safe = error as? CloudError ?? CloudError.unavailable
            return L.t("Preview unavailable: ", "Предпросмотр недоступен: ") + safe.localizedDescription
        }
    }

    static func listValidTitleIDsInDir(rootFD: Int32, dirName: String, jsonSuffix: Bool) throws -> Set<String> {
        guard let dirFD = try CloudGate.openOptionalDirRelative(rootFD: rootFD, components: [dirName]) else { return [] }
        defer { close(dirFD) }
        var out = Set<String>()
        for entry in try CloudGate.listDirFD(dirFD) {
            if jsonSuffix {
                if entry.type == S_IFREG && entry.name.hasSuffix(".json") {
                    let stem = String(entry.name.dropLast(5))
                    if CloudGate.title(stem) { out.insert(stem.uppercased()) }
                }
            } else {
                if entry.type == S_IFDIR && CloudGate.title(entry.name) {
                    out.insert(entry.name.uppercased())
                }
            }
        }
        return out
    }

    static func listValidLocalTitleIDs(in dir: URL, jsonSuffix: Bool) throws -> Set<String> {
        let dirFD = open(dir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        if dirFD < 0 {
            if errno == ENOENT { return [] }
            throw (errno == ELOOP || errno == ENOTDIR ? CloudError.invalid : CloudError.unavailable)
        }
        defer { close(dirFD) }
        var out = Set<String>()
        for entry in try CloudGate.listDirFD(dirFD) {
            if jsonSuffix {
                if entry.type == S_IFREG && entry.name.hasSuffix(".json") {
                    let stem = String(entry.name.dropLast(5))
                    if CloudGate.title(stem) { out.insert(stem.uppercased()) }
                }
            } else {
                if entry.type == S_IFDIR && CloudGate.title(entry.name) {
                    out.insert(entry.name.uppercased())
                }
            }
        }
        return out
    }

    private static func notifyBusy(_ delta: Int) {
        activeLock.lock()
        _activeSyncs = max(0, _activeSyncs + delta)
        let active = _activeSyncs > 0
        activeLock.unlock()
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: busyNotification, object: active)
        }
    }

    /// Run one provider pass (already under `withSyncLock`). Returns conflicts for this provider.
    private static func syncSingleProvider(direction: String, title: String?, passStatus: CloudStatus,
                                           enforcePinnedRoot: Bool, libraryPass: LibraryPass) throws -> Int {
        guard !libraryPass.conflicted else { throw CloudError.changed }
        let resolved = resolveAvailability(for: passStatus)
        guard resolved.available else { throw CloudError.unavailable }
        let resolvedRoot = resolved.root.standardizedFileURL
        if enforcePinnedRoot && envCloudDir == nil && passStatus.enabled {
            if let pinned = passStatus.pinnedRoot {
                if pinned != resolvedRoot.path {
                    var updated = status()
                    if updated.settingsVersion == passStatus.settingsVersion {
                        updated.enabled = false
                        updated.enabledProviders = []
                        updated.pinnedRoot = nil
                        updated.settingsVersion += 1
                        updated.result = L.t("Cloud root changed; re-enable sync to confirm.", "Папка облака изменилась; включите синхронизацию заново для подтверждения.")
                        saveStatus(updated)
                    }
                    throw CloudError.changed
                }
            } else if passStatus.provider != .icloud || resolvedRoot.path != defaultICloudRoot.path {
                var updated = status()
                if updated.settingsVersion == passStatus.settingsVersion {
                    updated.enabled = false
                    updated.enabledProviders = []
                    updated.settingsVersion += 1
                    updated.result = L.t("Cloud root unconfirmed; re-enable sync to confirm.", "Папка облака не подтверждена; включите синхронизацию заново.")
                    saveStatus(updated)
                }
                throw CloudError.changed
            }
        }

        return try withOpenContext(status: passStatus, resolvedRoot: resolvedRoot, createRoot: true) { ctx in
            try placeholdersFD(dirFD: ctx.rootFD, dirURL: ctx.root, isRoot: true)
            try recoverStages(ctx: ctx)
            try CloudGate.scanFD(rootFD: ctx.rootFD, rootURL: ctx.root, expected: ctx.rootID)

            var ids = Set<String>()
            if let title {
                ids.insert(title.uppercased())
            } else {
                ids.formUnion(try listValidLocalTitleIDs(in: Paths.support.appendingPathComponent("games"), jsonSuffix: false))
                ids.formUnion(try listValidTitleIDsInDir(rootFD: ctx.rootFD, dirName: "saves", jsonSuffix: false))
                ids.formUnion(try listValidLocalTitleIDs(in: Paths.support.appendingPathComponent("achievements"), jsonSuffix: true))
                ids.formUnion(try listValidTitleIDsInDir(rootFD: ctx.rootFD, dirName: "achievements", jsonSuffix: true))
            }

            var conflicts = 0
            try library(direction: direction, ctx: ctx, pass: libraryPass)
            for id in ids.sorted() {
                guard !running else { throw CloudError.running }
                if shouldSyncLegacySaves(id) {
                    conflicts += try syncTitle(id, direction: direction, ctx: ctx)
                } else {
                    print("[stm-cloud] skip legacy save sync for nxnative title \(id)")
                }
                try achievement(id, direction: direction, ctx: ctx)
            }
            let nxIDs = try collectNxNativeIDs(title: title, ctx: ctx)
            for id in nxIDs.sorted() {
                guard !running else { throw CloudError.running }
                conflicts += try syncNxNativeTitle(id, direction: direction, ctx: ctx)
            }
            if direction != "pull" {
                try ctx.verifyRoot()
                try CloudGate.writeRelative(json(["device": device, "lastPush": now()]), relative: "device.json", ctx: ctx)
            }
            try CloudGate.scanFD(rootFD: ctx.rootFD, rootURL: ctx.root, expected: ctx.rootID)
            try ctx.verifyRoot()
            print("[stm-cloud] sync complete provider=\(ctx.provider.rawValue); conflicts=\(conflicts)")
            return conflicts
        }
    }

    @discardableResult static func sync(direction: String = "auto", title: String? = nil, explicit: Bool = false, requireEnabled: Bool = false) throws -> Int {
        // "both" is the multi-cloud bridge alias of "auto" (pull/push then final push to first provider).
        let normalized = direction == "both" ? "auto" : direction
        guard ["auto", "push", "pull"].contains(normalized), title == nil || CloudGate.title(title!) else { throw CloudError.invalid }
        let conflicts = try withSyncLock(blocking: false) {
            let s = status()
            let targets = effectiveEnabledProviders(s)
            if requireEnabled && targets.isEmpty { throw CloudError.unavailable }
            if !explicit && targets.isEmpty { return 0 }
            guard !running else { throw CloudError.running }

            notifyBusy(1)
            defer { notifyBusy(-1) }

            let libraryPass = LibraryPass()
            // Single-provider (legacy or one checkbox): identical behaviour to pre-C37.
            if targets.count <= 1 {
                let target = targets.first ?? s.provider
                var pass = s
                pass.provider = target
                do {
                    let conflicts = try syncSingleProvider(direction: normalized, title: title, passStatus: pass, enforcePinnedRoot: true, libraryPass: libraryPass)
                    var latest = status()
                    if latest.settingsVersion == s.settingsVersion {
                        latest.lastSync = now()
                        latest.result = L.t("Sync complete", "Синхронизация завершена")
                        latest.conflicts += conflicts
                        if envCloudDir == nil && latest.enabled && latest.pinnedRoot == nil {
                            let root = resolveRoot(for: pass)
                            latest.pinnedRoot = root.path
                        }
                        saveStatus(latest)
                    }
                    return conflicts
                } catch {
                    let safe = error as? CloudError ?? CloudError.invalid
                    var latest = status()
                    if latest.settingsVersion == s.settingsVersion {
                        latest.result = safe.localizedDescription
                        saveStatus(latest)
                    }
                    print("[stm-cloud] sync failed: " + safe.localizedDescription)
                    throw safe
                }
            }

            // Multi-provider: sequential passes under the same flock; one failure does not block the other.
            var totalConflicts = 0
            var errors: [String] = []
            var lastError: CloudError? = nil
            var okCount = 0
            for target in targets {
                var pass = s
                pass.provider = target
                // Multi-root: do not fail-closed the whole sync on the single pinnedRoot field.
                do {
                    totalConflicts += try syncSingleProvider(direction: normalized, title: title, passStatus: pass, enforcePinnedRoot: false, libraryPass: libraryPass)
                    okCount += 1
                } catch {
                    let safe = error as? CloudError ?? CloudError.invalid
                    // Preserve the most specific real error instead of masking placeholder/unavailable as .invalid.
                    if lastError == nil || safe == .recoveryConflict ||
                        (lastError != .recoveryConflict && (safe == .placeholder || safe == .busy || safe == .running)) {
                        lastError = safe
                    }
                    let desc = (safe == .unavailable)
                        ? L.t("\(target.displayName) is not available", "\(target.displayName) недоступен")
                        : safe.localizedDescription
                    errors.append("\(target.displayName): \(desc)")
                    print("[stm-cloud] multi sync provider=\(target.rawValue) failed: " + desc)
                }
            }
            // Mac-as-bridge: after bidirectional multi-sync, push freshest local state into the first cloud.
            if (direction == "both" || normalized == "auto") && targets.count >= 2 && okCount > 0 {
                var bridge = s
                bridge.provider = targets[0]
                do {
                    totalConflicts += try syncSingleProvider(direction: "push", title: title, passStatus: bridge, enforcePinnedRoot: false, libraryPass: libraryPass)
                } catch {
                    let safe = error as? CloudError ?? CloudError.invalid
                    errors.append("bridge→\(targets[0].displayName): \(safe.localizedDescription)")
                    print("[stm-cloud] multi bridge push failed: " + safe.localizedDescription)
                }
            }

            var latest = status()
            if latest.settingsVersion == s.settingsVersion {
                latest.conflicts += totalConflicts
                if okCount > 0 {
                    latest.lastSync = now()
                    if errors.isEmpty {
                        latest.result = L.t("Sync complete", "Синхронизация завершена")
                    } else {
                        latest.result = L.t("Partial sync", "Частичная синхронизация") + ": " + errors.joined(separator: "; ")
                    }
                } else {
                    latest.result = errors.first ?? CloudError.unavailable.localizedDescription
                }
                saveStatus(latest)
            }
            // Before starting an individual game, surface a failed provider even
            // if another provider completed successfully with no local progress.
            if okCount == 0 || lastError == .recoveryConflict ||
                (!explicit && normalized == "pull" && title != nil && lastError != nil) {
                throw (lastError ?? CloudError.unavailable)
            }
            return totalConflicts
        }
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .stmLibraryChanged, object: nil)
        }
        return conflicts
    }

    static func automatic(direction: String = "auto", title: String? = nil, completion: ((String?) -> Void)? = nil) {
        automaticResult(direction: direction, title: title) { completion?($0?.localizedDescription) }
    }

    static func automaticResult(direction: String, title: String?, completion: @escaping (CloudError?) -> Void) {
        queue.async {
            let failure: CloudError?
            do {
                try sync(direction: direction, title: title)
                failure = nil
            } catch {
                failure = (error as? CloudError) ?? .invalid
            }
            DispatchQueue.main.async { completion(failure) }
        }
    }

    static func cli(_ args: [String]) -> Int32 {
        func value(_ name: String) -> String? { args.firstIndex(of: name).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
        let providerArg = value("--cloud-provider")
        let enableRequested = args.contains("--cloud-enable")
        let disableRequested = args.contains("--cloud-disable")
        let syncRequested = args.contains("--cloud-sync")

        // Never allow combining --cloud-provider and --cloud-sync without explicit --cloud-enable confirmation.
        if providerArg != nil && syncRequested && !enableRequested {
            print("[stm-cloud] combining --cloud-provider and --cloud-sync requires --cloud-enable")
            return 1
        }
        if let p = providerArg {
            let prov: CloudProvider
            if p == "icloud" { prov = .icloud }
            else if p == "gdrive" || p == "googleDrive" { prov = .googleDrive }
            else { print("[stm-cloud] unknown provider: \(p)"); return 2 }
            setProvider(prov, googleAccount: value("--cloud-account"))
        }
        if enableRequested {
            enable(true)
            if !status().enabled { print("[stm-cloud] " + CloudError.unavailable.localizedDescription); return 1 }
        }
        if disableRequested {
            enable(false)
        }
        if args.contains("--cloud-status") || (!syncRequested && (providerArg != nil || enableRequested || disableRequested)) {
            let s = status(); print("[stm-cloud] provider=\(s.provider.rawValue) account=\(s.googleDriveAccount ?? "-") enabled=\(s.enabled) available=\(available) running=\(running) lastSync=\(s.lastSync ?? "never") conflicts=\(s.conflicts) result=\(s.result)")
            if !syncRequested { return 0 }
        }
        // Check opt-in atomically inside sync() under cloud-sync.lock (no pre-lock TOCTOU window).
        do {
            try sync(direction: value("--direction") ?? "auto", title: value("--title"), explicit: true, requireEnabled: true)
            return 0
        } catch {
            print("[stm-cloud] " + error.localizedDescription)
            return 1
        }
    }
}

final class CloudModel: ObservableObject {
    @Published var status = CloudStatus()
    @Published var googleAccounts: [GoogleDriveAccount] = []
    @Published var busy = false
    @Published var running = false
    @Published var available = false
    @Published var preview: String?
    @Published var lastError: String?
    @Published var rootURL: URL?
    @Published var icloudAvailable = false
    @Published var icloudRootURL: URL? = nil
    @Published var googleAvailable = false
    @Published var googleRootURL: URL? = nil
    @Published var conflictsList: [CloudSync.SaveConflict] = []
    @Published var showConflictsSheet = false
    private let queue = DispatchQueue(label: "local.nativetactics.cloud-ui", qos: .userInitiated)
    /// User-initiated mutations (provider / enable / syncNow) — not bumped by background status refresh.
    private var actionGen = 0
    /// Background status / busy-notification refreshes.
    private var statusGen = 0
    var observers: [NSObjectProtocol] = []
    init() {
        refresh()
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.queue.async {
                    let run = CloudSync.running
                    DispatchQueue.main.async { self?.running = run }
                }
            })
        }
        observers.append(NotificationCenter.default.addObserver(forName: CloudSync.busyNotification, object: nil, queue: .main) { [weak self] n in
            guard let self else { return }
            self.busy = (n.object as? Bool) ?? CloudSync.isSyncActive
            // Status-only refresh — must not invalidate an in-flight syncNow actionGen.
            if !self.busy { self.refresh() }
        })
    }
    deinit {
        for observer in observers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            NotificationCenter.default.removeObserver(observer)
        }
    }

    private static func providerProbe(_ status: CloudStatus, _ provider: CloudProvider) -> (available: Bool, root: URL?) {
        var probe = status
        probe.provider = provider
        let resolved = CloudSync.resolveAvailability(for: probe)
        return (resolved.available, resolved.available ? resolved.root : nil)
    }

    private func applyProbeFields(status: CloudStatus, accounts: [GoogleDriveAccount], running: Bool) {
        let icloud = Self.providerProbe(status, .icloud)
        let google = Self.providerProbe(status, .googleDrive)
        self.status = status
        self.googleAccounts = accounts
        self.icloudAvailable = icloud.available
        self.icloudRootURL = icloud.root
        self.googleAvailable = google.available
        self.googleRootURL = google.root
        self.available = !CloudSync.effectiveEnabledProviders(status).isEmpty
            ? CloudSync.effectiveEnabledProviders(status).contains { Self.providerProbe(status, $0).available }
            : (icloud.available || google.available)
        self.running = running
        let preferred = status.provider
        let preferredRoot = Self.providerProbe(status, preferred).root
        self.rootURL = preferredRoot ?? icloud.root ?? google.root
        self.busy = CloudSync.isSyncActive
    }

    func refresh() {
        statusGen += 1
        let gen = statusGen
        busy = true
        queue.async { [weak self] in
            let status = CloudSync.status()
            let accounts = CloudSync.googleDriveAccounts()
            let running = CloudSync.running
            let conflicts = CloudSync.listConflicts()
            DispatchQueue.main.async {
                guard let self, gen == self.statusGen else { return }
                self.applyProbeFields(status: status, accounts: accounts, running: running)
                self.conflictsList = conflicts
            }
        }
    }
    func setProvider(_ provider: CloudProvider) {
        guard !busy else { return }
        actionGen += 1
        let gen = actionGen
        preview = nil; lastError = nil; busy = true
        queue.async { [weak self] in
            CloudSync.setProvider(provider)
            let status = CloudSync.status()
            let accounts = CloudSync.googleDriveAccounts()
            let running = CloudSync.running
            DispatchQueue.main.async {
                guard let self, gen == self.actionGen else { return }
                self.applyProbeFields(status: status, accounts: accounts, running: running)
            }
        }
    }
    func setGoogleAccount(_ folderName: String) {
        guard !busy else { return }
        actionGen += 1
        let gen = actionGen
        preview = nil; lastError = nil; busy = true
        queue.async { [weak self] in
            CloudSync.setProvider(.googleDrive, googleAccount: folderName)
            let status = CloudSync.status()
            let accounts = CloudSync.googleDriveAccounts()
            let running = CloudSync.running
            DispatchQueue.main.async {
                guard let self, gen == self.actionGen else { return }
                self.applyProbeFields(status: status, accounts: accounts, running: running)
            }
        }
    }
    func setEnabled(_ enabled: Bool) {
        guard !busy else { return }
        actionGen += 1
        let gen = actionGen
        preview = nil; lastError = nil; busy = true
        queue.async { [weak self] in
            CloudSync.enable(enabled)
            let status = CloudSync.status()
            let accounts = CloudSync.googleDriveAccounts()
            let running = CloudSync.running
            var previewText: String?
            if status.enabled && status.lastSync == nil {
                previewText = CloudSync.previewSummary()
            }
            DispatchQueue.main.async {
                guard let self, gen == self.actionGen else { return }
                self.applyProbeFields(status: status, accounts: accounts, running: running)
                self.preview = previewText
            }
        }
    }
    func setProviderEnabled(_ p: CloudProvider, _ on: Bool) {
        guard !busy else { return }
        actionGen += 1
        let gen = actionGen
        preview = nil; lastError = nil; busy = true
        queue.async { [weak self] in
            CloudSync.setProviderEnabled(p, on)
            let status = CloudSync.status()
            let accounts = CloudSync.googleDriveAccounts()
            let running = CloudSync.running
            var previewText: String?
            if status.enabled && status.lastSync == nil {
                previewText = CloudSync.previewSummary()
            }
            DispatchQueue.main.async {
                guard let self, gen == self.actionGen else { return }
                self.applyProbeFields(status: status, accounts: accounts, running: running)
                self.preview = previewText
            }
        }
    }
    func sync() {
        guard !busy else { return }
        actionGen += 1
        let gen = actionGen
        busy = true
        preview = nil
        lastError = nil
        CloudSync.automatic { [weak self] err in
            guard let self else { return }
            self.queue.async {
                let status = CloudSync.status()
                let accounts = CloudSync.googleDriveAccounts()
                let running = CloudSync.running
                let conflicts = CloudSync.listConflicts()
                DispatchQueue.main.async {
                    guard gen == self.actionGen else { return }
                    self.applyProbeFields(status: status, accounts: accounts, running: running)
                    self.conflictsList = conflicts
                    self.lastError = err
                    NotificationCenter.default.post(name: .stmLibraryMetadataRefresh, object: nil)
                    NotificationCenter.default.post(name: Notification.Name("STMAchUpdated"), object: nil)
                }
            }
        }
    }

    func resolveConflict(_ conflict: CloudSync.SaveConflict, keepLocal: Bool) {
        guard !busy else { return }
        actionGen += 1
        let gen = actionGen
        busy = true
        lastError = nil
        queue.async { [weak self] in
            do {
                try CloudSync.resolveConflict(conflict, keepLocal: keepLocal)
                var syncErr: String?
                if !keepLocal {
                    do {
                        _ = try CloudSync.sync(direction: "auto", explicit: true, requireEnabled: false)
                    } catch {
                        syncErr = error.localizedDescription
                    }
                }
                let status = CloudSync.status()
                let accounts = CloudSync.googleDriveAccounts()
                let running = CloudSync.running
                let conflicts = CloudSync.listConflicts()
                DispatchQueue.main.async {
                    guard let self, gen == self.actionGen else { return }
                    self.applyProbeFields(status: status, accounts: accounts, running: running)
                    self.conflictsList = conflicts
                    self.lastError = syncErr
                    if conflicts.isEmpty { self.showConflictsSheet = false }
                    NotificationCenter.default.post(name: .stmLibraryMetadataRefresh, object: nil)
                }
            } catch {
                let status = CloudSync.status()
                let accounts = CloudSync.googleDriveAccounts()
                let running = CloudSync.running
                let conflicts = CloudSync.listConflicts()
                DispatchQueue.main.async {
                    guard let self, gen == self.actionGen else { return }
                    self.applyProbeFields(status: status, accounts: accounts, running: running)
                    self.conflictsList = conflicts
                    self.lastError = error.localizedDescription
                }
            }
        }
    }

    /// Self-test: apply a sync completion as if `sync()` finished after a statusGen bump.
    func simulateSyncResultForTest(error: String?) {
        actionGen += 1
        let gen = actionGen
        statusGen += 1  // mimics busy=false → refresh racing ahead
        lastError = error
        busy = false
        _ = gen
    }
}

extension Notification.Name {
    static let stmLibraryMetadataRefresh = Notification.Name("STMLibraryMetadataRefresh")
    static let stmLibraryChanged = Notification.Name("STMLibraryChanged")
}
