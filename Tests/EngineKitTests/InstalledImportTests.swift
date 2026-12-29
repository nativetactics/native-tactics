import XCTest
import Darwin
import Foundation
@testable import NativeTactics

final class InstalledImportTests:XCTestCase {
    typealias I=InstalledImport
    typealias X=InstalledExtraction
    let token=String(repeating:"bc54",count:8)
    let id="010123456789ABCD",digest=String(repeating:"9b",count:32)
    let fm=FileManager.default
    var folder:URL!,work:URL!
    override func setUpWithError() throws {
        let path=try XCTUnwrap(realpath(fm.temporaryDirectory.path,nil))
        defer { free(path) }
        folder=URL(fileURLWithPath:String(cString:path)).appendingPathComponent("import-"+UUID().uuidString)
        try fm.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        work=folder.appendingPathComponent("work")
    }
    override func tearDownWithError() throws {
        if let folder { try fm.removeItem(at:folder) }
    }
    func line(_ value:String,_ version:String="v12") -> String {
        "NT-IMPORT-1\t\(value)\t\(id)\t\(version)\t\(digest)\n"
    }
    func session() throws -> I.Session {
        try I.Session(new:work,title:id,selected:"12",store:InstalledStore(base:folder))
    }
    func testCanonicalBytesAndExplicitSelection() throws {
        for version in ["v0","v4294967295","v12"] {
            let bytes=Data(line(token,version).utf8)
            let expected=I.Witness(title:id,version:version,hash:digest)
            XCTAssertEqual(I.Witness.parse(bytes,token:token,title:id,selected:nil),expected)
            XCTAssertEqual(I.Witness.parse(bytes,token:token,title:id,selected:String(version.dropFirst())),expected)
            XCTAssertNil(I.Witness.parse(bytes,token:token,title:id,selected:"1"))
        }
        let raw=line(token)
        for v in ["v4294967296","v-0","v+1","V1","1","v012","v0 ","v","v１","v1\t"] {
            XCTAssertNil(I.Witness.parse(Data(line(token,v).utf8),token:token,title:id,selected:nil),v)
        }
        let invalid = [raw+"\n",raw+raw,String(raw.dropLast()),String(raw.dropLast())+"\r\n",
                       raw.replacingOccurrences(of:digest,with:digest.uppercased()),
                       raw.replacingOccurrences(of:digest,with:"\t"+digest),line(token.uppercased()),
                       line(token+"1"),raw.replacingOccurrences(of:id,with:id.lowercased())," "+raw,
                       raw.replacingOccurrences(of:"NT-IMPORT-1",with:"NT-IMPORT-2"),
                       raw.replacingOccurrences(of:"\t",with:" "),String(repeating:"x",count:257)]
        for s in invalid {
            XCTAssertNil(I.Witness.parse(Data(s.utf8),token:token,title:id,selected:nil))
        }
    }
    func testCallerCannotChooseWitnessOrInheritExternalCacheForRebuild() {
        var source=[I.variable:"old","SDKROOT":"sdk","NT_PSO_CACHE_DIR":"external"]
        for name in I.external { source[name]="external" }
        let local=I.environment(source,token:token,local:true)
        XCTAssertEqual(local,["SDKROOT":"sdk"])
        let normal=I.environment(source,token:token,local:false)
        XCTAssertNil(normal[I.variable])
        for name in I.external { XCTAssertEqual(normal[name],"external") }
        XCTAssertEqual(I.environment([I.variable:"old"],token:token,local:false)[I.variable],token)
        XCTAssertTrue(I.environment([I.variable:token],token:nil,local:false).isEmpty)
        XCTAssertTrue(I.environment([:],token:"x",local:false).isEmpty)
    }
    func testDriverCanAcquireItsOwnWorkLockThenReleaseToConsumer() throws {
        let s=try session()
        let other=try X.directory(work)
        defer { close(other) }
        XCTAssertNotEqual(flock(other,LOCK_EX|LOCK_NB),0)
        let nonce=try XCTUnwrap(s.launchToken())
        XCTAssertNil(s.launchToken())
        XCTAssertEqual(flock(other,LOCK_EX|LOCK_NB),0)
        let path=work.appendingPathComponent(s.filename)
        try Data(line(nonce).utf8).write(to:path,options:.withoutOverwriting)
        XCTAssertThrowsError(try s.consume())
        XCTAssertTrue(fm.fileExists(atPath:path.path))
        XCTAssertEqual(flock(other,LOCK_UN),0)
        XCTAssertEqual(try s.consume().hash,digest)
        XCTAssertFalse(fm.fileExists(atPath:path.path))
        XCTAssertThrowsError(try s.consume())
        XCTAssertEqual(try fm.contentsOfDirectory(atPath:work.path),[])
    }
    func testExistingWorkIsNeverAdopted() throws {
        try fm.createDirectory(at:work,withIntermediateDirectories:false)
        try Data([2]).write(to:work.appendingPathComponent("sentinel"))
        XCTAssertThrowsError(try session())
        XCTAssertEqual(try fm.contentsOfDirectory(atPath:work.path),["sentinel"])
    }
    func testWrongReceiptDoesNotAuthorizeOrEraseAnyFiles() throws {
        let s=try session()
        let token=try XCTUnwrap(s.launchToken())
        let path=work.appendingPathComponent(s.filename)
        try Data(line(token,"v99").utf8).write(to:path)
        XCTAssertThrowsError(try s.consume())
        XCTAssertEqual(try Data(contentsOf:path),Data(line(token,"v99").utf8))
    }
    func testReceiptDoesNotFollowLinks() throws {
        let s=try session()
        let value=try XCTUnwrap(s.launchToken())
        let outside=folder.appendingPathComponent("foreign")
        try Data(line(value).utf8).write(to:outside)
        let path=work.appendingPathComponent(s.filename)
        try fm.createSymbolicLink(at:path,withDestinationURL:outside)
        XCTAssertThrowsError(try s.consume())
        XCTAssertTrue(fm.fileExists(atPath:outside.path))
    }
    func testWorkReplacementBetweenDriverAndReaderFails() throws {
        let s=try session()
        let value=try XCTUnwrap(s.launchToken())
        try fm.moveItem(at:work,to:folder.appendingPathComponent("old"))
        try fm.createDirectory(at:work,withIntermediateDirectories:false)
        let url=work.appendingPathComponent(s.filename)
        try Data(line(value).utf8).write(to:url)
        XCTAssertThrowsError(try s.consume())
        XCTAssertTrue(fm.fileExists(atPath:url.path))
    }
    func testSavedLaunchTokenNeverReused() throws {
        let s=try session()
        try Data(line(s.token).utf8).write(to:work.appendingPathComponent(s.filename))
        XCTAssertNil(s.launchToken())
        XCTAssertThrowsError(try s.consume())
    }
}
