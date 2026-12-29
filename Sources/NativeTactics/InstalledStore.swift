import CryptoKit
import Darwin
import Foundation

/// Private, immutable storage. An archive contains only small auxiliary inputs.
/// It can never authorize a build. A consumer always starts with the selected, signed app.
struct InstalledStore {
    typealias X = InstalledExtraction
    typealias Evidence = InstalledBuild.Evidence
    let base: URL
    static var application: Self { Self(base: Paths.support) }
    static let folder = "local-inputs-v1"

    static func key(_ evidence: Evidence) -> String {
        X.hex(SHA256.hash(data: evidence.encoded))
    }

    /// The caller supplies a single generated component, not a path from an input file.
    static func subdirectory(_ parent: URL, _ part: String, create: Bool, exclusive: Bool = false) throws -> URL {
        guard !part.isEmpty, part != ".", part != "..", part.utf8.count <= 100,
              part.utf8.allSatisfy({ (45...46).contains($0) || (48...57).contains($0)
                  || (65...90).contains($0) || (97...122).contains($0) }) else { throw X.invalid }
        let p = try X.directory(parent)
        defer { close(p) }
        if create, mkdirat(p, part, 0o700) != 0, exclusive || errno != EEXIST { throw X.invalid }
        let url = parent.appendingPathComponent(part, isDirectory: true)
        let d = openat(p, part, O_NOFOLLOW_ANY | O_DIRECTORY | O_RDONLY | O_CLOEXEC)
        guard d >= 0 else { throw X.invalid }
        defer { close(d) }
        try X.canonical(url)
        let found = try X.Stamp.descriptor(d)
        guard found.mode & 0o077 == 0, found.volume == (try X.Stamp.descriptor(p)).volume,
              found == (try X.Stamp.path(url)), try X.Stamp.descriptor(p) == X.Stamp.path(parent)
        else { throw X.invalid }
        return url
    }

    /// A temporary directory is always created exclusively, and only the inode we
    /// created is eligible for cleanup. Never enumerate and delete unrelated entries.
    final class PrivateDirectory {
        let url: URL
        private let created: X.Stamp
        private var closed = false
        init(in parent: URL) throws {
            url = try InstalledStore.subdirectory(parent, ".nt-" + UUID().uuidString, create:true, exclusive:true)
            created = try X.Stamp.path(url)
        }
        func check() throws {
            guard !closed else { throw X.invalid }
            try X.canonical(url)
            let current = try X.Stamp.path(url)
            guard current.isDirectory, current.volume == created.volume, current.inode == created.inode,
                  current.mode == created.mode else { throw X.invalid }
        }
        func discard() throws {
            if closed { return }
            try check()
            try FileManager.default.removeItem(at: url)
            closed = true
        }
        func publish(to parent: URL, key: String) throws {
            try check()
            guard InstalledBuild.validSHA(key), parent.path == url.deletingLastPathComponent().path else { throw X.invalid }
            let p = try X.directory(parent)
            defer { close(p) }
            let dir = try X.directory(url)
            defer { close(dir) }
            guard fsync(dir) == 0,
                  renameatx_np(p, url.lastPathComponent, p, key, UInt32(RENAME_EXCL)) == 0 else { throw X.invalid }
            closed = true
            guard fsync(p) == 0 else { throw X.invalid }
        }
        deinit { try? discard() }
    }

    func directory(_ evidence: Evidence, create: Bool) throws -> URL {
        guard evidence.valid else { throw X.invalid }
        let root = try Self.subdirectory(base, Self.folder, create:create)
        return try Self.subdirectory(root, evidence.title, create:create)
    }

    func load(_ evidence: Evidence, stop: () -> Bool = { false }) throws -> X.Snapshot {
        let parent = try directory(evidence, create:false)
        let folder = try Self.subdirectory(parent, Self.key(evidence), create:false)
        let stamp = try X.Stamp.path(folder)
        guard try X.names(folder, stamp: stamp) == [evidence.version] else { throw X.invalid }
        let url = try Self.subdirectory(folder, evidence.version, create:false)
        let restored = try X.scan(url, title:evidence.title, version:evidence.version, archive:evidence, stop:stop)
        guard try X.Stamp.path(folder) == stamp else { throw X.invalid }
        return restored
    }

    /// Invalid or conflicting old data remains untouched. A concurrent writer either
    /// wins with identical verified content, or this build declines the fast path.
    func persist(_ snapshot: X.Snapshot, stop: () -> Bool = { false }) throws -> X.Snapshot {
        let evidence = snapshot.record
        try snapshot.check()
        guard snapshot.stamps["RomFS.img"] != nil, !stop() else { throw X.invalid }
        let parent = try directory(evidence, create:true)
        let lock = try X.directory(parent)
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw X.invalid }
        let key = Self.key(evidence)
        var s = stat()
        if fstatat(lock, key, &s, AT_SYMLINK_NOFOLLOW) == 0 { return try load(evidence, stop:stop) }
        guard errno == ENOENT else { throw X.invalid }
        let temp = try PrivateDirectory(in:parent)
        let staged = try X.copy(snapshot, to:temp.url.appendingPathComponent(evidence.version), stop:stop)
        try snapshot.check()
        try staged.check()
        guard !stop(), try X.Stamp.descriptor(lock) == X.Stamp.path(parent) else { throw X.invalid }
        try temp.publish(to:parent, key:key)
        return try load(evidence, stop:stop)
    }
}
