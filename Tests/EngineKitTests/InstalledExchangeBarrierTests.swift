import CryptoKit
import Darwin
import Foundation
import XCTest
@testable import NativeTactics

final class InstalledExchangeBarrierTests: XCTestCase {
    typealias L = InstalledLibraryLease
    typealias E = InstalledExchange
    typealias Pair = InstalledLibraryLeaseTests.Pair
    typealias Log = InstalledExchangeLog
    typealias Gate = InstalledExchangeBarrier

    private func testPair(_ body: (Pair, URL) throws -> Void) throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? fm.removeItem(at:dir) }
        let path = try XCTUnwrap(realpath(dir.path,nil))
        defer { free(path) }
        let pair = try Pair(URL(fileURLWithPath:String(cString:path),isDirectory:true))
        let marker = try pair.visible.deletingLastPathComponent().appendingPathComponent(Gate.leaf(for:pair.visible))
        try body(pair,marker)
    }
    private func finish(_ pair:Pair, approval:Bool) throws {
        let log = try Log(root:pair.journal,job:pair.job)
        try L.finish(pair.visible,log:log,observe:pair.seen,accepted:{ approval && $0==pair.job.old })
    }
    private func revert(_ pair:Pair) throws {
        try pair.move()
        try pair.prepareReversal()
        try pair.move()
    }
    func testRestoredReadersWaitForIndependentCheck() throws {
        try testPair { pair,marker in
            try pair.move()
            XCTAssertThrowsError(try L(reading:pair.visible))
            XCTAssertThrowsError(try self.finish(pair,approval:true))
            try pair.prepareReversal()
            XCTAssertThrowsError(try L(reading:pair.visible))
            try pair.move()
            XCTAssertEqual(try Pair.item(pair.visible),pair.job.old)
            XCTAssertThrowsError(try L(reading:pair.visible))
            XCTAssertThrowsError(try self.finish(pair,approval:false))
            XCTAssertTrue(FileManager.default.fileExists(atPath:marker.path))
            try self.finish(pair,approval:true)
            try self.finish(pair,approval:true)
            XCTAssertFalse(FileManager.default.fileExists(atPath:marker.path))
            XCTAssertEqual(try L(reading:pair.visible).identity,pair.job.old.object)
        }
    }
    func testCompleteRequiresProofAndFreshMeasurement() throws {
        try testPair { pair,marker in
            try pair.move()
            let log = try Log(root:pair.journal,job:pair.job)
            let restored = pair.rollback.deletingLastPathComponent().appendingPathComponent("restore-test")
            try FileManager.default.copyItem(at:pair.hidden,to:restored)
            let proof = try E.Proof(id:pair.job.id,installed:pair.job.next,
                                  restored:Pair.item(restored),archive:Pair.item(pair.rollback),
                                  accepted:pair.job.accepted,launched:true,signaturesChecked:true)
            for phase in [E.Phase.confirmed, .retiring] {
                try log.append(.init(job:pair.job,phase:phase,proof:proof),expecting:log.current())
                XCTAssertThrowsError(try L.finish(pair.visible,log:log,observe:pair.seen,accepted:{_ in true}))
                XCTAssertThrowsError(try L(reading:pair.visible))
            }
            // Model retirement without deleting a single file.
            try FileManager.default.moveItem(at:pair.hidden,to:restored.deletingLastPathComponent().appendingPathComponent("retired"))
            try log.append(.init(job:pair.job,phase:.complete,proof:proof),expecting:log.current())
            let seen = try E.Observed(visible:Pair.item(pair.visible),hidden:nil,previous:nil,archive:Pair.item(pair.rollback),
                                      exclusive:true,readersIdle:true,intact:true)
            XCTAssertThrowsError(try L.finish(pair.visible,log:log,observe:{seen},accepted:{ _ in false }))
            XCTAssertThrowsError(try L(reading:pair.visible))
            try L.finish(pair.visible,log:log,observe:{seen},accepted:{ $0==pair.job.next })
            XCTAssertEqual(try L(reading:pair.visible).identity,pair.job.next.object)
            XCTAssertFalse(FileManager.default.fileExists(atPath:marker.path))
        }
    }
    func testInvalidExistingMarkerAndDanglingLinkArePreserved() throws {
        for alias in [false,true] {
            try testPair { pair,marker in
                let token = Data(repeating:1,count:32)
                if alias {
                    XCTAssertEqual(symlink("no-target",marker.path),0)
                } else { try token.write(to:marker) }
                XCTAssertThrowsError(try L(reading:pair.visible))
                XCTAssertThrowsError(try pair.move())
                XCTAssertEqual(try Pair.item(pair.visible),pair.job.old)
                if alias { XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath:marker.path),"no-target") }
                else { XCTAssertEqual(try Data(contentsOf:marker),token) }
            }
        }
    }
    func testCopiedWitnessAndAdditionalLinksStopRelease() throws {
        for copy in [false,true] {
            try testPair { pair,marker in
                try self.revert(pair)
                let payload = try Data(contentsOf:marker)
                if copy {
                    try payload.write(to:marker,options:.atomic)
                    XCTAssertEqual(chmod(marker.path,0o600),0)
                } else {
                    XCTAssertEqual(link(marker.path,marker.deletingLastPathComponent().appendingPathComponent("third-link").path),0)
                }
                XCTAssertThrowsError(try self.finish(pair,approval:true))
                XCTAssertThrowsError(try L(reading:pair.visible))
                XCTAssertEqual(try Data(contentsOf:marker),payload)
            }
        }
    }
    func testInterruptedGateBeforeSwapCanResumeOnlyItsOwnJob() throws {
        try testPair { pair,marker in
            var checks=0
            XCTAssertThrowsError(try pair.move(idle:{ checks+=1;return checks != 3 }))
            XCTAssertEqual(try pair.current().phase,.prepared)
            XCTAssertEqual(try Pair.item(pair.visible),pair.job.old)
            XCTAssertThrowsError(try L(reading:pair.visible))
            let bytes=try Data(contentsOf:marker)
            try pair.move()
            XCTAssertEqual(try Data(contentsOf:marker),bytes)
            XCTAssertEqual(try pair.current().phase,.exchanged)
            XCTAssertThrowsError(try L(reading:pair.visible))
        }
    }
    func testMarkerReplacementDuringSmokeStopsRelease() throws {
        try testPair { pair,marker in
            try self.revert(pair)
            let log=try Log(root:pair.journal,job:pair.job)
            let value=Data(repeating:9,count:32)
            XCTAssertThrowsError(try L.finish(pair.visible,log:log,observe:pair.seen,accepted:{ _ in
                try value.write(to:marker,options:.atomic)
                return true
            }))
            XCTAssertEqual(try Data(contentsOf:marker),value)
            XCTAssertThrowsError(try L(reading:pair.visible))
        }
    }
    func testCaseAndDecompositionShareTheBarrierName() throws {
        let root=URL(fileURLWithPath:"/example")
        let name=try Gate.leaf(for:root.appendingPathComponent("Café.app"))
        XCTAssertEqual(name,try Gate.leaf(for:root.appendingPathComponent("CAFE\u{301}.APP")))
        XCTAssertNotEqual(name,try Gate.leaf(for:root.appendingPathComponent("Cafe.app")))
        for other in [".x.app","x.txt",".app"] {
            XCTAssertThrowsError(try Gate.leaf(for:root.appendingPathComponent(other)))
        }
    }
}
