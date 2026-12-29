import Foundation
import XCTest
import CryptoKit
import Darwin
@testable import NativeTactics

final class InstalledReceiptReadTests: XCTestCase {
    let fm = FileManager.default
    let chain = "aabbccddeeff"
    var temp:URL!
    var app: URL { temp.appendingPathComponent("Fixture.app") }
    var folder: URL { app.appendingPathComponent("Contents/Resources/pso") }
    var context:BuildReceiptEngineContext {
        .init(upstreamSHA:nil,engineKitID:nil,patchRecipe:nil,hostProfileSHA256:nil,engineRoot:nil)
    }
    func put(_ path:URL,_ bytes: Data) throws {
        try fm.createDirectory(at:path.deletingLastPathComponent(),withIntermediateDirectories:true)
        try bytes.write(to:path)
    }
    func build(_ m:BuildReceiptMetrics = .init()) throws -> BuildReceipt {
        try BuildReceiptStore.buildFullReceipt(app:app,engine:context,metrics:m)
    }
    func session(_ id:String) throws -> InstalledImport.Session {
        let path=try XCTUnwrap(realpath(temp.path,nil))
        defer { free(path) }
        let root=URL(fileURLWithPath:String(cString:path))
        return try InstalledImport.Session(new:root.appendingPathComponent("trial"),title:id,
                                           selected:"1",store:InstalledStore(base:root))
    }
    var tables: [String:Data] {
        ["archive.tsv":Data("arch\tg13s\nplatform\tmacos\t26.0\ntoolchain\tdev\n".utf8),
         "prebuilt.tsv":Data("chain\t\(chain)\ndepth\t1\npairs\t5\tabcdef0123456789\n".utf8),
         "prewarm.tsv":Data("chain\t\(chain)\ndepth\t1\nfiles\t1\npipelines\t3\n".utf8),
         "rest_pairs.tsv":Data("a\tc\n".utf8)]
    }
    var indexes: [String:Data] {
        ["g13s.keys":Data("DMPSOIX3".utf8)+Data(repeating:1,count:131075),
         "g13s.keys.bind":Data("DMPSOBD1".utf8)+Data(repeating:0,count:96),
         "g13s-prewarm-00.keys":Data("DMPSOIX2".utf8)+Data(repeating:2,count:8)]
    }
    func digest(_ data:Data) -> String {
        SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()
    }
    override func setUpWithError() throws {
        temp=fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("test-read-"+UUID().uuidString)
        try fm.createDirectory(at:temp,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        let plist=["DMTitleID":"010123456789ABCD","DMChain":chain,"CFBundleShortVersionString":"1"]
        let bytes=try PropertyListSerialization.data(fromPropertyList:plist,format:.xml,options:0)
        try put(app.appendingPathComponent("Contents/Info.plist"),bytes)
        try put(app.appendingPathComponent("Contents/MacOS/dmhost"),Data("host".utf8))
        try put(app.appendingPathComponent("Contents/Resources/dm/shader_map.tsv"),Data("empty".utf8))
    }
    override func tearDownWithError() throws {
        if let temp { try fm.removeItem(at:temp) }
    }
    func fixture() throws {
        for name in ["g13s.mtl4a","g13s-prewarm-00.mtl4a"] {
            try put(folder.appendingPathComponent(name),Data(repeating:1,count:12))
        }
        for (name,data) in tables.merging(indexes,uniquingKeysWith:{a,_ in a}) {
            try put(folder.appendingPathComponent(name),data)
        }
    }
    func testValidDifferentReceiptBetweenBoundariesFails() throws {
        let earlier=try build()
        try fixture()
        let later=try build()
        XCTAssertNotEqual(earlier,later)
        try InstalledImport.Session.requireSame(.valid(earlier),as:earlier)
        XCTAssertThrowsError(try InstalledImport.Session.requireSame(.valid(later),as:earlier))
        for bad in [BuildReceiptReadResult.legacyMissing, .mismatch(["meta"]), .unsupportedSchema(100), .corrupt("fixture")] {
            XCTAssertThrowsError(try InstalledImport.Session.requireSame(bad,as:earlier))
        }
    }

    func testMissingOptionalWitnessStillRejectsChangedValidReceipt() throws {
        let earlier=try build()
        try fixture()
        let later=try build()
        try BuildReceiptStore.writeAtomically(later,in:app)
        XCTAssertEqual(BuildReceiptStore.readAndVerify(app:app),.valid(later))
        let s=try session(earlier.titleID)
        XCTAssertThrowsError(try s.finish(app:app,engine:temp,verified:earlier,stop:{ false }))
    }

    func testNoWitnessAndUnchangedReceiptIsStillOptional() throws {
        let original=try build()
        try BuildReceiptStore.writeAtomically(original,in:app)
        let s=try session(original.titleID)
        XCTAssertFalse(try s.finish(app:app,engine:temp,verified:original,stop:{ false }))
        XCTAssertFalse(try s.finish(app:app,engine:temp,verified:nil,stop:{ false }))
        XCTAssertThrowsError(try s.finish(app:app,engine:temp,verified:nil,stop:{ true }))
    }
    func testReadsEachTableAndIndexExactlyOnce() throws {
        let before=BuildReceiptMetrics(), after=BuildReceiptMetrics()
        _ = try build(before)
        try fixture()
        XCTAssertEqual(folder.resolvingSymlinksInPath().path,folder.path)
        let proof=try build(after)
        XCTAssertEqual(proof.pso?.tableSHA256,tables.mapValues(digest))
        XCTAssertEqual(proof.pso?.indexSHA256,indexes.mapValues(digest))
        XCTAssertEqual(proof.pso?.keysCount,2)
        XCTAssertEqual(proof.pso?.targetGPU,"g13s")
        XCTAssertTrue(proof.missingOrUnverified.contains("pso.bindings_unverified"))
        XCTAssertEqual(after.filesHashed-before.filesHashed,tables.count+indexes.count)
        let expected=(Array(tables.values)+Array(indexes.values)).reduce(0){ $0+Int64($1.count) }
        XCTAssertEqual(after.bytesRead-before.bytesRead,expected)
    }
    func testRejectsEmptyOversizedAndMalformedTables() throws {
        try fixture()
        let p=folder.appendingPathComponent("prewarm.tsv")
        for d in [Data(),Data([255]),Data("files\t1\nfiles\t1\n".utf8),Data(repeating:65,count:(2<<20)+1)] {
            try d.write(to:p)
            XCTAssertThrowsError(try build())
        }
    }
    func testInterruptedReceiptFailsEvenOnWitnessMiss() throws {
        let earlier=try build()
        try BuildReceiptStore.writeAtomically(earlier,in:app)
        try Data([1]).write(to:BuildReceiptStore.partialURL(in:app))
        let s=try session(earlier.titleID)
        XCTAssertThrowsError(try s.finish(app:app,engine:temp,verified:earlier,stop:{ false }))
    }

    func testOptionalTablesMayBeMissing() throws {
        try fixture()
        for name in tables.keys { try fm.removeItem(at:folder.appendingPathComponent(name)) }
        let doc=try build()
        XCTAssertEqual(doc.pso?.tableSHA256,[:])
        XCTAssertNil(doc.pso?.targetGPU)
    }

    func testRegularFileInPlaceOfPSORootIsNotOptional() throws {
        try put(folder,Data([1]))
        XCTAssertThrowsError(try build())
    }

    func testHeaderAndDataBoundarySizes() throws {
        try fixture()
        let p=folder.appendingPathComponent("g13s.keys")
        for n in [16,65535,65536,65537,131072] {
            let bytes=Data("DMPSOIX3".utf8)+Data(repeating:1,count:n-8)
            try bytes.write(to:p)
            let doc=try build()
            XCTAssertEqual(doc.pso?.indexSHA256?["g13s.keys"],digest(bytes))
        }
    }

    func testTablesOnTwoSidesOfBufferBoundary() throws {
        try fixture()
        let p=folder.appendingPathComponent("prebuilt.tsv")
        for n in [65535,65536,65537] {
            var bytes=try XCTUnwrap(tables["prebuilt.tsv"])
            bytes.append(Data([35]))
            bytes.append(Data(repeating:65,count:n-bytes.count))
            try bytes.write(to:p)
            let doc=try build()
            XCTAssertEqual(doc.pso?.tableSHA256?["prebuilt.tsv"],digest(bytes))
        }
    }
    func testRejectsLinkAndDirectory() throws {
        try fixture()
        let p=folder.appendingPathComponent("archive.tsv"), q=temp.appendingPathComponent("elsewhere")
        try fm.moveItem(at:p,to:q)
        try fm.createSymbolicLink(at:p,withDestinationURL:q)
        XCTAssertThrowsError(try build())
        try fm.removeItem(at:p)
        try fm.createDirectory(at:p,withIntermediateDirectories:false)
        XCTAssertThrowsError(try build())
    }
    func testRejectsHeaderOfWrongFamilyAndLength() throws {
        try fixture()
        for (name,original) in indexes {
            let p=folder.appendingPathComponent(name)
            var bad=original
            bad[0] ^= 1
            try bad.write(to:p)
            XCTAssertThrowsError(try build())
            try original.prefix(15).write(to:p)
            XCTAssertThrowsError(try build())
            try original.write(to:p)
        }
    }
    func testNewCallSeesChangesWithRestoredLengthAndTime() throws {
        try fixture()
        for (name,bytes) in [("g13s.keys",indexes["g13s.keys"]!),("archive.tsv",tables["archive.tsv"]!)] {
            let before=try build(),p=folder.appendingPathComponent(name)
            let when=try XCTUnwrap(fm.attributesOfItem(atPath:p.path)[.modificationDate] as? Date)
            var new=bytes
            new[bytes.count-2] ^= 1
            try new.write(to:p)
            try fm.setAttributes([.modificationDate:when],ofItemAtPath:p.path)
            let after=try build()
            XCTAssertNotEqual(before.pso,after.pso)
            try bytes.write(to:p)
        }
    }
}
