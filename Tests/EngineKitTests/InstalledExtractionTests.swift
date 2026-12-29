import XCTest
import Darwin
import Foundation
@testable import NativeTactics

final class InstalledExtractionTests:XCTestCase {
    typealias X=InstalledExtraction
    let fm=FileManager.default, tid="0123456789ABCDEF"
    var temp:URL!, source:URL!, cache:URL!, restore:URL!, image:URL!
    func file(_ path:String, data:Data=Data([37])) throws {
        let p=source.appendingPathComponent(path)
        try data.write(to:p)
        XCTAssertEqual(chmod(p.path,0o600),0)
    }
    func make(_ folder:URL) throws {
        try fm.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
    }
    func meta()->Data {
        var b=Data(repeating:0,count:0xa0)
        b[0..<4]=Data("META".utf8)
        b[0x70]=0x80;b[0x74]=0x18
        b[128..<132]=Data("ACI0".utf8)
        b[144..<152]=Data([239,205,171,137,103,69,35,1])
        return b
    }
    override func setUpWithError() throws {
        let canonical=try XCTUnwrap(realpath(fm.temporaryDirectory.path,nil))
        defer { free(canonical) }
        temp=URL(fileURLWithPath:String(cString:canonical),isDirectory:true).appendingPathComponent("source-\(UUID().uuidString)")
        source=temp.appendingPathComponent("origin/v12")
        cache=temp.appendingPathComponent("archive/v12")
        restore=temp.appendingPathComponent("restore/v12")
        image=temp.appendingPathComponent("distributed.img")
        try make(cache.deletingLastPathComponent())
        try make(restore.deletingLastPathComponent())
        try make(source.appendingPathComponent("ExeFS"))
        try make(source.appendingPathComponent("html/empty"))
        try file("html/list english.txt",data:Data())
        try file("ExeFS/main")
        try file("ExeFS/main.npdm",data:meta())
        try file("control.nacp")
        try file("icon.jpg")
        try file("RomFS.img",data:Data(repeating:1,count:512))
        try file("html.key")
        try file("extract.key")
        try file("RomFS.img.sources")
        try file("RomFS.img.formats")
        try fm.copyItem(at:source.appendingPathComponent("RomFS.img"),to:image)
    }
    override func tearDownWithError() throws {
        if let temp, temp.lastPathComponent.hasPrefix("source-") { try fm.removeItem(at:temp) }
    }
    func scan() throws -> X.Snapshot { try X.scan(source,title:tid,version:"v12") }
    func save() throws -> X.Snapshot { try X.copy(scan(),to:cache) }
    func testAfterPackingAcceptsOnlyBookkeeping() throws {
        let snap=try X.copy(save(),to:restore,image:image)
        try snap.checkAfterPacking()
        for name in X.metadata {
            try Data([1]).write(to:restore.appendingPathComponent(name))
            try snap.checkAfterPacking()
        }
        try Data([1]).write(to:restore.appendingPathComponent("alias.key"))
        XCTAssertThrowsError(try snap.checkAfterPacking())
    }
    func testAfterPackingRejectsChangedContentWithSameSizeAndDate() throws {
        let snap=try scan()
        let url=source.appendingPathComponent("ExeFS/main")
        let before=try XCTUnwrap(try url.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate)
        try file("ExeFS/main",data:Data([99]))
        try fm.setAttributes([.modificationDate:before],ofItemAtPath:url.path)
        XCTAssertThrowsError(try snap.checkAfterPacking())
    }
    func testAfterPackingRejectsReplacedOrLinkedEntries() throws {
        let snap=try scan()
        let url=source.appendingPathComponent("html.key")
        try fm.removeItem(at:url)
        try snap.checkAfterPacking()
        try fm.createSymbolicLink(at:url,withDestinationURL:image)
        XCTAssertThrowsError(try snap.checkAfterPacking())
        try fm.removeItem(at:url)
        try make(url)
        XCTAssertThrowsError(try snap.checkAfterPacking())
        try fm.removeItem(at:url)
        try Data([37]).write(to:source.appendingPathComponent("ExeFS/main"),options:.atomic)
        XCTAssertThrowsError(try snap.checkAfterPacking())
    }
    func testAfterPackingDoesNotAcceptArchiveWithoutImage() throws {
        let saved=try save()
        XCTAssertThrowsError(try saved.checkAfterPacking())
        let snap=try X.copy(saved,to:restore,image:image)
        try fm.removeItem(at:restore.appendingPathComponent("RomFS.img"))
        XCTAssertThrowsError(try snap.checkAfterPacking())
    }
    func testStoreOnceWithoutImageOrMemos() throws {
        let s = InstalledStore(base:temp)
        let original = try scan()
        XCTAssertThrowsError(try s.load(original.record))
        let a = try s.persist(original)
        let b = try s.persist(original)
        XCTAssertEqual(a.stamps,b.stamps)
        XCTAssertEqual(a.record,original.record)
        XCTAssertEqual(Set(a.stamps.keys),Set(original.stamps.keys).subtracting(X.metadata.union(["RomFS.img"])))
        XCTAssertThrowsError(try s.persist(a))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath:s.directory(original.record,create:false).path),
                       [InstalledStore.key(original.record)])
    }

    func testStoreRefusesMismatchedOrUnrelatedContent() throws {
        let s = InstalledStore(base:temp), original=try scan()
        let a=try s.persist(original)
        let file=a.root.appendingPathComponent("ExeFS/main")
        try Data([18]).write(to:file)
        XCTAssertThrowsError(try s.load(original.record))
        XCTAssertThrowsError(try s.persist(original))
        XCTAssertEqual(try Data(contentsOf:file),Data([18]))
    }

    func testStoreRefusesExtraVersions() throws {
        let s = InstalledStore(base:temp)
        let a=try s.persist(scan())
        try make(a.root.deletingLastPathComponent().appendingPathComponent("v13"))
        XCTAssertThrowsError(try s.load(a.record))
    }

    func testStoreCancellationLeavesNoPartial() throws {
        let s = InstalledStore(base:temp), original=try scan()
        var stops=0
        XCTAssertThrowsError(try s.persist(original,stop:{stops += 1;return stops>=3}))
        XCTAssertGreaterThanOrEqual(stops,3)
        XCTAssertTrue(try fm.contentsOfDirectory(atPath:s.directory(original.record,create:false).path).isEmpty)
    }

    func testStoreLockAndAlias() throws {
        let s = InstalledStore(base:temp), original=try scan()
        let d = try s.directory(original.record,create:true)
        let fd = try X.directory(d)
        defer { close(fd) }
        XCTAssertEqual(flock(fd,LOCK_EX|LOCK_NB),0)
        XCTAssertThrowsError(try s.persist(original))
        XCTAssertEqual(flock(fd,LOCK_UN),0)
        let alias=d.appendingPathComponent(InstalledStore.key(original.record))
        try fm.createSymbolicLink(at:alias,withDestinationURL:source)
        XCTAssertThrowsError(try s.load(original.record))
        XCTAssertThrowsError(try s.persist(original))
        XCTAssertEqual(try scan().record,original.record)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath:alias.path),source.path)
    }

    func testStoreNeverDeletesReplacedTemporaryDirectory() throws {
        let t=try InstalledStore.PrivateDirectory(in:temp)
        let replacement=t.url
        try fm.moveItem(at:replacement,to:temp.appendingPathComponent("moved"))
        try make(replacement)
        let keep=replacement.appendingPathComponent("foreign")
        try Data([99]).write(to:keep)
        XCTAssertThrowsError(try t.discard())
        XCTAssertEqual(try Data(contentsOf:keep),Data([99]))
    }

    func testStoreStrictComponents() throws {
        for part in ["..",".","x/../y","a/b","a\u{0}b","A:B",""] {
            XCTAssertThrowsError(try InstalledStore.subdirectory(temp,part,create:true))
        }
        let altered=temp.appendingPathComponent(InstalledStore.folder)
        try make(altered);XCTAssertEqual(chmod(altered.path,0o755),0)
        XCTAssertThrowsError(try InstalledStore(base:temp).persist(scan()))
    }

    func testRoundTrip() throws {
        let first=try scan()
        let stored=try X.copy(first,to:cache)
        let reopened=try X.scan(cache,title:tid,version:"v12",archive:first.record)
        XCTAssertEqual(reopened.record,first.record)
        XCTAssertEqual(stored.record,reopened.record)
        XCTAssertFalse(fm.fileExists(atPath:cache.appendingPathComponent("RomFS.img").path))
        for ignored in X.metadata { XCTAssertFalse(fm.fileExists(atPath:cache.appendingPathComponent(ignored).path)) }
        let work=try X.copy(reopened,to:restore,image:image)
        XCTAssertEqual(work.record,first.record)
        XCTAssertFalse(work.stamps["RomFS.img"]?.inode==first.stamps["RomFS.img"]?.inode)
        XCTAssertNotNil(work.stamps["html/empty"])
        XCTAssertThrowsError(try X.copy(reopened,to:restore,image:image))
        XCTAssertThrowsError(try X.copy(first,to:cache))
        try first.check(); try stored.check(); try work.check()
        XCTAssertEqual(try Data(contentsOf:restore.appendingPathComponent("RomFS.img")),Data(repeating:1,count:512))
    }
    func testWrongVersionAndProgram() throws {
        XCTAssertThrowsError(try X.scan(source,title:"1123456789ABCDEF",version:"v12"))
        XCTAssertThrowsError(try X.scan(source,title:tid,version:"v11"))
        XCTAssertThrowsError(try X.scan(source,title:tid,version:"v012"))
        let v=try save()
        XCTAssertThrowsError(try X.scan(cache,title:"1123456789ABCDEF",version:"v12",archive:v.record))
        XCTAssertThrowsError(try X.scan(cache,title:tid,version:"v12"))
    }
    func testHeaderBounds() {
        let data=meta()
        XCTAssertEqual(X.program(data),tid)
        XCTAssertNil(X.program(data.dropFirst()))
        for i in [0,0x70,0x71,0x72,0x73,0x75,0x76,0x77,128] {
            var b=data;b[i]=255; XCTAssertNil(X.program(b),"\(i)")
        }
        for i in 0..<0x98 { XCTAssertNil(X.program(data.prefix(i))) }
        var b=data; b[0x74]=23;XCTAssertNil(X.program(b))
    }
    func testSmallDataMutation() throws {
        let v=try save()
        try Data([18]).write(to:cache.appendingPathComponent("ExeFS/main"))
        XCTAssertThrowsError(try v.check())
        XCTAssertThrowsError(try X.scan(cache,title:tid,version:"v12",archive:v.record))
        XCTAssertThrowsError(try X.copy(v,to:restore,image:image))
    }
    func testEmptyDirectoryMatters() throws {
        let rec=try scan().record
        try fm.removeItem(at:source.appendingPathComponent("html/empty"))
        XCTAssertNotEqual(try scan().record,rec)
        try make(source.appendingPathComponent("html/empty"))
        XCTAssertEqual(try scan().record,rec)
    }
    func testMemoNeverTransferred() throws {
        let v=try save()
        try Data([7]).write(to:cache.appendingPathComponent("html.key"))
        XCTAssertThrowsError(try X.scan(cache,title:tid,version:"v12",archive:v.record))
    }
    func testWrongAsset() throws {
        let v=try save()
        try Data(repeating:9,count:512).write(to:image)
        XCTAssertThrowsError(try X.copy(v,to:restore,image:image))
        try v.check()
    }
    func testWrongSourceType() throws {
        let v=try save()
        try fm.removeItem(at:image)
        try fm.createSymbolicLink(at:image,withDestinationURL:source.appendingPathComponent("RomFS.img"))
        XCTAssertThrowsError(try X.copy(v,to:restore,image:image))
    }
    func testFilesOutsideSchema() throws {
        for p in ["unknown","html/.hidden","html/foo:bar","html/test\n1","ExeFS/main.sh","ExeFS/tool.py","aoc","RomFS.defaults.img","html/métro"] {
            try file(p)
            XCTAssertThrowsError(try scan(),p)
            try fm.removeItem(at:source.appendingPathComponent(p))
        }
        try make(source.appendingPathComponent("romfs_programs"))
        XCTAssertThrowsError(try scan())
    }
    func testLinksPipesAndWritable() throws {
        let p=source.appendingPathComponent("html/injected")
        try fm.createSymbolicLink(at:p,withDestinationURL:image)
        XCTAssertThrowsError(try scan());try fm.removeItem(at:p)
        try fm.linkItem(at:image,to:p)
        XCTAssertThrowsError(try scan());try fm.removeItem(at:p)
        XCTAssertEqual(mkfifo(p.path,0o600),0)
        XCTAssertThrowsError(try scan());try fm.removeItem(at:p)
        try file("html/injected")
        for mode in [0o666,0o700,0o1777] {
            XCTAssertEqual(chmod(p.path,mode_t(mode)),0)
            XCTAssertThrowsError(try scan())
        }
    }
    func testStop() throws {
        XCTAssertThrowsError(try X.scan(source,title:tid,version:"v12",stop:{true}))
        let v=try save()
        XCTAssertThrowsError(try X.copy(v,to:restore,image:image,stop:{true}))
        XCTAssertFalse(fm.fileExists(atPath:restore.path))
    }

    func testBoundedImageRead() throws {
        let url=source.appendingPathComponent("RomFS.img")
        let fd=open(url.path,O_RDWR|O_CLOEXEC|O_NOFOLLOW_ANY)
        guard fd>=0 else { XCTFail("open failed"); return }
        defer { close(fd) }
        XCTAssertEqual(ftruncate(fd,256<<20),0)
        var old=rusage(),new=rusage()
        XCTAssertEqual(getrusage(RUSAGE_SELF,&old),0)
        let check=try X.bytes(url,nextTo:X.Stamp.path(url),max:256<<20)
        XCTAssertTrue(check.data.isEmpty)
        XCTAssertEqual(check.hash,"08251467bfd88151e2631814aa35e9555d6af68bdedc37c027b4fb86b3334401")
        XCTAssertEqual(getrusage(RUSAGE_SELF,&new),0)
        XCTAssertLessThan(new.ru_maxrss-old.ru_maxrss,64<<20)
        var steps=0
        XCTAssertThrowsError(try X.bytes(url,nextTo:X.Stamp.path(url),max:256<<20,stop:{ steps += 1;return steps>=3 }))
        XCTAssertEqual(steps,3)
    }
}
