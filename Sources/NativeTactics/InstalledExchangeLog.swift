import CryptoKit
import Darwin
import Foundation

/// A short append-only log per accepted transaction. An entry is durable before
/// the caller is allowed to perform its corresponding filesystem operation.
/// The independent expected job and lease must be supplied by the coordinator.
/// Checksums catch corruption, not an attacker controlling the same account.
final class InstalledExchangeLog {
    typealias E=InstalledExchange
    typealias X=InstalledExtraction
    typealias J=E.Journal
    enum Event: CaseIterable { case created, written, synced, renamed, committed }
    typealias Hook=(Event) throws -> Void
    let job:E.Transaction
    let root:URL
    private let fd:Int32
    private let identity:E.Identity
    private let seal:InstalledExchangeSeal
    private var temp:String { ".writing-"+job.id.uuidString }
    private static let cap=8192
    private struct Entry:Codable,Equatable {
        let version:Int
        let ordinal:Int
        let preceding:String
        let record:J
    }
    private struct History:Equatable {
        var record:J?
        var count=0
        var preceding=String(repeating:"0",count:64)
        var draft:Data?
    }

    /// The caller creates a new, empty, 0700 directory for a fresh operation.
    /// No API treats an empty existing journal as an instruction to reapply it.
    init(root:URL,job:E.Transaction) throws {
        guard job.valid else { throw E.invalid }
        let d=try X.directory(root)
        do {
            guard flock(d,LOCK_EX|LOCK_NB)==0, try X.Stamp.descriptor(d).mode & 0o7777 == 0o700 else {
                throw E.invalid
            }
            identity=try E.Identity.directory(d)
            seal=try InstalledExchangeSeal(root:root,directory:identity,job:job)
        } catch { close(d);throw error }
        self.root=root; self.job=job; fd=d
    }
    deinit { close(fd) }
    private func anchored() throws -> X.Stamp {
        try X.canonical(root)
        let s=try X.Stamp.descriptor(fd)
        guard try E.Identity.directory(fd)==identity, s.mode & 0o7777 == 0o700,
              try X.Stamp.path(root)==s else { throw E.invalid }
        return s
    }
    private static func digest(_ d:Data) -> String { X.hex(SHA256.hash(data:d)) }
    private static func encode(_ entry:Entry) throws -> Data {
        let encoder=JSONEncoder()
        encoder.outputFormatting=[.sortedKeys,.withoutEscapingSlashes]
        let payload=try encoder.encode(entry)
        let data=Data(("NT-EXCHANGE-1\t"+digest(payload)+"\n").utf8)+payload
        guard data.count <= cap else { throw E.invalid }
        return data
    }
    private static func decode(_ data:Data) throws -> Entry {
        let n="NT-EXCHANGE-1\t".utf8.count+65
        guard data.count<=cap,data.count>n else { throw E.invalid }
        let payload=Data(data.dropFirst(n))
        guard data.prefix(n)==Data(("NT-EXCHANGE-1\t"+digest(payload)+"\n").utf8) else { throw E.invalid }
        let entry=try JSONDecoder().decode(Entry.self,from:payload)
        guard try encode(entry)==data else { throw E.invalid }
        return entry
    }
    private func eligible(_ entry:Entry, after h:History) -> Bool {
        let j=entry.record
        guard entry.version==1,entry.ordinal==h.count,entry.preceding==h.preceding,
              j.job==job,j.valid else { return false }
        switch (h.record?.phase,j.phase) {
        case (nil,.prepared),(.prepared,.exchanged),(.exchanged,.reverting),
             (.reverting,.restored),(.exchanged,.confirmed): return true
        case (.confirmed,.retiring),(.retiring,.complete): return h.record?.proof==j.proof
        default:return false
        }
    }
    private func history() throws -> History {
        let base=try anchored()
        let names=try X.names(root,stamp:base,knownHidden:[temp])
        guard names.count<=5 else { throw E.invalid }
        var h=History(),seen=[(URL,X.Stamp)](),hashes=[String]()
        for name in names.filter({$0 != temp}) {
            let item=root.appendingPathComponent(name)
            let stamp=try X.Stamp.path(item)
            guard name=="\(h.count).record",stamp.mode & 0o7777 == 0o600 else { throw E.invalid }
            let bytes=try X.bytes(item,nextTo:stamp,max:Int64(Self.cap),keep:true).data
            guard try planned(name,stamp:stamp)==bytes else { throw E.invalid }
            let entry=try Self.decode(bytes)
            guard eligible(entry,after:h) else { throw E.invalid }
            h.record=entry.record; h.count+=1; h.preceding=Self.digest(bytes)
            hashes.append(h.preceding)
            seen.append((item,stamp))
        }
        if names.contains(temp) {
            let item=root.appendingPathComponent(temp)
            let stamp=try X.Stamp.path(item)
            let bytes=try X.bytes(item,nextTo:stamp,max:Int64(Self.cap),keep:true).data
            let data=try planned(temp,stamp:stamp)
            guard data.starts(with:bytes),eligible(try Self.decode(data),after:h) else { throw E.invalid }
            h.draft=data
            seen.append((item,stamp))
        }
        for (u,s) in seen { guard try X.Stamp.path(u)==s else { throw E.invalid } }
        guard try anchored()==base else { throw E.invalid }
        try seal.verify(hashes,hasDraft:h.draft != nil,logFD:fd)
        guard try anchored()==base else { throw E.invalid }
        return h
    }

    private func planned(_ name:String,stamp:X.Stamp) throws -> Data {
        let f=openat(fd,name,O_RDONLY|O_CLOEXEC|O_NOFOLLOW_ANY|O_NONBLOCK)
        guard f>=0 else { throw E.invalid }
        defer { close(f) }
        guard try X.Stamp.descriptor(f)==stamp else { throw E.invalid }
        let result=try seal.planned(f,cap:Self.cap)
        guard try X.Stamp.descriptor(f)==stamp else { throw E.invalid }
        return result
    }

    /// A killed writer can resume only its exact in-flight append after the
    /// caller independently checks that the operation remains appropriate.
    func interrupted() throws -> J? {
        guard let data=try history().draft else { return nil }
        return try Self.decode(data).record
    }
    func current() throws -> J {
        guard let found=try history().record else { throw E.invalid }
        return found
    }

    /// After an error the caller must read the journal and recheck all live
    /// artifacts instead of assuming that recording the step failed.
    func append(_ record:J, expecting prior:J?, hook:Hook={_ in}) throws {
        let h=try history()
        let entry=Entry(version:1,ordinal:h.count,preceding:h.preceding,record:record)
        guard h.record==prior,eligible(entry,after:h) else { throw E.invalid }
        let data=try Self.encode(entry)
        guard h.draft==nil || h.draft==data else { throw E.invalid }
        if h.count==0 { try seal.begin() }
        let target="\(h.count).record"
        let flags=O_RDWR|O_NONBLOCK|O_CLOEXEC|O_NOFOLLOW_ANY
        let handle=h.draft==nil ? openat(fd,temp,O_CREAT|O_EXCL|flags,0o600) : openat(fd,temp,flags)
        guard handle>=0 else { throw E.invalid }
        var published=false
        func ours(_ filename:String) -> Bool {
            var a=stat(),b=stat()
            return fstat(handle,&a)==0 && fstatat(fd,filename,&b,AT_SYMLINK_NOFOLLOW)==0 &&
                a.st_ino==b.st_ino && a.st_dev==b.st_dev && a.st_uid==getuid() && a.st_nlink==1 &&
                a.st_mode & S_IFMT == S_IFREG && a.st_mode & 0o7777 == 0o600
        }
        defer {
            if !published && h.draft==nil && ours(temp) { _ = unlinkat(fd,temp,0) }
            close(handle)
        }
        if h.draft==nil { try seal.startDraft(handle,data:data) }
        try hook(.created)
        var staged=h
        staged.draft=data
        guard ours(temp),try history()==staged,try seal.planned(handle,cap:Self.cap)==data,
              data.withUnsafeBytes({ Darwin.write(handle,$0.baseAddress,$0.count) })==data.count else {
            throw E.invalid
        }
        try hook(.written)
        guard fsync(handle)==0 else { throw E.invalid }
        try hook(.synced)
        guard try history()==staged else { throw E.invalid }
        let base=try anchored()
        let names=try X.names(root,stamp:base,knownHidden:[temp])
        guard Set(names)==Set((0..<h.count).map { "\($0).record" }+[temp]), ours(temp),
              try X.bytes(root.appendingPathComponent(temp),nextTo:X.Stamp.descriptor(handle),
                          max:Int64(Self.cap),keep:true).data==data,try anchored()==base,
              renameatx_np(fd,temp,fd,target,UInt32(RENAME_EXCL))==0 else { throw E.invalid }
        published=true
        try hook(.renamed)
        guard ours(target),fsync(fd)==0 else { throw E.invalid }
        guard try history()==History(record:record,count:h.count+1,preceding:Self.digest(data)) else {
            throw E.invalid
        }
        try hook(.committed)
        guard try current()==record else { throw E.invalid }
    }
}
