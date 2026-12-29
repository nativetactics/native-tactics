import Darwin
import Foundation
import CryptoKit

/// One version of one verified package. A portable cache intentionally contains neither
/// the large image nor any of the importer memos from the original work directory.
enum InstalledExtraction {
    typealias Evidence = InstalledBuild.Evidence
    static var invalid: BuildError { InstalledBuild.unavailable }
    static let maximum = Int64(1) << 30
    static let metadata = Set(["extract.key","html.key","RomFS.img.formats","RomFS.img.sources"])
    static let files = Set(["control.nacp","icon.jpg"])
    struct Stamp: Equatable {
        let volume: dev_t
        let inode: ino_t
        let mode: mode_t
        let bytes: Int64
        let count: nlink_t
        let changeSec,changeNS,modSec,modNS: Int
        init(_ s: stat, allowPair: Bool = false) throws {
            guard s.st_uid == getuid(), s.st_mode & 0o022 == 0,
                  (s.st_mode & S_IFMT == S_IFDIR || (s.st_mode & S_IFMT == S_IFREG
                    && (s.st_nlink == 1 || (allowPair && s.st_nlink == 2)) && s.st_mode & 0o7111 == 0))
            else { throw InstalledExtraction.invalid }
            volume=s.st_dev; inode=s.st_ino; mode=s.st_mode; bytes=s.st_size; count=s.st_nlink
            changeSec=s.st_ctimespec.tv_sec; changeNS=s.st_ctimespec.tv_nsec
            modSec=s.st_mtimespec.tv_sec; modNS=s.st_mtimespec.tv_nsec
        }
        var isDirectory: Bool { mode & S_IFMT == S_IFDIR }
        static func path(_ file:URL, allowPair:Bool = false) throws -> Stamp {
            var s=stat()
            guard lstat(file.path,&s)==0 else { throw InstalledExtraction.invalid }
            return try Stamp(s,allowPair:allowPair)
        }
        static func descriptor(_ file:Int32, allowPair:Bool = false) throws -> Stamp {
            var s=stat()
            guard fstat(file,&s)==0 else { throw InstalledExtraction.invalid }
            return try Stamp(s,allowPair:allowPair)
        }
    }

    struct Snapshot {
        let root:URL
        let record:Evidence
        let stamps:[String:Stamp]
        func check() throws {
            for (relative,saved) in stamps {
                let item = relative.isEmpty ? root : root.appendingPathComponent(relative)
                guard try Stamp.path(item) == saved else { throw InstalledExtraction.invalid }
            }
        }

        /// Recheck the exact private input after the driver has returned. It may add
        /// four top-level bookkeeping files, but may not replace even one of the
        /// inputs we measured. Keep the primary image check constant-space.
        func checkAfterPacking() throws {
            try InstalledExtraction.canonical(root)
            let top = try Stamp.path(root)
            guard let original = stamps[""], top.isDirectory, top.volume == original.volume,
                  top.inode == original.inode, top.mode == original.mode,
                  stamps["RomFS.img"] != nil else { throw InstalledExtraction.invalid }
            let names = try InstalledExtraction.names(root, stamp:top)
            let expected = stamps.keys.filter { !$0.isEmpty && !$0.contains("/") && !metadata.contains($0) }
            guard names.filter({ !metadata.contains($0) }) == expected.sorted() else {
                throw InstalledExtraction.invalid
            }
            for name in names where metadata.contains(name) {
                let memo = try Stamp.path(root.appendingPathComponent(name))
                guard !memo.isDirectory, memo.volume == top.volume, memo.bytes >= 0,
                      memo.bytes <= 16 << 20 else { throw InstalledExtraction.invalid }
            }
            for (relative,saved) in stamps where !relative.isEmpty && !metadata.contains(relative) {
                guard try Stamp.path(root.appendingPathComponent(relative)) == saved else {
                    throw InstalledExtraction.invalid
                }
            }
            guard try Stamp.path(root) == top else { throw InstalledExtraction.invalid }
        }
        var orderedNames:[String] {
            stamps.keys.filter { !$0.isEmpty && !InstalledExtraction.metadata.contains($0) && $0 != "RomFS.img" }.sorted()
        }
    }

    static func canonical(_ path: URL) throws {
        // Foundation can shorten /private/var into its symlink spelling. Compare POSIX paths
        // exactly; the subsequent descriptor opens enforce the same rule during the operation.
        let value=path.path
        guard path.isFileURL,value.hasPrefix("/"),value != "/",!value.utf8.contains(0),
              let resolved=realpath(value,nil) else { throw invalid }
        defer { free(resolved) }
        guard let actual=String(validatingUTF8:resolved),
              actual.utf8.elementsEqual(value.utf8) else { throw invalid }
    }

    static func names(_ path:URL, stamp:Stamp, knownHidden:Set<String> = []) throws -> [String] {
        let fd=open(path.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW_ANY|O_CLOEXEC)
        guard fd >= 0 else { throw invalid }
        guard let entries=fdopendir(fd) else { close(fd); throw invalid }
        defer { closedir(entries) }
        guard try Stamp.descriptor(fd)==stamp else { throw invalid }
        var result:[String]=[], folded=Set<String>()
        while true {
            errno=0
            guard let item=readdir(entries) else {
                if errno != 0 { throw invalid }
                break
            }
            let length=Int(item.pointee.d_namlen)
            let value=withUnsafePointer(to:&item.pointee.d_name) {
                $0.withMemoryRebound(to:CChar.self,capacity:length+1) { String(validatingUTF8:$0) }
            }
            guard let name=value,name.utf8.count==length else { throw invalid }
            if name=="." || name==".." { continue }
            // Restrict v1 to filenames with identical encoding on all supported volumes.
            guard length>0, length<=255, (!name.hasPrefix(".") || knownHidden.contains(name)), !name.hasPrefix(" "), !name.hasSuffix(" "),
                  name.utf8.allSatisfy({ (32...126).contains($0) && $0 != 47 && $0 != 58 && $0 != 92 }),
                  folded.insert(name.lowercased()).inserted, result.count<4096 else { throw invalid }
            result.append(name)
        }
        guard try Stamp.descriptor(fd)==stamp, try Stamp.path(path)==stamp else { throw invalid }
        return result.sorted()
    }

    static func bytes(_ url:URL, nextTo wanted: Stamp, max:Int64, keep:Bool=false,
                      stop:()->Bool = { false }) throws -> (hash:String,data:Data) {
        guard !wanted.isDirectory, wanted.bytes>=0, wanted.bytes<=max,
              !keep || max<=16<<20 else { throw invalid }
        let fd=open(url.path,O_RDONLY|O_NOFOLLOW_ANY|O_NONBLOCK|O_CLOEXEC)
        guard fd>=0 else { throw invalid }
        defer { close(fd) }
        let pair=wanted.count==2
        guard try Stamp.descriptor(fd,allowPair:pair)==wanted else { throw invalid }
        // A Foundation FileHandle in a long-lived task can accumulate autoreleased blocks
        // for the entire image. Keep the image on disk and reuse one buffer per open file.
        var total:Int64=0, sha=SHA256(), data=Data()
        var storage = [UInt8](repeating:0,count:Int(min(2<<20, Swift.max(1,wanted.bytes))))
        try storage.withUnsafeMutableBytes { region in
            guard let base=region.baseAddress else { throw invalid }
            while true {
                if stop() { throw invalid }
                let count=Darwin.read(fd,base,region.count)
                if count<0 && errno==EINTR { continue }
                guard count>=0 else { throw invalid }
                if count==0 { break }
                total+=Int64(count)
                guard total<=wanted.bytes else { throw invalid }
                sha.update(bufferPointer:UnsafeRawBufferPointer(start:base,count:count))
                if keep { data.append(base.assumingMemoryBound(to:UInt8.self),count:count) }
            }
        }
        guard total==wanted.bytes, try Stamp.descriptor(fd,allowPair:pair)==wanted,
              try Stamp.path(url,allowPair:pair)==wanted
        else { throw invalid }
        return (hex(sha.finalize()),data)
    }

    static func hex<D:Sequence>(_ digest:D) -> String where D.Element==UInt8 {
        digest.map { String(format:"%02x", $0) }.joined()
    }

    /// The content header declares the only program ID accepted by the existing-build reader.
    static func program(_ data:Data) -> String? {
        guard data.startIndex==0,data.count>=0x80,data[0..<4]==Data("META".utf8) else { return nil }
        func little(_ start:Int,_ count:Int) -> UInt64 {
            (0..<count).reduce(UInt64(0)) { $0 | (UInt64(data[start+$1]) << ($1*8)) }
        }
        let start=Int(little(0x70,4)), count=Int(little(0x74,4))
        guard start>=0x80,count>=24,start<=data.count-count,
              data[start..<(start+4)]==Data("ACI0".utf8) else { return nil }
        return String(format:"%016llX",little(start+16,8))
    }

    /// 'archive' is a small, untrusted cache. Its entire content must match the signed
    /// evidence before a byte can be used. The large image is independently checked on clone.
    static func scan(_ root:URL, title:String, version:String, archive:Evidence?=nil,
                     stop:()->Bool = { false }) throws -> Snapshot {
        guard InstalledBuild.Selection(action:.installed,title:title,version:version,programs:[title],
                       addons:0,packageInputs:[],signingIdentity:nil,dataSealMatches:true).allowed,
              root.lastPathComponent==version else { throw invalid }
        try canonical(root)
        if let archive {
            guard archive.valid, archive.title == title, archive.version == version else { throw invalid }
        }
        let top = try Stamp.path(root)
        guard top.isDirectory else { throw invalid }
        var digest=SHA256(), seen=[String:Stamp](), aggregate:Int64=0
        var imageHash=archive?.imageSHA256, imageSize=archive?.imageBytes
        digest.update(data:Data("NT-X1\t\(title)\t\(version)\n".utf8))
        func visit(_ path:URL,_ rel:String,_ depth:Int,_ pick:Stamp) throws {
            guard !stop(), depth<=16, rel.utf8.count<=1024, seen.count<4096,
                  seen[rel]==nil,pick.volume==top.volume else { throw invalid }
            seen[rel]=pick
            if pick.isDirectory {
                guard rel.isEmpty || rel=="ExeFS" || rel=="html" || rel.hasPrefix("html/") else { throw invalid }
                digest.update(data:Data("D\t\(rel)\n".utf8))
                for name in try names(path,stamp:pick) {
                    let url=path.appendingPathComponent(name)
                    let next=rel.isEmpty ? name : rel+"/"+name
                    try visit(url,next,depth+1,Stamp.path(url))
                }
                guard try Stamp.path(path)==pick else { throw invalid }
                return
            }
            if metadata.contains(rel) {
                guard archive==nil,pick.bytes>=0,pick.bytes<=16<<20 else { throw invalid }
                return
            }
            if rel=="RomFS.img" {
                guard archive==nil,pick.bytes>=32,pick.bytes<=Int64(1)<<39 else { throw invalid }
                imageHash=try bytes(path,nextTo:pick,max:Int64(1)<<39,stop:stop).hash
                imageSize=pick.bytes
                return
            }
            guard files.contains(rel) || rel.hasPrefix("html/") ||
                  (rel.hasPrefix("ExeFS/") && rel.range(of:"^ExeFS/(main|main\\.npdm|sdk|rtld|subsdk[0-9]{1,2})$",
                                                       options:.regularExpression) != nil) else { throw invalid }
            guard pick.bytes>=0, pick.bytes<=maximum-aggregate,
                  pick.bytes != 0 || rel.hasPrefix("html/") else { throw invalid }
            aggregate += pick.bytes
            let header=rel=="ExeFS/main.npdm"
            let result=try bytes(path,nextTo:pick,max:header ? 1<<20 : maximum,keep:header,stop:stop)
            if header, program(result.data) != title { throw invalid }
            digest.update(data:Data("F\t\(rel)\t\(pick.bytes)\t\(result.hash)\n".utf8))
        }
        try visit(root,"",0,top)
        guard let imageHash,let imageSize, imageSize>=32, imageSize<=Int64(1)<<39,
              seen["ExeFS/main"] != nil,seen["ExeFS/main.npdm"] != nil, seen["control.nacp"] != nil,
              seen["html"]?.isDirectory == true else { throw invalid }
        let result=Evidence(title:title,version:version,extractionSHA256:hex(digest.finalize()),
                            imageSHA256:imageHash,imageBytes:imageSize)
        guard result.valid, archive==nil || archive==result else { throw invalid }
        let snapshot=Snapshot(root:root,record:result,stamps:seen)
        try snapshot.check()
        return snapshot
    }

    static func directory(_ path:URL) throws -> Int32 {
        try canonical(path)
        let stamp=try Stamp.path(path)
        guard stamp.isDirectory else { throw invalid }
        let fd=open(path.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW_ANY|O_CLOEXEC)
        guard fd>=0 else { throw invalid }
        guard (try? Stamp.descriptor(fd))==stamp else { close(fd);throw invalid }
        return fd
    }

    static func clone(_ path:URL, _ to:URL, _ expected:Stamp) throws {
        let parent=try directory(to.deletingLastPathComponent())
        defer { close(parent) }
        let fd=open(path.path,O_RDONLY|O_NOFOLLOW_ANY|O_CLOEXEC|O_NONBLOCK)
        guard fd>=0 else { throw invalid }
        defer { close(fd) }
        let pair=expected.count==2
        guard !expected.isDirectory,try Stamp.descriptor(fd,allowPair:pair)==expected,
              fclonefileat(fd,parent,to.lastPathComponent,UInt32(CLONE_NOOWNERCOPY))==0,
              try Stamp.descriptor(fd,allowPair:pair)==expected,
              try Stamp.path(path,allowPair:pair)==expected else { throw invalid }
        let child=try Stamp.path(to)
        guard child.volume==expected.volume,child.inode != expected.inode,
              !child.isDirectory,child.bytes==expected.bytes else { throw invalid }
    }

    /// Caller supplies a fresh, private transaction directory. Never replace an entry.
    /// With no image we store the small snapshot. With an image we reconstruct a work input.
    static func copy(_ source:Snapshot, to target:URL, image:URL?=nil,
                     stop:()->Bool = { false }) throws -> Snapshot {
        try source.check()
        guard target.lastPathComponent==source.record.version, !stop(),
              !target.path.hasPrefix(source.root.path+"/") else { throw invalid }
        let parent=try directory(target.deletingLastPathComponent())
        defer { close(parent) }
        guard mkdirat(parent,target.lastPathComponent,0o700)==0 else { throw invalid }
        let folder=try Stamp.path(target)
        for r in source.orderedNames {
            guard let stamp=source.stamps[r],!stop() else { throw invalid }
            let out=target.appendingPathComponent(r)
            if stamp.isDirectory {
                let fd=try directory(out.deletingLastPathComponent())
                defer { close(fd) }
                guard mkdirat(fd,out.lastPathComponent,0o700)==0 else { throw invalid }
            } else {
                try clone(source.root.appendingPathComponent(r),out,stamp)
            }
        }
        if let image {
            try canonical(image)
            let stamp=try Stamp.path(image)
            guard !stamp.isDirectory,stamp.bytes==source.record.imageBytes,
                  source.stamps["RomFS.img"]==nil else { throw invalid }
            try clone(image,target.appendingPathComponent("RomFS.img"),stamp)
        } else if source.stamps["RomFS.img"]==nil { throw invalid }
        let result=try scan(target,title:source.record.title,version:source.record.version,
                            archive:image==nil ? source.record:nil,stop:stop)
        try source.check()
        guard result.record==source.record, let current=result.stamps[""],
              current.inode==folder.inode, current.volume==folder.volume else { throw invalid }
        return result
    }
}
