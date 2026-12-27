import CryptoKit
import Foundation
import XCTest
@testable import NativeTactics

final class RuntimeGameProfileTests: XCTestCase {
    let fm = FileManager.default
    let game = "0100123456789000"
    let child = "0100123456789001"
    let old = String(repeating:"a", count:64)
    private var scratch: URL!
    private var app: URL { scratch.appendingPathComponent("Synthetic.app") }
    private var info: URL { app.appendingPathComponent("Contents/Info.plist") }
    private var file: URL { RuntimeGameProfile.inApp(app) }
    private var source: EngineBuildSource {
        .init(repo:scratch,root:scratch,revision:String(repeating:"2",count:40),patchRecipe:"stock")
    }
    private var generated: URL { scratch.appendingPathComponent("dm/host/gen/\(game)/game_profile.tsv") }
    private var legacy: [String:Any] {
        ["DMTitleID":game, "DMHostProfileSHA256":old, "DMGuestEngineCommit":String(repeating:"1", count:40),
         "DMEnginePatchRecipe":"stock", "CFBundleShortVersionString":"1", "LSMinimumSystemVersion":"26.0"]
    }
    private func section(_ i:Int, _ tid:String) -> String {
        "[program \(i)]\nid\t\(tid)\nname\tTest\nprogram_id\t0x\(tid)\nmodules\tmain\n"
    }
    private func write(_ text:String, _ url:URL) throws {
        try fm.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
        try Data(text.utf8).write(to:url)
    }
    private func installInfo(_ plist:[String:Any]) throws {
        try PropertyListSerialization.data(fromPropertyList:plist,format:.xml,options:0).write(to:info)
    }

    override func setUpWithError() throws {
        scratch = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:file.deletingLastPathComponent().appendingPathComponent("dm"),withIntermediateDirectories:true)
        try write("host fixture",app.appendingPathComponent("Contents/MacOS/dmhost"))
        try write("// fixture",scratch.appendingPathComponent("dm/host/game_profile.c"))
        try write("# fixture\n"+section(0,game),generated)
        try installInfo(legacy)
        XCTAssertEqual(generated.standardizedFileURL.path,generated.resolvingSymlinksInPath().path)
        XCTAssertEqual(game.utf8.count,16)
        XCTAssertNotNil(BuildReceiptStore.runtimeTable(generated))
        XCTAssertNotNil(RuntimeGameProfile(generated))
    }
    override func tearDownWithError() throws {
        if let root=scratch { try fm.removeItem(at:root) }
    }

    func testLegacyMigrationChecksOldHeaderAndProgramSet() throws {
        try write(section(0,game)+section(1,child),generated)
        let table = try XCTUnwrap(RuntimeGameProfile.generated(scratch,game))
        let all = [0:game,1:child]
        XCTAssertTrue(table.mayReplace(app:app,plist:legacy,legacyHash:old,programs:all))
        XCTAssertFalse(table.mayReplace(app:app,plist:legacy,legacyHash:nil,programs:all))
        XCTAssertFalse(table.mayReplace(app:app,plist:legacy,legacyHash:old,programs:nil))
        XCTAssertFalse(table.mayReplace(app:app,plist:legacy,legacyHash:old,programs:[0:child,1:game]))
        XCTAssertFalse(table.mayReplace(app:app,plist:legacy,legacyHash:table.digest,programs:all))
        var plist = legacy
        try table.stage(in:app,plist:&plist)
        XCTAssertEqual(plist["DMGuestEngineCommit"] as? String,legacy["DMGuestEngineCommit"] as? String)
        XCTAssertTrue(RuntimeGameProfile.valid(app:app,plist:plist,expected:table.digest,programIDs:all))
        XCTAssertFalse(RuntimeGameProfile.valid(app:app,plist:plist,expected:table.digest,programIDs:[0:game]))
        XCTAssertTrue(table.mayReplace(app:app,plist:plist,legacyHash:nil,programs:all))
        try write(section(0,game)+section(1,child)+"name\tOther\n",file)
        XCTAssertFalse(table.mayReplace(app:app,plist:plist,legacyHash:old,programs:all))
        XCTAssertThrowsError(try table.stage(in:app,plist:&plist))
    }

    func testRejectsWrongIdentityMalformedAndMissingPrograms() throws {
        let single = section(0,game)
        for text in ["","[program 0]\n",single+section(2,child),single+section(1,game),
                     single+"id\t\(child)\n",single+"program_id\t0x\(child)\n",single+"\u{0}\n",
                     single.replacingOccurrences(of:"0x"+game,with:"0x"+child),
                     single.replacingOccurrences(of:"program_id",with:"other"),section(1,game),
                     String(single.dropLast()),single.replacingOccurrences(of:"\n",with:"\r\n"),
                     (0...16).map {section($0,String(format:"%016X",$0+10))}.joined()] {
            try write(text,generated)
            XCTAssertNil(RuntimeGameProfile(generated))
        }
        try write(section(0,child),generated)
        XCTAssertNil(RuntimeGameProfile.generated(scratch,game))
        XCTAssertNil(RuntimeGameProfile.generated(scratch,"../../not-a-game"))
    }

    func testNoLegacyFallbackWithPartialMarkersSymlinksOrLeftoverFile() throws {
        let table = try XCTUnwrap(RuntimeGameProfile(generated))
        var meta = legacy
        for key in [RuntimeGameProfile.owner,RuntimeGameProfile.marker] {
            var broken = legacy
            broken[key] = game
            XCTAssertFalse(RuntimeGameProfile.isLegacy(app:app,plist:broken))
            XCTAssertThrowsError(try table.stage(in:app,plist:&broken))
        }
        for destination in [scratch.appendingPathComponent("absent"),generated] {
            try fm.createSymbolicLink(at:file,withDestinationURL:destination)
            XCTAssertFalse(RuntimeGameProfile.isLegacy(app:app,plist:meta))
            XCTAssertNil(RuntimeGameProfile(file))
            XCTAssertThrowsError(try table.stage(in:app,plist:&meta))
            try fm.removeItem(at:file)
        }
        try write("foreign",file)
        XCTAssertThrowsError(try table.stage(in:app,plist:&meta))
        XCTAssertEqual(try String(contentsOf:file,encoding:.utf8),"foreign")
    }

    func testStockFullBuildRequiresExactGeneratedBytesAndNoPartialMarkers() throws {
        let table = try XCTUnwrap(RuntimeGameProfile(generated))
        try write(section(0,game),file)
        XCTAssertThrowsError(try EngineBuildProvenance.record(source,in:app,fullBuild:true,profileDigest:table.digest))
        try table.bytes.write(to:file)
        var broken = legacy
        broken[RuntimeGameProfile.owner] = game
        try installInfo(broken)
        XCTAssertThrowsError(try EngineBuildProvenance.record(source,in:app,fullBuild:true,profileDigest:table.digest))
        try installInfo(legacy)
        try EngineBuildProvenance.record(source,in:app,fullBuild:true,profileDigest:table.digest)
        let installed = try EngineBuildProvenance.read(from:app)
        XCTAssertTrue(RuntimeGameProfile.valid(app:app,plist:installed,expected:table.digest))
        try fm.removeItem(at:file)
        XCTAssertFalse(RuntimeGameProfile.valid(app:app,plist:installed,expected:table.digest))
    }

    func testFastReceiptKeepsGuestAndDetectsStrippedMarkersAndFile() throws {
        let table = try XCTUnwrap(RuntimeGameProfile(generated))
        try EngineBuildProvenance.record(source,in:app,fullBuild:false,hostTable:table)
        let after = try EngineBuildProvenance.read(from:app)
        XCTAssertEqual(after["DMGuestEngineCommit"] as? String,legacy["DMGuestEngineCommit"] as? String)
        let context = BuildReceiptEngineContext(upstreamSHA:source.revision,engineKitID:nil,
            patchRecipe:source.patchRecipe,hostProfileSHA256:table.digest,engineRoot:scratch)
        let receipt = try BuildReceiptStore.updateForFastHost(app:app,hostEngine:context,prior:nil)
        XCTAssertEqual(receipt.host.runtimeProfileSHA256,table.digest)
        XCTAssertEqual(BuildReceiptStore.readAndVerify(app:app),.valid(receipt))
        var stripped = after
        stripped.removeValue(forKey:RuntimeGameProfile.owner)
        stripped.removeValue(forKey:RuntimeGameProfile.marker)
        try fm.removeItem(at:file)
        try installInfo(stripped)
        guard case .mismatch(let reasons) = BuildReceiptStore.readAndVerify(app:app) else { return XCTFail("missing table accepted") }
        XCTAssertTrue(reasons.contains("runtime_profile_mismatch"))
        XCTAssertThrowsError(try BuildReceiptStore.previous(in:app,ids:nil))
    }
}
