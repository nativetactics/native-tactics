import CryptoKit
import Darwin
import Foundation

/// A visible path stays busy across process exits, both swaps and the
/// post-install checks. No registration database or app bundle is modified.
/// The marker and its witness live on the same filesystem as the two apps.
/// Only participants in this protocol observe the gate.
final class InstalledExchangeBarrier {
    typealias E = InstalledExchange
    typealias X = InstalledExtraction
    private let front, back: Int32
    private let left, right: URL
    private let place, owner: E.Identity
    private let log: InstalledExchangeLog
    private let name, master, closed: String
    private let job: E.Transaction

    private struct Binding: Encodable {
        let version: Int
        let location, store: E.Identity
        let name: String
        let job: E.Transaction
        let inode: UInt64
        let born: Int64
        let nanos: Int32
        let generation: UInt32
    }

    static func leaf(for visible: URL) throws -> String {
        let key = visible.lastPathComponent.precomposedStringWithCanonicalMapping
            .folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        guard key.hasSuffix(".app"), key != ".app", !key.hasPrefix("."), E.component(key)
        else { throw E.invalid }
        return ".nt-update-" + X.hex(SHA256.hash(data: Data(key.utf8))) + ".noindex"
    }

    /// Check only after pinning the current app inode. Writers must own both
    /// directory locks before entering, leaving or altering the gate.
    static func requireAvailable(_ url: URL) throws {
        let component = try leaf(for: url)
        let parent = url.deletingLastPathComponent()
        let fd = open(parent.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard fd >= 0 else { throw E.invalid }
        defer { close(fd) }
        guard try absent(component, fd) else { throw E.invalid }
    }
    private static func absent(_ component: String, _ d: Int32) throws -> Bool {
        var s = stat()
        if fstatat(d, component, &s, AT_SYMLINK_NOFOLLOW) == 0 { return false }
        guard errno == ENOENT else { throw E.invalid }
        return true
    }

    init(_ visible: URL, log: InstalledExchangeLog) throws {
        self.log = log
        self.job = log.job
        name = try Self.leaf(for: visible)
        left = visible.deletingLastPathComponent()
        right = log.root.deletingLastPathComponent()
        master = ".busy-" + log.job.id.uuidString
        closed = ".released-" + log.job.id.uuidString
        let a = try X.directory(left)
        do {
            let b = try X.directory(right)
            do {
                place = try E.Identity.directory(a)
                owner = try E.Identity.directory(b)
                guard !place.aliases(owner), place.volume == owner.volume,
                      place.volume == job.old.object.volume,
                      try X.Stamp.descriptor(b).mode & 0o7777 == 0o700 else { throw E.invalid }
            } catch { close(b); throw error }
            front = a
            back = b
        } catch { close(a); throw error }
    }
    deinit { close(front); close(back) }

    private func anchored() throws {
        let a = try X.directory(left)
        defer { close(a) }
        let b = try X.directory(right)
        defer { close(b) }
        guard try E.Identity.directory(a) == place, try E.Identity.directory(b) == owner,
              try E.Identity.directory(front) == place, try E.Identity.directory(back) == owner,
              try X.Stamp.descriptor(back).mode & 0o7777 == 0o700 else { throw E.invalid }
    }

    private func bytes(_ fd: Int32) throws -> Data {
        var s = stat()
        guard fstat(fd, &s) == 0, (s.st_mode & S_IFMT) == S_IFREG,
              (s.st_mode & 0o7777) == 0o600, s.st_uid == getuid(),
              s.st_dev == place.volume, s.st_ino != 0, s.st_birthtimespec.tv_sec > 0 else { throw E.invalid }
        let binding = Binding(version: 1, location: place, store: owner, name: name,
                              job: job, inode: s.st_ino, born: Int64(s.st_birthtimespec.tv_sec),
                              nanos: Int32(s.st_birthtimespec.tv_nsec), generation: s.st_gen)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return Data(SHA256.hash(data: try encoder.encode(binding)))
    }
    private func create() throws {
        let fd = openat(back, master, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw E.invalid }
        defer { close(fd) }
        let data = try bytes(fd)
        let n = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        guard n == data.count, fsync(fd) == 0, fsync(back) == 0 else { throw E.invalid }
    }

    /// A matching byte string alone never permits withdrawal. Check the
    /// publication and private witness as two names for the identical inode.
    private func verify(_ marker: (String, Int32)?) throws {
        try anchored()
        let fd = openat(back, master, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw E.invalid }
        defer { close(fd) }
        let s = try X.Stamp.descriptor(fd, allowPair: true)
        let expected = try bytes(fd)
        guard s.bytes == expected.count, s.count == (marker == nil ? 1 : 2) else { throw E.invalid }
        var actual = Data(count: expected.count)
        let n = actual.withUnsafeMutableBytes { pread(fd, $0.baseAddress, $0.count, 0) }
        guard n == expected.count, actual == expected else { throw E.invalid }
        func matched(_ file: String, _ parent: Int32) throws {
            var a = stat()
            guard fstatat(parent, file, &a, AT_SYMLINK_NOFOLLOW) == 0,
                  try X.Stamp(a, allowPair: true) == s else { throw E.invalid }
        }
        try matched(master, back)
        if let m = marker { try matched(m.0, m.1) }
        guard try X.Stamp.descriptor(fd, allowPair: true) == s else { throw E.invalid }
    }

    func enter(orResume journal: E.Journal, beforeFirstSwap: Bool) throws {
        try anchored()
        guard try log.current() == journal, journal.job == job,
              try Self.absent(closed, back) else { throw E.invalid }
        if try Self.absent(name, front) {
            guard beforeFirstSwap, journal.phase == .prepared else { throw E.invalid }
            if try Self.absent(master, back) { try create() }
            try verify(nil)
            guard linkat(back, master, front, name, 0) == 0 else { throw E.invalid }
        }
        guard fsync(back) == 0, fsync(front) == 0 else { throw E.invalid }
        try held()
    }
    func held() throws {
        try verify((name, front))
        guard try Self.absent(closed, back) else { throw E.invalid }
    }
    func finish(_ witness: InstalledLibraryLease.VerifiedRelease) throws {
        let journal = witness.journal
        guard witness.log === log, journal.job == job, try log.current() == journal,
              journal.phase == .complete || journal.phase == .restored else { throw E.invalid }
        if try Self.absent(closed, back) {
            try held()
            // Never replace an unrelated file. Preserve the witness and
            // retirement evidence inside the private transaction directory.
            guard renameatx_np(front, name, back, closed, UInt32(RENAME_EXCL)) == 0 else { throw E.invalid }
        }
        guard fsync(back) == 0, fsync(front) == 0, try Self.absent(name, front) else { throw E.invalid }
        try verify((closed, back))
        guard try log.current() == journal else { throw E.invalid }
    }
}
