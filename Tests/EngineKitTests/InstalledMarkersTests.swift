import XCTest
import Darwin
import Foundation
@testable import NativeTactics

final class InstalledMarkersTests:XCTestCase {
    typealias M=InstalledMarkers
    let fm=FileManager.default
    let data=Data("local-source\n".utf8)
    let extra=Data("local-stages\n".utf8)
    var base:URL!,root:URL!
    enum Interrupted:Error { case fault }

    override func setUpWithError() throws {
        let p=try XCTUnwrap(realpath(fm.temporaryDirectory.path,nil))
        defer { free(p) }
        base=URL(fileURLWithPath:String(cString:p)).appendingPathComponent(UUID().uuidString)
        root=base.appendingPathComponent("private")
        try fm.createDirectory(at:root,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
    }
    override func tearDownWithError() throws {
        if let base { try fm.removeItem(at:base) }
    }
    func names() throws -> [String] {
        try fm.contentsOfDirectory(atPath:root.path).sorted()
    }
    func testInstalledPairIsExactAndNotReplaced() throws {
        XCTAssertTrue(try M.install(in:root,record:data,optional:extra))
        XCTAssertThrowsError(try M.install(in:root,record:extra,optional:nil))
        XCTAssertEqual(try names(),[M.primary,M.stages].sorted())
        XCTAssertEqual(try Data(contentsOf:root.appendingPathComponent(M.primary)),data)
        XCTAssertEqual(try Data(contentsOf:root.appendingPathComponent(M.stages)),extra)
    }
    func testMainFaultLeavesNoRecordsOrScratch() throws {
        for step in M.Step.allCases {
            XCTAssertFalse(try M.install(in:root,record:data,optional:extra) { file,point in
                if point==step && file==M.primary { throw Interrupted.fault }
            })
            XCTAssertEqual(try names(),[])
        }
    }
    func testOptionalFaultKeepsPrimaryOnly() throws {
        for step in M.Step.allCases {
            XCTAssertTrue(try M.install(in:root,record:data,optional:extra) { file,point in
                if point==step && file==M.stages { throw Interrupted.fault }
            })
            XCTAssertEqual(try names(),[M.primary])
            let url=root.appendingPathComponent(M.primary)
            XCTAssertEqual(try Data(contentsOf:url),data)
            try fm.removeItem(at:url)
        }
    }
    func testCannotRemoveOtherWriterOrSignOrphan() throws {
        let path=root.appendingPathComponent(M.primary)
        XCTAssertThrowsError(try M.install(in:root,record:data,optional:extra) { file,point in
            if point == .renamed && file==M.stages {
                try self.extra.write(to:path,options:.withoutOverwriting)
            }
        })
        XCTAssertEqual(try names(),[M.primary])
        XCTAssertEqual(try Data(contentsOf:path),extra)
    }
    func testReplacedStageIsNotUnlinked() throws {
        let url=root.appendingPathComponent(M.stages)
        XCTAssertThrowsError(try M.install(in:root,record:data,optional:extra) { file,point in
            if point == .renamed && file==M.stages {
                try self.data.write(to:url,options:.atomic)
            }
        })
        XCTAssertEqual(try Data(contentsOf:url),data)
        XCTAssertEqual(try names(),[M.stages])
    }
    func testChangedParentAbortsWithoutModifyingOtherDirectory() throws {
        let old=base.appendingPathComponent("old")
        XCTAssertThrowsError(try M.install(in:root,record:data,optional:nil) { _,point in
            if point == .synced {
                try self.fm.moveItem(at:self.root,to:old)
                try self.fm.createDirectory(at:self.root,withIntermediateDirectories:false)
                try self.extra.write(to:self.root.appendingPathComponent("foreign"))
            }
        })
        XCTAssertEqual(try names(),["foreign"])
        XCTAssertTrue(try fm.contentsOfDirectory(atPath:old.path).isEmpty)
    }
    func testUnsupportedPayloadSizes() throws {
        XCTAssertFalse(try M.install(in:root,record:Data(),optional:extra))
        XCTAssertTrue(try M.install(in:root,record:data,optional:Data(repeating:1,count:385)))
        XCTAssertEqual(try names(),[M.primary])
    }
}
