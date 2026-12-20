import Foundation
import CryptoKit

/// Switch 1 packages vs Switch 2 NUP / unpacked dump (nxnative needs no keys for the latter).
enum NxNativeInput {
    enum Kind: String { case switch1, nup, dump }

    /// Input format determines the engine before any optional key processing.
    static func engineProblem(_ kind: Kind, preferred: String?) -> String? {
        guard kind != .switch1, let preferred, preferred != "nxnative" else { return nil }
        return L.t("For NUP files and Switch 2 dumps, select the nxnative engine.",
                   "Для файлов NUP и распакованных игр Switch 2 выберите движок nxnative.")
    }

    static let packageExts: Set<String> = ["nsp", "xci", "nsz", "xcz"]

    /// Resolve a NUP path: bare `.nup` file, or a folder that holds exactly one `.nup`.
    static func resolvedNUPFile(_ path: String) -> URL? {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDir) else { return nil }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        if !isDir.boolValue { return url.pathExtension.lowercased() == "nup" ? url : nil }
        guard let items = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return nil }
        let nups = items.filter { $0.pathExtension.lowercased() == "nup" }
        return nups.count == 1 ? nups[0] : nil
    }

    static func kind(_ path: String) -> Kind {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDir) else { return .switch1 }
        let url = URL(fileURLWithPath: path)
        if !isDir.boolValue {
            let ext = url.pathExtension.lowercased()
            if ext == "nup" { return .nup }
            return .switch1
        }
        if let items = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            let nups = items.filter { $0.pathExtension.lowercased() == "nup" }
            let pkgs = items.filter { packageExts.contains($0.pathExtension.lowercased()) }
            if pkgs.isEmpty, nups.count == 1 { return .nup }
            // Treat dump-shaped folders as dump even when the newest update is incomplete (probe sets error).
            if pkgs.isEmpty, isDump(url) || dumpLayoutPresent(url) { return .dump }
        }
        return .switch1
    }

    /// `base/exefs` or `updates/<ver>/exefs` present — dump-shaped even if not yet packable.
    static func dumpLayoutPresent(_ folder: URL) -> Bool {
        let baseExefs = folder.appendingPathComponent("base/exefs")
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: baseExefs.path, isDirectory: &isDir), isDir.boolValue { return true }
        if FileManager.default.fileExists(atPath: folder.appendingPathComponent("exefs").path, isDirectory: &isDir), isDir.boolValue,
           FileManager.default.fileExists(atPath: folder.appendingPathComponent("romfs").path, isDirectory: &isDir) { return true }
        // A complete ExeFS alone still identifies a direct unpacked version.
        if hasExeFSMain(folder) && dumpHasCode(folder) { return true }
        return !dumpUpdateDirs(folder).isEmpty
    }

    static func keysOptional(_ path: String) -> Bool {
        switch kind(path) {
        case .nup, .dump: return true
        case .switch1: return false
        }
    }

    /// Match upstream `pack_dump.is_dump` + R51: require `exefs/main` (`S_ISREG`) and reject when the
    /// newest update (the one `pack_dump` would select) is incomplete.
    static func isDump(_ folder: URL) -> Bool {
        dumpPackSource(folder) != nil
    }

    /// `exefs/main` must be a regular file (`pack_dump.pack_version`).
    static func hasExeFSMain(_ src: URL) -> Bool {
        isRegularFile(src.appendingPathComponent("exefs/main"))
    }

    static func hasCode(_ src: URL) -> Bool {
        isValidNPDM(src.appendingPathComponent("exefs/main.npdm")) && hasExeFSMain(src)
    }

    static func hasRomFS(_ src: URL) -> Bool { isValidRomFS(src.appendingPathComponent("romfs")) }

    /// Packable version folder: `exefs/main` + `exefs/main.npdm` + `romfs/` (`pack_dump.pack_version`).
    static func isPackableVersion(_ src: URL) -> Bool {
        hasCode(src) && hasRomFS(src)
    }

    static func dumpUpdateDirs(_ folder: URL) -> [URL] {
        let u = folder.appendingPathComponent("updates")
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue,
              let kids = try? FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return [] }
        return kids.filter {
            $0.lastPathComponent.allSatisfy(\.isNumber)
                && ((try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true)
        }
    }

    /// `pack_dump.has_code`: `exefs/main.npdm` is a regular file (not yet parsed).
    static func dumpHasCode(_ src: URL) -> Bool {
        isRegularFile(src.appendingPathComponent("exefs/main.npdm"))
    }

    /// `pack_dump.base_of`: base/ when `has_code`, or the folder itself when it is a version.
    /// Distinguishes missing NPDM from a present-but-corrupt file (scan rejects the latter).
    static func dumpBaseOf(_ folder: URL) -> URL? {
        let baseCandidate = folder.appendingPathComponent("base")
        if dumpHasCode(baseCandidate) { return baseCandidate }
        if dumpHasCode(folder) && hasRomFS(folder) { return folder }
        return nil
    }

    /// Same default selection as `pack_dump.main`: `max(updates)` when present, else base.
    /// Returns nil when that selected source is incomplete (do not silently fall back).
    /// When base is present, the selected update's Title ID must match the base (`pack_dump.pack_version`).
    /// A present but unreadable base NPDM rejects the dump even if an update is valid (`pack_dump.scan`).
    static func dumpPackSource(_ folder: URL) -> URL? {
        let ups = dumpUpdateDirs(folder)
        let base = dumpBaseOf(folder)
        // Layout must look like a dump first (base code + some romfs, or update-only).
        let layoutOK: Bool = {
            if let base {
                if hasRomFS(base) { return true }
                return ups.contains { hasRomFS($0) }
            }
            return ups.contains { isPackableVersion($0) }
        }()
        guard layoutOK else { return nil }
        // Corrupt/unreadable base NPDM → reject (do not treat as "no base" and accept an update).
        if let base {
            let npdm = base.appendingPathComponent("exefs/main.npdm")
            guard isValidNPDM(npdm) else { return nil }
        }
        let baseID = base.flatMap { programID(fromNPDMPath: $0.appendingPathComponent("exefs/main.npdm").path) }
        // pack_dump.scan: base Program ID must have zero low 12 bits (not a program index).
        func isBaseTitleID(_ hex: String) -> Bool {
            guard let raw = UInt64(hex, radix: 16) else { return false }
            return (raw & 0xFFF) == 0
        }
        if let baseID, !isBaseTitleID(baseID) { return nil }
        if let newest = ups.max(by: { (Int($0.lastPathComponent) ?? 0) < (Int($1.lastPathComponent) ?? 0) }) {
            // pack_dump defaults to max(vers) — reject incomplete newest instead of older fallback.
            guard isPackableVersion(newest) else { return nil }
            if let baseID {
                let upID = programID(fromNPDMPath: newest.appendingPathComponent("exefs/main.npdm").path)
                guard upID == baseID else { return nil }
            } else if let upID = programID(fromNPDMPath: newest.appendingPathComponent("exefs/main.npdm").path),
                      !isBaseTitleID(upID) {
                return nil
            }
            return newest
        }
        guard let base, isPackableVersion(base) else { return nil }
        return base
    }

    /// Follows symlinks to a regular file (`pack_dump.has_code` / `Path.is_file()`).
    static func isRegularFile(_ url: URL) -> Bool {
        var st = stat()
        guard stat(url.path, &st) == 0 else { return false }
        return (Int(st.st_mode) & Int(S_IFMT)) == Int(S_IFREG)
    }

    static func isValidNPDM(_ url: URL) -> Bool {
        guard isRegularFile(url), let data = try? Data(contentsOf: url), data.count >= 0x80,
              data.prefix(4) == Data("META".utf8) else { return false }
        return programID(fromNPDM: data) != nil
    }

    /// `pack_dump` requires `romfs` to be a directory (`S_ISDIR`), not a loose image file.
    static func isValidRomFS(_ url: URL) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        return (Int(st.st_mode) & Int(S_IFMT)) == Int(S_IFDIR)
    }

    /// Safe `UInt64` → `Int` (nil on overflow).
    static func safeInt(_ v: UInt64) -> Int? {
        guard v <= UInt64(Int.max) else { return nil }
        return Int(v)
    }
    static func safeAdd(_ a: Int, _ b: Int) -> Int? {
        let (r, o) = a.addingReportingOverflow(b)
        return o ? nil : r
    }

    static func nupRecordCount(_ count: UInt64, width: Int, remaining: Int) -> Int? {
        guard width > 0, remaining >= 0, count <= UInt64(remaining / width) else { return nil }
        return Int(count)
    }

    static func readU16(_ data: Data, _ o: Int) -> UInt16 {
        UInt16(data[o]) | (UInt16(data[o + 1]) << 8)
    }
    static func readU32(_ data: Data, _ o: Int) -> UInt32 {
        UInt32(data[o]) | (UInt32(data[o + 1]) << 8) | (UInt32(data[o + 2]) << 16) | (UInt32(data[o + 3]) << 24)
    }
    static func readU64(_ data: Data, _ o: Int) -> UInt64 {
        (0..<8).reduce(UInt64(0)) { $0 | (UInt64(data[o + $1]) << ($1 * 8)) }
    }

    /// 16-digit uppercase hex for a Title/Program ID (`%016X` truncates UInt64 to 32-bit!).
    static func hex16(_ v: UInt64) -> String {
        let s = String(v, radix: 16, uppercase: true)
        return String(repeating: "0", count: max(0, 16 - s.count)) + s
    }

    /// ACI0 program ID from an NPDM blob (`pack_nup.program_id` / `pack_dump.program_id`).
    static func programID(fromNPDM data: Data) -> String? {
        guard data.count >= 0x80, data.prefix(4) == Data("META".utf8) else { return nil }
        let off = readU32(data, 0x70)
        let size = readU32(data, 0x74)
        let o = Int(off)
        // A readable ID alone does not make an incomplete ACI0 record usable.
        guard size >= 0x18, o >= 0x80, o <= data.count, Int(size) <= data.count - o,
              data[o..<(o + 4)].elementsEqual(Data("ACI0".utf8)) else { return nil }
        return hex16(readU64(data, o + 0x10))
    }

    static func programID(fromNPDMPath path: String) -> String? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
        return programID(fromNPDM: data)
    }

    /// Only warn about the selected version. An empty program can share its data with another one.
    static func noVisibleDumpFiles(_ version: URL) -> Bool {
        let folder = version.appendingPathComponent("romfs")
        var interrupted = false
        guard let scan = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles], errorHandler: { _, _ in interrupted = true; return false }) else {
            return false
        }
        for case let file as URL in scan where isRegularFile(file) { return false }
        return !interrupted
    }

    /// Best-effort GameInfo without prod.keys (NUP / dump only). Sets `error` when unverified / invalid.
    static func probe(_ path: String, titleID: String? = nil) -> GameInfo {
        var g = GameInfo(path: path)
        g.role = "base"
        let url = URL(fileURLWithPath: path).standardizedFileURL
        let name = url.deletingPathExtension().lastPathComponent
        g.name = name
        let override = titleID.flatMap { tid -> String? in
            let u = tid.uppercased()
            return (u.count == 16 && u.allSatisfy(\.isHexDigit) && u != "0000000000000000") ? u : nil
        }
        if let tid = override {
            g.applicationID = tid; g.titleID = tid
        } else {
            g.applicationID = "0000000000000000"; g.titleID = g.applicationID
        }
        switch kind(path) {
        case .nup:
            g.publisher = "Switch 2 NUP"
            g.container = "nup"
            guard let nupURL = resolvedNUPFile(path) else {
                g.error = L.t("not a valid NUP (missing NUP file)", "неверный NUP (нет файла NUP)")
                return g
            }
            g.path = nupURL.path
            let check = validateNUP(nupURL)
            if let err = check.error {
                g.error = err
            } else {
                // Prefer NPDM program ID (pack_nup.scan); filename tag only as last resort.
                if override == nil {
                    if let tid = check.titleID {
                        g.applicationID = tid; g.titleID = tid
                    } else if let tid = titleIDFromName(name) {
                        g.applicationID = tid; g.titleID = tid
                    }
                }
                if g.applicationID == "0000000000000000" {
                    g.error = L.t("NUP title ID unverified — pass --title-id", "ID тайтла NUP не подтверждён — укажите --title-id")
                }
                g.displayVersion = check.hasEmbeddedDLC ? "nup+dlc" : "nup"
            }
        case .dump:
            g.publisher = "Switch 2 dump"
            g.container = "dump"
            if let selected = dumpPackSource(url) {
                if noVisibleDumpFiles(selected) {
                    g.inputWarning = L.t("No visible files in the selected romfs folder. Check that the game data was copied.",
                                         "В выбранной папке romfs нет видимых файлов. Проверьте, все ли данные игры скопированы.")
                }
            } else {
                let latest = dumpUpdateDirs(url).max { (Int($0.lastPathComponent) ?? 0) < (Int($1.lastPathComponent) ?? 0) }
                let selected = latest ?? dumpBaseOf(url) ?? url
                if hasCode(selected), !FileManager.default.fileExists(atPath: selected.appendingPathComponent("romfs").path) {
                    g.error = L.t("The selected version has no romfs folder next to exefs. Copy the full version again.",
                                  "У выбранной версии рядом с exefs нет папки romfs. Скопируйте эту версию целиком.")
                    return g
                }
                g.error = L.t("not a valid dump (need exefs/main + main.npdm + romfs; newest update must be complete)",
                              "неверный dump (нужны exefs/main + main.npdm + romfs; старшее обновление должно быть полным)")
            }
            if g.error == nil {
                if g.applicationID == "0000000000000000", let tid = dumpTitleID(url) {
                    g.applicationID = tid; g.titleID = tid
                }
                if g.applicationID == "0000000000000000" {
                    g.displayVersion = "unverified"
                }
            }
        case .switch1:
            break
        }
        return g
    }

    /// Title ID as `pack_dump.scan`: from base when present, else from the newest complete update.
    static func dumpTitleID(_ folder: URL) -> String? {
        if let base = dumpBaseOf(folder),
           let tid = programID(fromNPDMPath: base.appendingPathComponent("exefs/main.npdm").path) {
            // Still require a packable selected source (rejects foreign-title newest update).
            guard dumpPackSource(folder) != nil else { return nil }
            return tid
        }
        guard let src = dumpPackSource(folder) else { return nil }
        return programID(fromNPDMPath: src.appendingPathComponent("exefs/main.npdm").path)
    }

    // Foundation can fall back to reading the entire package on removable volumes.
    // Keep a single descriptor open for all reads and never fetch the RomFS just to identify a title.
    static func validateNUP(_ url: URL) -> (titleID: String?, hasEmbeddedDLC: Bool, error: String?) {
        do {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            guard let length = Int(exactly: try file.seekToEnd()) else { throw CocoaError(.fileReadTooLarge) }
            let result = try scanNUP(length: length) { range in
                try file.seek(toOffset: UInt64(range.lowerBound))
                var bytes = Data()
                while bytes.count < range.count {
                    guard let part = try file.read(upToCount: min(1 << 20, range.count - bytes.count)),
                          !part.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
                    bytes.append(part)
                }
                return bytes
            }
            guard try file.seekToEnd() == UInt64(length) else { throw CocoaError(.fileReadCorruptFile) }
            return result
        } catch {
            return (nil, false, L.t("unreadable NUP", "нечитаемый NUP"))
        }
    }

    /// Superblock + TOC validation (`pack_nup.Nup._read`); Title ID from NPDM of the highest-index program (`pack_nup.scan`).
    static func scanNUP(length: Int, read: (Range<Int>) throws -> Data) throws
        -> (titleID: String?, hasEmbeddedDLC: Bool, error: String?) {
        func exact(_ range: Range<Int>) throws -> Data {
            guard range.lowerBound >= 0, range.upperBound <= length else { throw CocoaError(.fileReadCorruptFile) }
            let bytes = try read(range)
            guard bytes.count == range.count else { throw CocoaError(.fileReadCorruptFile) }
            return bytes
        }
        let superSize = 0x80, tocHdr = 0x30, pkgSize = 0x40, dirSize = 0x18, fileSize = 0x50
        let noDir: UInt32 = 0xFFFFFFFF
        guard length >= superSize else {
            return (nil, false, L.t("not a valid NUP (too short)", "неверный NUP (слишком короткий)"))
        }
        let data = try exact(0..<superSize)
        let magic = data.prefix(4)
        guard magic.prefix(3) == Data("NUP".utf8) else {
            return (nil, false, L.t("not a valid NUP (missing NUP header)", "неверный NUP (нет заголовка NUP)"))
        }
        guard magic[3] == 1 else {
            return (nil, false, L.t("unsupported NUP format version", "неподдерживаемая версия NUP"))
        }
        guard let hsize = safeInt(UInt64(readU16(data, 4))),
              let tocOff = safeInt(readU64(data, 8)),
              let tocSize = safeInt(readU64(data, 16)),
              let blob = safeInt(readU64(data, 56)),
              let fsize = safeInt(readU64(data, 64)),
              let npkg = safeInt(UInt64(readU32(data, 72))) else {
            return (nil, false, L.t("unsupported NUP header", "неподдерживаемый заголовок NUP"))
        }
        let tocSHA = data.subdata(in: 24..<(24 + 32))
        let flags = readU32(data, 76)
        guard hsize >= superSize, tocOff == hsize, flags == 0 else {
            return (nil, false, L.t("unsupported NUP header", "неподдерживаемый заголовок NUP"))
        }
        guard fsize == length else {
            return (nil, false, L.t("NUP truncated or incomplete download", "NUP обрезан или скачан не полностью"))
        }
        guard let tocEnd = safeAdd(tocOff, tocSize), tocSize > 0, tocEnd <= length,
              blob >= tocEnd, blob % 16 == 0, blob <= fsize else {
            return (nil, false, L.t("NUP TOC/data regions invalid", "некорректные области TOC/данных NUP"))
        }
        let toc = try exact(tocOff..<tocEnd)
        guard Data(SHA256.hash(data: toc)) == tocSHA else {
            return (nil, false, L.t("NUP TOC SHA-256 mismatch", "несовпадение SHA-256 TOC NUP"))
        }
        guard toc.count >= tocHdr, toc.prefix(4) == Data([0x54, 0x4F, 0x43, 0x01]) else {
            return (nil, false, L.t("malformed NUP table of contents", "повреждённая таблица содержимого NUP"))
        }
        let tpkg = Int(readU32(toc, 4))
        guard let poolOff = safeInt(readU64(toc, 24)), let poolSize = safeInt(readU64(toc, 32)),
              (tocHdr...toc.count).contains(poolOff), poolSize <= toc.count - poolOff else {
            return (nil, false, L.t("malformed NUP table of contents", "повреждённая таблица содержимого NUP"))
        }
        guard tpkg == npkg, npkg > 0,
              nupRecordCount(UInt64(npkg), width: pkgSize, remaining: poolOff - tocHdr) != nil else {
            return (nil, false, L.t("malformed NUP table of contents", "повреждённая таблица содержимого NUP"))
        }
        let needPkgs = tocHdr + npkg * pkgSize
        guard let ndirs = nupRecordCount(readU64(toc, 8), width: dirSize, remaining: poolOff - needPkgs) else {
            return (nil, false, L.t("malformed NUP table of contents", "повреждённая таблица содержимого NUP"))
        }
        let needDirs = needPkgs + ndirs * dirSize
        guard let nfiles = nupRecordCount(readU64(toc, 16), width: fileSize, remaining: poolOff - needDirs),
              (poolOff - (needDirs + nfiles * fileSize)) % 4 == 0 else {
            return (nil, false, L.t("malformed NUP table of contents", "повреждённая таблица содержимого NUP"))
        }
        let poolEnd = poolOff + poolSize
        let pool = toc.subdata(in: poolOff..<poolEnd)
        func poolName(_ off: Int, _ n: Int) -> String? {
            guard off >= 0, n >= 0, let end = safeAdd(off, n), end <= pool.count else { return nil }
            return String(decoding: pool[off..<end], as: UTF8.self)
        }
        struct Pkg {
            var titleID: UInt64; var root: UInt32; var exefs: UInt32; var romfs: UInt32
            var version: UInt32; var kind: UInt8; var flags: UInt8
            var metaOff: UInt64; var metaSize: UInt32
        }
        var packages: [Pkg] = []
        var off = tocHdr
        for _ in 0..<npkg {
            // Missing package record is an error (never `break` with success).
            guard off + pkgSize <= toc.count else {
                return (nil, false, L.t("malformed NUP table of contents", "повреждённая таблица содержимого NUP"))
            }
            let pkg = Pkg(titleID: readU64(toc, off),
                          root: readU32(toc, off + 8), exefs: readU32(toc, off + 12), romfs: readU32(toc, off + 16),
                          version: readU32(toc, off + 20), kind: toc[off + 24], flags: toc[off + 25],
                          metaOff: readU64(toc, off + 32), metaSize: readU32(toc, off + 40))
            packages.append(pkg)
            off += pkgSize
        }
        struct DirRec { var name: String; var first: Int; var count: Int }
        var dirs: [DirRec] = []
        for _ in 0..<ndirs {
            guard off + dirSize <= toc.count else {
                return (nil, false, L.t("malformed NUP table of contents", "повреждённая таблица содержимого NUP"))
            }
            let no = Int(readU32(toc, off)), nl = Int(readU32(toc, off + 4))
            let first = Int(readU32(toc, off + 8)), count = Int(readU32(toc, off + 12))
            guard let name = poolName(no, nl) else {
                return (nil, false, L.t("malformed NUP table of contents", "повреждённая таблица содержимого NUP"))
            }
            dirs.append(DirRec(name: name, first: first, count: count))
            off += dirSize
        }
        struct FileRec { var name: String; var size: UInt64; var eoff: UInt64; var esz: UInt64; var sha: Data; var codec: UInt8 }
        var files: [FileRec] = []
        for _ in 0..<nfiles {
            guard off + fileSize <= toc.count else {
                return (nil, false, L.t("malformed NUP table of contents", "повреждённая таблица содержимого NUP"))
            }
            let no = Int(readU32(toc, off)), nl = Int(readU32(toc, off + 4))
            let size = readU64(toc, off + 8), eoff = readU64(toc, off + 16), esz = readU64(toc, off + 24)
            let sha = toc.subdata(in: (off + 32)..<(off + 64))
            let codec = toc[off + 64]
            let cflags = toc[off + 65]
            guard let name = poolName(no, nl) else {
                return (nil, false, L.t("malformed NUP table of contents", "повреждённая таблица содержимого NUP"))
            }
            // pack_nup: every file record must be in-bounds (raw or zstd); reject before success.
            guard codec == 0 || codec == 1, cflags == 0 else {
                return (nil, false, L.t("unsupported NUP file codec", "неподдерживаемый кодек файла NUP"))
            }
            if size == 0 {
                guard eoff == 0, esz == 0, codec == 0 else {
                    return (nil, false, L.t("malformed NUP file record", "повреждённая запись файла NUP"))
                }
            } else {
                guard let eo = safeInt(eoff), let es = safeInt(esz), es > 0,
                      eo >= blob, eo % 16 == 0, let end = safeAdd(eo, es), end <= fsize,
                      codec != 0 || esz == size else {
                    return (nil, false, L.t("malformed NUP file record", "повреждённая запись файла NUP"))
                }
            }
            files.append(FileRec(name: name, size: size, eoff: eoff, esz: esz, sha: sha, codec: codec))
            off += fileSize
        }
        let slotBytes = poolOff - off
        guard slotBytes % 4 == 0 else {
            return (nil, false, L.t("malformed NUP table of contents", "повреждённая таблица содержимого NUP"))
        }
        var slots: [UInt32] = []
        var sOff = off
        while sOff + 4 <= poolOff {
            slots.append(readU32(toc, sOff)); sOff += 4
        }
        for d in dirs {
            guard d.first >= 0, d.count >= 0, d.first + d.count <= slots.count else {
                return (nil, false, L.t("malformed NUP table of contents", "повреждённая таблица содержимого NUP"))
            }
        }
        for s in slots {
            guard Int(s) < ndirs + nfiles else {
                return (nil, false, L.t("malformed NUP table of contents", "повреждённая таблица содержимого NUP"))
            }
        }
        // pack_nup._acyclic: refuse a folder that contains itself at any depth.
        if ndirs > 0 {
            var kids: [[Int]] = Array(repeating: [], count: ndirs)
            for (di, d) in dirs.enumerated() {
                for i in d.first..<(d.first + d.count) {
                    let s = Int(slots[i])
                    if s < ndirs { kids[di].append(s) }
                }
            }
            var state = [UInt8](repeating: 0, count: ndirs) // 0 unseen, 1 on path, 2 done
            for top in 0..<ndirs where state[top] == 0 {
                state[top] = 1
                var stack: [(Int, Int)] = [(top, 0)]
                while let last = stack.last {
                    let (d, i) = last
                    if i == kids[d].count {
                        state[d] = 2; stack.removeLast(); continue
                    }
                    stack[stack.count - 1] = (d, i + 1)
                    let c = kids[d][i]
                    if state[c] == 1 {
                        return (nil, false, L.t("NUP directory cycle", "цикл каталогов NUP"))
                    }
                    if state[c] == 0 {
                        state[c] = 1
                        stack.append((c, 0))
                    }
                }
            }
        }
        var hasDLC = false
        for p in packages {
            if p.kind == 2 { hasDLC = true }
            // pack_nup: package root must exist (NO_DIR / out-of-range rejected).
            guard p.root != noDir, Int(p.root) < ndirs else {
                return (nil, false, L.t("malformed NUP package root", "повреждённый корень пакета NUP"))
            }
            for d in [p.exefs, p.romfs] where d != noDir {
                if Int(d) >= ndirs {
                    return (nil, false, L.t("malformed NUP table of contents", "повреждённая таблица содержимого NUP"))
                }
            }
            if p.metaSize != 0 {
                guard let mo = safeInt(p.metaOff), let mend = safeAdd(mo, Int(p.metaSize)), mend <= fsize else {
                    return (nil, false, L.t("malformed NUP table of contents", "повреждённая таблица содержимого NUP"))
                }
            }
        }
        // Locate main.npdm under each package's exefs (pack_nup.scan); pick highest program index.
        func childFile(dirIdx: UInt32, name: String) -> FileRec? {
            guard dirIdx != noDir, Int(dirIdx) < dirs.count else { return nil }
            let d = dirs[Int(dirIdx)]
            for i in d.first..<(d.first + d.count) {
                let s = Int(slots[i])
                if s >= ndirs {
                    let f = files[s - ndirs]
                    if f.name == name { return f }
                }
            }
            return nil
        }
        /// Python with verified zstd: Overlay `PythonEnv.base`, build-manifest python, inspector, then system.
        func pythonWithZstd() -> String? {
            var cands: [String] = []
            if let p = PythonEnv.base { cands.append(p) }
            if let e = EngineRegistry.shared.engines.first(where: { $0.id == "nxnative" }) {
                // Build-manifest `python` (Builder.swift / engines/*.json) and inspect_python checkout paths.
                if let name = e.python, !name.isEmpty {
                    if name.hasPrefix("/") { cands.append(name) }
                    else {
                        for d in ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"] {
                            cands.append((d as NSString).appendingPathComponent(name))
                        }
                    }
                }
                for rel in e.inspect_python ?? [] {
                    cands.append((e.path as NSString).appendingPathComponent(rel))
                }
            }
            if let p = PythonEnv.inspector() { cands.append(p) }
            cands += ["/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"]
            var seen = Set<String>()
            for cand in cands where seen.insert(cand).inserted {
                if PythonEnv.healthy(cand, imports: "compression.zstd") { return cand }
                if Sh.ok([cand, "-c", "from backports import zstd"]) { return cand }
            }
            return nil
        }
        /// Decompress zstd via Python (`compression.zstd` / `backports.zstd`) — matches pack_nup.
        /// `expectedSize` is checked `UInt64 → Int` BEFORE conversion; output capped on ZstdDecompressor
        /// (no unbounded `zstd.decompress(data)` fallback).
        func inflateZstd(_ compressed: Data, expectedSize: UInt64) -> Data? {
            guard let expected = safeInt(expectedSize), expected > 0, expected <= 64 * 1024 * 1024 else { return nil }
            guard let pyPath = pythonWithZstd() else { return nil }
            let fm = FileManager.default
            let dir = fm.temporaryDirectory.appendingPathComponent("nt-nup-zstd-\(UUID().uuidString)", isDirectory: true)
            defer { try? fm.removeItem(at: dir) }
            guard (try? fm.createDirectory(at: dir, withIntermediateDirectories: true)) != nil else { return nil }
            let src = dir.appendingPathComponent("in.zst")
            let dst = dir.appendingPathComponent("out.bin")
            guard (try? compressed.write(to: src)) != nil else { return nil }
            let py = """
            import io, sys
            try:
                from compression import zstd
            except ImportError:
                from backports import zstd
            want = int(sys.argv[3])
            if want <= 0 or want > 64 * 1024 * 1024:
                sys.exit(3)
            data = open(sys.argv[1], 'rb').read()
            d = zstd.ZstdDecompressor()
            try:
                out = d.decompress(data, max_length=want)
            except TypeError:
                # No max_length: stream with a hard cap (never unbounded zstd.decompress(data)).
                if not hasattr(d, 'stream_reader'):
                    sys.exit(4)
                r = d.stream_reader(io.BytesIO(data))
                out = r.read(want + 1)
                if len(out) != want:
                    sys.exit(2)
            else:
                if len(out) != want:
                    sys.exit(2)
                if hasattr(d, 'eof') and not d.eof:
                    sys.exit(2)
            open(sys.argv[2], 'wb').write(out)
            """
            let script = dir.appendingPathComponent("inflate.py")
            guard (try? py.write(to: script, atomically: true, encoding: .utf8)) != nil else { return nil }
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: pyPath)
            proc.arguments = [script.path, src.path, dst.path, "\(expected)"]
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            do {
                try proc.run(); proc.waitUntilExit()
            } catch { return nil }
            guard proc.terminationStatus == 0,
                  let out = try? Data(contentsOf: dst), out.count == expected else { return nil }
            return out
        }
        func readFile(_ f: FileRec) throws -> Data? {
            guard f.size > 0, let eoff = safeInt(f.eoff), let esz = safeInt(f.esz),
                  let plainSize = safeInt(f.size),
                  eoff >= blob, let end = safeAdd(eoff, esz), end <= fsize else { return nil }
            let slice = try exact(eoff..<end)
            let plain: Data?
            if f.codec == 0 {
                guard f.esz == f.size else { return nil }
                plain = slice
            } else if f.codec == 1 {
                plain = inflateZstd(slice, expectedSize: f.size)
            } else {
                return nil
            }
            guard let plain, plain.count == plainSize, Data(SHA256.hash(data: plain)) == f.sha else { return nil }
            return plain
        }
        // pack_nup.scan: no base ⇒ every update must be STANDALONE; else reject.
        // (Empty base records still count as "a base is present" for this gate.)
        let standaloneFlag: UInt8 = 1
        let bases = packages.filter { $0.kind == 0 }
        let updates = packages.filter { $0.kind == 1 }
        if bases.isEmpty {
            if updates.isEmpty || updates.contains(where: { ($0.flags & standaloneFlag) == 0 }) {
                return (nil, hasDLC, L.t("NUP has no base game (need base or standalone updates)",
                                         "в NUP нет базовой игры (нужен base или standalone updates)"))
            }
        }
        // pack_nup.tree_bytes: uncompressed size under a folder (skip dump-tool `.listing`).
        func treeBytes(_ dirIdx: UInt32) -> UInt64 {
            guard dirIdx != noDir, Int(dirIdx) < dirs.count else { return 0 }
            let d = dirs[Int(dirIdx)]
            var sum: UInt64 = 0
            for i in d.first..<(d.first + d.count) {
                let s = Int(slots[i])
                if s < ndirs {
                    sum += treeBytes(UInt32(s))
                } else {
                    let f = files[s - ndirs]
                    if f.name != ".listing" { sum += f.size }
                }
            }
            return sum
        }
        // Package meta → SaveDataOwnerId from NACP (pack_nup.nacp_ids / Package.meta); nil when absent/0/wrong size.
        // Matches shifted_meta + SPEC §5 type 2; never fall through to type-1 NPDM bytes.
        func nacpOwner(of p: Pkg) throws -> UInt64? {
            guard p.metaSize != 0,
                  let mo = safeInt(p.metaOff), let ms = Int(exactly: p.metaSize), ms > 0,
                  let mend = safeAdd(mo, ms), mend <= fsize else { return nil }
            let meta = try exact(mo..<mend)
            var recs: [UInt16: Data] = [:]
            var pos = 0
            while pos + 8 <= meta.count {
                let t = readU16(meta, pos)
                let n = Int(readU32(meta, pos + 4))
                pos += 8
                guard n >= 0, let end = safeAdd(pos, n), end <= meta.count else { return nil }
                if recs[t] == nil { recs[t] = meta.subdata(in: pos..<end) }
                pos = end
            }
            let nacpSize = 0x4000, ownerOff = 0x3078
            let tNACP: UInt16 = 2, tIcon: UInt16 = 3, tBuildID: UInt16 = 7
            func isImage(_ v: Data?) -> Bool {
                guard let v, v.count >= 2 else { return false }
                if v[0] == 0xFF, v[1] == 0xD8 { return true }
                return v.count >= 4 && v.starts(with: Data([0x89, 0x50, 0x4E, 0x47]))
            }
            // pack_nup.nacp_like: size 0x4000, not an image; META+valid ACI0 ⇒ NPDM, not NACP.
            func nacpLike(_ v: Data?) -> Bool {
                guard let v, v.count == nacpSize, !isImage(v) else { return false }
                if !v.starts(with: Data("META".utf8)) { return true }
                return programID(fromNPDM: v) == nil
            }
            // pack_nup.shifted_meta: nup PR #20 enum started at 0; prefer NACP/image evidence.
            let buildID = recs[tBuildID]
            let rule = recs[0] != nil || (buildID != nil && buildID!.count != 32)
            var shifted = rule
            for (test, at): ((Data?) -> Bool, UInt16) in [(nacpLike, tNACP), (isImage, tIcon)] {
                let low = test(recs[at &- 1]), spec = test(recs[at])
                if low != spec {
                    shifted = low
                    break
                }
            }
            var normalized = recs
            if shifted {
                normalized = Dictionary(uniqueKeysWithValues: recs.map { ($0.key &+ 1, $0.value) })
            }
            guard let control = normalized[tNACP], control.count == nacpSize else { return nil }
            let owner = readU64(control, ownerOff)
            return owner != 0 ? owner : nil
        }
        // pack_nup.scan: group by full Program ID from main.npdm (not low 12 bits);
        // include packages with readable NPDM even without `main` — check selected version after choice.
        // Empty bases (tree_bytes==0) are skipped before grouping; non-empty loose base without NPDM
        // attaches to the single program (pack_nup:284-295).
        // Owner search order = real + updates (base before update), independent of TOC order.
        struct ProgLayout {
            var pid: UInt64; var hex: String; var base: Pkg?; var vers: [UInt32: Pkg]
            var pkgs: [Pkg]  // ordered real-base then updates (+ loose at front after attach)
        }
        var byPID: [UInt64: ProgLayout] = [:]
        var looseBases: [Pkg] = []
        // pack_nup: `real = [k for k in bases if tree_bytes(k.root)]` then `for k in real + updates`.
        let realBases = bases.filter { treeBytes($0.root) > 0 }
        for p in realBases + updates {
            let npdmFile = (p.exefs != noDir) ? childFile(dirIdx: p.exefs, name: "main.npdm") : nil
            if npdmFile == nil {
                if p.kind == 0 { looseBases.append(p) }
                continue
            }
            guard let blob = try readFile(npdmFile!),
                  let pidHex = programID(fromNPDM: blob),
                  let raw = UInt64(pidHex, radix: 16) else {
                // Damaged NPDM: packer raises — reject the NUP.
                return (nil, hasDLC, L.t("NUP has damaged main.npdm", "в NUP повреждён main.npdm"))
            }
            var layout = byPID[raw] ?? ProgLayout(pid: raw, hex: pidHex, base: nil, vers: [:], pkgs: [])
            layout.pkgs.append(p)
            if p.kind == 0 {
                if layout.base != nil {
                    return (nil, hasDLC, L.t("NUP has multiple base packages for one program",
                                             "в NUP несколько base-пакетов одной программы"))
                }
                layout.base = p
            } else {
                if p.version == 0 {
                    return (nil, hasDLC, L.t("NUP update of version 0", "в NUP обновление версии 0"))
                }
                if layout.vers[p.version] != nil {
                    return (nil, hasDLC, L.t("NUP has duplicate update versions",
                                             "в NUP дублируются версии обновлений"))
                }
                layout.vers[p.version] = p
            }
            byPID[raw] = layout
        }
        guard !byPID.isEmpty else {
            return (nil, hasDLC, L.t("NUP has no loadable program (exefs/main.npdm)",
                                     "в NUP нет загружаемой программы (exefs/main.npdm)"))
        }
        if !looseBases.isEmpty {
            if byPID.count > 1 || looseBases.count > 1 {
                return (nil, hasDLC, L.t("NUP base without main.npdm among several programs",
                                         "base без main.npdm среди нескольких программ NUP"))
            }
            // Attach the single loose base (RomFS without NPDM) to the only program.
            // pack_nup inserts loose at the front of that program's package list before owner pick.
            // After attach, two bases of one program → reject (pack_nup:301-303).
            var only = byPID[byPID.keys.first!]!
            if only.base != nil {
                return (nil, hasDLC, L.t("NUP has multiple base packages for one program",
                                         "в NUP несколько base-пакетов одной программы"))
            }
            only.base = looseBases[0]
            only.pkgs.insert(looseBases[0], at: 0)
            byPID[only.pid] = only
        }
        // pack_nup.scan: programs of one NUP must share SaveDataOwnerId (else pid & ~0xFFF).
        // First non-nil nacp_ids along pkgs (real+updates order, loose at front).
        var owners = Set<UInt64>()
        for (pid, layout) in byPID {
            var hint: UInt64?
            for package in layout.pkgs {
                hint = try nacpOwner(of: package)
                if hint != nil { break }
            }
            owners.insert(hint ?? (pid & ~UInt64(0xFFF)))
        }
        if owners.count > 1 {
            return (nil, hasDLC, L.t("NUP packages of different applications",
                                     "в NUP пакеты разных приложений"))
        }
        // Distinct program indices (low 12 bits); default = highest index (pack_nup.scan).
        let indices = Dictionary(grouping: byPID.keys, by: { $0 & 0xFFF })
        if indices.values.contains(where: { $0.count > 1 }) {
            return (nil, hasDLC, L.t("NUP has two programs of the same index",
                                     "в NUP две программы с одним индексом"))
        }
        let bestIdx = indices.keys.max()!
        let bestPID = indices[bestIdx]!.first!
        let layout = byPID[bestPID]!
        // Select highest update version first, else base — then validate the chosen package.
        let selected: Pkg?
        if let maxVer = layout.vers.keys.max() {
            selected = layout.vers[maxVer]
        } else {
            selected = layout.base
        }
        guard let sel = selected, sel.exefs != noDir,
              childFile(dirIdx: sel.exefs, name: "main") != nil,
              childFile(dirIdx: sel.exefs, name: "main.npdm") != nil else {
            return (nil, hasDLC, L.t("NUP selected version incomplete (exefs/main + main.npdm)",
                                     "выбранная версия NUP неполная (exefs/main + main.npdm)"))
        }
        // pack_nup.romfs_of: selected's own RomFS, else the attached base's (nil-base → noDir, not true).
        let applicableRomFS: UInt32 = {
            if sel.romfs != noDir { return sel.romfs }
            if let b = layout.base, b.romfs != noDir { return b.romfs }
            return noDir
        }()
        if applicableRomFS == noDir {
            return (nil, hasDLC, L.t("NUP selected version has no romfs (own or base)",
                                     "у выбранной версии NUP нет romfs (своего или base)"))
        }
        return (layout.hex, hasDLC, nil)
    }

    static func nupHasEmbeddedDLC(_ path: String) -> Bool {
        guard let url = resolvedNUPFile(path) else { return false }
        return validateNUP(url).hasEmbeddedDLC
    }

    static func isNUPMagic(_ url: URL) -> Bool {
        validateNUP(resolvedNUPFile(url.path) ?? url).error == nil
    }

    static func titleIDFromName(_ name: String) -> String? {
        let pattern = #"\[([0-9A-Fa-f]{16})\]"#
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)),
              let r = Range(m.range(at: 1), in: name) else { return nil }
        return String(name[r]).uppercased()
    }

    /// Short content fingerprint for unrecognized NUP/dump work keys (no secrets).
    /// Directories include main.npdm bytes + child names/sizes so a replaced dump at the same path changes the key.
    static func contentTag(_ paths: [String]) -> String {
        var hasher = SHA256()
        for p in paths.sorted() {
            let url = URL(fileURLWithPath: p).standardizedFileURL
            hasher.update(data: Data(url.path.utf8))
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue,
               let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) {
                if let size = attrs[.size] as? NSNumber {
                    hasher.update(data: Data("\(size.int64Value)".utf8))
                }
                if let m = attrs[.modificationDate] as? Date {
                    hasher.update(data: Data("\(Int(m.timeIntervalSince1970))".utf8))
                }
                if url.pathExtension.lowercased() == "nup" {
                    var inner = SHA256()
                    if hashFileStreaming(url, into: &inner, expected: (attrs[.size] as? NSNumber)?.uint64Value) {
                        hasher.update(data: Data(inner.finalize()))
                    }
                }
            } else {
                hasher.update(data: Data("dir".utf8))
                hashDumpContents(url, into: &hasher)
            }
        }
        let digest = hasher.finalize()
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// Stream SHA-256 of a regular file in 256 KiB chunks (never `Data(contentsOf:)` whole file).
    @discardableResult
    private static func hashFileStreaming(_ url: URL, into hasher: inout SHA256, expected: UInt64? = nil) -> Bool {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? fh.close() }
        let chunk = 256 * 1024
        var total: UInt64 = 0
        do {
            while let data = try autoreleasepool(invoking: { try fh.read(upToCount: chunk) }), !data.isEmpty {
                hasher.update(data: data)
                total += UInt64(data.count)
            }
            return expected == nil || total == expected
        } catch { return false }
    }

    /// `pack_dump.exefs` / `Path.is_file()`: regular file, or visible symlink whose target is a regular file.
    private static func isVisibleRegularFile(_ url: URL) -> Bool {
        var lst = stat()
        guard lstat(url.path, &lst) == 0 else { return false }
        let kind = Int(lst.st_mode) & Int(S_IFMT)
        if kind == Int(S_IFREG) { return true }
        if kind == Int(S_IFLNK) {
            var st = stat()
            guard stat(url.path, &st) == 0 else { return false }
            return (Int(st.st_mode) & Int(S_IFMT)) == Int(S_IFREG)
        }
        return false
    }

    private static func hashDumpContents(_ folder: URL, into hasher: inout SHA256) {
        let fm = FileManager.default
        // R51/R53: hash ExeFS/RomFS like pack_dump (`Path.is_file()`), including symlink→regular-file.
        guard let enumerator = fm.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]) else { return }
        var entries: [(String, Int)] = []
        var contentPaths: [URL] = []
        while let item = enumerator.nextObject() as? URL {
            let rel = String(item.path.dropFirst(folder.path.count))
            if isVisibleRegularFile(item) {
                var st = stat()
                let size = (stat(item.path, &st) == 0) ? Int(st.st_size) : 0
                entries.append((rel, size))
                let lower = rel.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                // All files under any exefs/ tree + RomFS payloads (streamed, never whole-file load).
                if lower.contains("exefs/") || lower.hasPrefix("exefs/")
                    || lower.contains("romfs/") || lower.hasPrefix("romfs/") {
                    contentPaths.append(item)
                }
            } else {
                entries.append((rel, -1))
            }
        }
        for url in contentPaths.sorted(by: { $0.path < $1.path }) {
            hasher.update(data: Data(url.path.utf8))
            hashFileStreaming(url, into: &hasher)
        }
        for (rel, size) in entries.sorted(by: { $0.0 < $1.0 }) {
            hasher.update(data: Data(rel.utf8))
            hasher.update(data: Data("\(size)".utf8))
        }
    }
}

/// Flat symlink folder of selected base+update+DLC (nxnative scans one directory, does not recurse into DLC/).
enum NxNativePackages {
    /// Private per-run links directory (`0700`); register in `scratch` immediately after `mkdir` (before setAttributes).
    static func prepareLinks(base: String, update: String?, dlc: [String], work: String, scratch: BuildScratch) throws -> String {
        let fm = FileManager.default
        let workURL = URL(fileURLWithPath: work).standardizedFileURL
        try ensureNoSymlinkParents(workURL)
        let dir = workURL.appendingPathComponent("nsp-links-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        scratch.add(dir.path)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        var sources = [base]
        if let update { sources.append(update) }
        sources.append(contentsOf: dlc)
        var used = Set<String>() // lowercased names for APFS case-insensitive collisions
        for src in sources {
            let abs = URL(fileURLWithPath: src).standardizedFileURL.path
            let name = (abs as NSString).lastPathComponent
            var destName = name
            var n = 2
            while used.contains(destName.lowercased()) {
                destName = "\(n)-\(name)"; n += 1
            }
            used.insert(destName.lowercased())
            let dest = dir.appendingPathComponent(destName)
            try fm.createSymbolicLink(atPath: dest.path, withDestinationPath: abs)
        }
        return dir.path
    }

    /// Darwin mount aliases (`/var`→`/private/var`, `/tmp`, `/etc`) are not hostile work parents.
    private static let systemSymlinkAliases: Set<String> = [
        "/var", "/tmp", "/etc", "/private/var", "/private/tmp", "/private/etc"
    ]

    /// Refuse a symlinked `work` path or any existing ancestor up to (but not including) system aliases / `/`.
    /// Uses `lstat` so dangling symlinks (which `fileExists` skips) are still caught (R49).
    static func ensureNoSymlinkParents(_ url: URL) throws {
        var cur = url.standardizedFileURL
        while cur.path != "/" && !cur.path.isEmpty {
            if systemSymlinkAliases.contains(cur.path) { break }
            var st = stat()
            if lstat(cur.path, &st) == 0 {
                if (Int(st.st_mode) & Int(S_IFMT)) == Int(S_IFLNK) {
                    throw BuildError.message(L.t("refusing to use symlinked work parent: \(cur.path)",
                                                "отказ: родитель work — симлинк: \(cur.path)"))
                }
            }
            let parent = cur.deletingLastPathComponent()
            if parent.path == cur.path { break }
            cur = parent
        }
    }

    /// When update/DLC are separate Switch 1 packages, or base is a lone package file, use a flat links dir.
    /// NUP + external DLC must use `--aoc-dir` instead (see Builder).
    static func needsFlatDir(base: String, update: String?, dlc: [String]) -> Bool {
        let k = NxNativeInput.kind(base)
        if k == .nup || k == .dump { return false }
        if update != nil || !dlc.isEmpty { return true }
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: base, isDirectory: &isDir)
        return !isDir.boolValue && NxNativeInput.packageExts.contains((base as NSString).pathExtension.lowercased())
    }
}

/// JSONL progress from `build_ipa_from_nsp.py --progress json`.
/// Real `progress` / `stage_end` events omit `n` — keep k/n from the last valid `stage`.
enum NxNativeProgress {
    struct State {
        var progress: Double = 0
        var stageK: Int?
        var stageN: Int?
    }

    /// Apply one JSONL line; returns new absolute progress when it advances, else nil.
    static func apply(_ line: String, state: inout State) -> Double? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ev = obj["ev"] as? String else { return nil }
        let previous = state.progress
        var next = previous
        switch ev {
        case "stage":
            guard let k = intField(obj["k"]), let n = intField(obj["n"]), n > 0, k >= 1, k <= n else { return nil }
            state.stageK = k; state.stageN = n
            next = max(previous, min(0.95, (Double(k) - 0.5) / Double(n)))
        case "step":
            return nil
        case "progress":
            // R51: explicit invalid `k` (incl. Bool) rejects; fallback only when key is absent.
            let k: Int
            if obj.keys.contains("k") {
                guard let parsed = intField(obj["k"]) else { return nil }
                k = parsed
            } else {
                guard let sk = state.stageK else { return nil }
                k = sk
            }
            // Explicit invalid `n` rejects the event; fallback only when key is absent.
            let n: Int
            if obj.keys.contains("n") {
                guard let parsed = intField(obj["n"]) else { return nil }
                n = parsed
            } else {
                n = state.stageN ?? 0
            }
            guard n > 0, k >= 1, k <= n else { return nil }
            let frac = double(obj["frac"])
            let done = double(obj["done"])
            let total = double(obj["total"])
            let within: Double
            if let frac { within = min(max(frac, 0), 0.99) }
            else if let done, let total, total > 0 { within = min(done / total, 0.99) }
            else { within = 0 }
            next = max(previous, min(0.99, (Double(k) - 1 + within) / Double(n)))
        case "stage_end":
            guard let k = intField(obj["k"]) else { return nil }
            // If `"n"` is present but not a valid whole Int — reject the whole event (R49).
            let n: Int
            if obj.keys.contains("n") {
                guard let parsed = intField(obj["n"]) else { return nil }
                n = parsed
            } else {
                n = state.stageN ?? 0
            }
            guard n > 0, k >= 1, k <= n else { return nil }
            state.stageK = k
            next = max(previous, min(0.99, Double(k) / Double(n)))
            if obj["ok"] as? Bool == true, k >= n { next = max(next, 0.99) }
        default:
            return nil
        }
        if next > previous { state.progress = next; return next }
        return nil
    }

    /// Back-compat wrapper used by older call sites / tests.
    static func parseLine(_ line: String, previous: Double) -> Double? {
        var s = State(progress: previous)
        return apply(line, state: &s)
    }

    private static func isJSONBool(_ v: Any) -> Bool {
        // Prefer CFBoolean — bare `v is Bool` is true for many NSNumber integers via bridging.
        if let n = v as? NSNumber { return CFGetTypeID(n as CFTypeRef) == CFBooleanGetTypeID() }
        return v is Bool
    }

    private static func double(_ v: Any?) -> Double? {
        guard let v else { return nil }
        if isJSONBool(v) { return nil }
        if let d = v as? Double { return d }
        if let i = v as? Int { return Double(i) }
        if let n = v as? NSNumber { return n.doubleValue }
        return nil
    }

    /// Safe whole-integer decode for JSONL. Rejects Bool / CFBoolean, non-integers, and values
    /// outside the exact Double integer range (`|v| < 2^53`). Never uses `Double(Int.max)`.
    private static let maxExactDoubleInt: Int64 = 9_007_199_254_740_991 // 2^53 - 1

    private static func intField(_ v: Any?) -> Int? {
        guard let v else { return nil }
        if isJSONBool(v) { return nil }
        if let n = v as? NSNumber {
            if CFGetTypeID(n as CFTypeRef) == CFBooleanGetTypeID() { return nil }
            let d = n.doubleValue
            // Strict: whole number strictly inside exact Double integer range.
            guard d.truncatingRemainder(dividingBy: 1) == 0,
                  d > Double(-maxExactDoubleInt - 1),
                  d < Double(maxExactDoubleInt + 1),
                  abs(d) <= Double(maxExactDoubleInt) else { return nil }
            let i64 = Int64(d)
            guard Double(i64) == d, let i = Int(exactly: i64) else { return nil }
            // Round-trip through NSNumber must not have been a Bool-like 0/1 with bool type (handled above).
            return i
        }
        if let i = v as? Int {
            guard abs(i) <= Int(maxExactDoubleInt) else { return nil }
            return i
        }
        if let i64 = v as? Int64 {
            guard abs(i64) <= maxExactDoubleInt, let i = Int(exactly: i64) else { return nil }
            return i
        }
        return nil
    }
}

/// Validated `KEY=VALUE` env-file body for nxnative `--env-file`.
enum NxNativeEnvFile {
    static let maxKeyLen = 128
    static let maxLineBytes = 4096  // launcher.c reads whole KEY=VALUE\n into a 4096-byte buffer
    static let maxPairs = 256
    /// Separators rejected in keys/values: C0 newlines + Python `str.splitlines()` extras (VT/FF/FS/GS/RS).
    private static let lineSeps: Set<UnicodeScalar> = [
        "\n", "\r", "\0", "\u{0085}", "\u{2028}", "\u{2029}",
        "\u{000B}", "\u{000C}", "\u{001C}", "\u{001D}", "\u{001E}"
    ]

    static func validateAndSerialize(_ env: [String: String]) throws -> String {
        // `\A…\z` — full-string match; `$` would allow a trailing LF in the key.
        let keyRe = try! NSRegularExpression(pattern: "\\A[A-Za-z_][A-Za-z0-9_]*\\z")
        guard env.count <= maxPairs else {
            throw BuildError.message(L.t("too many env-file entries", "слишком много переменных в env-file"))
        }
        var lines: [String] = []
        for key in env.keys.sorted() {
            let value = env[key] ?? ""
            let keyRange = NSRange(key.startIndex..., in: key)
            guard key.utf8.count <= maxKeyLen,
                  keyRange.length == (key as NSString).length,
                  keyRe.numberOfMatches(in: key, options: [], range: keyRange) == 1,
                  !containsLineSeparator(key) else {
                throw BuildError.message(L.t("invalid env-file variable name: \(key)", "неверное имя переменной env-file: \(key)"))
            }
            if containsLineSeparator(value) {
                throw BuildError.message(L.t("invalid env-file value for \(key)", "неверное значение env-file для \(key)"))
            }
            let line = "\(key)=\(value)\n"
            guard line.utf8.count < maxLineBytes else {
                throw BuildError.message(L.t("invalid env-file value for \(key)", "неверное значение env-file для \(key)"))
            }
            lines.append("\(key)=\(value)")
        }
        return lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")
    }

    private static func containsLineSeparator(_ s: String) -> Bool {
        s.unicodeScalars.contains { lineSeps.contains($0) }
    }

    /// Create `0700` dir, register in scratch, then create the file with mode `0600` from the first byte
    /// (`open(O_CREAT|O_EXCL|O_WRONLY, 0600)` — never world-readable even briefly).
    static func writeTemporary(_ env: [String: String], scratch: BuildScratch) throws -> String {
        let body = try validateAndSerialize(env)
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("nt-env-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        scratch.add(dir.path)
        let file = dir.appendingPathComponent("nativetactics-env.txt")
        let path = file.path
        let fd = open(path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
        guard fd >= 0 else {
            throw BuildError.message(L.t("could not create env-file", "не удалось создать env-file"))
        }
        defer { close(fd) }
        let bytes = Array(body.utf8)
        var written = 0
        while written < bytes.count {
            let n = bytes.withUnsafeBufferPointer { buf -> Int in
                write(fd, buf.baseAddress!.advanced(by: written), bytes.count - written)
            }
            if n < 0 {
                throw BuildError.message(L.t("could not write env-file", "не удалось записать env-file"))
            }
            written += n
        }
        return path
    }
}

/// Scratch paths created for one build (links dir, env file) — always cleaned up.
final class BuildScratch {
    var paths: [String] = []
    func add(_ p: String?) { if let p { paths.append(p) } }
    func cleanup() {
        let fm = FileManager.default
        for p in paths.reversed() {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: p, isDirectory: &isDir) {
                // env file lives in a private dir — remove the parent UUID dir when possible
                let url = URL(fileURLWithPath: p)
                if url.lastPathComponent == "nativetactics-env.txt" {
                    try? fm.removeItem(at: url.deletingLastPathComponent())
                } else {
                    try? fm.removeItem(atPath: p)
                }
            }
        }
        paths.removeAll()
    }
    deinit { cleanup() }
}

/// Read-only structural + optional `nxnative --check` for nxnative Mac apps (never runs a launcher without --check support).
enum NxNativeVerify {
    /// Explain a failed check for a known game with a relative, fixed path.
    /// This does not grant permission to update or open an app.
    static func componentIssue(app: String, knownEngine: String?) -> String? {
        guard knownEngine == "nxnative" || isNxNativeApp(app) else { return nil }
        func unreadable(_ relative: String) -> String {
            L.t("The game cannot use \(relative). Restore the app or rebuild it from the original files.",
                "Игра не может использовать \(relative). Восстановите приложение или пересоберите его из исходных файлов.")
        }
        guard let contents = bundleContents(app) else { return unreadable("Contents") }
        guard let info = infoPlist(app), info["CFBundleExecutable"] as? String == "nxnative",
              validTitleID(from: info) != nil else { return unreadable("Contents/Info.plist") }
        for name in ["nxnative", "dmhost"] {
            let path = contents + "/MacOS/" + name
            if containedPath(path, in: contents) == nil || !isRegularExecutable(path) {
                return unreadable("Contents/MacOS/" + name)
            }
        }
        return nil
    }

    /// Marker present only in NT-patched / derived launchers that honour early `--check`.
    static let checkSupportMarker = "check: ok name="

    static func isNxNativeApp(_ app: String) -> Bool {
        guard let info = infoPlist(app) else { return false }
        let exe = info["CFBundleExecutable"] as? String
        return exe == "nxnative" && validTitleID(from: info) != nil
    }

    static func infoPlist(_ app: String) -> [String: Any]? {
        guard let contents = bundleContents(app),
              let plist = containedPath(contents + "/Info.plist", in: contents),
              isRegularPath(plist) else { return nil }
        let url = URL(fileURLWithPath: plist)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    /// Derived launcher requires `DMTitleID` as a String of exactly 16 ASCII hex digits in the **original**
    /// string (before any `uppercased()`), so U+FB00 etc. cannot expand into ASCII hex (R49).
    static func validTitleID(from info: [String: Any]) -> String? {
        guard let s = info["DMTitleID"] as? String else { return nil }
        guard s.utf8.count == 16 else { return nil }
        let asciiHex = CharacterSet(charactersIn: "0123456789abcdefABCDEF")
        for u in s.unicodeScalars {
            guard asciiHex.contains(u) else { return nil }
        }
        let v = s.uppercased()
        guard v.count == 16, v != "0000000000000000" else { return nil }
        return v
    }

    static func supportsCheck(_ launcher: String) -> Bool {
        guard let fh = try? FileHandle(forReadingFrom: URL(fileURLWithPath: launcher)) else { return false }
        defer { try? fh.close() }
        // Scan up to 4 MiB for the marker (Mach-O string table).
        let chunk = fh.readData(ofLength: 4 * 1024 * 1024)
        return String(decoding: chunk, as: UTF8.self).contains(checkSupportMarker)
            || chunk.range(of: Data(checkSupportMarker.utf8)) != nil
    }

    static func isRegularExecutable(_ path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        let mode = Int(st.st_mode)
        guard (mode & Int(S_IFMT)) == Int(S_IFREG) else { return false }
        return access(path, X_OK) == 0
    }

    private static func isRegularPath(_ path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        return (Int(st.st_mode) & Int(S_IFMT)) == Int(S_IFREG)
    }

    /// Regular file reachable for reading (`launcher.c` checks `access(..., R_OK)`).
    private static func isReadableRegularPath(_ path: String) -> Bool {
        isRegularPath(path) && access(path, R_OK) == 0
    }

    private static func canonicalPath(_ path: String) -> String? {
        guard !path.utf8.contains(0), let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(validatingUTF8: resolved)
    }

    private static func bundleContents(_ app: String) -> String? {
        guard let root = canonicalPath(app) else { return nil }
        let contents = root + "/Contents"
        var info = stat()
        guard lstat(contents, &info) == 0, (Int(info.st_mode) & Int(S_IFMT)) == Int(S_IFDIR) else {
            return nil
        }
        return contents
    }

    private static func containedPath(_ path: String, in contents: String) -> String? {
        guard let resolved = canonicalPath(path), resolved.hasPrefix(contents + "/") else { return nil }
        return resolved
    }

    /// Library admission: dmhost + non-empty (romfs.img|romfs/) + dm/ directory.
    static func hasGameFiles(app: String) -> String? {
        let fm = FileManager.default
        guard let contents = bundleContents(app) else { return "missing or invalid Contents directory" }
        let macOS = contents + "/MacOS"
        let res = contents + "/Resources"
        let host = (macOS as NSString).appendingPathComponent("dmhost")
        guard containedPath(host, in: contents) != nil, isRegularExecutable(host) else {
            return "missing/non-exec Contents/MacOS/dmhost"
        }
        // pack_app now writes GameData directly, without a Resources symlink.
        // As in launcher.c, an image takes precedence over either directory.
        // Keep validating an old Resources alias when both image paths exist.
        let bundled = "PlugIns/GameData.bundle/Contents/Resources"
        var hasImage = false
        for root in [bundled, "Resources"] {
            let relative = root + "/romfs.img"
            let file = contents + "/" + relative
            var image = stat()
            if lstat(file, &image) != 0 {
                if errno == ENOENT { continue }
                return "cannot inspect Contents/\(relative)"
            }
            guard let path = containedPath(file, in: contents),
                  stat(path, &image) == 0,
                  (Int(image.st_mode) & Int(S_IFMT)) == Int(S_IFREG), image.st_size > 0 else {
                return "invalid or external Contents/\(relative)"
            }
            hasImage = true
        }
        var isDir: ObjCBool = false
        if !hasImage {
            var romfsDir = contents + "/" + bundled + "/romfs"
            var directory = stat()
            if lstat(romfsDir, &directory) != 0 && errno == ENOENT {
                romfsDir = res + "/romfs"
            }
            guard let path = containedPath(romfsDir, in: contents),
                  fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue,
                  let kids = try? fm.contentsOfDirectory(atPath: path), !kids.isEmpty else {
                return "missing, empty or external romfs in GameData.bundle or Contents/Resources"
            }
        }
        let dm = (res as NSString).appendingPathComponent("dm")
        guard containedPath(dm, in: contents) != nil,
              fm.fileExists(atPath: dm, isDirectory: &isDir), isDir.boolValue else {
            return "missing or external Contents/Resources/dm"
        }
        return nil
    }

    /// Full static structure before optional --check — aligned with C11 `launcher.c` + `nt_launcher_check.h`.
    /// Checks the module inventory for complete ARM64 pairs or ARM32 quartets.
    /// Requires either `DMRequiredModules` or the legacy floor (`main`+`sdk`, Mario also `subsdk0`).
    static func staticCheck(app: String, expectedTitleID: String? = nil) -> String? {
        if let err = hasGameFiles(app: app) { return err }
        guard let contents = bundleContents(app) else { return "missing or invalid Contents directory" }
        let macOS = contents + "/MacOS"
        let res = contents + "/Resources"
        let launcher = (macOS as NSString).appendingPathComponent("nxnative")
        guard containedPath(launcher, in: contents) != nil, isRegularExecutable(launcher) else {
            return "missing/non-exec Contents/MacOS/nxnative"
        }
        let dm = (res as NSString).appendingPathComponent("dm")
        guard let info = infoPlist(app), let tid = validTitleID(from: info) else {
            return "Info.plist missing valid 16-hex DMTitleID String"
        }
        if let expected = expectedTitleID?.uppercased(), !expected.isEmpty, expected != "0000000000000000", expected != tid {
            return "DMTitleID \(tid) != expected \(expected)"
        }
        // launcher.c: DMModuleFiles required, non-empty CFArray of basenames.
        guard let inventory = info["DMModuleFiles"] else {
            return "missing DMModuleFiles inventory"
        }
        guard let mods = inventory as? [String], !mods.isEmpty, Set(mods).count == mods.count else {
            return "invalid DMModuleFiles inventory"
        }
        let declared = Set(mods)
        let arm32 = declared.contains("main.bin")
        let arm32Suffixes = [".tr.bin", ".tr.idx", ".fixups.tsv", ".bin"]
        let suffixes = arm32 ? arm32Suffixes : [".patched.bin", ".fixups.tsv"]
        var moduleBases = Set<String>()
        for name in mods {
            guard !name.isEmpty, name != ".", name != "..", !name.contains("/"),
                  !name.hasPrefix("."), !name.contains(".."), !name.utf8.contains(0) else {
                return "invalid DMModuleFiles entry"
            }
            let path = (dm as NSString).appendingPathComponent(name)
            guard isReadableRegularPath(path) else {
                return "missing or unreadable DMModuleFiles file dm/\(name)"
            }
            if name.hasSuffix(".patched.bin") && arm32 {
                return "DMModuleFiles mixes ARM32 and ARM64 modules"
            }
            if !arm32, let suffix = arm32Suffixes.first(where: { name.hasSuffix($0) }),
               suffix != ".fixups.tsv", !name.hasSuffix(".patched.bin") {
                return "DMModuleFiles mixes ARM32 and ARM64 modules"
            }
            if let suffix = suffixes.first(where: { name.hasSuffix($0) }) {
                moduleBases.insert(String(name.dropLast(suffix.count)))
            }
        }
        let mainFiles = suffixes.map { "main" + $0 }
        guard declared.isSuperset(of: mainFiles) else {
            return "DMModuleFiles must include " + mainFiles.joined(separator: " + ")
        }
        for module in moduleBases {
            if !declared.isSuperset(of: suffixes.map({ module + $0 })) {
                return "missing declared DMModuleFiles \(arm32 ? "quartet" : "pair") for dm/\(module)"
            }
        }
        if let required = info["DMRequiredModules"] {
            guard let req = required as? [String], !req.isEmpty else {
                return "invalid DMRequiredModules"
            }
            for module in req {
                guard moduleBases.contains(module) else {
                    return "DMRequiredModules missing module \(module)"
                }
            }
        } else {
            // nt_launcher_check.h legacy floor when DMRequiredModules is absent.
            var floor = ["main", "sdk"]
            if tid == "010067300059A000" { floor.append("subsdk0") }
            for module in floor {
                guard moduleBases.contains(module) else {
                    return "missing required module \(module) (launcher floor)"
                }
            }
        }
        return nil
    }

    /// Returns nil on success, or an error message. Never spawns a launcher that lacks `--check` support.
    static func check(app: String, expectedTitleID: String? = nil, onLine: ((String) -> Void)? = nil) -> String? {
        if let err = staticCheck(app: app, expectedTitleID: expectedTitleID) { return err }
        onLine?("codesign --verify --deep --strict")
        if Sh.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", app], onLine: onLine) != 0 {
            return "codesign --verify --deep --strict failed"
        }
        let launcher = (app as NSString).appendingPathComponent("Contents/MacOS/nxnative")
        guard supportsCheck(launcher) else {
            onLine?("nxnative --check skipped (launcher has no read-only --check marker; static+codesign OK)")
            return nil
        }
        onLine?("nxnative --check (read-only)")
        let rc = Sh.run([launcher, "--check"], onLine: onLine)
        if rc != 0 { return "nxnative --check failed (rc=\(rc))" }
        return nil
    }
}

/// Save / log locations for library UI (path construction only — never creates or mutates user data).
enum GameDataPaths {
    enum EngineKind: String { case macnativegames, nxnative, unknown }

    static func engine(of entry: LibraryEntry) -> EngineKind {
        if let e = entry.engine {
            if e == "nxnative" { return .nxnative }
            if e == "macnativegames" || e == "SwitchToMac" || e == "NativeTactics" { return .macnativegames }
        }
        if NxNativeVerify.isNxNativeApp(entry.path) { return .nxnative }
        return .macnativegames
    }

    /// Prefer DM_SAVE from the app's bundled env when present; else active nxnative / legacy trees (portable-aware).
    static func saveDirectory(for entry: LibraryEntry) -> URL? {
        guard let tid = entry.titleID, tid.count == 16 else { return nil }
        if let custom = dmEnvValue("DM_SAVE", from: entry.path, titleID: tid) {
            return anchorPath(custom, relativeTo: Paths.nxNativeDataRoot.appendingPathComponent(tid, isDirectory: true))
        }
        switch engine(of: entry) {
        case .nxnative:
            return Paths.nxNativeDataRoot.appendingPathComponent("\(tid)/save", isDirectory: true)
        case .macnativegames, .unknown:
            return Paths.support.appendingPathComponent("games/\(tid)", isDirectory: true)
        }
    }

    /// Atmosphère cheats folder for an `nxnative` game (`<nxNativeDataRoot>/<TID>/cheats`, or `DM_CHEATS`/`DM_ROOT`).
    static func cheatsDirectory(for entry: LibraryEntry) -> URL? {
        guard engine(of: entry) == .nxnative, let tid = entry.titleID, tid.count == 16 else { return nil }
        let titleRoot = Paths.nxNativeDataRoot.appendingPathComponent(tid, isDirectory: true)
        if let rawCheats = dmEnvValue("DM_CHEATS", from: entry.path, titleID: tid) {
            return anchorPath(rawCheats, relativeTo: titleRoot)
        }
        if let rawRoot = dmEnvValue("DM_ROOT", from: entry.path, titleID: tid) {
            return anchorPath(rawRoot, relativeTo: titleRoot).appendingPathComponent("cheats", isDirectory: true)
        }
        return titleRoot.appendingPathComponent("cheats", isDirectory: true)
    }

    /// First 16 hex characters (uppercased) of the main NSO Build ID from `Contents/Resources/dm/main.fixups.tsv`.
    static func mainBuildID(forAppPath appPath: String) -> String? {
        let fixups = URL(fileURLWithPath: appPath).appendingPathComponent("Contents/Resources/dm/main.fixups.tsv")
        guard let text = try? String(contentsOf: fixups, encoding: .utf8) else { return nil }
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("# BUILD_ID") else { continue }
            let parts = line.split(whereSeparator: { $0 == "\t" || $0 == " " })
            if let hex = parts.last, hex.count >= 16 {
                let id = String(hex.prefix(16)).uppercased()
                if id.allSatisfy(\.isHexDigit) { return id }
            }
        }
        return nil
    }

    static func logFile(for entry: LibraryEntry) -> URL? {
        guard let tid = entry.titleID, tid.count == 16 else { return nil }
        let home = FileManager.default.homeDirectoryForCurrentUser
        switch engine(of: entry) {
        case .nxnative:
            return home.appendingPathComponent("Library/Logs/nxnative/\(tid).log")
        case .macnativegames, .unknown:
            return home.appendingPathComponent("Library/Logs/NativeTactics/\(tid).log")
        }
    }

    private static func anchorPath(_ raw: String, relativeTo base: URL) -> URL {
        let expanded = (raw as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") {
            return URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
        }
        return URL(fileURLWithPath: expanded, isDirectory: true, relativeTo: base).standardizedFileURL
    }

    private static func dmEnvValue(_ key: String, from app: String, titleID: String) -> String? {
        let prefix = "\(key)="
        let playerEnv = Paths.nxNativeDataRoot.appendingPathComponent("\(titleID)/env.txt")
        let appURL = URL(fileURLWithPath: app)
        let bundleCandidates = [
            "Contents/Resources/dm/env.txt",
            "Contents/Resources/env.txt",
            "Contents/Resources/nativetactics-env.txt",
            "Contents/Resources/launcher.json"
        ].map { appURL.appendingPathComponent($0) }

        for url in [playerEnv] + bundleCandidates {
            guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) else { continue }
            for line in text.split(whereSeparator: \.isNewline) {
                if line.hasPrefix(prefix) {
                    let v = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                    if !v.isEmpty { return v }
                }
            }
            if url.pathExtension == "json",
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let env = obj["env"] as? [String: String], let v = env[key], !v.isEmpty {
                return v
            }
        }
        return nil
    }
}
