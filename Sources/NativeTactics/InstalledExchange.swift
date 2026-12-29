import Darwin
import Foundation

/// A replay decision, never permission to install an untested build. A prepared pair
/// is immutable. Files and directory identities must be measured again while the
/// installer holds its lease. Absence of a confirmed journal is not a commit.
enum InstalledExchange {
    typealias Digest = String
    typealias X = InstalledExtraction
    static var invalid: BuildError { InstalledBuild.unavailable }
    static func digest(_ text: String) -> Bool { InstalledBuild.validSHA(text) }
    struct Identity: Equatable, Hashable, Codable {
        let volume: Int32
        let inode: UInt64
        let generation: UInt32
        let born: Int64
        let nanos: Int32
        var valid: Bool {
            inode != 0 && born > 0 && (0..<1_000_000_000).contains(nanos)
        }
        func aliases(_ object: Self) -> Bool { volume == object.volume && inode == object.inode }
        init(volume: Int32, inode: UInt64, generation: UInt32, born: Int64, nanos: Int32) {
            self.volume=volume; self.inode=inode; self.generation=generation; self.born=born; self.nanos=nanos
        }
        init(_ s: stat) throws {
            guard (s.st_mode & S_IFMT) == S_IFDIR, s.st_uid == getuid(),
                  s.st_mode & 0o022 == 0, let ns=Int32(exactly:s.st_birthtimespec.tv_nsec) else {
                throw InstalledExchange.invalid
            }
            self.init(volume:s.st_dev, inode:s.st_ino, generation:s.st_gen, born:Int64(s.st_birthtimespec.tv_sec), nanos:ns)
            if !valid { throw InstalledExchange.invalid }
        }
        static func directory(_ fd: Int32) throws -> Self {
            var s=stat()
            guard fstat(fd,&s)==0 else { throw InstalledExchange.invalid }
            return try Self(s)
        }
        static func child(_ name:String, of parent:Int32) throws -> Self {
            var s=stat()
            guard InstalledExchange.component(name),
                  fstatat(parent,name,&s,AT_SYMLINK_NOFOLLOW)==0 else { throw InstalledExchange.invalid }
            return try Self(s)
        }
    }

    /// Use a single leaf under an already opened parent. Never decode path separators.
    static func component(_ name:String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && name.utf8.count<=255 &&
        !name.utf8.contains { $0<32 || $0==127 || $0==47 || $0==92 || $0==58 }
    }

    struct Item: Equatable, Codable {
        let object: Identity
        let content: Digest
        var valid: Bool { object.valid && InstalledExchange.digest(content) }
    }
    /// The prior rollback is a separate generation, not a second name for the
    /// currently installed app. A new complete archive exists before exchange.
    struct Transaction: Equatable, Codable {
        let id: UUID
        let title: String
        let old, next: Item
        let previous: Item?
        let archive: Item
        let accepted: Digest
        var valid: Bool {
            let items = [old,next,archive] + (previous.map { [$0] } ?? [])
            return InstalledBuild.isTitle(title) && InstalledExchange.digest(accepted) &&
                items.allSatisfy { $0.valid } &&
                items.allSatisfy { item in items.filter { $0.object.aliases(item.object) }.count == 1 } &&
                old.object.volume == next.object.volume
        }
    }
    enum Phase: String, Codable, CaseIterable {
        case prepared, exchanged, reverting, restored, confirmed, retiring, complete
    }
    /// Issued by the caller only after checking the actual visible game and
    /// reconstructing the previous game from that installation and the new archive.
    struct Proof: Equatable, Codable {
        let id: UUID
        let installed, restored, archive: Item
        let accepted: Digest
        let launched: Bool
        let signaturesChecked: Bool
        func proves(_ job:Transaction) -> Bool {
            id == job.id && installed == job.next && archive == job.archive &&
            restored.valid && restored.content == job.old.content &&
            ![job.next,job.old,job.archive,job.previous].compactMap { $0 }.contains { restored.object.aliases($0.object) } &&
            accepted == job.accepted && launched && signaturesChecked
        }
    }
    struct Journal: Equatable, Codable {
        let job: Transaction
        let phase: Phase
        let proof: Proof?
        var valid: Bool {
            guard job.valid else { return false }
            switch phase {
            case .confirmed, .retiring, .complete: return proof?.proves(job) == true
            default: return proof == nil
            }
        }
    }
    struct Observed {
        let visible: Item
        let hidden: Item?
        let previous: Item?
        let archive: Item
        let exclusive: Bool
        let readersIdle: Bool
        let intact: Bool
    }

    enum Action: Equatable {
        case hold
        case exchange
        case recordExchange
        case checkInstalled
        case reverse
        case recordRestored
        case checkRestored
        case beginRetirement
        case retirePrevious
        case retireHidden
        case recordComplete
        case finished
    }
    static func next(_ j: Journal?, _ s: Observed, expected:Transaction) -> Action {
        guard let j, j.job == expected, j.valid, s.exclusive, s.readersIdle, s.intact,
              s.archive == j.job.archive else { return .hold }
        let job=j.job
        let before=s.visible==job.old && s.hidden==job.next
        let after=s.visible==job.next && s.hidden==job.old
        if s.previous != job.previous &&
           !(s.previous == nil && (j.phase == .retiring || j.phase == .complete)) { return .hold }
        switch j.phase {
        case .prepared:
            return before ? .exchange : (after ? .recordExchange : .hold)
        case .exchanged:
            return after ? .checkInstalled : .hold
        case .reverting:
            return after ? .reverse : (before ? .recordRestored : .hold)
        case .restored:
            return before ? .checkRestored : .hold
        case .confirmed:
            return after ? .beginRetirement : .hold
        case .retiring:
            guard s.visible==job.next else { return .hold }
            if s.previous != nil { return after ? .retirePrevious : .hold }
            if after { return .retireHidden }
            return s.hidden == nil ? .recordComplete : .hold
        case .complete:
            return s.visible==job.next && s.hidden==nil && s.previous==nil ? .finished : .hold
        }
    }
}
