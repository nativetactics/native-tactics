import Darwin
import Foundation

/// A transaction inside a private staging app. Neither record is ever modified
/// in place. If only a cache is unavailable we may finish an ordinary import
/// without it. If the directory is no longer ours the whole staging app fails.
enum InstalledMarkers {
    typealias X = InstalledExtraction
    static let primary = "nt_local_inputs.v1"
    static let stages = "nt_local_stages.v1"

    enum Step: CaseIterable { case opened, written, synced, renamed }
    typealias Hook = (_ target:String, _ step:Step) throws -> Void

    private final class Slot {
        let target:String
        let payload:Data
        var name = ".nt-" + UUID().uuidString
        var fd:Int32 = -1
        init(_ target:String,_ payload:Data) { self.target=target; self.payload=payload }
        deinit { if fd >= 0 { close(fd) } }

        func owned(_ parent:Int32) throws {
            var a=stat(),b=stat()
            guard fd >= 0, fstat(fd,&a)==0, fstatat(parent,name,&b,AT_SYMLINK_NOFOLLOW)==0,
                  a.st_dev==b.st_dev, a.st_ino==b.st_ino, a.st_uid==getuid(),
                  a.st_nlink==1, a.st_mode & S_IFMT == S_IFREG else { throw X.invalid }
        }
        func prepare(_ parent:Int32, _ hook:Hook) throws {
            guard !payload.isEmpty,payload.count <= 384 else { throw X.invalid }
            fd=openat(parent,name,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW_ANY|O_CLOEXEC,0o600)
            guard fd >= 0 else { throw X.invalid }
            try hook(target,.opened)
            let n=payload.withUnsafeBytes { Darwin.write(fd,$0.baseAddress,$0.count) }
            guard n==payload.count else { throw X.invalid }
            try hook(target,.written)
            guard fsync(fd)==0 else { throw X.invalid }
            try hook(target,.synced)
        }
        func publish(_ parent:Int32, _ hook:Hook) throws {
            try owned(parent)
            guard renameatx_np(parent,name,parent,target,UInt32(RENAME_EXCL))==0 else { throw X.invalid }
            name=target
            try hook(target,.renamed)
        }
        func verify(_ parent:Int32, in folder:URL) throws {
            try owned(parent)
            let url=folder.appendingPathComponent(target)
            let stamp=try X.Stamp.descriptor(fd)
            guard stamp==((try X.Stamp.path(url))),
                  try X.bytes(url,nextTo:stamp,max:384,keep:true).data==payload else { throw X.invalid }
        }
        func rollback(_ parent:Int32) throws {
            if fd < 0 { return }
            try owned(parent)
            guard unlinkat(parent,name,0)==0 else { throw X.invalid }
            close(fd);fd = -1
        }
    }

    /// False means a clean skip. Any thrown error means the enclosing app must
    /// be discarded. The fault hook is only used by transaction tests.
    static func install(in folder:URL,record:Data,optional:Data?,
                        hook:Hook = {_,_ in}) throws -> Bool {
        let parent=try X.directory(folder)
        defer { close(parent) }
        func sameDirectory() throws {
            try X.canonical(folder)
            guard try X.Stamp.descriptor(parent)==X.Stamp.path(folder) else { throw X.invalid }
        }
        func absent(_ name:String) throws {
            var s=stat()
            guard fstatat(parent,name,&s,AT_SYMLINK_NOFOLLOW) != 0,errno==ENOENT else { throw X.invalid }
        }
        try sameDirectory()
        try absent(stages);try absent(primary)
        let main=Slot(primary,record)
        var extra=optional.map { Slot(stages,$0) }
        do {
            try main.prepare(parent,hook)
            if let side=extra {
                do {
                    try side.prepare(parent,hook)
                    try sameDirectory()
                    try side.publish(parent,hook)
                    try side.verify(parent,in:folder)
                } catch {
                    try side.rollback(parent)
                    try absent(stages)
                    extra=nil
                }
            }
            try sameDirectory()
            try main.publish(parent,hook)
            guard fsync(parent)==0 else { throw X.invalid }
            try sameDirectory()
            try main.verify(parent,in:folder)
            if let extra { try extra.verify(parent,in:folder) }
            else { try absent(stages) }
            return true
        } catch {
            try main.rollback(parent)
            try extra?.rollback(parent)
            try sameDirectory()
            try absent(primary);try absent(stages)
            return false
        }
    }
}
