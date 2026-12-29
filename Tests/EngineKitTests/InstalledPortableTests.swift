import XCTest
import Darwin
import Foundation
@testable import NativeTactics

extension InstalledStagesTests {
    private var docs:[String] {
        let w="pso/mac-work/"
        return ["run.key","bases.mtl4-json","prewarm/rows.tsv",
            "prewarm/export/key","prewarm/export/prewarm_export.json",
            "prewarm/export/prewarm.tsv","prewarm/export/prewarm.published.tsv",
            "prewarm/tables/shader_map.tsv","prewarm/tables/c1_full.tsv",
            "prewarm/tables/cb_extent.tsv"].map { w+$0 }
    }
    private func localFiles(link:Bool=false) throws {
        for p in docs {
            if link,p.hasSuffix("published.tsv") { continue }
            try put(p,bytes:Data("scratch-1".utf8))
        }
        try put("pso/mac/prewarm.tsv",bytes:Data("files\t1\n".utf8))
        if link {
            try fm.linkItem(at:work.appendingPathComponent("pso/mac/prewarm.tsv"),
                to:work.appendingPathComponent("pso/mac-work/prewarm/export/prewarm.published.tsv"))
        }
        try put("pso/mac/"+gpu+"-prewarm-00.keys",bytes:Data("published".utf8))
        try put("pso/mac-work/prewarm/"+gpu+"/batch-00.keys")
    }
    func testPortableProjectionRoundTrip() throws {
        try pso()
        try localFiles(link:true)
        XCTAssertEqual(Set(docs),S.pipelineScratch)
        let a=try scan(.pipelines)
        XCTAssertEqual(Set(a.sourceOnly.keys),Set(docs))
        XCTAssertTrue(Set(a.entries.keys).isDisjoint(with:docs))
        let b=try S.persist(a,store:store)
        let c=try S.copy(b,to:dest)
        XCTAssertEqual(a.hash,b.hash)
        XCTAssertEqual(b.hash,c.hash)
        XCTAssertEqual(Set(c.entries.keys),Set(a.entries.keys))
        XCTAssertTrue(b.sourceOnly.isEmpty && c.sourceOnly.isEmpty)
        for p in docs { XCTAssertFalse(fm.fileExists(atPath:dest.appendingPathComponent(p).path)) }
        for (p,s) in a.entries where !s.isDirectory {
            let from=work.appendingPathComponent(p),to=dest.appendingPathComponent(p)
            XCTAssertEqual(try Data(contentsOf:from),try Data(contentsOf:to))
            XCTAssertEqual(c.entries[p]?.modNS,s.modNS)
            XCTAssertEqual(c.entries[p]?.modSec,s.modSec)
            XCTAssertEqual(c.entries[p]?.count,1)
        }
    }
    func testPortableNamesAndTimestampsAreNotInputs() throws {
        try pso()
        try localFiles()
        let original=try scan(.pipelines)
        for (i,p) in docs.enumerated() {
            try Data(("new-path-"+String(i)).utf8).write(to:work.appendingPathComponent(p))
            XCTAssertEqual(try scan(.pipelines).hash,original.hash,p)
        }
        XCTAssertThrowsError(try original.check())
        XCTAssertThrowsError(try S.copy(original,to:dest))
    }
    func testPortableUnlistedFileStillRejected() throws {
        try pso()
        try localFiles()
        try put("pso/mac-work/prewarm/export/extra.tsv")
        XCTAssertThrowsError(try scan(.pipelines))
    }
    func testPortableScratchDirectoryDisallowed() throws {
        try pso()
        try make(work.appendingPathComponent("pso/mac-work/run.key"))
        XCTAssertThrowsError(try scan(.pipelines))
    }
    func testPortableScratchSymlinkDisallowed() throws {
        try pso()
        let here=work.appendingPathComponent(docs[0])
        try fm.createSymbolicLink(at:here,withDestinationURL:work.appendingPathComponent("pso/mac/archive.tsv"))
        XCTAssertThrowsError(try scan(.pipelines))
    }
    func testPortableBadSiblingAlias() throws {
        try pso()
        try localFiles()
        let inside=work.appendingPathComponent("pso/mac-work/prewarm/rows.tsv")
        try fm.linkItem(at:inside,to:dest.appendingPathComponent("unknown"))
        XCTAssertThrowsError(try scan(.pipelines))
    }
    func testPortableSwappedExternalAlias() throws {
        try pso()
        try localFiles(link:true)
        let table=work.appendingPathComponent("pso/mac-work/prewarm/export/prewarm.published.tsv")
        let orig=try scan(.pipelines)
        try fm.removeItem(at:table)
        try fm.linkItem(at:work.appendingPathComponent("pso/mac/archive.tsv"),to:table)
        XCTAssertThrowsError(try orig.check())
        XCTAssertThrowsError(try scan(.pipelines))
    }
    func testPortableNoConsumerFiltering() throws {
        try pso()
        try localFiles()
        let tree=try S.persist(scan(.pipelines),store:store)
        for p in docs {
            let f=tree.root.appendingPathComponent(p)
            try Data([1]).write(to:f,options:.withoutOverwriting)
            XCTAssertThrowsError(try S.load(store,record:record,group:.pipelines,digest:tree.hash,chain:chain))
            try fm.removeItem(at:f)
        }
        XCTAssertEqual(try S.load(store,record:record,group:.pipelines,digest:tree.hash,chain:chain).hash,tree.hash)
    }
    func testPortableLegacyDigestStillReadInFull() throws {
        try pso()
        try localFiles()
        let tree=try S.persist(scan(.pipelines),store:store)
        let batch=try S.copy(tree,to:dest)
        for p in docs { try Data([1]).write(to:dest.appendingPathComponent(p),options:.withoutOverwriting) }
        let prior=try S.scan(dest,.pipelines,record:record,chain:chain)
        XCTAssertTrue(prior.sourceOnly.isEmpty)
        XCTAssertNotEqual(batch.hash,prior.hash)
        let archived=try S.persist(prior,store:store)
        let legacy=try S.load(store,record:record,group:.pipelines,digest:archived.hash,chain:chain)
        XCTAssertEqual(Set(docs).intersection(legacy.entries.keys),Set(docs))
        try Data([2]).write(to:legacy.root.appendingPathComponent(docs[0]))
        XCTAssertThrowsError(try S.load(store,record:record,group:.pipelines,digest:archived.hash,chain:chain))
    }
    func testPortableArchiveOrKeyByteChangeNotLost() throws {
        try pso()
        try localFiles()
        let tree=try S.persist(scan(.pipelines),store:store)
        let batch=try S.copy(tree,to:dest)
        let targets=["pso/mac/"+gpu+"-prewarm-00.mtl4a","pso/mac/"+gpu+"-prewarm-00.keys",
                     "pso/mac-work/prewarm/"+gpu+"/batch-00.keys"]
        for p in targets {
            let u=dest.appendingPathComponent(p)
            var bytes=try Data(contentsOf:u)
            let stamp=try XCTUnwrap(batch.entries[p])
            let restore=bytes
            bytes[0]^=1
            var times=Array(repeating:timespec(tv_sec:Int(stamp.modSec),tv_nsec:Int(stamp.modNS)),count:2)
            try bytes.write(to:u)
            XCTAssertEqual(utimensat(AT_FDCWD,u.path,&times,AT_SYMLINK_NOFOLLOW),0)
            let found=try S.scan(dest,.pipelines,record:record,chain:chain,producer:true)
            XCTAssertNotEqual(found.hash,batch.hash)
            XCTAssertEqual(found.entries[p]?.modSec,stamp.modSec)
            XCTAssertEqual(found.entries[p]?.modNS,stamp.modNS)
            try restore.write(to:u)
            XCTAssertEqual(utimensat(AT_FDCWD,u.path,&times,AT_SYMLINK_NOFOLLOW),0)
            XCTAssertEqual(try S.scan(dest,.pipelines,record:record,chain:chain,producer:true).hash,batch.hash)
        }
    }
}
