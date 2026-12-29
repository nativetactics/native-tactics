import CryptoKit
import Foundation
import Darwin

/// Versioned, deterministic build-composition receipt stored at
/// `Contents/Resources/dm/build_receipt.json` and sealed by the app's final `codesign`.
///
/// Design invariants:
/// - Zero absolute user paths, timestamps, secrets, or game-asset payloads.
/// - Never hashes multi-gigabyte archives (`romfs.img`, `b-<chain>.img`, `*.mtl4a`).
/// - Distinguishes actual build outputs from unavailable/unverified fields.
/// - On fast host updates, never attributes new host provenance to untouched shaders/guest/PSO stages.
struct BuildReceipt: Codable, Equatable {
    static let currentSchemaVersion = 2
    static let relativePath = "Contents/Resources/dm/build_receipt.json"

    struct HostProvenance: Codable, Equatable {
        let upstreamSHA: String?
        let engineKitID: String?
        let patchRecipe: String?
        let hostProfileSHA256: String?
        let gameProfileSHA256: String?
        let globalGamePySHA256: String?
        let dmhostSHA256: String?
        // Optional for pre-table builds. Prevent a missing table and stripped
        // plist markers from being mistaken for a valid legacy installation.
        var runtimeProfileSHA256: String?
    }

    struct ProgramEntry: Codable, Equatable {
        let index: Int
        let programID: String? // DM_PROGRAM may be a route index, not a title ID.
        let shaderBankKind: String?
        let explicitPSOBundle: Bool?
        let programTableSHA256: String?
        let shaderMapSHA256: String?
        let shaderFactsSHA256: String?
        let hasGLShaders: Bool
    }

    struct GuestProvenance: Codable, Equatable {
        let upstreamSHA: String?
        let patchRecipe: String?
        let programs: [ProgramEntry]
        let addonCount: Int
        let addonNameDigests: [String]
        let programProfileHashes: [String: String]
    }

    struct ShaderProvenance: Codable, Equatable {
        let dmshChain: String?
        let translatorSHA256: String?
        let abiHeaderSHA256: String?
        let shaderBankKind: String // "img" | "dir" | "none"
        let hasGLShaders: Bool
    }

    struct PSOProvenance: Codable, Equatable {
        let present: Bool
        let targetGPU: String?
        let metalToolchain: String?
        let prebuiltDepth: String?
        let prebuiltPairsHash: String?
        let baseArchiveCount: Int
        let prewarmFilesCount: Int
        let prewarmPipelinesCount: Int?
        let keysFormats: [String]
        let keysCount: Int
        let keysBindCount: Int
        let keysBindValidCount: Int? // nil if any bindings require verification outside this metadata reader.
        var archivePlatform: String?
        var archiveTargetOS: String?
        var prebuiltPairsCount: Int?
        var basePipelines: Int?
        var restPipelines: Int?
        var computePipelines: Int?
        var prewarmOSBuild: String?
        var archiveIndexes: [String: String]? // actual archive name -> header magic or "none"
        var bindingNames: [String]?
        var indexSHA256: [String: String]?
        var tableSHA256: [String: String]?
    }

    let schemaVersion: Int
    /// Records provenance only. This field never authorizes reuse of an artifact.
    let completeness: String
    let titleID: String
    let gameVersion: String?
    let targetOSMin: String?
    let host: HostProvenance
    let guest: GuestProvenance?
    let shaders: ShaderProvenance?
    let pso: PSOProvenance?
    let missingOrUnverified: [String]
}

struct BuildReceiptEngineContext {
    let upstreamSHA: String?
    let engineKitID: String?
    let patchRecipe: String?
    let hostProfileSHA256: String?
    let engineRoot: URL?
    // Optional verified build profile binding for all program indices, including index zero.
    var programIDsByIndex: [Int: String]?
}

enum BuildReceiptReadResult: Equatable {
    case legacyMissing
    case valid(BuildReceipt)
    case unsupportedSchema(Int)
    case corrupt(String)
    case mismatch([String])
}

enum BuildReceiptError: Error, LocalizedError {
    case missingTitleID
    case cannotUpgradeContradictoryReceipt(String)
    case ioFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingTitleID: return "Info.plist is missing a valid DMTitleID"
        case .cannotUpgradeContradictoryReceipt(let r): return "Refusing to overwrite contradictory receipt: \(r)"
        case .ioFailed(let r): return "Receipt I/O failed: \(r)"
        }
    }
}

final class BuildReceiptMetrics {
    var bytesRead: Int64 = 0
    var filesHashed: Int = 0
}

enum BuildReceiptStore {
    static func receiptURL(in app: URL) -> URL {
        app.appendingPathComponent(BuildReceipt.relativePath)
    }

    static func partialURL(in app: URL) -> URL {
        receiptURL(in: app).appendingPathExtension("partial")
    }

    // MARK: - Compact Hashing (never reads multi-GB romfs/shader/mtl4a payloads)

    private static func withRegular<T>(_ file: URL, max: Int, _ body: (FileHandle, Int) throws -> T?) -> T? {
        var path = file.standardizedFileURL.path
        guard path == file.resolvingSymlinksInPath().path, !file.path.utf8.contains(0),
              !file.path.split(separator:"/").contains("..") else { return nil }
        // Foundation shortens /private/var to /var for the staged build.
        // Expand only the two known, root-owned macOS temporary aliases,
        // retaining O_NOFOLLOW_ANY on every component of the physical path.
        for alias in ["/var", "/tmp"] where path.hasPrefix(alias + "/") {
            var link = stat()
            guard lstat(alias,&link) == 0, link.st_uid == 0, link.st_mode & S_IFMT == S_IFLNK,
                  let target = try? FileManager.default.destinationOfSymbolicLink(atPath:alias),
                  target == "private" + alias || target == "/private" + alias else { return nil }
            path = "/private" + path
        }
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var a = stat(), b = stat(), linked = stat()
        guard fstat(fd, &a) == 0, a.st_mode & S_IFMT == S_IFREG,
              a.st_size >= 0, a.st_size <= max else { return nil }
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        guard let value = try? body(h, Int(a.st_size)),
              fstat(fd, &b) == 0, a.st_size == b.st_size,
              a.st_ctimespec.tv_sec == b.st_ctimespec.tv_sec,
              a.st_ctimespec.tv_nsec == b.st_ctimespec.tv_nsec,
              lstat(path, &linked) == 0, linked.st_dev == b.st_dev, linked.st_ino == b.st_ino,
              linked.st_size == b.st_size, linked.st_ctimespec.tv_sec == b.st_ctimespec.tv_sec,
              linked.st_ctimespec.tv_nsec == b.st_ctimespec.tv_nsec else { return nil }
        return value
    }

    private struct HashedFile {
        let size: Int
        let prefix: Data
        let digest: String
    }

    private static func hashedFile(_ url: URL, metrics: BuildReceiptMetrics?, maxBytes: Int,
                                   prefixCount: Int = 0) -> HashedFile? {
        withRegular(url, max:maxBytes) { h, size in
            var hasher=SHA256(), remaining=size
            var prefix=Data()
            guard size>0, prefixCount>=0, prefixCount<=8, size>=prefixCount else { return nil }
            while remaining>0 {
                guard let chunk=try h.read(upToCount:min(remaining,65536)), !chunk.isEmpty else { return nil }
                remaining-=chunk.count
                if prefix.count<prefixCount { prefix.append(contentsOf:chunk.prefix(prefixCount-prefix.count)) }
                metrics?.bytesRead+=Int64(chunk.count)
                hasher.update(data:chunk)
            }
            metrics?.filesHashed+=1
            let digest=hasher.finalize().map { String(format:"%02x",$0) }.joined()
            return HashedFile(size:size,prefix:prefix,digest:digest)
        }
    }

    private static func sha256File(_ url: URL, metrics: BuildReceiptMetrics? = nil, maxBytes: Int = 256 << 20) -> String? {
        hashedFile(url,metrics:metrics,maxBytes:maxBytes)?.digest
    }

    private static func readSmallData(_ url: URL, maxBytes: Int = 2 << 20, metrics: BuildReceiptMetrics? = nil) -> Data? {
        withRegular(url, max: maxBytes) { h, size in
            guard size > 0 else { return nil }
            var data=Data()
            data.reserveCapacity(size)
            while data.count<size {
                guard let part=try h.read(upToCount:min(65536,size-data.count)), !part.isEmpty else { return nil }
                data.append(part)
            }
            metrics?.bytesRead += Int64(size)
            return data
        }
    }

    static func runtimeTable(_ url: URL) -> Data? {
        readSmallData(url, maxBytes:16 << 20)
    }

    private static func readPlist(in app: URL, metrics: BuildReceiptMetrics? = nil) -> [String: Any]? {
        let url = app.appendingPathComponent("Contents/Info.plist")
        guard let data = readSmallData(url, metrics: metrics),
              let obj = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return nil
        }
        return obj
    }

    private static func validTitleID(_ raw: String?) -> String? {
        guard let s = raw?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
              s.count == 16,
              s.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) || ("A"..."F").contains($0) }) else {
            return nil
        }
        return s
    }

    // MARK: - Actual Bundle Inspection

    private static func mslRoot(in app: URL) -> URL? {
        let fm = FileManager.default
        let primary = app.appendingPathComponent("Contents/PlugIns/ShaderLibraries.bundle/Contents/Resources/msl", isDirectory: true)
        if fm.fileExists(atPath: primary.path) { return primary }
        let legacy = app.appendingPathComponent("Contents/Resources/msl", isDirectory: true)
        if fm.fileExists(atPath: legacy.path) { return legacy }
        return nil
    }

    private static func psoRoot(in app: URL) -> URL? {
        let fm = FileManager.default
        let primary = app.appendingPathComponent("Contents/PlugIns/PipelineArchive.bundle/Contents/Resources/pso", isDirectory: true)
        if fm.fileExists(atPath: primary.path) { return primary }
        let legacy = app.appendingPathComponent("Contents/Resources/pso", isDirectory: true)
        if fm.fileExists(atPath: legacy.path) { return legacy }
        return nil
    }

    private static func aocRoot(in app: URL) -> URL? {
        let fm = FileManager.default
        let primary = app.appendingPathComponent("Contents/PlugIns/AddOnContent.bundle/Contents/Resources/aoc", isDirectory: true)
        if fm.fileExists(atPath: primary.path) { return primary }
        let legacy = app.appendingPathComponent("Contents/Resources/aoc", isDirectory: true)
        if fm.fileExists(atPath: legacy.path) { return legacy }
        return nil
    }

    private static func fileSize(_ url: URL) -> Int? {
        guard url.standardizedFileURL.path == url.resolvingSymlinksInPath().path,
              let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              v.isRegularFile == true else { return nil }
        return v.fileSize
    }

    private static func tableData(_ url: URL, metrics: BuildReceiptMetrics?) -> Data? {
        guard let n = fileSize(url), n > 0, n <= 2 * 1024 * 1024,
              let data = readSmallData(url, maxBytes: n, metrics: metrics), data.count == n else { return nil }
        return data
    }

    private static let routesKey = "DMProgramIDsByIndexV1"

    private static func inspectPrograms(in app: URL, titleID: String, plist: [String: Any],
                                        ids: [Int: String]?, metrics: BuildReceiptMetrics?,
                                        fullBuild: Bool = false) throws -> (entries: [BuildReceipt.ProgramEntry], numeric: Bool) {
        let fm = FileManager.default
        let dm = app.appendingPathComponent("Contents/Resources/dm")
        let msl = mslRoot(in: app)
        let table = dm.appendingPathComponent("programs.tsv")
        let sealed = plist["DMNVNTablesV1"] as? [String: String]
        let bad = BuildReceiptError.ioFailed("guest.programs: missing or inconsistent metadata")
        guard plist["DMNVNTablesV1"] == nil || sealed != nil else { throw bad }
        var rows: [Int: [String: String]] = [:]
        var tableHash: String?
        if fm.fileExists(atPath: table.path) || sealed?["programs.tsv"] != nil {
            guard let data = tableData(table, metrics: metrics), let text = String(data: data, encoding: .utf8) else { throw bad }
            tableHash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            if let sealed, sealed["programs.tsv"] != tableHash { throw bad }
            for line in text.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
                let cols = line.split(separator: "\t", omittingEmptySubsequences: false)
                guard let first = cols.first, let i = Int(first), i >= 0, String(i) == first, rows[i] == nil else { throw bad }
                var env: [String: String] = [:]
                for field in cols.dropFirst() {
                    let kv = field.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                    guard kv.count == 2, !kv[0].isEmpty,
                          env.updateValue(String(kv[1]), forKey: String(kv[0])) == nil else { throw bad }
                }
                rows[i] = env
            }
        } else {
            rows[0] = [:]
        }
        let indices = Array(0..<rows.count)
        guard !indices.isEmpty, rows.keys.sorted() == indices, ids == nil || ids?.keys.sorted() == indices else { throw bad }
        let numeric = rows.contains { i, env in i != 0 && env["DM_PROGRAM"] == String(i) }
        var bindings = ids
        // A fresh build must derive every binding from the pinned build profiles.
        // On later reads the sealed map is independent of the receipt and of any newer host.
        if let stored = plist[routesKey] {
            guard numeric, !fullBuild || ids != nil, let map = stored as? [String: String],
                  map.count == rows.count, map.count <= 256 else { throw bad }
            var recorded = [Int: String]()
            for i in indices {
                guard let id = map[String(i)] else { throw bad }
                recorded[i] = id
            }
            guard ids == nil || ids == recorded else { throw bad }
            bindings = recorded
        }
        var entries: [BuildReceipt.ProgramEntry] = []
        var mapPaths = Set<String>()
        var seenIDs = Set<String>()
        for i in indices {
            guard let env = rows[i] else { throw bad }
            let sub = i == 0 ? "" : "/p\(i)"
            let map = (i == 0 ? "" : "p\(i)/") + "shader_map.tsv"
            mapPaths.insert(map)
            let raw = env["DM_PROGRAM"]
            var id: String? = i == 0 ? titleID : nil
            if let raw, raw != String(i) {
                guard let explicit = validTitleID(raw), raw == explicit, i != 0 || explicit == titleID else { throw bad }
                id = explicit
            }
            if let trusted = bindings?[i] {
                guard trusted == validTitleID(trusted), id == nil || id == trusted else { throw bad }
                id = trusted
            }
            if let id, !seenIDs.insert(id).inserted { throw bad }
            if tableHash != nil {
                let root = "@C@/PlugIns/ShaderLibraries.bundle/Contents/Resources/msl"
                guard i == 0 || raw != nil,
                      let path = env["DM_NVN_SHMAP"], ["@R@/dm/" + map, "dm/" + map].contains(path),
                      let bank = env["DM_MSL_DIR"], [root + sub, i == 0 ? "msl/" : "msl" + sub].contains(bank),
                      env["arg"] == nil || env["arg"] == "@R@/dm" + sub,
                      env["DM_PSO_BUNDLE"] == nil || env["DM_PSO_BUNDLE"] == "@C@/PlugIns/PipelineArchive.bundle/Contents/Resources/pso"
                else { throw bad }
            }
            // Never append a path or title ID taken verbatim from the program table.
            let file = dm.appendingPathComponent(map)
            let facts = file.deletingLastPathComponent().appendingPathComponent("shader_facts.tsv")
            guard let n = fileSize(file), n > 0, let hash = sha256File(file, metrics: metrics),
                  sealed == nil || sealed?[map] == hash else { throw bad }
            var factsHash: String?
            if fm.fileExists(atPath: facts.path) {
                guard fileSize(facts) != nil, let digest = sha256File(facts, metrics: metrics) else { throw bad }
                factsHash = digest
            }
            let base = i == 0 ? msl : msl?.appendingPathComponent("p\(i)")
            let gl = base.map { fileSize($0.appendingPathComponent("gl/gl_shaders.metallib")) != nil } ?? false
            let kind = shaderBankKind(base, chain: plist["DMChain"] as? String)
            entries.append(.init(index: i, programID: id, shaderBankKind: kind,
                                 explicitPSOBundle: tableHash == nil ? nil : env["DM_PSO_BUNDLE"] != nil,
                                 programTableSHA256: tableHash, shaderMapSHA256: hash,
                                 shaderFactsSHA256: factsHash, hasGLShaders: gl))
        }
        if let sealed, Set(sealed.keys.filter { $0 == "shader_map.tsv" || $0.hasSuffix("/shader_map.tsv") }) != mapPaths {
            throw bad
        }
        return (entries, numeric)
    }

    private static func inspectAddons(in app: URL) throws -> [String] {
        guard let dir = aocRoot(in: app) else { return [] }
        guard dir.resolvingSymlinksInPath().path == dir.path else { throw BuildReceiptError.ioFailed("aoc.path") }
        let entries = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        guard entries.count <= 4096 else { throw BuildReceiptError.ioFailed("aoc.count") }
        // Only a list fingerprint. The game archive contents are intentionally never read here.
        return entries.filter { !$0.hasPrefix(".") }.map { name in
            SHA256.hash(data: Data(name.utf8)).map { String(format:"%02x", $0) }.joined()
        }.sorted()
    }

    // Only the pinned build profile may bind a numeric route to an actual program ID.
    static func profileIDs(root: URL, titleID: String) throws -> [Int: String]? {
        let bad = BuildReceiptError.ioFailed("game.programs")
        guard validTitleID(titleID) == titleID else { throw bad }
        let dir = root.appendingPathComponent("dm/games")
        func profile(_ tid:String) throws -> [String:String]? {
            let path = dir.appendingPathComponent(tid + "/game.tsv")
            guard let data = tableData(path, metrics:nil), let lines = String(data:data,encoding:.utf8) else { return nil }
            var fields: [String:String] = [:]
            for row in lines.split(whereSeparator:\.isNewline) {
                let col = row.split(separator:"\t",maxSplits:1,omittingEmptySubsequences:false)
                if let k = col.first, ["program_id","title_id","programs"].contains(k) {
                    guard col.count == 2, fields.updateValue(String(col[1]),forKey:String(k)) == nil else { throw bad }
                }
            }
            return fields
        }
        guard let main = try profile(titleID), let links = main["programs"] else { return nil }
        guard main["program_id"] == titleID, main["title_id"] == titleID else { throw bad }
        var ids = [0:titleID], seen = Set([titleID])
        for pair in links.split(whereSeparator:\.isWhitespace) {
            let kv = pair.split(separator:"=",omittingEmptySubsequences:false)
            guard kv.count == 2, let k = UInt8(kv[0]), k > 0, String(k) == kv[0],
                  let id = validTitleID(String(kv[1])), id == kv[1], seen.insert(id).inserted,
                  ids.updateValue(id,forKey:Int(k)) == nil else { throw bad }
            guard let aux = try profile(id) else { return nil }
            guard aux["program_id"] == id,
                  aux["title_id"] == titleID || aux["title_id"] == id else { throw bad }
        }
        guard ids.keys.sorted() == Array(0..<ids.count) else { throw bad }
        return ids
    }

    private static func shaderBankKind(_ msl: URL?, chain: String?) -> String {
        guard let msl, let c = chain, c.count == 12, c.allSatisfy(\.isHexDigit) else { return "none" }
        let fm = FileManager.default
        if (fileSize(msl.appendingPathComponent("b-\(c).img")) ?? 0) > 0 { return "img" }
        var isDir: ObjCBool = false
        let dir = msl.appendingPathComponent("b-\(c)")
        if dir.resolvingSymlinksInPath().path == dir.path, fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue {
            return "dir"
        }
        return "none"
    }

    private static func parseKV(_ url: URL, metrics: BuildReceiptMetrics?,
                                digests: inout [String:String]) throws -> [String: String] {
        let error = BuildReceiptError.ioFailed("pso.invalid_table")
        guard let data = tableData(url, metrics: metrics),
              let text = String(data: data, encoding: .utf8) else { throw error }
        var out: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
            let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 2, !parts[0].isEmpty,
                  out.updateValue(parts[1], forKey: parts[0]) == nil else { throw error }
        }
        // The metadata and its digest must describe the very same bytes.
        digests[url.lastPathComponent] = SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined()
        metrics?.filesHashed += 1
        return out
    }

    private static func inspectPSO(in app: URL, chain: String?, metrics: BuildReceiptMetrics?,
                                   missing: inout [String]) throws -> BuildReceipt.PSOProvenance {
        guard let dir = psoRoot(in: app) else {
            missing.append("pso.archive_dir")
            return BuildReceipt.PSOProvenance(
                present: false, targetGPU: nil, metalToolchain: nil,
                prebuiltDepth: nil, prebuiltPairsHash: nil,
                baseArchiveCount: 0, prewarmFilesCount: 0, prewarmPipelinesCount: nil,
                keysFormats: [], keysCount: 0, keysBindCount: 0, keysBindValidCount: 0
            )
        }
        let bad = BuildReceiptError.ioFailed("pso.inconsistent_metadata")
        var first=stat(), last=stat()
        guard dir.resolvingSymlinksInPath().path == dir.path, lstat(dir.path,&first)==0,
              first.st_mode & S_IFMT == S_IFDIR,
              let names=try? FileManager.default.contentsOfDirectory(atPath:dir.path) else { throw bad }
        let sorted = names.filter { !$0.hasPrefix(".") }.sorted()
        guard sorted.count <= 8192 else { throw bad }
        var indexSHA = [String:String](), tableSHA = [String:String]()
        func table(_ name:String) throws -> [String:String] {
            guard sorted.contains(name) else {
                var alias=stat()
                guard lstat(dir.appendingPathComponent(name).path,&alias) != 0, errno==ENOENT else { throw bad }
                return [:]
            }
            return try parseKV(dir.appendingPathComponent(name),metrics:metrics,digests:&tableSHA)
        }
        let prebuilt = try table("prebuilt.tsv")
        let prewarm = try table("prewarm.tsv")
        let archive = try table("archive.tsv")
        let archives = sorted.filter { $0.hasSuffix(".mtl4a") }
        let keys = sorted.filter { $0.hasSuffix(".keys") }
        let binds = sorted.filter { $0.hasSuffix(".keys.bind") }
        if sorted.contains("rest_pairs.tsv") {
            guard let hash = sha256File(dir.appendingPathComponent("rest_pairs.tsv"), metrics: metrics, maxBytes: 32 << 20)
            else { throw bad }
            tableSHA["rest_pairs.tsv"] = hash
        }
        let warm = archives.filter { $0.contains("-prewarm-") }
        let ordinary = archives.count - warm.count
        var indexes = [String: String]()
        for name in archives {
            guard name.range(of: #"^[A-Za-z0-9_-]+\.mtl4a$"#, options: .regularExpression) != nil,
                  (fileSize(dir.appendingPathComponent(name)) ?? 0) > 0 else { throw bad }
            indexes[name] = "none"
        }
        var formats = Set<String>()
        for name in keys {
            let pair = String(name.dropLast(5)) + ".mtl4a"
            let u = dir.appendingPathComponent(name)
            guard indexes[pair] != nil,
                  let bytes = hashedFile(u,metrics:metrics,maxBytes:32<<20,prefixCount:8),bytes.size >= 16,
                  let magic = String(data: bytes.prefix, encoding: .ascii),
                  magic == (warm.contains(pair) ? "DMPSOIX2" : "DMPSOIX3") else { throw bad }
            indexSHA[name] = bytes.digest
            indexes[pair] = magic
            formats.insert(magic)
        }
        for name in binds {
            let pair = String(name.dropLast(".keys.bind".count)) + ".mtl4a"
            let u = dir.appendingPathComponent(name)
            guard indexes[pair] == "DMPSOIX3",
                  let bytes = hashedFile(u,metrics:metrics,maxBytes:104,prefixCount:8),bytes.size == 104,
                  bytes.prefix == Data("DMPSOBD1".utf8) else { throw bad }
            indexSHA[name] = bytes.digest
        }
        // A plausible header and a common stem do not authenticate the archive/index pair.
        if !binds.isEmpty { missing.append("pso.bindings_unverified") }
        if indexes.values.filter({ $0 == "DMPSOIX3" }).count != binds.count { missing.append("pso.bindings_missing") }
        if warm.contains(where: { indexes[$0] == "none" }) { missing.append("pso.prewarm_index") }
        func count(_ value: String?) throws -> Int? {
            guard let value else { return nil }
            guard let n = Int(value), n >= 0, String(n) == value else { throw bad }
            return n
        }
        for table in [prebuilt, prewarm] where !table.isEmpty {
            guard let chain, table["chain"] == chain else { throw bad }
        }
        if let n = try count(prewarm["files"]), n != warm.count { throw bad }
        if let depth = prewarm["depth"], let base = prebuilt["depth"], depth != base { throw bad }
        if !warm.isEmpty && prewarm["files"] == nil { missing.append("pso.prewarm_files") }
        let gpu = archive["arch"].flatMap { $0.isEmpty ? nil : $0 }
        let tc = archive["toolchain"].flatMap { $0.isEmpty || $0 == "not used (function constants only)" ? nil : $0 }
        if gpu == nil { missing.append("pso.targetGPU") }
        if tc == nil { missing.append("pso.metalToolchain") }
        let platform = archive["platform"]?.split(separator: "\t", omittingEmptySubsequences: false).map(String.init) ?? []
        guard platform.isEmpty || (platform.count == 2 && platform.allSatisfy({ !$0.isEmpty })) else { throw bad }
        if platform.isEmpty { missing.append("pso.platform") }
        let pairs = prebuilt["pairs"]?.split(separator: "\t", omittingEmptySubsequences: false).map(String.init) ?? []
        guard pairs.isEmpty || (pairs.count == 2 && pairs[1].count == 16 && pairs[1].allSatisfy(\.isHexDigit)) else { throw bad }
        if pairs.isEmpty { missing.append("pso.prebuilt_pairs") }
        let bases = try count(archive["bases"]), rest = try count(archive["rest"]), compute = try count(archive["compute"])
        if let bases, let rest, let compute {
            guard (ordinary > 0) == (bases > 0 || rest > 0 || compute > 0) else { throw bad }
        } else { missing.append("pso.pipeline_counts") }
        if archives.isEmpty { missing.append("pso.archives") }
        guard lstat(dir.path,&last)==0, first.st_dev==last.st_dev, first.st_ino==last.st_ino,
              first.st_ctimespec.tv_sec==last.st_ctimespec.tv_sec,
              first.st_ctimespec.tv_nsec==last.st_ctimespec.tv_nsec else { throw bad }
        return try BuildReceipt.PSOProvenance(
            present: !archives.isEmpty, targetGPU: gpu, metalToolchain: tc,
            prebuiltDepth: prebuilt["depth"], prebuiltPairsHash: pairs.last,
            baseArchiveCount: ordinary, prewarmFilesCount: warm.count,
            prewarmPipelinesCount: count(prewarm["pipelines"]), keysFormats: formats.sorted(),
            keysCount: keys.count, keysBindCount: binds.count, keysBindValidCount: binds.isEmpty ? 0 : nil,
            archivePlatform: platform.first, archiveTargetOS: platform.last, prebuiltPairsCount: count(pairs.first),
            basePipelines: bases, restPipelines: rest, computePipelines: compute,
            prewarmOSBuild: prewarm["os"], archiveIndexes: indexes, bindingNames: binds, indexSHA256: indexSHA, tableSHA256: tableSHA)
    }

    // MARK: - Build & Write (Full Build vs Fast Host Update)

    static func buildFullReceipt(
        app: URL,
        engine: BuildReceiptEngineContext,
        stampProgramIDs: Bool = false,
        metrics: BuildReceiptMetrics? = nil
    ) throws -> BuildReceipt {
        guard let plist = readPlist(in: app, metrics: metrics),
              let titleID = validTitleID(plist["DMTitleID"] as? String) else {
            throw BuildReceiptError.missingTitleID
        }
        var missing: [String] = []
        let chain = plist["DMChain"] as? String
        if chain == nil { missing.append("Info.plist:DMChain") }

        let dmhostSHA = sha256File(app.appendingPathComponent("Contents/MacOS/dmhost"), metrics: metrics)
        if dmhostSHA == nil { missing.append("Contents/MacOS/dmhost") }

        let translatorSHA = engine.engineRoot.flatMap { sha256File($0.appendingPathComponent("dm/gfx/tools/dmsh_xlate_bin/dmsh_xlate"), metrics: metrics) }
        let abiSHA = engine.engineRoot.flatMap { sha256File($0.appendingPathComponent("dm/gfx/nvn/dmsh_abi.h"), metrics: metrics) }
        let gamePySHA = engine.engineRoot.flatMap { sha256File($0.appendingPathComponent("dm/games/game.py"), metrics: metrics) }
        let gameTsvSHA = engine.engineRoot.flatMap { sha256File($0.appendingPathComponent("dm/games/\(titleID)/game.tsv"), metrics: metrics) }

        if translatorSHA == nil { missing.append("shaders.translatorSHA256") }
        if abiSHA == nil { missing.append("shaders.abiHeaderSHA256") }
        if gamePySHA == nil { missing.append("host.globalGamePySHA256") }
        if gameTsvSHA == nil { missing.append("host.gameProfileSHA256") }

        let (programs, numeric) = try inspectPrograms(in: app, titleID: titleID, plist: plist,
                                                     ids: engine.programIDsByIndex, metrics: metrics, fullBuild: true)
        for p in programs {
            if p.programID == nil { missing.append("guest.programs.\(p.index).programID") }
            if p.shaderBankKind == "none" { missing.append("guest.programs.\(p.index).shaderBank") }
        }
        let addonNames = try inspectAddons(in: app)
        var profiles = [String:String]()
        for p in programs {
            guard let tid = p.programID, let root = engine.engineRoot,
                  let hash = sha256File(root.appendingPathComponent("dm/games/\(tid)/game.tsv"), metrics: metrics) else {
                missing.append("guest.programs.\(p.index).profile")
                continue
            }
            profiles[tid] = hash
        }
        let hasGL = programs.contains(where: \.hasGLShaders)
        let bankKind = programs.first?.shaderBankKind ?? "none"
        let pso = try inspectPSO(in: app, chain: chain, metrics: metrics, missing: &missing)

        let upstream = engine.upstreamSHA ?? (plist["DMHostEngineCommit"] as? String)
        let recipe = engine.patchRecipe ?? (plist["DMEnginePatchRecipe"] as? String)
        let hostProf = engine.hostProfileSHA256 ?? (plist["DMHostProfileSHA256"] as? String)
        guard RuntimeGameProfile.valid(app:app,plist:plist,expected:hostProf,
                                       programIDs:engine.programIDsByIndex) else {
            throw BuildReceiptError.ioFailed("host.runtime_profile")
        }
        let guestSHA = plist["DMGuestEngineCommit"] as? String
        guard upstream == nil || validHex(upstream, 40),
              guestSHA == nil || validHex(guestSHA,40),
              guestSHA == nil || upstream == nil || guestSHA == upstream,
              (plist["DMHostEngineCommit"] as? String).map({ $0 == upstream }) ?? true,
              (plist["DMEnginePatchRecipe"] as? String).map({ $0 == recipe }) ?? true,
              (plist["DMHostProfileSHA256"] as? String).map({ $0 == hostProf }) ?? true,
              validHostFields(upstream,engine.engineKitID,recipe,hostProf),
              chain == nil || validHex(chain,12) else { throw BuildReceiptError.ioFailed("full.provenance") }
        if upstream == nil { missing.append("host.upstreamSHA") }
        if engine.engineKitID == nil { missing.append("host.engineKitID") }
        if recipe == nil { missing.append("host.patchRecipe") }
        if hostProf == nil { missing.append("host.hostProfileSHA256") }
        if guestSHA == nil { missing.append("guest.upstreamSHA") }
        if plist["DMEnginePatchRecipe"] == nil { missing.append("guest.patchRecipe") }
        if plist["DMNVNTablesV1"] == nil { missing.append("guest.mapProof") }
        let release = version(plist["CFBundleShortVersionString"])
        let minOS = version(plist["LSMinimumSystemVersion"])
        if release == nil { missing.append("gameVersion") }
        if minOS == nil { missing.append("targetOSMin") }
        let host = BuildReceipt.HostProvenance(
            upstreamSHA: upstream,
            engineKitID: engine.engineKitID,
            patchRecipe: recipe,
            hostProfileSHA256: hostProf,
            gameProfileSHA256: gameTsvSHA,
            globalGamePySHA256: gamePySHA,
            dmhostSHA256: dmhostSHA,
            runtimeProfileSHA256: plist[RuntimeGameProfile.marker] as? String
        )
        let guest = BuildReceipt.GuestProvenance(
            upstreamSHA: guestSHA,
            patchRecipe: plist["DMEnginePatchRecipe"] as? String,
            programs: programs,
            addonCount: addonNames.count,
            addonNameDigests: addonNames,
            programProfileHashes: profiles
        )
        let shaders = BuildReceipt.ShaderProvenance(
            dmshChain: chain,
            translatorSHA256: translatorSHA,
            abiHeaderSHA256: abiSHA,
            shaderBankKind: bankKind,
            hasGLShaders: hasGL
        )
        // Only full staging may persist the original profile map under the final app signature.
        if stampProgramIDs, numeric, let ids = engine.programIDsByIndex {
            var stamped = plist
            stamped[routesKey] = Dictionary(uniqueKeysWithValues: ids.map { (String($0.key), $0.value) })
            let url = app.appendingPathComponent("Contents/Info.plist")
            let data = try PropertyListSerialization.data(fromPropertyList: stamped, format: .xml, options: 0)
            guard url.resolvingSymlinksInPath().path == url.path, data.count <= 2 << 20 else {
                throw BuildReceiptError.ioFailed("guest.programs.plist")
            }
            try data.write(to: url, options: .atomic)
        }
        return BuildReceipt(
            schemaVersion: BuildReceipt.currentSchemaVersion,
            completeness: missing.isEmpty ? "metadata_only" : "partial",
            titleID: titleID,
            gameVersion: release,
            targetOSMin: minOS,
            host: host,
            guest: guest,
            shaders: shaders,
            pso: pso,
            missingOrUnverified: missing.sorted()
        )
    }

    static func encode(_ receipt: BuildReceipt) throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try enc.encode(receipt)
        data.append(0x0A)
        return data
    }

    static func writeAtomically(_ receipt: BuildReceipt, in app: URL) throws {
        let dst = receiptURL(in: app)
        let directory = dst.deletingLastPathComponent()
        let fm = FileManager.default
        guard directory.resolvingSymlinksInPath().path == directory.path,
              !fm.fileExists(atPath: partialURL(in: app).path),
              (try? directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
              dst.resolvingSymlinksInPath().path == dst.path else {
            throw BuildReceiptError.ioFailed("receipt.destination")
        }
        let data = try encode(receipt)
        guard data.count <= 2 << 20 else { throw BuildReceiptError.ioFailed("receipt.size") }
        try data.write(to: dst, options:.atomic)
    }

    private static func version(_ raw: Any?) -> String? {
        guard let value = raw as? String, value.utf8.count <= 64,
              value.range(of:#"^[0-9][0-9A-Za-z._-]*\z"#,options:.regularExpression) != nil else { return nil }
        return value
    }

    private static func validHex(_ value: String?, _ n: Int) -> Bool {
        guard let value, value.utf8.count == n else { return false }
        return value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func validHostFields(_ sha: String?, _ kit: String?, _ recipe: String?, _ digest: String?) -> Bool {
        (sha == nil || validHex(sha, 40)) && (kit == nil || validHex(kit,64)) &&
        (recipe == nil || recipe == "stock" || validHex(recipe,64)) && (digest == nil || validHex(digest,64))
    }

    /// Lookup hint for engine update checks only. The signed kit, inventory and
    /// profile hashes are checked separately; no asset reuse can be authorised here.
    static func kitHint(in app: URL, plist: [String: Any]) throws -> String? {
        let fm = FileManager.default
        let url = receiptURL(in: app)
        guard !fm.fileExists(atPath: partialURL(in: app).path) else { throw CocoaError(.fileReadCorruptFile) }
        guard fm.fileExists(atPath: url.path) else { return nil }
        guard let raw = readSmallData(url),
              let receipt = try? JSONDecoder().decode(BuildReceipt.self, from: raw),
              receipt.schemaVersion == BuildReceipt.currentSchemaVersion,
              receipt.titleID == validTitleID(plist["DMTitleID"] as? String),
              receipt.host.upstreamSHA == plist[EngineBuildProvenance.hostCommit] as? String,
              receipt.host.patchRecipe == plist[EngineBuildProvenance.patchRecipe] as? String,
              receipt.host.hostProfileSHA256 == EngineBuildProvenance.profileDigest(in: plist),
              receipt.host.runtimeProfileSHA256 == plist[RuntimeGameProfile.marker] as? String,
              RuntimeGameProfile.valid(app:app,plist:plist,expected:receipt.host.hostProfileSHA256),
              receipt.host.engineKitID.map({ EngineKit.isHex($0, 64) }) ?? true
        else { throw CocoaError(.fileReadCorruptFile) }
        return receipt.host.engineKitID
    }

    // Read before replacing the old host. This keeps the original host digest meaningful.
    static func previous(in app: URL, ids: [Int:String]?) throws -> BuildReceipt? {
        switch readAndVerify(app:app,programIDsByIndex:ids) {
        case .valid(let r): return r
        case .legacyMissing: return nil
        default: throw BuildReceiptError.cannotUpgradeContradictoryReceipt("previous metadata")
        }
    }

    @discardableResult
    static func updateForFastHost(app:URL, hostEngine:BuildReceiptEngineContext, prior:BuildReceipt?,
                                  metrics:BuildReceiptMetrics? = nil) throws -> BuildReceipt {
        guard let plist = readPlist(in:app,metrics:metrics),
              let tid = validTitleID(plist["DMTitleID"] as? String),
              prior == nil || prior?.titleID == tid,
              RuntimeGameProfile.valid(app:app,plist:plist,expected:hostEngine.hostProfileSHA256,
                                       programIDs:hostEngine.programIDsByIndex),
              validHostFields(hostEngine.upstreamSHA,hostEngine.engineKitID,hostEngine.patchRecipe,hostEngine.hostProfileSHA256),
              hostEngine.upstreamSHA != nil, hostEngine.upstreamSHA == plist["DMHostEngineCommit"] as? String,
              let hash = sha256File(app.appendingPathComponent("Contents/MacOS/dmhost"),metrics:metrics)
        else { throw BuildReceiptError.ioFailed("fast.host") }
        let game = hostEngine.engineRoot.flatMap { sha256File($0.appendingPathComponent("dm/games/\(tid)/game.tsv"),metrics:metrics) }
        let py = hostEngine.engineRoot.flatMap { sha256File($0.appendingPathComponent("dm/games/game.py"),metrics:metrics) }
        let host = BuildReceipt.HostProvenance(upstreamSHA:hostEngine.upstreamSHA,
            engineKitID:hostEngine.engineKitID,patchRecipe:hostEngine.patchRecipe,
            hostProfileSHA256:hostEngine.hostProfileSHA256, gameProfileSHA256:game,globalGamePySHA256:py,dmhostSHA256:hash,
            runtimeProfileSHA256:plist[RuntimeGameProfile.marker] as? String)
        var missing = prior?.missingOrUnverified.filter { !$0.hasPrefix("host.") && $0 != "Contents/MacOS/dmhost" }
            ?? ["guest.unverified_no_prior_receipt","pso.unverified_no_prior_receipt","shaders.unverified_no_prior_receipt"]
        for (k,v) in [("engineKitID",host.engineKitID),("patchRecipe",host.patchRecipe),
                      ("hostProfileSHA256",host.hostProfileSHA256),("gameProfileSHA256",game),("globalGamePySHA256",py)]
            where v == nil { missing.append("host."+k) }
        let updated=BuildReceipt(schemaVersion:BuildReceipt.currentSchemaVersion,
            completeness:prior?.guest == nil ? "partial_host_only" : missing.isEmpty ? "metadata_only_host_refresh" : "partial_host_refresh",
            titleID:tid,gameVersion:version(plist["CFBundleShortVersionString"]),
            targetOSMin:version(plist["LSMinimumSystemVersion"]),host:host,guest:prior?.guest,
            shaders:prior?.shaders,pso:prior?.pso,missingOrUnverified:missing.sorted())
        try writeAtomically(updated,in:app)
        guard case .valid(let verified)=readAndVerify(app:app,programIDsByIndex:hostEngine.programIDsByIndex),
              verified == updated else { throw BuildReceiptError.ioFailed("fast.verify") }
        return updated
    }

    // MARK: - Read & Verify

    static func readAndVerify(
        app: URL,
        metrics: BuildReceiptMetrics? = nil,
        programIDsByIndex: [Int: String]? = nil
    ) -> BuildReceiptReadResult {
        let fm = FileManager.default
        let url = receiptURL(in: app)
        let part = partialURL(in: app)

        if !fm.fileExists(atPath: url.path) {
            if fm.fileExists(atPath: part.path) {
                return .corrupt("interrupted_write_partial_leftover_without_receipt")
            }
            return .legacyMissing
        }
        if fm.fileExists(atPath: part.path) {
            return .corrupt("interrupted_write_partial_leftover_beside_receipt")
        }

        guard let data = readSmallData(url, metrics: metrics) else {
            return .corrupt("unreadable_receipt_file")
        }
        // Peek schemaVersion first so unknown future schemas are cleanly distinguished from corrupt JSON.
        if let rawObj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let sv = rawObj["schemaVersion"] as? Int,
           sv != BuildReceipt.currentSchemaVersion {
            return .unsupportedSchema(sv)
        }
        let receipt: BuildReceipt
        do {
            receipt = try JSONDecoder().decode(BuildReceipt.self, from: data)
        } catch {
            return .corrupt("json_decode_failed: \(error.localizedDescription)")
        }

        var mismatches: [String] = []
        guard let plist = readPlist(in: app, metrics: metrics) else {
            return .mismatch(["Info.plist_unreadable"])
        }
        let liveTID = validTitleID(plist["DMTitleID"] as? String)
        if liveTID != receipt.titleID {
            mismatches.append("titleID_mismatch:plist=\(liveTID ?? "nil")!=receipt=\(receipt.titleID)")
        }
        let host=receipt.host
        if host.runtimeProfileSHA256 != plist[RuntimeGameProfile.marker] as? String ||
            !RuntimeGameProfile.valid(app:app,plist:plist,expected:host.hostProfileSHA256,
                                      programIDs:programIDsByIndex) {
            mismatches.append("runtime_profile_mismatch")
        }
        let liveSHA=plist["DMHostEngineCommit"] as? String
        let gameVersion=version(plist["CFBundleShortVersionString"])
        let minimum=version(plist["LSMinimumSystemVersion"])
        if receipt.schemaVersion != BuildReceipt.currentSchemaVersion ||
            !validHostFields(host.upstreamSHA,host.engineKitID,host.patchRecipe,host.hostProfileSHA256) ||
            host.upstreamSHA != liveSHA || receipt.gameVersion != gameVersion || receipt.targetOSMin != minimum {
            mismatches.append("host_or_version_mismatch")
        }
        let actual = sha256File(app.appendingPathComponent("Contents/MacOS/dmhost"), metrics:metrics)
        if actual != host.dmhostSHA256 { mismatches.append("host_digest_mismatch") }
        if let guest = receipt.guest {
            let partial = !receipt.missingOrUnverified.isEmpty
            let refreshed=receipt.completeness.hasSuffix("_host_refresh")
            let scope=(partial ? "partial" : "metadata_only") + (refreshed ? "_host_refresh" : "")
            if receipt.completeness != scope || receipt.shaders == nil || receipt.pso == nil ||
                guest.upstreamSHA != plist["DMGuestEngineCommit"] as? String ||
                guest.patchRecipe != plist["DMEnginePatchRecipe"] as? String ||
                receipt.shaders?.dmshChain != plist["DMChain"] as? String ||
                (!refreshed && (host.patchRecipe != guest.patchRecipe || host.upstreamSHA != guest.upstreamSHA ||
                                host.hostProfileSHA256 != plist["DMHostProfileSHA256"] as? String)) {
                mismatches.append("guest_metadata_mismatch")
            }
            if !partial && (host.engineKitID == nil || host.dmhostSHA256 == nil || guest.upstreamSHA == nil ||
                             guest.patchRecipe == nil || receipt.shaders?.dmshChain == nil ||
                             guest.programs.contains(where: { $0.programID == nil || $0.shaderMapSHA256 == nil }) ||
                             guest.programProfileHashes.count != guest.programs.count) {
                mismatches.append("incomplete")
            }
            if guest.addonCount != guest.addonNameDigests.count || (try? inspectAddons(in: app)) != guest.addonNameDigests {
                mismatches.append("addons_mismatch")
            }
            let programs = try? inspectPrograms(in: app, titleID: receipt.titleID, plist: plist,
                                                ids: programIDsByIndex, metrics: metrics)
            if programs?.entries != guest.programs { mismatches.append("programs_mismatch") }
            var missing: [String] = []
            let pso = try? inspectPSO(in: app, chain: plist["DMChain"] as? String, metrics: metrics, missing: &missing)
            if pso == nil || pso != receipt.pso || !Set(missing).isSubset(of: Set(receipt.missingOrUnverified)) {
                mismatches.append("pso_mismatch")
            }
        } else if receipt.completeness != "partial_host_only" || receipt.shaders != nil || receipt.pso != nil ||
                  !receipt.missingOrUnverified.contains("guest.unverified_no_prior_receipt") {
            mismatches.append("invalid_scope")
        }
        return mismatches.isEmpty ? .valid(receipt) : .mismatch(mismatches)
    }
}
