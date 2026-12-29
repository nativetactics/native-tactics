import XCTest
@testable import NativeTactics

final class InstalledBuildTests: XCTestCase {
    let title = "0123456789ABCDEF"
    let digest = String(repeating:"bc",count:32)
    func choice(_ action:InstalledBuild.Selection.Action = .installed, version:String="v12",
                programs:[String]?=nil, addons:Int=0, packages:[String]=[], signer:String?=nil, matched:Bool=true) -> Bool {
        InstalledBuild.Selection(action:action,title:title,version:version,programs:programs ?? [title],
            addons:addons,packageInputs:packages,signingIdentity:signer,dataSealMatches:matched).allowed
    }

    func testPhysicalImageBoundsApplyAtParsing() {
        for size:Int64 in [-1,0,1,31,32,1 << 39,(1 << 39)+1,.max] {
            let record=InstalledBuild.Evidence(title:title,version:"v4294967295",extractionSHA256:digest,
                                               imageSHA256:digest,imageBytes:size)
            XCTAssertEqual(InstalledBuild.Evidence.parse(record.encoded) != nil,(32...(Int64(1)<<39)).contains(size))
        }
    }

    func testImportIsNeverReinterpreted() {
        XCTAssertFalse(choice(.packages))
        XCTAssertFalse(choice(.packages,packages:["same version"]))
        XCTAssertFalse(choice(packages:["same version"]))
        XCTAssertFalse(choice(packages:[""]))
        XCTAssertFalse(choice(.packages,packages:[]))
        XCTAssertTrue(choice(.installed))
        XCTAssertTrue(choice(.installed,signer:"-"))
    }

    func testOnlyVerifiedSingleRoute() {
        XCTAssertFalse(choice(programs:[]))
        XCTAssertFalse(choice(programs:[title,title]))
        XCTAssertFalse(choice(programs:[title,"1123456789ABCDEF"]))
        XCTAssertFalse(choice(programs:[title.lowercased()]))
        XCTAssertFalse(choice(matched:false))
        XCTAssertFalse(choice(addons:1))
        XCTAssertFalse(choice(addons:-1))
        XCTAssertFalse(choice(signer:"custom identity"))
        XCTAssertFalse(choice(signer:""))
        // A runtime-only or SDK-only change doesn't change the selected release.
        // No cache shortcut on generated modules or shaders follows from this.
        XCTAssertTrue(choice())
    }

    func testCanonicalNumbers() {
        for v in ["v0","v1","v4294967295"] { XCTAssertTrue(choice(version:v),v) }
        for v in ["","V0","v+1","v-1","v01","v","v4294967296","v1.0","v2 ","v5\n","v０","v3\0"] {
            XCTAssertFalse(choice(version:v),v)
        }
    }

    func testExactEvidenceEncoding() throws {
        let rec=InstalledBuild.Evidence(title:title,version:"v7",extractionSHA256:digest,
                                       imageSHA256:digest,imageBytes:16234567890)
        let wire="NT-LOCAL-1\t\(title)\tv7\t\(digest)\t\(digest)\t16234567890\n"
        XCTAssertEqual(rec.encoded,Data(wire.utf8))
        XCTAssertEqual(InstalledBuild.Evidence.parse(rec.encoded),rec)
        for candidate in [wire+wire,String(wire.dropLast()),wire+"\n",wire+" ",wire+"\0",wire+"\t",String(repeating:"8",count:300)] {
            XCTAssertNil(InstalledBuild.Evidence.parse(Data(candidate.utf8)))
        }
        let fields = [("NT-LOCAL-1","NT-LOCAL-2"),(title,"0000000000000000"),
                      (title,title.lowercased()),(title,"Ａ"+String(title.dropFirst())),
                      ("v7","v07"),("v7","v+7"),("v7","v7\t"),(digest,digest.uppercased()),
                      (digest,String(digest.dropLast())),(digest,String(repeating:"z",count:64)),
                      ("16234567890","+16234567890"),("16234567890","016234567890"),
                      ("16234567890","0"),("16234567890","-1"),("16234567890","9223372036854775808")]
        for (old,new) in fields {
            XCTAssertNil(InstalledBuild.Evidence.parse(Data(wire.replacingOccurrences(of:old,with:new).utf8)))
        }
        var nonUTF8=rec.encoded; nonUTF8.insert(255,at:0)
        XCTAssertNil(InstalledBuild.Evidence.parse(nonUTF8))
    }
}
