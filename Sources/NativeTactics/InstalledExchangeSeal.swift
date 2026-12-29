import CryptoKit
import Darwin
import Foundation

/// A distinct high-water mark on the transaction's private parent, outside
/// the numbered journal. Losing log files alone must never re-arm a rollback.
/// Requires xattrs and directory fsync. No fallback to a weaker format.
final class InstalledExchangeSeal {
    typealias E = InstalledExchange
    typealias X = InstalledExtraction
    private let parent: URL
    private let fd: Int32
    private let identity: E.Identity
    private let binding: String
    private let key: String
    private static let draftKey = "org.nativetactics.exchange.draft.v1"
    private static let privatePrefix = "org.nativetactics.exchange.v1."

    /// A user can explicitly select the other half of an exchange by path,
    /// despite its private parent's mode. Reject it even after a rollback.
    static func requirePublicParent(_ url:URL) throws {
        let d=open(url.path,O_RDONLY|O_DIRECTORY|O_CLOEXEC|O_NOFOLLOW_ANY)
        guard d>=0 else { throw E.invalid }
        defer { close(d) }
        var names=[CChar](repeating:0,count:64<<10)
        let n=names.withUnsafeMutableBufferPointer { flistxattr(d,$0.baseAddress,$0.count,0) }
        if n<0 && errno==ENOTSUP { return } // No exchange can be sealed on that volume.
        guard n>=0, n<=names.count else { throw E.invalid }
        let prefix=privatePrefix.utf8.map { CChar(bitPattern:$0) }
        guard !names.prefix(n).split(separator:0).contains(where:{ $0.starts(with:prefix) }) else { throw E.invalid }
    }
    private static func digest(_ data: Data) -> String { X.hex(SHA256.hash(data:data)) }

    init(root:URL, directory:E.Identity, job:E.Transaction) throws {
        let path = root.deletingLastPathComponent()
        let p = try X.directory(path)
        do {
            let id = try E.Identity.directory(p)
            guard !id.aliases(directory), id.volume == directory.volume,
                  try X.Stamp.descriptor(p).mode & 0o7777 == 0o700,
                  try E.Identity.child(root.lastPathComponent,of:p) == directory else { throw E.invalid }
            let enc = JSONEncoder()
            enc.outputFormatting = [.sortedKeys,.withoutEscapingSlashes]
            var body = try enc.encode([id,directory])
            body.append(try enc.encode(job))
            body.append(Data(root.path.utf8))
            binding = Self.digest(body)
            identity = id
        } catch { close(p); throw error }
        key = Self.privatePrefix + job.id.uuidString + "."
        parent = path
        fd = p
    }
    deinit { close(fd) }

    private func anchored() throws {
        let live = try X.directory(parent)
        defer { close(live) }
        guard try E.Identity.directory(live)==identity, try E.Identity.directory(fd)==identity,
              try X.Stamp.descriptor(fd).mode & 0o7777 == 0o700 else { throw E.invalid }
    }
    private static func read(_ d:Int32, _ name:String, limit:Int=64) throws -> Data? {
        var bytes = Data(count:limit)
        let n = bytes.withUnsafeMutableBytes { fgetxattr(d,name,$0.baseAddress,$0.count,0,0) }
        if n == -1 && errno == ENOATTR { return nil }
        guard n > 0 && n <= limit else { throw E.invalid }
        return bytes.prefix(n)
    }
    private static func create(_ d:Int32, _ name:String, _ bytes:Data) throws {
        let rc = bytes.withUnsafeBytes { fsetxattr(d,name,$0.baseAddress,$0.count,0,XATTR_CREATE) }
        guard rc == 0, fsync(d)==0,
              try read(d,name,limit:bytes.count)==bytes else { throw E.invalid }
    }

    /// The caller explicitly prepares a new job. A reader never creates a root.
    func begin() throws {
        try anchored()
        let value = Data(binding.utf8)
        if let known = try Self.read(fd,key+"root") {
            guard known == value else { throw E.invalid }
        } else {
            try Self.create(fd,key+"root",value)
        }
        try anchored()
    }

    /// An interrupted rename may leave exactly one *newer* immutable record.
    /// Fsync it before recording its digest. An older prefix or a gap always fails.
    func verify(_ hashes:[String], hasDraft:Bool, logFD:Int32) throws {
        try anchored()
        guard hashes.count<=5 else { throw E.invalid }
        let root = try Self.read(fd,key+"root")
        guard root == Data(binding.utf8) || (root == nil && hashes.isEmpty && !hasDraft) else { throw E.invalid }
        var pending: (String,Data)?
        for n in 0..<5 {
            let name = key+String(n)
            let found = try Self.read(fd,name)
            if n >= hashes.count {
                guard found == nil else { throw E.invalid }
                continue
            }
            let value = Data(Self.digest(Data((binding+hashes[n]).utf8)).utf8)
            if found == nil && n == hashes.count-1 && !hasDraft { pending=(name,value) }
            else if found != value { throw E.invalid }
        }
        if let (k,v) = pending {
            guard fsync(logFD)==0 else { throw E.invalid }
            try Self.create(fd,k,v)
        }
        try anchored()
    }

    /// Bind an unpublished file to its exact inode, creation time, operation
    /// and bytes before writing. Copying an xattr onto a new file does not work.
    private func prefix(_ handle:Int32) throws -> Data {
        var s=stat()
        guard fstat(handle,&s)==0, s.st_uid==getuid(), s.st_mode & S_IFMT == S_IFREG,
              s.st_nlink==1, s.st_mode & 0o7777==0o600 else { throw E.invalid }
        let id = "\(s.st_dev)/\(s.st_ino)/\(s.st_gen)/\(s.st_birthtimespec.tv_sec)/\(s.st_birthtimespec.tv_nsec)"
        return Data(Self.digest(Data((binding+id).utf8)).utf8)
    }
    func startDraft(_ handle:Int32, data:Data) throws {
        try Self.create(handle,Self.draftKey,try prefix(handle)+data)
    }
    func planned(_ handle:Int32, cap:Int) throws -> Data {
        guard let data = try Self.read(handle,Self.draftKey,limit:cap+64),
              data.count > 64, data.prefix(64) == (try prefix(handle)) else { throw E.invalid }
        return Data(data.dropFirst(64))
    }
}
