import XCTest
import Darwin
import Foundation
@testable import NativeTactics

final class InstalledStagesTests:XCTestCase {
    typealias S=InstalledStages
    typealias X=InstalledExtraction
    let fm=FileManager.default
    let id="010123456789ABCD", chain="abcdef011234"
    var record: S.E {
        S.E(title:id,version:"v9",extractionSHA256:String(repeating:"a",count:64),
            imageSHA256:String(repeating:"b",count:64),imageBytes:64)
    }
    var dir:URL!,work:URL!,dest:URL!
    var store:InstalledStore { InstalledStore(base:dir) }
    var first:String { "font/standard.ttf" }
    func make(_ root:URL) throws {
        try fm.createDirectory(at:root,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
    }
    func put(_ path:String, bytes:Data=Data([1,2,3,4])) throws {
        let p=work.appendingPathComponent(path)
        try make(p.deletingLastPathComponent())
        try bytes.write(to:p,options:.withoutOverwriting)
        try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:p.path)
    }
    override func setUpWithError() throws {
        let path=try XCTUnwrap(realpath(fm.temporaryDirectory.path,nil))
        defer { free(path) }
        dir=URL(fileURLWithPath:String(cString:path)).appendingPathComponent("acc-\(UUID().uuidString)")
        work=dir.appendingPathComponent("origin")
        dest=dir.appendingPathComponent("copy")
        try make(work)
        try make(dest)
        for file in S.fonts { try put(file) }
        try put("font.key")
    }
    override func tearDownWithError() throws {
        if let dir { try fm.removeItem(at:dir) }
    }
    func library() throws {
        for p in S.tables { try put("profile/"+id+"/"+p) }
        for p in ["profile/\(id).derived.key","profile/\(id).derived.split.key","shader/pkg/ps_ex.bin",
                  "shader/cache/b-\(chain).img","shader/pkg.key","shader/pkg.outputs.key","shader/mac-b-\(chain).key"] { try put(p) }
    }
    let gpu="applegpu_g13s"
    func psoMetadata(_ parts:Int,bases:Int=0,compute:Int=0) throws {
        var archive="arch\t"+(parts>0 ? gpu : "")+"\n"
        archive+="bases\t\(bases)\ncompute\t\(compute)\n"
        if parts>1 { archive+="files\t\(gpu) \(parts)\n" }
        try put("pso/mac/archive.tsv",bytes:Data(archive.utf8))
        try put("pso/mac/prebuilt.tsv",bytes:Data("chain\t\(chain)\ndepth\tnear=0\npairs\t1\t0123456789abcdef\n".utf8))
    }
    func published(_ parts:Int,bases:Int=1,compute:Int=0,emptyIndex:Bool=false) throws {
        try psoMetadata(parts,bases:bases,compute:compute)
        try put("pso/mac-work/key."+gpu)
        try put("pso/mac-work/nt-ix3."+gpu+".json")
        try put("pso/mac-work/parts."+gpu,bytes:Data("\(parts)\t64000\t3758096384\t3221225472\n".utf8))
        for i in 1...parts {
            let stem="pso/mac/"+gpu+(parts==1 ? "" : String(format:"-part-%02d-of-%02d",i,parts))
            try put(stem+".mtl4a")
            var index=Data("DMPSOIX3".utf8)
            index.append(contentsOf:emptyIndex ? [UInt8](repeating:0,count:8) : [1,0,0,0,1,0,0,0,1,0,0,0,0,0,0,0])
            try put(stem+".keys",bytes:index)
            if !emptyIndex { try put(stem+".keys.bind",bytes:Data(repeating:1,count:104)) }
        }
    }
    func batch(_ name:String) throws {
        let folder="pso/mac-work/batches."+gpu+"/"+name+"/"
        for file in [gpu+".mtl4a","key."+gpu,"nt-group."+gpu+".json"] { try put(folder+file) }
    }
    func pso() throws {
        try psoMetadata(0)
        let path="pso/mac/applegpu_g13s-prewarm-00.mtl4a"
        try put(path)
        let other=work.appendingPathComponent("pso/mac-work/prewarm/applegpu_g13s/"+String(repeating:"a",count:24)+".mtl4a")
        try make(other.deletingLastPathComponent())
        try fm.linkItem(at:work.appendingPathComponent(path),to:other)
    }
    func scan(_ group:S.Group = .fonts, producing:Bool = true) throws -> S.Tree {
        try S.scan(work,group,record:record,chain:chain,producer:producing)
    }
    func marker(_ group:S.Group, hash:String) -> S.Seal {
        .init(binding:InstalledStore.key(record),chain:chain,hashes:[group:hash])
    }
    func testThirdBuildUsesNewGroupsDespiteDifferentChainAndOldInputImage() throws {
        try library()
        try pso()
        let sealA=try XCTUnwrap(try S.capture(work,record:record,chain:chain,store:store))
        XCTAssertEqual(sealA.hashes.count,3)
        let a=try S.candidates(sealA,store:store,record:record)
        let b=try S.restore(a,in:dest)
        let next="abcdef012345"
        let oldLib="shader/cache/b-\(chain).img",newLib="shader/cache/b-\(next).img"
        let newKey="shader/mac-b-\(next).key"
        for path in [newLib,newKey] {
            try Data([2,8,7]).write(to:dest.appendingPathComponent(path),options:.withoutOverwriting)
        }
        XCTAssertThrowsError(try S.scan(dest,.libraries,record:record,chain:next,producer:true))
        let sealB=try XCTUnwrap(try S.capture(dest,record:record,chain:next,store:store,previous:b))
        XCTAssertEqual(sealB.chain,next)
        XCTAssertNotNil(sealB.hashes[.libraries])
        XCTAssertNotNil(sealB.hashes[.fonts])
        XCTAssertNil(sealB.hashes[.pipelines]) // A's prebuilt.tsv is not B's output.
        XCTAssertNotEqual(sealB.hashes[.libraries],sealA.hashes[.libraries])
        XCTAssertEqual(try S.candidates(sealA,store:store,record:record).count,3)
        let c=dir.appendingPathComponent("third")
        try make(c)
        let groups=try S.restore(S.candidates(sealB,store:store,record:record),in:c)
        XCTAssertEqual(groups.count,2)
        XCTAssertFalse(fm.fileExists(atPath:c.appendingPathComponent(oldLib).path))
        XCTAssertEqual(try Data(contentsOf:c.appendingPathComponent(newLib)),Data([2,8,7]))
        XCTAssertTrue(fm.fileExists(atPath:dest.appendingPathComponent(oldLib).path))
        try Data([99]).write(to:dest.appendingPathComponent(oldLib),options:.atomic)
        let contaminated=try XCTUnwrap(try S.capture(dest,record:record,chain:next,store:store,previous:b))
        XCTAssertNil(contaminated.hashes[.libraries])
    }
    func testRecaptureNeverCarriesAStaleGroupForward() throws {
        try library()
        let firstSeal=try XCTUnwrap(try S.capture(work,record:record,chain:chain,store:store))
        let before=try S.candidates(firstSeal,store:store,record:record)
        let b=try S.restore(before,in:dest)
        try fm.removeItem(at:dest.appendingPathComponent("font.key"))
        let seal=try XCTUnwrap(try S.capture(dest,record:record,chain:chain,store:store,previous:b))
        XCTAssertNil(seal.hashes[.fonts])
        XCTAssertEqual(seal.hashes[.libraries],firstSeal.hashes[.libraries])
        XCTAssertEqual(try S.candidates(firstSeal,store:store,record:record).count,2)
        XCTAssertNil(try S.capture(dest,record:record,chain:nil,store:store))
        XCTAssertThrowsError(try S.capture(dest,record:record,chain:chain,store:store,stop:{true}))
    }
    func testCanonicalSeal() throws {
        let recordHash=try scan().hash, seal=marker(.fonts,hash:recordHash)
        XCTAssertEqual(S.Seal.parse(seal.encoded,for:record,chain:chain),seal)
        let str=String(decoding:seal.encoded,as:UTF8.self)
        for wrong in [str.uppercased(),str+str,String(str.dropLast()),str+" ",str.replacingOccurrences(of:recordHash,with:"-"),
                      str.replacingOccurrences(of:"NT-STAGES-1",with:"NT-STAGES-2"),str.replacingOccurrences(of:"\t",with:" "),
                      str.replacingOccurrences(of:recordHash,with:"../any"),str.replacingOccurrences(of:"\n",with:"\r\n")] {
            XCTAssertNil(S.Seal.parse(Data(wrong.utf8),for:record,chain:chain))
        }
        XCTAssertNil(S.Seal.parse(Data(repeating:1,count:385),for:record,chain:chain))
        XCTAssertNil(S.Seal.parse(seal.encoded,for:record,chain:"000000000000"))
        let old=S.E(title:id,version:"v8",extractionSHA256:record.extractionSHA256,imageSHA256:record.imageSHA256,imageBytes:record.imageBytes)
        XCTAssertNil(S.Seal.parse(seal.encoded,for:old,chain:chain))
    }
    func testIndependentIdentities() throws {
        let a=try scan()
        let b=try S.copy(a,to:dest)
        XCTAssertEqual(a.hash,b.hash); XCTAssertEqual(b.entries.count,8)
        XCTAssertNotEqual(a.entries[first]?.inode,b.entries[first]?.inode)
        XCTAssertThrowsError(try S.copy(a,to:dest))
        XCTAssertEqual(try scan().hash,b.hash)
        XCTAssertThrowsError(try S.scan(work,.fonts,record:record,chain:"123"))
    }
    func testTwoAliasesOnlyInClosedPair() throws {
        try pso()
        let tree=try scan(.pipelines)
        XCTAssertThrowsError(try scan(.pipelines,producing:false))
        let copy=try S.copy(tree,to:dest)
        XCTAssertEqual(tree.hash,copy.hash)
        let x=copy.entries.values.filter{ !$0.isDirectory }
        XCTAssertTrue(x.allSatisfy{ $0.count==1 })
        XCTAssertEqual(Set(x.map(\.inode)).count,x.count)
        let p=work.appendingPathComponent("pso/mac/applegpu_g13s-prewarm-00.mtl4a")
        try fm.linkItem(at:p,to:dir.appendingPathComponent("outside"))
        XCTAssertThrowsError(try scan(.pipelines))
        XCTAssertThrowsError(try tree.check())
    }
    func testSplitArchivesAndIndependentBatchNumbers() throws {
        try published(2,bases:1001,compute:1)
        for n in ["00001","00002","c00001"] { try batch(n) }
        let prefix="pso/mac-work/batches."+gpu+"/00001/"
        try put(prefix+"metal-tt."+gpu+".log",bytes:Data())
        let tree=try scan(.pipelines)
        let copy=try S.copy(tree,to:dest)
        XCTAssertEqual(copy.hash,tree.hash)
        XCTAssertTrue(copy.entries.values.filter{ !$0.isDirectory }.allSatisfy{ $0.count==1 })
        XCTAssertFalse(copy.entries.keys.contains(where:{$0.hasSuffix(".log")}))
        try put("pso/mac/"+gpu+".mtl4a")
        XCTAssertThrowsError(try scan(.pipelines))
    }
    func testHeaderOnlySingleArchiveNeedsNoBinding() throws {
        try published(1,emptyIndex:true)
        _=try scan(.pipelines,producing:false)
        try put("pso/mac/"+gpu+".keys.bind",bytes:Data(repeating:1,count:104))
        XCTAssertThrowsError(try scan(.pipelines))
    }
    func testPipelineChainAndPublishedGPUAgree() throws {
        try published(1)
        _=try scan(.pipelines)
        XCTAssertThrowsError(try S.scan(work,.pipelines,record:record,chain:"000000000000"))
        try put("pso/mac/applegpu_g14s-prewarm-00.mtl4a")
        XCTAssertThrowsError(try scan(.pipelines))
    }
    func testIncompletePartsAndRecordsAreRejected() throws {
        try published(2,bases:1001)
        try batch("00001")
        try batch("00002")
        for path in ["pso/mac/prebuilt.tsv","pso/mac/archive.tsv","pso/mac-work/key."+gpu,
                     "pso/mac-work/nt-ix3."+gpu+".json","pso/mac-work/parts."+gpu,
                     "pso/mac/"+gpu+"-part-02-of-02.mtl4a","pso/mac/"+gpu+"-part-01-of-02.keys",
                     "pso/mac/"+gpu+"-part-02-of-02.keys.bind"] {
            let old=work.appendingPathComponent(path), temp=dir.appendingPathComponent("held")
            try fm.moveItem(at:old,to:temp)
            XCTAssertThrowsError(try scan(.pipelines),path)
            try fm.moveItem(at:temp,to:old)
        }
        _=try scan(.pipelines)
        try fm.removeItem(at:work.appendingPathComponent("pso/mac-work/parts."+gpu))
        try put("pso/mac-work/parts."+gpu,bytes:Data("1\t64000\t3758096384\t3221225472\n".utf8))
        XCTAssertThrowsError(try scan(.pipelines))
    }
    func testBatchGapsOrMissingWitness() throws {
        try published(1,bases:0,compute:33)
        try batch("c00001")
        try batch("c00003")
        XCTAssertThrowsError(try scan(.pipelines))
        try batch("c00002")
        _=try scan(.pipelines)
        let last=work.appendingPathComponent("pso/mac-work/batches."+gpu+"/c00003")
        try fm.removeItem(at:last)
        XCTAssertThrowsError(try scan(.pipelines))
        try batch("c00003")
        _=try scan(.pipelines)
        let first="pso/mac-work/batches."+gpu+"/c00001/"
        try fm.removeItem(at:work.appendingPathComponent(first+"nt-group."+gpu+".json"))
        XCTAssertThrowsError(try scan(.pipelines))
    }
    func testBadBatchPathsAndPartNames() throws {
        try published(1,bases:1001)
        try batch("00001")
        try batch("00002")
        let batchRoot="pso/mac-work/batches."+gpu+"/"
        for path in [batchRoot+"00001/applegpu_g14s.mtl4a",batchRoot+"00001/key.applegpu_g14s",
                     batchRoot+"00001/metal-tt.applegpu_g14s.log",batchRoot+"00001/file",
                     "pso/mac/"+gpu+"-part-00-of-01.mtl4a","pso/mac/"+gpu+"-part-001-of-02.keys",
                     "pso/mac/"+gpu+"-part-01-of-02.mtl4a.partial","pso/mac/"+gpu+"-prewarm-01.keys"] {
            try put(path,bytes:path.hasSuffix(".log") ? Data() : Data([1]))
            XCTAssertThrowsError(try scan(.pipelines),path)
            try fm.removeItem(at:work.appendingPathComponent(path))
        }
        for name in ["00000","c00000","0001","C00001","00001/tmp","c000002"] {
            let path=work.appendingPathComponent(batchRoot+name)
            try make(path)
            XCTAssertThrowsError(try scan(.pipelines),name)
            try fm.removeItem(at:path)
        }
        _=try scan(.pipelines)
    }
    func testPrewarmOnlyStartsAtZeroAndRequiresPrebuilt() throws {
        try pso()
        try put("pso/mac/prewarm.tsv",bytes:Data("files\t2\n".utf8))
        XCTAssertThrowsError(try scan(.pipelines))
        try put("pso/mac/"+gpu+"-prewarm-01.mtl4a")
        _=try scan(.pipelines)
        try fm.removeItem(at:work.appendingPathComponent("pso/mac/prebuilt.tsv"))
        XCTAssertThrowsError(try scan(.pipelines))
    }
    func testRejectOpenPair() throws {
        try pso()
        let link=work.appendingPathComponent("pso/mac/archive.tsv")
        try fm.linkItem(at:link,to:dir.appendingPathComponent("outside"))
        XCTAssertThrowsError(try scan(.pipelines))
    }
    func testNoWeakeningOfRequiredSource() throws {
        let file=work.appendingPathComponent(first)
        try fm.linkItem(at:file,to:dir.appendingPathComponent("outside"))
        XCTAssertThrowsError(try X.Stamp.path(file))
        XCTAssertThrowsError(try scan(.fonts))
    }
    func testNoLinksEvenToLegitimateInputs() throws {
        let path=work.appendingPathComponent(first)
        try fm.removeItem(at:path)
        try fm.createSymbolicLink(at:path,withDestinationURL:work.appendingPathComponent("font.key"))
        XCTAssertThrowsError(try scan())
    }
    func testMissOnRemovalAndWrongType() throws {
        let p=work.appendingPathComponent(first)
        try fm.removeItem(at:p)
        XCTAssertThrowsError(try scan())
        try make(p)
        XCTAssertThrowsError(try scan())
    }
    func testExecutableAndHiddenFilesExcluded() throws {
        let path=work.appendingPathComponent(first)
        try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:path.path)
        XCTAssertThrowsError(try scan())
        try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:path.path)
        try put("font/.temp")
        XCTAssertThrowsError(try scan())
    }
    func testNoDatabaseOrOldChain() throws {
        try library()
        let original=try scan(.libraries)
        try put("shader/cache/cas-\(chain).db")
        let current=try scan(.libraries)
        XCTAssertEqual(original.hash,current.hash)
        XCTAssertThrowsError(try scan(.libraries,producing:false))
        _=try S.copy(current,to:dest)
        XCTAssertFalse(fm.fileExists(atPath:dest.appendingPathComponent("shader/cache/cas-\(chain).db").path))
        try put("shader/cache/cas-\(chain).db-wal")
        XCTAssertThrowsError(try scan(.libraries))
        XCTAssertThrowsError(try S.scan(work,.libraries,record:record,chain:"000000000000",producer:true))
    }
    private var folder:String { "profile/"+id+"/" }
    private var seedName:String { "pso_build_"+String(repeating:"0b",count:16)+".tsv.gz" }
    func testGeneratedProfileWithoutReadmeRoundTrips() throws {
        try library()
        try fm.removeItem(at:work.appendingPathComponent(folder+"README.md"))
        let plain=try scan(.libraries)
        try put(folder+seedName)
        let generated=try scan(.libraries)
        XCTAssertNotEqual(generated.hash,plain.hash)
        let storage=try S.persist(generated,store:store)
        let restored=try S.copy(storage,to:dest)
        XCTAssertEqual(generated.hash,restored.hash)
        XCTAssertEqual(try Data(contentsOf:dest.appendingPathComponent(folder+seedName)),Data([1,2,3,4]))
    }
    func testReadmeRemainsInDigestAndSeedBytesBind() throws {
        try library()
        let original=try scan(.libraries)
        try put(folder+seedName)
        let one=try scan(.libraries)
        XCTAssertNotEqual(original.hash,one.hash)
        try fm.removeItem(at:work.appendingPathComponent(folder+seedName))
        try put(folder+seedName,bytes:Data([4,3,2,1]))
        let two=try scan(.libraries,producing:false)
        XCTAssertNotEqual(one.hash,two.hash)
        try fm.removeItem(at:work.appendingPathComponent(folder+"README.md"))
        XCTAssertNotEqual(try scan(.libraries).hash,two.hash)
    }
    func testEveryWorkingTableStillRequired() throws {
        try library()
        try put(folder+seedName)
        XCTAssertEqual(S.requiredTables.count,9)
        for file in S.requiredTables.sorted() {
            try fm.removeItem(at:work.appendingPathComponent(folder+file))
            XCTAssertThrowsError(try scan(.libraries),file)
            XCTAssertThrowsError(try scan(.libraries,producing:false),file)
            try put(folder+file)
        }
    }
    func testNoEmptyProfileTable() throws {
        try library()
        for file in [seedName,"README.md","shader_map.tsv"] {
            if file != seedName { try fm.removeItem(at:work.appendingPathComponent(folder+file)) }
            try put(folder+file,bytes:Data())
            XCTAssertThrowsError(try scan(.libraries),file)
            XCTAssertThrowsError(try scan(.libraries,producing:false),file)
            try fm.removeItem(at:work.appendingPathComponent(folder+file))
            try put(folder+file)
        }
    }
    func testInvalidTableNamesAndDirectories() throws {
        try library()
        let hash=String(repeating:"a",count:32)
        for file in ["pso_build_"+hash.uppercased()+".tsv.gz","pso_build_a.tsv.gz",
                     "pso_build_"+hash+"0.tsv.gz",seedName+".tmp","_"+seedName,
                     seedName.replacingOccurrences(of:".tsv.",with:"-tsv-")] {
            try put(folder+file)
            XCTAssertThrowsError(try scan(.libraries),file)
            XCTAssertThrowsError(try scan(.libraries,producing:false),file)
            try fm.removeItem(at:work.appendingPathComponent(folder+file))
        }
        try make(work.appendingPathComponent(folder+seedName))
        XCTAssertThrowsError(try scan(.libraries))
    }
    func testMultipleBuildTablesAndOtherTitle() throws {
        try library()
        try put(folder+seedName)
        let first=try scan(.libraries)
        try put(folder+"pso_build_"+String(repeating:"3f",count:16)+".tsv.gz")
        let second=try scan(.libraries)
        XCTAssertNotEqual(first.hash,second.hash)
        XCTAssertEqual(try scan(.libraries,producing:false).hash,second.hash)
        try put("profile/0100000000000000/"+seedName)
        XCTAssertThrowsError(try scan(.libraries))
    }
    var meshSample:String { "0123456789abcdef\tfedcba9876543210" }
    func testMeshTransferIncludesBytes() throws {
        try library()
        let absent=try scan(.libraries)
        let path=folder+"geo_mesh.tsv"
        let bytes=Data(("# from a profile\n"+meshSample+"\n").utf8)
        try put(path,bytes:bytes)
        let producer=try scan(.libraries)
        XCTAssertNotEqual(producer.hash,absent.hash)
        XCTAssertEqual(try scan(.libraries,producing:false).hash,producer.hash)
        let copy=try S.copy(try S.persist(producer,store:store),to:dest)
        XCTAssertEqual(producer.hash,copy.hash)
        XCTAssertEqual(try Data(contentsOf:dest.appendingPathComponent(path)),bytes)
        try fm.removeItem(at:work.appendingPathComponent(path))
        XCTAssertEqual(try scan(.libraries).hash,absent.hash)
    }
    func testMeshContentAndCommentChanges() throws {
        try library()
        let path=folder+"geo_mesh.tsv"
        var names=Set<String>()
        for row in [meshSample,"1"+String(meshSample.dropFirst()),"# a\n"+meshSample,"# b\n"+meshSample] {
            try put(path,bytes:Data(row.utf8))
            let key=try scan(.libraries).hash
            XCTAssertTrue(names.insert(key).inserted)
            try fm.removeItem(at:work.appendingPathComponent(path))
        }
    }
    func testMeshMalformedFailsForProducerAndConsumer() throws {
        try library()
        let path=folder+"geo_mesh.tsv"
        for text in ["","# only\n","ab",meshSample+"\ta",meshSample.uppercased(),
                     meshSample+String("\0"),meshSample+"\n"+meshSample,meshSample+"f",
                     meshSample.replacingOccurrences(of:"\t",with:" "),String(meshSample.dropLast())] {
            try put(path,bytes:Data(text.utf8))
            XCTAssertThrowsError(try scan(.libraries))
            XCTAssertThrowsError(try scan(.libraries,producing:false))
            try fm.removeItem(at:work.appendingPathComponent(path))
        }
    }
    func testMeshInvalidUTF8AndSize() throws {
        XCTAssertFalse(S.plainMeshPairs(Data([0xff,0x0a])+Data(meshSample.utf8)))
        XCTAssertFalse(S.plainMeshPairs(Data(repeating:35,count:Int(S.meshLimit)+1)+Data(("\n"+meshSample).utf8)))
        XCTAssertTrue(S.plainMeshPairs(Data((meshSample+"\n# optional comment\n\n").utf8)))
    }
    func testMeshNameIsExactAndNoOtherBackendAdmitted() throws {
        try library()
        for name in ["geo_Mesh.tsv","geo_mesh.tsv.gz","geo_mesh.tsv.bak","geo_mesh.tsv/extra",
                     "gl_capture.tsv","ue3_defaults.tsv","shader_seen.tsv"] {
            let path=folder+name
            try put(path,bytes:Data(meshSample.utf8))
            XCTAssertThrowsError(try scan(.libraries),name)
            XCTAssertThrowsError(try scan(.libraries,producing:false),name)
            try fm.removeItem(at:work.appendingPathComponent(folder+String(name.split(separator:"/")[0])))
        }
    }
    func testMeshDoesNotReplaceRequiredFile() throws {
        try library()
        try put(folder+"geo_mesh.tsv",bytes:Data(meshSample.utf8))
        try fm.removeItem(at:work.appendingPathComponent(folder+"geo_pairs.tsv"))
        XCTAssertThrowsError(try scan(.libraries))
        XCTAssertThrowsError(try scan(.libraries,producing:false))
    }
    func testBadProfileAndArbitraryData() throws {
        try library()
        let p=work.appendingPathComponent("profile/"+id+"/game.tsv")
        try fm.removeItem(at:p)
        XCTAssertThrowsError(try scan(.libraries))
        try put("profile/"+id+"/game.tsv")
        try put("shader/pkg/other.txt")
        XCTAssertThrowsError(try scan(.libraries))
    }
    func testOnlyRecognizedTransientFiles() throws {
        try pso()
        let tree=try scan(.pipelines)
        try put("pso/.mac.pso.lock",bytes:Data())
        try put("pso/mac-work/metal-pack.applegpu_g13s.log",bytes:Data())
        let after=try scan(.pipelines)
        XCTAssertEqual(try S.copy(after,to:dest).hash,tree.hash)
        try put("pso/mac-work/batches.applegpu_g13s/c00001/metal-tt.applegpu_g13s.log")
        XCTAssertThrowsError(try scan(.pipelines))
    }
    func testInterruptedBeforePublish() throws {
        let tree=try scan()
        var steps=0
        XCTAssertThrowsError(try S.persist(tree,store:store,stop:{ steps+=1;return steps>=7 }))
        let p=try S.folder(store,record:record,group:.fonts,create:false)
        XCTAssertTrue(try fm.contentsOfDirectory(atPath:p.path).isEmpty)
        let saved=try S.persist(tree,store:store)
        let again=try S.persist(tree,store:store)
        XCTAssertEqual(saved.entries,again.entries)
    }
    func testCollisionDoesNotReplaceExistingFolder() throws {
        let src=try scan()
        let p=try S.folder(store,record:record,group:.fonts,create:true).appendingPathComponent(src.hash)
        try make(p)
        let sentinel=p.appendingPathComponent("owner")
        try Data([1]).write(to:sentinel)
        XCTAssertThrowsError(try S.persist(src,store:store))
        XCTAssertEqual(try Data(contentsOf:sentinel),Data([1]))
    }
    func testCorruptionOfOptionalGroupDoesNotRejectOtherGroups() throws {
        try library()
        let a=try S.persist(scan(),store:store)
        let b=try S.persist(scan(.libraries),store:store)
        let ticket=S.Seal(binding:InstalledStore.key(record),chain:chain,hashes:[.fonts:a.hash,.libraries:b.hash])
        XCTAssertEqual(try S.candidates(ticket,store:store,record:record).count,2)
        let file=a.root.appendingPathComponent(first)
        let stamp=try X.Stamp.path(file)
        try Data([8,2,3,4]).write(to:file)
        var times=[timespec(tv_sec:stamp.modSec,tv_nsec:stamp.modNS),timespec(tv_sec:stamp.modSec,tv_nsec:stamp.modNS)]
        XCTAssertEqual(utimensat(AT_FDCWD,file.path,&times,AT_SYMLINK_NOFOLLOW),0)
        XCTAssertEqual(try X.Stamp.path(file).modNS,stamp.modNS)
        let usable=try S.candidates(ticket,store:store,record:record)
        XCTAssertEqual(usable.map(\.group),[.libraries])
        XCTAssertEqual(try S.restore(usable,in:dest).count,1)
        XCTAssertThrowsError(try S.candidates(ticket,store:store,record:record,stop:{true}))
        XCTAssertThrowsError(try a.check())
    }
    func testStageLookupIgnoresUnexpectedRootName() throws {
        let a=try S.persist(scan(),store:store)
        let k=marker(.fonts,hash:a.hash)
        try Data([1]).write(to:a.root.appendingPathComponent("unknown"))
        XCTAssertTrue(try S.candidates(k,store:store,record:record).isEmpty)
    }
    func testPeerTypesAreNotInterchangeable() throws {
        let a="pso/mac/applegpu_g13s-prewarm-02"
        let b="pso/mac-work/prewarm/applegpu_g13s/"
        let mapped=b+"batch-02.keys"
        let digest=b+String(repeating:"0",count:24)+".mtl4a"
        XCTAssertTrue(S.matchedPSOPair([a+".keys",mapped]))
        XCTAssertTrue(S.matchedPSOPair([digest,a+".mtl4a"]))
        XCTAssertTrue(S.matchedPSOPair(["pso/mac/prewarm.tsv","pso/mac-work/prewarm/export/prewarm.published.tsv"]))
        for bad in [b+"batch-01.keys",b+"batch-002.keys",b+"batch-02.keys\n",digest,
                    mapped.replacingOccurrences(of:"g13s",with:"g14s"),a+".keys"] {
            XCTAssertFalse(S.matchedPSOPair([bad,a+".keys"]))
        }
        XCTAssertFalse(S.matchedPSOPair([mapped,a+".mtl4a"]))
        XCTAssertFalse(S.matchedPSOPair([mapped,a+".keys",a+".keys"]))
        XCTAssertFalse(S.matchedPSOPair([digest,a+".mtl4a.bind"]))
    }
    func testFullPathClosingIncompatiblePair() throws {
        try pso()
        try fm.linkItem(at:work.appendingPathComponent("pso/mac/archive.tsv"),
                        to:work.appendingPathComponent("pso/mac-work/run.key"))
        XCTAssertThrowsError(try scan(.pipelines))
    }
    func testRejectMutatedMarkerBytes() throws {
        let a=marker(.fonts,hash:try scan().hash).encoded
        for i in a.indices {
            var value=a
            value[i]=0xFF
            XCTAssertNil(S.Seal.parse(value,for:record,chain:chain))
        }
        for n in 0..<a.count { XCTAssertNil(S.Seal.parse(a.prefix(n),for:record,chain:chain)) }
    }
    func testNoEvidenceWithoutMaterial() throws {
        let a=try scan()
        let k=marker(.fonts,hash:a.hash)
        XCTAssertTrue(try S.candidates(k,store:store,record:record).isEmpty)
    }
}
