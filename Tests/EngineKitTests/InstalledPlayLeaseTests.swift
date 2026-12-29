import XCTest
import Darwin
import Foundation
@testable import NativeTactics

final class InstalledPlayLeaseTests: XCTestCase {
    typealias L=InstalledPlayLease
    typealias Pair=InstalledLibraryLeaseTests.Pair
    typealias Log=InstalledExchangeLog
    typealias E=InstalledExchange
    let fm=FileManager.default
    class Instance {
        let pid:Int
        var ended=false
        init(_ value:Int) { pid=value }
    }
    private func fixture(_ test:(Pair,URL)throws->Void)throws {
        let dir=fm.temporaryDirectory.appendingPathComponent("play-"+UUID().uuidString)
        try fm.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? fm.removeItem(at:dir) }
        let name=try XCTUnwrap(realpath(dir.path,nil))
        defer { free(name) }
        let root=URL(fileURLWithPath:String(cString:name),isDirectory:true)
        try test(Pair(root),root)
    }
    func testHoldWhileWaitingAndThroughExitOfActualInstance() throws {
        try fixture { p,_ in
            let set=InstalledLaunchSet<Instance>()
            let id=set.begin(try L(reading:p.visible.path))
            XCTAssertThrowsError(try p.move())
            set.reap { _ in true }
            XCTAssertEqual(set.count,1) // No completion yet.
            XCTAssertThrowsError(try p.move())
            let a=Instance(88), b=Instance(88)
            set.resolve(id,instance:a)
            set.resolve(id,instance:nil) // Duplicate callback cannot unlock it.
            set.resolve(set.begin(try L(reading:p.visible.path)),instance:b)
            XCTAssertEqual(set.count,2)
            a.ended=true
            set.reap { $0.ended }
            XCTAssertEqual(set.count,1)
            XCTAssertThrowsError(try p.move())
            b.ended=true
            set.reap { $0.ended }
            XCTAssertEqual(set.count,0)
            XCTAssertEqual(try p.move().phase,.exchanged)
        }
    }
    func testReturnOfSameApplicationCannotReassignAnotherPin() throws {
        try fixture { p,root in
            let other=root.appendingPathComponent("Twin.app",isDirectory:true)
            try fm.createDirectory(at:other,withIntermediateDirectories:false)
            let app=Instance(88)
            let set=InstalledLaunchSet<Instance>()
            let a=set.begin(try L(reading:p.visible.path))
            XCTAssertTrue(set.resolve(a,instance:app))
            let b=set.begin(try L(reading:other.path))
            XCTAssertFalse(set.resolve(b,instance:app))
            XCTAssertEqual(set.pendingCount,0)
            XCTAssertEqual(set.count,1)
            XCTAssertThrowsError(try p.move())
            set.reap { $0===app }
            XCTAssertEqual(try p.move().phase,.exchanged)
        }
    }

    func testConfirmedEarlyExitWaitsForFinalReply() throws {
        try fixture { p,_ in
            var finished=[InstalledLaunchSet<Instance>.Interval]()
            let set=InstalledLaunchSet<Instance>()
            let id=set.begin(try L(reading:p.visible.path)) { finished.append($0) }
            let a=Instance(42)
            XCTAssertTrue(set.attach(a,path:p.visible.path))
            set.reap { $0===a }
            XCTAssertTrue(finished.isEmpty)
            XCTAssertThrowsError(try p.move())
            XCTAssertFalse(set.resolve(id,instance:nil))
            XCTAssertEqual(finished.count,1)
            XCTAssertNotNil(finished.first?.end)
            XCTAssertFalse(set.resolve(id,instance:a))
            XCTAssertEqual(finished.count,1)
            XCTAssertEqual(try p.move().phase,.exchanged)
        }
    }

    func testIdenticalWrappersHaveOneExitAndTwoInstancesHaveOnePost() throws {
        try fixture { p,_ in
            var count=0
            // The test supplies immutable application identities, not OS PIDs.
            let set=InstalledLaunchSet<Instance>(same:{ $0.pid==$1.pid })
            let id=set.begin(try L(reading:p.visible.path)) { _ in count+=1 }
            let a=Instance(1), copy=Instance(1), b=Instance(2)
            XCTAssertTrue(set.attach(a,path:p.visible.path))
            XCTAssertTrue(set.resolve(id,instance:copy))
            XCTAssertEqual(set.count,1)
            XCTAssertTrue(set.attach(b,path:p.visible.path))
            set.reap { $0===a }
            XCTAssertEqual(count,0)
            XCTAssertThrowsError(try p.move())
            set.reap { $0===b }
            XCTAssertEqual(count,1)
            XCTAssertEqual(set.count,0)
            XCTAssertEqual(try p.move().phase,.exchanged)
        }
    }

    func testAlreadyActiveAndFailedOpen() throws {
        try fixture { p,_ in
            let set=InstalledLaunchSet<Instance>()
            let running=Instance(42)
            for _ in 0..<4 { set.resolve(set.begin(try L(reading:p.visible.path)),instance:running) }
            XCTAssertEqual(set.count,1)
            let second=set.begin(try L(reading:p.visible.path))
            XCTAssertEqual(set.count,2)
            set.resolve(second,instance:nil)
            XCTAssertThrowsError(try p.move())
            set.reap { $0===running }
            XCTAssertEqual(try p.move().phase,.exchanged)
        }
    }
    func testStagingCannotBeOpenedAsALibraryGame() throws {
        try fixture { p,root in
            let alias=root.appendingPathComponent("Other.app")
            try fm.createSymbolicLink(at:alias,withDestinationURL:p.hidden)
            XCTAssertThrowsError(try L(reading:p.hidden.path))
            XCTAssertThrowsError(try L(reading:alias.path))
            try p.move()
            XCTAssertThrowsError(try L(reading:p.visible.path))
            XCTAssertThrowsError(try L(reading:p.hidden.path))
            try p.prepareReversal()
            try p.move()
            XCTAssertThrowsError(try L(reading:p.visible.path))
            XCTAssertThrowsError(try L(reading:p.hidden.path))
            do {
                let log=try Log(root:p.journal,job:p.job)
                try InstalledLibraryLease.finish(p.visible,log:log,observe:p.seen,accepted:{ $0==p.job.old })
            }
            XCTAssertNoThrow(try L(reading:p.visible.path))
            XCTAssertThrowsError(try L(reading:alias.path))
        }
    }
    func testOtherParentIsNotCoveredByTheJournal() throws {
        try fixture { p,root in
            let second=root.appendingPathComponent("other")
            try fm.createDirectory(at:second,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
            let target=second.appendingPathComponent(p.hidden.lastPathComponent)
            try fm.moveItem(at:p.hidden,to:target)
            let log=try Log(root:p.journal,job:p.job)
            let view=E.Observed(visible:p.job.old,hidden:p.job.next,previous:nil,archive:p.job.archive,
                                    exclusive:true,readersIdle:true,intact:true)
            XCTAssertThrowsError(try InstalledLibraryLease.exchange(p.visible,target,log:log,
                                                                    observe:{view},idle:{true}))
            XCTAssertEqual(try Pair.item(p.visible),p.job.old)
        }
    }
    func testAliasAndExternalMoveInTheCloudGap() throws {
        try fixture { p,root in
            let alias=root.appendingPathComponent("Alias.app")
            try fm.createSymbolicLink(at:alias,withDestinationURL:p.visible)
            let pin=try L(reading:alias.path)
            XCTAssertTrue(pin.matches(p.visible.path))
            try fm.removeItem(at:alias)
            try fm.createSymbolicLink(at:alias,withDestinationURL:p.hidden)
            XCTAssertFalse(pin.matches(alias.path))
            XCTAssertTrue(pin.matches(p.visible.path))
            // A non-participating writer ignores advisory locks.
            try fm.moveItem(at:p.visible,to:root.appendingPathComponent("old.app"))
            try fm.createDirectory(at:p.visible,withIntermediateDirectories:false)
            XCTAssertFalse(pin.matches(p.visible.path))
        }
    }
    func testSharedReadOnlyLibraryDoesNotNeedWriterPermissions() throws {
        try fixture { p,_ in
            try fm.setAttributes([.posixPermissions:0o775],ofItemAtPath:p.visible.path)
            let pin=try L(reading:p.visible.path)
            XCTAssertTrue(pin.matches(p.visible.path))
            XCTAssertThrowsError(try InstalledLibraryLease(reading:p.visible))
            XCTAssertThrowsError(try p.move())
            XCTAssertThrowsError(try L(reading:p.visible.path+"\0.spurious"))
        }
    }
}
