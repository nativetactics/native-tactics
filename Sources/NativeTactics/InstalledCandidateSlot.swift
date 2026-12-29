import CryptoKit
import Darwin
import Foundation

/// A one-shot, private candidate directory. A recovered ticket never authorizes another build.
/// Keep the slot alive while the writer runs. No removal or reset is part of this primitive.
final class InstalledCandidateSlot {
    typealias ID = InstalledExchange.Identity
    private typealias X = InstalledExtraction
    enum Failure: Error { case busy, invalid }
    enum Edge: CaseIterable { case directory, created, written, synced, renamed, committed }
    enum State: Equatable { case empty, draft, resume(Ticket) }

    struct Ticket: Codable, Equatable {
        let id: UUID
        let root, slot, directory, source: ID
        let key, binding, rootPathHash: String
        let recordInode: UInt64
        let generation: UInt32
        let birth, nanos: Int

        fileprivate func bytes() throws -> Data {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let digest = X.hex(SHA256.hash(data: try encoder.encode(self)))
            return Data("NT-STARTED-1\t\(id.uuidString)\t\(binding)\t\(digest)\n".utf8)
        }
    }

    /// The normal operation takes a shared root lease, maintenance an exclusive one.
    final class Gate {
        let url: URL
        let identity: ID
        fileprivate let fd: Int32
        fileprivate let exclusive: Bool

        init(_ url: URL, exclusive: Bool = false, expected: ID? = nil) throws {
            let d = try X.directory(url)
            do {
                guard flock(d, (exclusive ? LOCK_EX : LOCK_SH) | LOCK_NB) == 0 else {
                    throw errno == EWOULDBLOCK ? Failure.busy : Failure.invalid
                }
                let id = try ID.directory(d)
                guard expected == nil || expected == id else { throw Failure.invalid }
                self.identity = id
            } catch { close(d); throw error }
            self.fd = d
            self.url = url
            self.exclusive = exclusive
            try check()
        }

        func check() throws {
            guard try X.Stamp.descriptor(fd).mode & 0o7777 == 0o700, try ID.directory(fd) == identity else {
                throw Failure.invalid
            }
            let now = try X.directory(url)
            defer { close(now) }
            guard try ID.directory(now) == identity else { throw Failure.invalid }
        }
        deinit { close(fd) }
    }

    private let gate, slot: Gate
    private let key, binding: String
    private let source: ID
    private var draft: String { key + ".draft" }
    private var record: String { key + ".started" }

    init(_ gate: Gate, key: String, source: ID, binding: String, create: Bool = false) throws {
        guard !gate.exclusive, InstalledBuild.validSHA(key), InstalledBuild.validSHA(binding),
              source.valid, source.volume == gate.identity.volume, !source.aliases(gate.identity)
        else { throw Failure.invalid }
        try gate.check()
        var s = stat()
        if create, fstatat(gate.fd, key, &s, AT_SYMLINK_NOFOLLOW) != 0 {
            guard errno == ENOENT else { throw Failure.invalid }
            // A missing child under an existing pointer requires inspection, never recreation.
            for name in [key + ".started", key + ".draft"] {
                guard fstatat(gate.fd, name, &s, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT
                else { throw Failure.invalid }
            }
            guard mkdirat(gate.fd, key, 0o700) == 0 || errno == EEXIST else { throw Failure.invalid }
        }
        // Open only the component below the held parent. A replacement path cannot redirect mkdirat.
        let url = try InstalledStore.subdirectory(gate.url, key, create: false)
        slot = try Gate(url, exclusive: true, expected: ID.child(key, of: gate.fd))
        self.gate = gate
        self.key = key
        self.binding = binding
        self.source = source
        try anchored()
    }

    private func anchored() throws {
        try gate.check()
        try slot.check()
        guard try ID.child(key, of: gate.fd) == slot.identity,
              slot.identity.volume == source.volume, !slot.identity.aliases(source) else { throw Failure.invalid }
    }

    private func file(_ name: String) throws -> stat? {
        var st = stat()
        if fstatat(gate.fd, name, &st, AT_SYMLINK_NOFOLLOW) != 0 {
            guard errno == ENOENT else { throw Failure.invalid }
            return nil
        }
        guard st.st_mode & S_IFMT == S_IFREG, st.st_mode & 0o7777 == 0o600, st.st_nlink == 1,
              st.st_uid == getuid(), st.st_dev == source.volume, (0...256).contains(st.st_size)
        else { throw Failure.invalid }
        return st
    }

    private func child(_ id: UUID) throws -> ID {
        let name = id.uuidString
        let d = openat(slot.fd, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_DIRECTORY)
        guard d >= 0 else { throw Failure.invalid }
        defer { close(d) }
        let current = try ID.directory(d)
        guard try X.Stamp.descriptor(d).mode & 0o7777 == 0o700,
              current == (try ID.child(name, of: slot.fd)), current.volume == source.volume,
              !current.aliases(source) else { throw Failure.invalid }
        return current
    }

    private func ticket(_ id: UUID, _ st: stat) throws -> Ticket {
        Ticket(id: id, root: gate.identity, slot: slot.identity, directory: try child(id),
               source: source, key: key, binding: binding, rootPathHash: X.hex(SHA256.hash(data: Data(gate.url.path.utf8))),
               recordInode: st.st_ino,
               generation: st.st_gen, birth: st.st_birthtimespec.tv_sec, nanos: st.st_birthtimespec.tv_nsec)
    }

    private func matches(_ name: String, _ expected: Ticket) throws {
        guard let st = try file(name), try ticket(expected.id, st) == expected,
              try X.bytes(gate.url.appendingPathComponent(name), nextTo: X.Stamp(st), max: 256,
                          keep: true).data == expected.bytes(),
              let after = try file(name), try X.Stamp(after) == X.Stamp(st),
              try child(expected.id) == expected.directory else { throw Failure.invalid }
        try anchored()
    }

    func vacantDirectory() throws -> URL {
        guard try state() == .empty else { throw Failure.invalid }
        return slot.url
    }

    /// There is no constructor from a recovered Ticket. Cancellation and
    /// dispatch compete for the same in-process right and only one may win.
    final class Attempt {
        private let owner: InstalledCandidateSlot
        let job: Ticket
        private let mutex=NSLock()
        private var held=true
        fileprivate init(_ owner:InstalledCandidateSlot, _ job:Ticket) {
            self.owner=owner
            self.job=job
        }
        func handoff<T>(stop:()->Bool, _ body:() throws -> T) throws -> T {
            guard try owner.state() == .resume(job) else { throw Failure.invalid }
            try owner.readyForFirstUse(job)
            let cancelled=stop()
            mutex.lock()
            guard held,!cancelled else { mutex.unlock(); throw Failure.invalid }
            held=false
            mutex.unlock()
            return try body()
        }
        @discardableResult
        func withdrawIfUnsent(_ observe: (Retirement) throws -> Void = { _ in }) throws -> Bool {
            mutex.lock()
            guard held else { mutex.unlock(); return false }
            held=false
            mutex.unlock()
            try owner.withdraw(job,observe)
            return true
        }
    }

    func reserve() throws -> Attempt { try Attempt(self,start()) }
    enum Retirement: CaseIterable { case parked, checked, released }

    // Keep an independent barrier until both moves are durable and checked.
    // The tiny cancellation receipt remains as evidence. There is deliberately
    // no app data here and no check-then-unlink race on a reassigned name.
    private static let retiring="org.nativetactics.candidate.retiring.v1"
    private func withdraw(_ job:Ticket,_ observe:(Retirement) throws -> Void) throws {
        guard try state() == .resume(job) else { throw Failure.invalid }
        try readyForFirstUse(job)
        let from=job.id.uuidString
        let parked=".unsent-"+from
        let child=try X.directory(directory(job))
        defer { close(child) }
        let marker=openat(gate.fd,record,O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard marker>=0 else { throw Failure.invalid }
        defer { close(marker) }
        let data=try job.bytes()
        func checkMarker(_ parent:Int32,_ at:URL) throws {
            let name=at.lastPathComponent
            var st=stat()
            let stamp=try X.Stamp.descriptor(marker)
            guard fstatat(parent,name,&st,AT_SYMLINK_NOFOLLOW)==0,
                  st.st_ino==job.recordInode, st.st_gen==job.generation, st.st_dev==job.root.volume,
                  st.st_birthtimespec.tv_sec==job.birth, st.st_birthtimespec.tv_nsec==job.nanos,
                  st.st_mode & 0o7777 == 0o600, try X.Stamp(st)==stamp,
                  try X.bytes(at,nextTo:stamp,max:256,keep:true).data==data
            else { throw Failure.invalid }
        }
        let holding=gate.url.appendingPathComponent(parked,isDirectory:true)
        func validate(_ names:[String]) throws {
            try anchored()
            guard try ID.directory(child)==job.directory,
                  try ID.child(parked,of:gate.fd)==job.directory,
                  try X.Stamp.descriptor(child).mode & 0o7777 == 0o700,
                  try X.names(holding,stamp:X.Stamp.descriptor(child))==names,
                  try X.names(slot.url,stamp:X.Stamp.descriptor(slot.fd)).isEmpty,
                  try file(draft)==nil else { throw Failure.invalid }
        }
        try checkMarker(gate.fd,gate.url.appendingPathComponent(record))
        try readyForFirstUse(job)
        let seal=Data(SHA256.hash(data:data))
        let rc=seal.withUnsafeBytes { fsetxattr(slot.fd,Self.retiring,$0.baseAddress,$0.count,0,XATTR_CREATE) }
        guard rc==0,fsync(slot.fd)==0 else { throw Failure.invalid }
        try anchored()
        guard try ID.directory(child)==job.directory,
              renameatx_np(slot.fd,from,gate.fd,parked,UInt32(RENAME_EXCL))==0,
              fsync(slot.fd)==0, fsync(gate.fd)==0 else { throw Failure.invalid }
        try observe(.parked)
        try validate([])
        try observe(.checked)
        try checkMarker(gate.fd,gate.url.appendingPathComponent(record))
        try validate([])
        guard renameatx_np(gate.fd,record,child,"intent",UInt32(RENAME_EXCL))==0,
              fsync(child)==0,fsync(gate.fd)==0 else { throw Failure.invalid }
        try observe(.released)
        try validate(["intent"])
        try checkMarker(child,holding.appendingPathComponent("intent"))
        var current=Data(count:seal.count)
        let length=current.withUnsafeMutableBytes { fgetxattr(slot.fd,Self.retiring,$0.baseAddress,$0.count,0,0) }
        guard length==seal.count, current==seal, fsync(child)==0, fsync(gate.fd)==0,
              fremovexattr(slot.fd,Self.retiring,0)==0, fsync(slot.fd)==0,
              try state() == .empty else { throw Failure.invalid }
    }

    func state() throws -> State {
        try anchored()
        guard fgetxattr(slot.fd,Self.retiring,nil,0,0,0) == -1, errno==ENOATTR
        else { throw Failure.invalid }
        let before = try X.Stamp.descriptor(slot.fd)
        let names = try X.names(slot.url, stamp: before)
        let pending = try file(draft)
        let final = try file(record)
        let result: State
        if names.isEmpty && pending == nil && final == nil {
            result = .empty
        } else {
            guard names.count == 1, let id = UUID(uuidString: names[0]), id.uuidString == names[0]
            else { throw Failure.invalid }
            if let final {
                guard pending == nil, fsync(gate.fd) == 0 else { throw Failure.invalid }
                let value = try ticket(id, final)
                try matches(record, value)
                result = .resume(value)
            } else {
                _ = try child(id)
                result = .draft
            }
        }
        try anchored()
        guard try X.Stamp.descriptor(slot.fd) == before else { throw Failure.invalid }
        return result
    }

    private func readyForFirstUse(_ ticket: Ticket) throws {
        let folder = slot.url.appendingPathComponent(ticket.id.uuidString, isDirectory: true)
        guard try child(ticket.id) == ticket.directory,
              try X.names(folder, stamp: X.Stamp.path(folder)).isEmpty,
              try child(ticket.id) == ticket.directory else { throw Failure.invalid }
        try anchored()
    }

    /// Only a successful return from start grants the first caller its single launch.
    func start(_ hook: (Edge) throws -> Void = { _ in }) throws -> Ticket {
        guard try state() == .empty else { throw Failure.invalid }
        let id = UUID()
        guard mkdirat(slot.fd, id.uuidString, 0o700) == 0 else { throw Failure.invalid }
        let childID = try child(id)
        guard fsync(slot.fd) == 0, fsync(gate.fd) == 0 else { throw Failure.invalid }
        try hook(.directory)
        try anchored()
        let fd = openat(gate.fd, draft, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw Failure.invalid }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0 else { throw Failure.invalid }
        let value = try ticket(id, st)
        guard value.directory == childID else { throw Failure.invalid }
        try hook(.created)
        let bytes = try value.bytes()
        guard bytes.withUnsafeBytes({ Darwin.write(fd, $0.baseAddress, bytes.count) }) == bytes.count
        else { throw Failure.invalid }
        try hook(.written)
        guard fsync(fd) == 0 else { throw Failure.invalid }
        try hook(.synced)
        guard try state() == .draft else { throw Failure.invalid }
        try readyForFirstUse(value)
        try matches(draft, value)
        guard renameatx_np(gate.fd, draft, gate.fd, record, UInt32(RENAME_EXCL)) == 0
        else { throw Failure.invalid }
        try hook(.renamed)
        guard fsync(gate.fd) == 0 else { throw Failure.invalid }
        try hook(.committed)
        guard try state() == .resume(value) else { throw Failure.invalid }
        try readyForFirstUse(value)
        return value
    }

    func directory(_ ticket: Ticket) throws -> URL {
        guard try state() == .resume(ticket) else { throw Failure.invalid }
        return slot.url.appendingPathComponent(ticket.id.uuidString, isDirectory: true)
    }
}
