import Darwin
import Foundation
import SwiftUI

/// A read-only estimate of regular files under Builder.workDir's managed layout.
/// APFS clones can share blocks even when their inodes differ.
struct ManagedStorageReport: Sendable {
    private(set) var allocatedBytes: Int64 = 0
    private(set) var cacheBytes: Int64 = 0
    private(set) var snapshotBytes: Int64 = 0
    private(set) var pipelineBytes: Int64 = 0
    private(set) var xlateBytes: Int64 = 0
    private(set) var sharedBytes: Int64 = 0
    var otherBytes: Int64 { allocatedBytes - sharedBytes - cacheBytes }
    private(set) var folders: [Workspace] = []
    var workspaces: Int { folders.count }
    private(set) var files = 0
    private(set) var incomplete = false

    struct Workspace: Identifiable, Sendable {
        let id: String // Full relative path, including the engine, optional dump tag and profile.
        let game: String
        let version: String
        var bytes: Int64 = 0
        var extractBytes: Int64 = 0

        init(engine: String, key: String, profile: String) {
            id = "\(engine)/\(key)/\(profile)"
            // Only called for validated Builder.workDir components. Unknown dumps stay separate.
            let tag = key.prefix { $0 != "_" }
            game = tag.hasPrefix("unknown-") ? String(tag) : String(tag.prefix(16))
            version = String(key.dropFirst(tag.count + 1))
        }
    }

    struct Game: Identifiable {
        let id: String
        let names: [String]
        let folders: [Workspace]
    }

    // Library labels are optional. A disconnected volume or an absent app says
    // nothing about whether a particular build folder is still needed.
    func games(matching query: String, library: [LibraryEntry]) -> [Game] {
        var names: [String: Set<String>] = [:]
        for entry in library where !entry.hidden {
            guard let id = entry.titleID, !entry.title.isEmpty else { continue }
            names[id.uppercased(), default: []].insert(entry.title)
        }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = folders.filter { folder in
            term.isEmpty || folder.id.localizedCaseInsensitiveContains(term) ||
                names[folder.game]?.contains(where: { $0.localizedCaseInsensitiveContains(term) }) == true
        }
        return Dictionary(grouping: matches, by: \.game).map { id, rows in
            Game(id: id, names: names[id]?.sorted() ?? [], folders: rows.sorted {
                if $0.version != $1.version {
                    return $0.version.localizedStandardCompare($1.version) == .orderedAscending
                }
                return $0.id < $1.id
            })
        }.sorted { $0.id < $1.id }
    }

    private struct Identity: Hashable {
        let device: dev_t
        let inode: ino_t
        init(_ info: stat) { device = info.st_dev; inode = info.st_ino }
    }

    private enum ScanError: Error { case invalidRoot }

    /// Only for an explicitly selected bundle or its active save directory.
    static func selectedDirectoryBytes(_ url: URL) throws -> Int64? {
        guard url.isFileURL, url.path != "/", !url.pathComponents.contains("..") else { return nil }
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW_ANY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0 else { return nil }
        var scan = Scanner(device: st.st_dev)
        // Enter the walker below its managed workspace path filters.
        try scan.visit(parent: fd, name: ".", depth: 3)
        return scan.report.incomplete ? nil : scan.report.allocatedBytes
    }

    static func scan(root: String) throws -> Self {
        guard root.hasPrefix("/"), !root.contains("\0"), !root.split(separator: "/").isEmpty,
              !root.split(separator: "/").contains("..") else { throw ScanError.invalidRoot }
        let fd = open(root, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
        if fd < 0 && errno == ENOENT { return Self() } // No builds yet.
        guard fd >= 0 else { throw ScanError.invalidRoot }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw ScanError.invalidRoot }
        var scan = Scanner(device: info.st_dev)
        // The user can choose a shared parent. Never enumerate the parent itself.
        for engine in ["nxnative", "macnativegames"] {
            try scan.visit(parent: fd, name: engine, depth: 0)
        }
        return scan.report
    }

    private struct Scanner {
        let device: dev_t
        var report = ManagedStorageReport()
        var visited = Set<Identity>()
        var current: Workspace?

        // Only generated directories named by the nxnative build script.
        // A profile may itself contain a cache or shader folder at any depth.
        enum Area {
            case other, nxnative, shader, pso, cache, extract
            case snapshotRoot, pipelineRoot, snapshots, pipelines
            case xlateRoot, xlateSlot

            func descending(into name: String, depth: Int) -> Area {
                if self == .cache || self == .extract { return self }
                switch depth {
                case 0: return name == "nxnative" ? .nxnative : .other
                case 1, 2: return self
                case 3 where name == "extract": return .extract
                case 3 where self == .nxnative:
                    if name == "shader" { return .shader }
                    if name == "pso" { return .pso }
                case 4 where self == .shader:
                    if ["cache", "ios", "partial"].contains(name) { return .cache }
                case 4 where self == .pso:
                    if name == "mac" || name == "mac-work" { return .cache }
                default: break
                }
                return .other
            }
        }

        // Only count named data files in stores created by the build tools.
        // Marker files and in-flight writes are intentionally excluded.
        private func hasShaderOwner(_ folder: Int32, _ name: String) -> Bool {
            let fd = openat(folder, ".nt-shader-cas-v3", O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            guard fd >= 0 else { return false }
            defer { close(fd) }
            var st = stat()
            let size = name.utf8.count + 33
            guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG,
                  st.st_nlink == 1, st.st_uid == getuid(), st.st_size == size else { return false }
            var bytes = [UInt8](repeating: 0, count: size)
            guard read(fd, &bytes, size) == size, let text = String(bytes: bytes, encoding: .ascii) else { return false }
            return text.hasPrefix(name + "/") && text.suffix(32).allSatisfy { $0.isHexDigit && !$0.isUppercase }
        }

        private func hasPipelineOwner(_ entries: UnsafeMutablePointer<DIR>, _ folder: Int32) -> Bool {
            defer { rewinddir(entries) }
            var found = false
            while let entry = readdir(entries) {
                let length = Int(entry.pointee.d_namlen)
                guard length == 39 else { continue }
                let name = withUnsafePointer(to: &entry.pointee.d_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: length + 1) { String(cString: $0) }
                }
                guard name.hasPrefix(".owner-") else { continue }
                var st = stat()
                guard !found, name.range(of: #"\A\.owner-[a-f0-9]{32}\z"#, options: .regularExpression) != nil,
                      fstatat(folder, name, &st, AT_SYMLINK_NOFOLLOW) == 0, st.st_mode & S_IFMT == S_IFREG,
                      st.st_size == 0, st.st_nlink == 1, st.st_uid == getuid() else { return false }
                found = true
            }
            return found
        }

        private func xlateRootToken(_ folder: Int32, _ name: String) -> String? {
            let fd = openat(folder, ".nt-xlate-root-v1", O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            guard fd >= 0 else { return nil }
            defer { close(fd) }
            var st = stat()
            let size = name.utf8.count + 33
            guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG,
                  st.st_nlink == 1, st.st_uid == getuid(), st.st_mode & 0o077 == 0,
                  st.st_size == size else { return nil }
            var bytes = [UInt8](repeating: 0, count: size)
            guard read(fd, &bytes, size) == size, let text = String(bytes: bytes, encoding: .ascii),
                  text.hasPrefix(name + "/") else { return nil }
            let token = String(text.suffix(32))
            guard token.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else { return nil }
            return token
        }

        private func hasXlateSlotOwner(_ folder: Int32, _ name: String, rootToken: String) -> Bool {
            let fd = openat(folder, ".nt-xlate-slot-v1", O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            guard fd >= 0 else { return false }
            defer { close(fd) }
            var st = stat()
            let prefix = "\(name)/\(rootToken)/"
            let size = prefix.utf8.count + 32
            guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG,
                  st.st_nlink == 1, st.st_uid == getuid(), st.st_mode & 0o077 == 0,
                  st.st_size == size else { return false }
            var bytes = [UInt8](repeating: 0, count: size)
            guard read(fd, &bytes, size) == size, let text = String(bytes: bytes, encoding: .ascii),
                  text.hasPrefix(prefix) else { return false }
            return text.suffix(32).allSatisfy { $0.isHexDigit && !$0.isUppercase }
        }

        mutating func visit(parent: Int32, name: String, depth: Int, area: Area = .other,
                            xlateToken: String? = nil, parentName: String = "") throws {
            try Task.checkCancellation()
            // <engine>/<title or dump tag>_<version>/<profile SHA-256 or noprofile>
            var childArea = area.descending(into: name, depth: depth)
            switch (depth, area, name) {
            case (1, .nxnative, "shader-cas-v1"): childArea = .snapshotRoot
            case (1, .nxnative, "pipeline-cache"): childArea = .pipelineRoot
            case (1, .nxnative, _) where name == "xlate-cache-v1" || name.range(of: #"\Axlate-cache-v1-portable-[0-9a-f]{16}\z"#, options: .regularExpression) != nil:
                childArea = .xlateRoot
            case (2, .snapshotRoot, _):
                guard name.range(of: #"\A[0-9A-F]{16}\z"#, options: .regularExpression) != nil else { return }
                childArea = .snapshots
            case (2, .pipelineRoot, _):
                guard name == "nt-pso-v1" else { return }
                childArea = .pipelines
            case (2, .xlateRoot, _):
                guard name.range(of: #"\A[0-9A-F]{16}(?:-[0-9A-F]{16}-[a-z0-9]{1,12})?\z"#, options: .regularExpression) != nil else { return }
                childArea = .xlateSlot
            case (3, .snapshots, _):
                guard name == "cas-0.db" || name == "cas-1.db" else { return }
            case (3, .pipelines, _):
                guard name.range(of: #"\A(base|prewarm)\.[A-Za-z0-9_-]{1,64}\.[0-9a-f]{64}\.pso\z"#, options: .regularExpression) != nil else { return }
            case (3, .xlateSlot, _):
                guard ["xlate.db", "xlate.db-wal", "xlate.db-shm", "xlate.db-journal"].contains(name) else { return }
            default:
                if depth == 1 && name.range(of: #"\A(?:[0-9A-F]{16}(?:-[0-9a-f]{16})?|unknown-[0-9a-f]{16})_(?:base|default|[0-9]+)\z"#, options: .regularExpression) == nil { return }
                if depth == 2 && name != "noprofile" && name.range(of: #"\A[0-9a-f]{64}\z"#, options: .regularExpression) == nil { return }
            }
            var info = stat()
            guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                if depth != 0 || errno != ENOENT { report.incomplete = true }
                return
            }
            let type = info.st_mode & S_IFMT
            if type == S_IFLNK { return }
            guard info.st_dev == device else { report.incomplete = true; return }
            let id = Identity(info)
            if area == .snapshots || area == .pipelines || area == .xlateSlot {
                guard type == S_IFREG, info.st_uid == getuid() else { return }
            }
            if depth > 2 && type == S_IFREG {
                if info.st_nlink > 1 && !visited.insert(id).inserted { return }
                let blocks = Int64(info.st_blocks)
                guard blocks >= 0, blocks <= (Int64.max - report.allocatedBytes) / 512 else {
                    report.incomplete = true
                    return
                }
                // Hard links always belong to a separate bucket, regardless
                // of which workspace or cache was seen first.
                let bytes = blocks * 512
                report.allocatedBytes += bytes
                if info.st_nlink == 1 {
                    current?.bytes += bytes
                    if area == .extract { current?.extractBytes += bytes }
                }
                if info.st_nlink > 1 { report.sharedBytes += bytes }
                else if area == .snapshots {
                    report.snapshotBytes += bytes
                    report.cacheBytes += bytes
                } else if area == .pipelines {
                    report.pipelineBytes += bytes
                    report.cacheBytes += bytes
                } else if area == .xlateSlot {
                    report.xlateBytes += bytes
                    report.cacheBytes += bytes
                } else if area == .cache { report.cacheBytes += bytes }
                report.files += 1
                return
            }
            guard type == S_IFDIR else {
                if depth <= 2 { report.incomplete = true }
                return
            }
            guard depth < 128, visited.insert(id).inserted else { report.incomplete = true; return }
            let child = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard child >= 0 else { report.incomplete = true; return }
            // A concurrent replacement must not redirect traversal after fstatat.
            guard fstat(child, &info) == 0, Identity(info) == id, let entries = fdopendir(child) else {
                close(child)
                report.incomplete = true
                return
            }
            defer { closedir(entries) }
            var nextXlateToken = xlateToken
            switch childArea {
            case .snapshotRoot, .snapshots:
                guard info.st_uid == getuid(), info.st_mode & 0o077 == 0, hasShaderOwner(child, name) else { return }
            case .pipelineRoot:
                guard info.st_uid == getuid(), info.st_mode & 0o022 == 0 else { return }
            case .pipelines:
                guard info.st_uid == getuid(), info.st_mode & 0o077 == 0, hasPipelineOwner(entries, child) else { return }
            case .xlateRoot:
                guard info.st_uid == getuid(), info.st_mode & 0o077 == 0,
                      let token = xlateRootToken(child, name) else { return }
                nextXlateToken = token
            case .xlateSlot:
                guard info.st_uid == getuid(), info.st_mode & 0o077 == 0,
                      let rootToken = xlateToken,
                      hasXlateSlotOwner(child, name, rootToken: rootToken) else { return }
            default:
                if depth == 2 {
                    current = Workspace(engine: area == .nxnative ? "nxnative" : "macnativegames",
                                        key: parentName, profile: name)
                }
            }
            defer {
                if depth == 2, let folder = current {
                    report.folders.append(folder)
                    current = nil
                }
            }
            while true {
                errno = 0
                guard let entry = readdir(entries) else {
                    if errno != 0 { report.incomplete = true }
                    return
                }
                let length = Int(entry.pointee.d_namlen)
                let next = withUnsafePointer(to: &entry.pointee.d_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: length + 1) { String(validatingUTF8: $0) }
                }
                guard let next else { report.incomplete = true; continue }
                if next != "." && next != ".." {
                    try visit(parent: child, name: next, depth: depth + 1, area: childArea,
                              xlateToken: nextXlateToken, parentName: name)
                }
            }
        }
    }

    static func selfTest() throws -> Bool {
        let fm = FileManager.default
        // Foundation may shorten /private/var to /var. Only canonicalize the fixture parent.
        guard let parent = realpath(fm.temporaryDirectory.path, nil) else { return false }
        defer { free(parent) }
        let tmp = URL(fileURLWithPath: String(cString: parent), isDirectory: true).appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: tmp) }
        let root = tmp.appendingPathComponent("work")
        guard try scan(root: root.path).workspaces == 0, !fm.fileExists(atPath: root.path) else { return false }
        let title = root.appendingPathComponent("nxnative/0100000000000000_base")
        let a = title.appendingPathComponent("noprofile")
        let b = root.appendingPathComponent("macnativegames/unknown-0123456789abcdef_123/" + String(repeating: "a", count: 64))
        let foreign = title.appendingPathComponent("unrelated")
        for folder in [a, b, foreign] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        let caches = ["shader/cache/b-123456789abc.img", "shader/partial/part", "shader/ios/i",
                      "pso/mac/data", "pso/mac-work/tmp/a"].map { a.appendingPathComponent($0) }
        let others = [a.appendingPathComponent("profile/shader/cache/keep"),
                      a.appendingPathComponent("shader/notes"),
                      b.appendingPathComponent("shader/cache/unknown")]
        for file in caches + others {
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 9, count: 4096).write(to: file)
        }
        let item = a.appendingPathComponent("shader/cache/.sample")
        try Data(repeating: 7, count: 8192).write(to: item)
        try fm.linkItem(at: item, to: b.appendingPathComponent("duplicate"))
        try Data([1]).write(to: foreign.appendingPathComponent("ignored"))
        try fm.createSymbolicLink(at: a.appendingPathComponent("outside"), withDestinationURL: foreign)
        try fm.createSymbolicLink(at: b.appendingPathComponent("loop"), withDestinationURL: root)
        let alias = tmp.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: root)
        guard (try? scan(root: alias.path)) == nil else { return false }
        let shaderRoot = root.appendingPathComponent("nxnative/shader-cas-v1")
        let cas = shaderRoot.appendingPathComponent("010067300059A000")
        let pso = root.appendingPathComponent("nxnative/pipeline-cache/nt-pso-v1")
        let xlateRoot = root.appendingPathComponent("nxnative/xlate-cache-v1")
        let xlateSlot = xlateRoot.appendingPathComponent("010067300059A000")
        let token = String(repeating: "1", count: 32)
        let slotToken = String(repeating: "2", count: 32)
        let shader = cas.appendingPathComponent("cas-0.db")
        let archive = pso.appendingPathComponent("base.applegpu_g13s.\(token)\(token).pso")
        let xlateDB = xlateSlot.appendingPathComponent("xlate.db")
        let xlateWal = xlateSlot.appendingPathComponent("xlate.db-wal")
        for folder in [shaderRoot, cas, pso, xlateRoot, xlateSlot] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        for file in [shader, archive, xlateDB, xlateWal, cas.appendingPathComponent("notes"), pso.appendingPathComponent("unrelated.pso"), xlateSlot.appendingPathComponent("foreign.db")] {
            try Data(repeating: 1, count: 8192).write(to: file)
        }
        let unowned = try scan(root: root.path)
        guard unowned.files == caches.count + others.count + 1,
              unowned.pipelineBytes == 0, unowned.snapshotBytes == 0, unowned.xlateBytes == 0 else { return false }
        for folder in [shaderRoot, cas] {
            try Data((folder.lastPathComponent + "/" + token).utf8).write(to: folder.appendingPathComponent(".nt-shader-cas-v3"))
        }
        try Data().write(to: pso.appendingPathComponent(".owner-" + token))
        let xRootSentinel = xlateRoot.appendingPathComponent(".nt-xlate-root-v1")
        let xSlotSentinel = xlateSlot.appendingPathComponent(".nt-xlate-slot-v1")
        try Data(("xlate-cache-v1/" + token).utf8).write(to: xRootSentinel)
        try Data(("010067300059A000/" + token + "/" + slotToken).utf8).write(to: xSlotSentinel)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: xRootSentinel.path)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: xSlotSentinel.path)
        try fm.createSymbolicLink(at: cas.appendingPathComponent("cas-1.db"), withDestinationURL: shader)
        try fm.createSymbolicLink(at: xlateSlot.appendingPathComponent("xlate.db-journal"), withDestinationURL: xlateDB)
        let report = try scan(root: root.path)
        func bytes(_ files: [URL]) throws -> Int64 {
            try files.reduce(0) { total, file in
                var info = stat()
                guard lstat(file.path, &info) == 0 else { throw ScanError.invalidRoot }
                return total + Int64(info.st_blocks) * 512
            }
        }
        let cache = try bytes(caches + [shader, archive, xlateDB, xlateWal]), other = try bytes(others), shared = try bytes([item])
        let shaderSize = try bytes([shader]), archiveSize = try bytes([archive]), xlateSize = try bytes([xlateDB, xlateWal])
        guard report.workspaces == 2, report.files == caches.count + others.count + 5,
              report.snapshotBytes == shaderSize, report.pipelineBytes == archiveSize, report.xlateBytes == xlateSize,
              report.cacheBytes == cache, report.otherBytes == other, report.sharedBytes == shared,
              report.allocatedBytes == cache + other + shared, !report.incomplete,
              try bytes([b.appendingPathComponent("duplicate")]) == shared else { return false }
        // Two versions, a second profile and a tagged dump. No app needs to exist.
        let gameID = "0100ABCDE0000000", otherID = "0100AAAAA0000000"
        let v2 = root.appendingPathComponent("nxnative/\(gameID)_2/noprofile")
        let v10 = root.appendingPathComponent("nxnative/\(gameID)_10/noprofile")
        let profile = String(repeating: "c", count: 64)
        let second = root.appendingPathComponent("nxnative/\(gameID)_10/\(profile)")
        let dump = root.appendingPathComponent("nxnative/\(gameID)-0123456789abcdef_default/noprofile")
        let otherGame = root.appendingPathComponent("macnativegames/\(otherID)_base/noprofile")
        for dir in [v2, v10, second, dump, otherGame] {
            try fm.createDirectory(at: dir.appendingPathComponent("extract/sub"), withIntermediateDirectories: true)
        }
        let older = v2.appendingPathComponent("extract/sub/older")
        let newer = v10.appendingPathComponent("extract/newer")
        let linked = v2.appendingPathComponent("extract/shared")
        let outside = second.appendingPathComponent("notes")
        for file in [older, newer, linked, outside] {
            try Data(repeating: 3, count: 8192).write(to: file)
        }
        try fm.linkItem(at: linked, to: v10.appendingPathComponent("extract/shared"))
        try fm.createSymbolicLink(at: second.appendingPathComponent("extract/alias"), withDestinationURL: v2)
        let absent = tmp.appendingPathComponent("Absent.app")
        let library = [gameID.lowercased(), otherID].map {
            LibraryEntry(path: absent.path, title: "Test Name", bundleID: "", titleID: $0)
        }
        let expanded = try scan(root: root.path)
        let games = expanded.games(matching: " test NAME ", library: library)
        let byID = expanded.games(matching: gameID.lowercased(), library: [])
        let byPath = expanded.games(matching: "\(gameID)_10/\(profile)", library: library)
        guard !expanded.incomplete, expanded.workspaces == report.workspaces + 5,
              games.map(\.id) == [otherID, gameID], byID.count == 1,
              byID.first?.folders.map(\.version) == ["2", "10", "10", "default"],
              byPath.first?.folders.count == 1, byPath.first?.folders.first?.extractBytes == 0,
              try byPath.first?.folders.first?.bytes == bytes([outside]),
              try byID.first?.folders.first?.extractBytes == bytes([older]),
              try expanded.folders.reduce(0, { $0 + $1.extractBytes }) == bytes([older, newer]),
              try expanded.sharedBytes == shared + bytes([linked]),
              expanded.folders.reduce(0, { $0 + $1.bytes }) == expanded.allocatedBytes - expanded.sharedBytes
                - expanded.snapshotBytes - expanded.pipelineBytes - expanded.xlateBytes,
              expanded.games(matching: "unknown-", library: []).first?.id == "unknown-0123456789abcdef",
              expanded.games(matching: "unrelated", library: []).isEmpty,
              !fm.fileExists(atPath: absent.path) else { return false }
        try Data([1]).write(to: title.appendingPathComponent(String(repeating: "b", count: 64)))
        let partial = try scan(root: root.path)
        return partial.incomplete && partial.files == expanded.files && partial.allocatedBytes == expanded.allocatedBytes
            && partial.workspaces == expanded.workspaces
    }
}

private struct WorkspaceDetails: View {
    let report: ManagedStorageReport
    let library: [LibraryEntry]
    @State private var query = ""

    private func versionLabel(_ version: String) -> String {
        switch version {
        case "base": return L.build("Base game", "Базовая игра")
        case "default": return L.build("Update version unknown", "Версия обновления неизвестна")
        default: return L.build("Version \(version)", "Версия \(version)")
        }
    }

    var body: some View {
        let games = report.games(matching: query, library: library)
        VStack(alignment: .leading, spacing: 10) {
            TextField(L.build("Game, Title ID, version or folder", "Игра, Title ID, версия или папка"), text: $query)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if games.isEmpty {
                        Text(L.build("No matching folders", "Подходящих папок нет")).foregroundStyle(.secondary)
                    }
                    ForEach(games) { game in
                        Text(verbatim: (game.names + [game.id]).joined(separator: " · ")).font(.headline)
                        ForEach(game.folders) { folder in
                            let size = ByteCountFormatter.string(fromByteCount: folder.bytes, countStyle: .file)
                            let extract = ByteCountFormatter.string(fromByteCount: folder.extractBytes, countStyle: .file)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(versionLabel(folder.version))
                                    Spacer()
                                    Text(L.build("≈ \(size) · Extracted \(extract)", "≈ \(size) · Распаковано \(extract)"))
                                }
                                Text(verbatim: folder.id)
                                    .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Divider()
                    }
                }
                .textSelection(.enabled)
            }
            Text(L.build("Folder sizes exclude shared caches and hard links. Other versions may be needed for rollback.",
                         "Общие кэши и файлы с жёсткими ссылками учтены отдельно. Другие версии могут понадобиться для отката."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: 460, height: 324).padding()
    }
}

struct ManagedStorageView: View {
    let root: String
    let library: [LibraryEntry]
    var autoScan = false
    @State private var showingFolders = false
    @State private var request: UUID?
    @State private var report: ManagedStorageReport?
    @State private var failed = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack {
                if let report {
                    let size = ByteCountFormatter.string(fromByteCount: report.allocatedBytes, countStyle: .file)
                    Text(L.build("Build folders · \(report.workspaces) · ≈ \(size)", "Папки сборок · \(report.workspaces) · ≈ \(size)"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if request != nil { ProgressView().controlSize(.small) }
                Button(L.build("Estimate disk usage", "Оценить занятое место")) {
                    failed = false
                    report = nil
                    request = UUID()
                }
                .disabled(request != nil)
                .controlSize(.small)
            }
            if failed {
                Text(L.build("Choose a readable folder without symbolic links in its path.",
                             "Выберите доступную папку без символических ссылок в пути."))
                    .font(.caption).foregroundStyle(.orange)
            } else if let report {
                let cache = ByteCountFormatter.string(fromByteCount: report.cacheBytes, countStyle: .file)
                let other = ByteCountFormatter.string(fromByteCount: report.otherBytes, countStyle: .file)
                let shared = ByteCountFormatter.string(fromByteCount: report.sharedBytes, countStyle: .file)
                Text(L.build("Rebuildable graphics cache \(cache) · Other data \(other) · Hard-linked files \(shared)",
                             "Восстанавливаемый кэш графики \(cache) · Остальные данные \(other) · Общие файлы (жёсткие ссылки) \(shared)"))
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
                if report.snapshotBytes > 0 || report.pipelineBytes > 0 || report.xlateBytes > 0 {
                    let shaders = ByteCountFormatter.string(fromByteCount: report.snapshotBytes, countStyle: .file)
                    let pipelines = ByteCountFormatter.string(fromByteCount: report.pipelineBytes, countStyle: .file)
                    let xlate = ByteCountFormatter.string(fromByteCount: report.xlateBytes, countStyle: .file)
                    Text(L.build("Included in cache · Shared shaders \(shaders) · Metal pipelines \(pipelines) · Translation \(xlate)",
                                 "В том числе в кэше · Общие шейдеры \(shaders) · Конвейеры Metal \(pipelines) · Перевод \(xlate)"))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if report.incomplete {
                    Text(L.build("Some items could not be counted.", "Часть данных не удалось учесть."))
                        .font(.caption).foregroundStyle(.orange)
                }
                if !report.folders.isEmpty {
                    Button(L.build("Show folders by game and version", "Показать папки по играм и версиям")) {
                        showingFolders = true
                    }
                    .controlSize(.small)
                    .popover(isPresented: $showingFolders) {
                        WorkspaceDetails(report: report, library: library)
                    }
                }
                Text(L.build("Only Native Tactics build folders are counted. APFS copies can share space.",
                             "Учтены только папки сборок Native Tactics. Копии APFS могут занимать общие блоки."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .onAppear {
            if autoScan && request == nil && report == nil { request = UUID() }
        }
        .task(id: request) {
            guard let id = request else { return }
            let job = Task.detached(priority: .utility) { [root] in try ManagedStorageReport.scan(root: root) }
            let result = await withTaskCancellationHandler(operation: { await job.result }, onCancel: { job.cancel() })
            guard !Task.isCancelled, id == request else { return }
            switch result {
            case .success(let value): report = value
            case .failure: failed = true
            }
            request = nil
        }
    }
}
