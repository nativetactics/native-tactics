import CryptoKit
import Darwin
import Foundation
import XCTest
@testable import NativeTactics

final class InstalledTrimTests: XCTestCase {
    typealias S = InstalledStages
    let arch = "applegpu_g13s", chain = "abcdef011234", tag = "trim-0123456789ab"
    let limits = "\t64000\t3758096384\t3221225472"
    let work = "pso/mac-work/", out = "pso/mac/"
    let key = String(repeating:"b",count:64), groupKey = String(repeating:"c",count:64)
    let evidence = S.E(title:"010123456789ABCD",version:"v9",extractionSHA256:String(repeating:"a",count:64),
                       imageSHA256:String(repeating:"b",count:64),imageBytes:64)
    var root:URL!
    let fm = FileManager.default

    override func setUpWithError() throws {
        let path=try XCTUnwrap(realpath(fm.temporaryDirectory.path,nil))
        defer { free(path) }
        root=URL(fileURLWithPath:String(cString:path)).appendingPathComponent(UUID().uuidString)
        try make(root)
    }
    override func tearDownWithError() throws {
        if let root { try fm.removeItem(at:root) }
    }
    func make(_ url:URL) throws {
        try fm.createDirectory(at:url,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
    }
    func put(_ path:String,_ bytes:Data) throws {
        let file=root.appendingPathComponent(path)
        try make(file.deletingLastPathComponent())
        try bytes.write(to:file,options:.atomic)
        try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:file.path)
    }
    func hash(_ bytes:Data) -> String { InstalledExtraction.hex(SHA256.hash(data:bytes)) }
    func seal(_ path:String,_ fields:[Any]) throws {
        let body=try JSONSerialization.data(withJSONObject:fields)
        try put(path,Data((hash(body)+"\n").utf8)+body)
    }
    func note(_ path:String,_ k:String,_ file:Data,_ failed:Any = NSNull()) throws {
        let body:[String:Any]=["batch":k,"outputs":[hash(file),failed]]
        try put(path,JSONSerialization.data(withJSONObject:body))
    }
    func scan(_ producer:Bool = false) throws -> S.Tree {
        try S.scan(root,.pipelines,record:evidence,chain:chain,producer:producer)
    }
    func fixture(compute:Bool = false,trimmed:Bool = true) throws {
        let folder=work+"batches."+arch+(compute ? "/c00001/" : "/00001/")
        let full=Data("whole".utf8), final=trimmed ? Data("cut".utf8) : full
        let name=arch+".mtl4a"
        let lines="arch\t\(arch)\nbases\t\(compute ? 0 : 1)\ncompute\t\(compute ? 1 : 0)\n"
        try put(out+"archive.tsv",Data(lines.utf8))
        try put(out+"prebuilt.tsv",Data("chain\t\(chain)\n".utf8))
        try put(work+"parts."+arch,Data(("1"+limits+(trimmed ? "\t"+tag : "")+"\n").utf8))
        try put(folder+name,full)
        try put(folder+"key."+arch,Data((groupKey+"\n").utf8))
        try put(work+"key."+arch,Data((key+"\n").utf8))
        try put(out+name,final)
        func edge(_ bytes:Data) -> Data {
            let size=withUnsafeBytes(of:UInt64(bytes.count).littleEndian) { Data($0) }
            return Data(SHA256.hash(data:size+bytes+bytes))
        }
        let index=Data("DMPSOIX3".utf8)+Data([1,0,0,0,1,0,0,0,1,0,0,0,0,0,0,0])
        var binding=Data("DMPSOBD1".utf8)
        binding.append(contentsOf:SHA256.hash(data:Data(name.utf8)))
        binding.append(edge(final))
        binding.append(contentsOf:SHA256.hash(data:index))
        try put(out+arch+".keys",index)
        try put(out+arch+".keys.bind",binding)
        let group:[Any]=[1,compute ? "c00001" : "00001",groupKey,[1,2,full.count,3,4],
                         InstalledExtraction.hex(edge(full)),hash(full),NSNull()]
        try seal(folder+"nt-group."+arch+".json",group)
        let row:[Any]=[name,[1,2,final.count,3,4],hash(final),InstalledExtraction.hex(index),InstalledExtraction.hex(binding)]
        try seal(work+"nt-ix3."+arch+".json",[2,key,true,NSNull(),[row]])
    }

    // Prepare receipts with real dates, then simulate nt_pso_binding refreshing
    // the local file identities after a restore into a different work folder.
    private func rewriteIdentity(_ base:Bool, fileStamp:Int64? = nil,
                                 updated:Bool=false, boolean:Bool=false) throws {
        let folder=work+"batches."+arch+"/c00001/"
        let metadata=base ? work+"nt-ix3."+arch+".json" : folder+"nt-group."+arch+".json"
        let target=(base ? out : folder)+arch+".mtl4a"
        let stamp=try InstalledExtraction.Stamp.path(root.appendingPathComponent(target))
        var local:[Any]=[1,updated ? 203:102,stamp.bytes,
                         fileStamp ?? Int64(stamp.modSec*1_000_000_000+stamp.modNS),updated ? 6:4]
        if boolean { local[0]=true }
        let raw=try Data(contentsOf:root.appendingPathComponent(metadata))
        var record=try XCTUnwrap(try JSONSerialization.jsonObject(with:raw.dropFirst(65)) as? [Any])
        if base {
            var rows=try XCTUnwrap(record[4] as? [[Any]])
            rows[0][1]=local
            record[4]=rows
        } else {
            record[3]=local
        }
        try seal(metadata,record)
    }

    private func migrated(_ check:(S.Store,S.Tree,S.Tree)throws->Void) throws {
        let base=try XCTUnwrap(root)
        defer { root=base }
        root=base.appendingPathComponent("source")
        try fixture(compute:true)
        try rewriteIdentity(true)
        try rewriteIdentity(false)
        let store=S.Store(base:base)
        let original=try S.persist(scan(true),store:store)
        root=base.appendingPathComponent("restore")
        try make(root)
        let restored=try S.copy(original,to:root)
        XCTAssertEqual(original.hash,restored.hash)
        try check(store,original,restored)
    }

    func testRebindOutputAndBatchPreservesExactSignedGroup() throws {
        try migrated { store,original,restored in
            try rewriteIdentity(true,updated:true)
            try rewriteIdentity(false,updated:true)
            let produced=try scan(true)
            XCTAssertNotEqual(produced.hash,original.hash)
            let marker=try S.capture(root,record:evidence,chain:chain,store:store,previous:[restored])
            XCTAssertEqual(marker?.hashes[.pipelines],original.hash)
            XCTAssertEqual(try fm.contentsOfDirectory(atPath:original.root.deletingLastPathComponent().path),[original.hash])
            XCTAssertEqual(try scan(true).hash,produced.hash)
            try original.check()
        }
    }

    func testRebindIndexOnlyAndMissingAuthority() throws {
        try migrated { store,original,restored in
            try rewriteIdentity(true,updated:true)
            let produced=try scan(true)
            XCTAssertNotEqual(original.hash,produced.hash)
            XCTAssertEqual(try S.relocated(produced,previous:[restored],store:store)?.hash,original.hash)
            XCTAssertNil(try S.relocated(produced,previous:[],store:store))
            XCTAssertThrowsError(try S.relocated(produced,previous:[restored],store:store,stop:{true}))
            let child=root.deletingLastPathComponent().appendingPathComponent("other")
            try make(child)
            let other=try S.copy(produced,to:child)
            XCTAssertNil(try S.relocated(other,previous:[restored],store:store))
        }
    }

    func testRebindRejectsOtherOutputOrDate() throws {
        try migrated { store,original,restored in
            try rewriteIdentity(true,updated:true)
            try put(out+"archive.tsv",Data("arch\t\(arch)\nbases\t0\ncompute\t1\nmemo\t1\n".utf8))
            let changed=try scan(true)
            XCTAssertNil(try S.relocated(changed,previous:[restored],store:store))
            let marker=try S.capture(root,record:evidence,chain:chain,store:store,previous:[restored])
            XCTAssertEqual(marker?.hashes[.pipelines],changed.hash)
            XCTAssertNotEqual(changed.hash,original.hash)
        }
    }

    func testRebindRejectsWrongArchiveTime() throws {
        try migrated { store,original,restored in
            try rewriteIdentity(true,fileStamp:15,updated:true)
            let marker=try S.capture(root,record:evidence,chain:chain,store:store,previous:[restored])
            XCTAssertNotEqual(marker?.hashes[.pipelines],original.hash)
            XCTAssertEqual(marker?.hashes[.pipelines],try scan(true).hash)
        }
    }

    func testRebindRejectsBooleanAndStaleStore() throws {
        try migrated { store,original,restored in
            try rewriteIdentity(false,updated:true,boolean:true)
            let marker=try S.capture(root,record:evidence,chain:chain,store:store,previous:[restored])
            XCTAssertNotEqual(marker?.hashes[.pipelines],original.hash)
            try rewriteIdentity(false,updated:true)
            let produced=try scan(true)
            let bad=original.root.appendingPathComponent(out+arch+".mtl4a")
            try Data("bad".utf8).write(to:bad)
            XCTAssertThrowsError(try S.relocated(produced,previous:[restored],store:store))
            let safe=try S.capture(root,record:evidence,chain:chain,store:store,previous:[restored])
            XCTAssertEqual(safe?.hashes[.pipelines],produced.hash)
        }
    }

    func testCanonicalRecordsOnly() {
        let value="1"+limits
        XCTAssertEqual(S.partRecord(value+"\n",limit:1)?.trim,"")
        XCTAssertEqual(S.partRecord(value+"\t"+tag+"\n",limit:1)?.trim,tag)
        for bad in ["01"+limits, "2"+limits, "٠"+limits, "1\t1\t1\t1", value+"\ttrim-0123456789AB",
                    value+"\ttrim-0123456789a", value+"\t"+tag+"\t", value+"\r",value+"\n",String(repeating:"9",count:600)] {
            XCTAssertNil(S.partRecord(bad+"\n",limit:1))
        }
    }

    func testTrimmedPeerRequiresExactName() {
        let path=out+arch+"-prewarm-00.mtl4a"
        let base=work+"prewarm/"+arch+"/"+String(repeating:"a",count:24)
        XCTAssertTrue(S.matchedPSOPair([path,base+"."+tag]))
        for bad in [base+".trim-0123456789AB",base+".trim-0123456789a",base+"."+tag+".tmp",
                    base.replacingOccurrences(of:arch,with:"applegpu_g14s")+"."+tag] {
            XCTAssertFalse(S.matchedPSOPair([path,bad]))
        }
    }

    func testWholeComputeAndOptionalReceipts() throws {
        try fixture(compute:true,trimmed:false)
        _=try scan()
        let folder=work+"batches."+arch+"/c00001/"
        try note(folder+"key."+arch+".ntp",groupKey,Data("whole".utf8))
        try note(work+"key."+arch+".ntp",key,Data("whole".utf8))
        _=try scan(true)
        try note(folder+"key."+arch+".ntp",groupKey,Data("wrong".utf8))
        XCTAssertThrowsError(try scan())
    }

    func testRenderRejectsChangedGroupOrIndex() throws {
        try fixture()
        _=try scan()
        let folder=work+"batches."+arch+"/00001/"
        for path in [folder+arch+".mtl4a",folder+"nt-group."+arch+".json",work+"nt-ix3."+arch+".json",
                     out+arch+".mtl4a",out+arch+".keys",out+arch+".keys.bind"] {
            let saved=try Data(contentsOf:root.appendingPathComponent(path))
            try put(path,Data(repeating:1,count:saved.count))
            XCTAssertThrowsError(try scan(),path)
            try put(path,saved)
        }
        _=try scan()
        try fm.removeItem(at:root.appendingPathComponent(work+"batches."+arch))
        XCTAssertThrowsError(try scan())
    }

    func testPrewarmCutSurvivesCloneAndNeedsEvidence() throws {
        try fixture()
        let base=work+"prewarm/"+arch+"/"+String(repeating:"f",count:24)
        let publicFile=out+arch+"-prewarm-00.mtl4a"
        let full=Data("prewarm".utf8)
        try put(base+".mtl4a",full)
        try put(base+".failed",Data())
        func state(_ p:String) throws -> [Int64] {
            let f=try InstalledExtraction.Stamp.path(root.appendingPathComponent(p))
            return [f.bytes,Int64(f.modSec)*1_000_000_000+Int64(f.modNS)]
        }
        let values=try [state(base+".mtl4a"),state(base+".failed")]
        let receipt:[String:Any]=["key":key,"outputs":values]
        try put(base+".key",JSONSerialization.data(withJSONObject:receipt))
        try put(base+"."+tag,Data("smaller".utf8))
        try fm.linkItem(at:root.appendingPathComponent(base+"."+tag),to:root.appendingPathComponent(publicFile))
        XCTAssertThrowsError(try scan(true))
        try note(base+".key.ntp",key,full,hash(Data()))
        let tree=try scan(true)
        let dest=root.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        try make(dest)
        defer { try? fm.removeItem(at:dest) }
        let copy=try S.copy(tree,to:dest)
        XCTAssertEqual(copy.hash,tree.hash)
        let parts=work+"parts."+arch
        try put(parts,Data(("1"+limits+"\ttrim-000000000000\n").utf8))
        XCTAssertThrowsError(try scan(true))
        try put(parts,Data(("1"+limits+"\t"+tag+"\n").utf8))
        try put(publicFile,Data("changed".utf8))
        XCTAssertThrowsError(try scan(true))
    }
}
