import Darwin
import Foundation
import XCTest
@testable import NativeTactics

/// Real uncatchable exits in disposable helper processes. No app is launched.
final class InstalledExchangeCrashTests: XCTestCase {
    typealias L = InstalledLibraryLease
    typealias E = InstalledExchange
    typealias Log = InstalledExchangeLog
    typealias Pair = InstalledLibraryLeaseTests.Pair
    static let marker = "NT_TEST_EXCHANGE_CRASH"
    private struct Input:Codable { let job:E.Transaction; let operation:String; let edge:String }
    private func testPair(_ body: (Pair,URL)throws->Void) throws {
        let fm=FileManager.default
        let path=fm.temporaryDirectory.appendingPathComponent("exchange-\(UUID().uuidString).noindex",isDirectory:true)
        try fm.createDirectory(at:path,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? fm.removeItem(at:path) }
        let resolved=try XCTUnwrap(realpath(path.path,nil))
        defer { free(resolved) }
        let root=URL(fileURLWithPath:String(cString:resolved),isDirectory:true)
        try body(try Pair(root),root)
    }
    private func stop(_ info:Input, at root:URL) throws {
        let spec=try JSONEncoder().encode(info)
        try spec.write(to:root.appendingPathComponent("case.json"),options:.withoutOverwriting)
        let child=Process()
        child.executableURL=URL(fileURLWithPath:"/usr/bin/xcrun")
        child.arguments=["xctest","-XCTest","EngineKitTests.InstalledExchangeCrashTests/testIsolatedWriter",
                         Bundle(for:Self.self).bundleURL.path]
        child.currentDirectoryURL=root
        var env=ProcessInfo.processInfo.environment.filter {
            ["PATH","TMPDIR","LANG","HOME","DEVELOPER_DIR","DYLD_FRAMEWORK_PATH","DYLD_LIBRARY_PATH"].contains($0.key)
        }
        env[Self.marker]=info.job.id.uuidString
        child.environment=env
        child.standardInput=FileHandle.nullDevice
        let log=root.appendingPathComponent("helper.txt")
        try Data().write(to:log,options:.withoutOverwriting)
        let h=try FileHandle(forWritingTo:log)
        defer { try? h.close() }
        child.standardOutput=h;child.standardError=h
        try child.run()
        child.waitUntilExit()
        let marker=root.appendingPathComponent("edge")
        guard child.terminationReason == .uncaughtSignal,child.terminationStatus==SIGKILL,
              (try? Data(contentsOf:marker))==Data(info.edge.utf8) else {
            let why=String(decoding:try Data(contentsOf:log).suffix(650),as:UTF8.self)
            XCTFail("Helper did not reach \(info.operation) \(info.edge) (\(child.terminationStatus)) \(why)")
            throw E.invalid
        }
    }

    /// The child can operate only on this run's generated fixture. It stops itself.
    func testIsolatedWriter() throws {
        guard let id=ProcessInfo.processInfo.environment[Self.marker] else { return }
        let root=URL(fileURLWithPath:FileManager.default.currentDirectoryPath,isDirectory:true)
        guard root.lastPathComponent.hasPrefix("exchange-"),root.pathExtension=="noindex",
              UUID(uuidString:String(root.deletingPathExtension().lastPathComponent.dropFirst(9))) != nil else {
            throw E.invalid
        }
        let info=try JSONDecoder().decode(Input.self,from:Data(contentsOf:root.appendingPathComponent("case.json")))
        guard info.job.id.uuidString==id,info.job.title=="010123456789ABCD",info.job.previous==nil else { throw E.invalid }
        let live=root.appendingPathComponent("live/Fixture.app")
        let scratch=root.appendingPathComponent("stage/Fixture.app")
        let archive=root.appendingPathComponent("rollback")
        let journal=root.appendingPathComponent("stage/journal")
        func hit(_ name:String) throws {
            if name==info.edge {
                try Data(name.utf8).write(to:root.appendingPathComponent("edge"),options:.withoutOverwriting)
                Darwin.kill(getpid(),SIGKILL)
                _exit(92)
            }
        }
        let log=try Log(root:journal,job:info.job)
        if info.operation=="log" {
            try log.append(.init(job:info.job,phase:.reverting,proof:nil),expecting:log.current()) {
                try hit(String(describing:$0))
            }
        } else {
            guard ["forward","reverse"].contains(info.operation) else { throw E.invalid }
            _=try L.exchange(live,scratch,log:log,observe:{
                try E.Observed(visible:Pair.item(live),hidden:Pair.item(scratch),previous:nil,
                               archive:Pair.item(archive),exclusive:true,readersIdle:true,intact:true)
            },idle:{true},edge:{try hit(String(describing:$0))})
        }
        XCTFail("Requested checkpoint missing")
    }

    func testActualExitAtAllFiveJournalBoundaries() throws {
        for e in Log.Event.allCases {
            try testPair { pair,dir in
                try pair.move()
                let j=try pair.current()
                let back=E.Journal(job:pair.job,phase:.reverting,proof:nil)
                try stop(Input(job:pair.job,operation:"log",edge:String(describing:e)),at:dir)
                do {
                    let log=try Log(root:pair.journal,job:pair.job)
                    let published=[Log.Event.renamed,.committed].contains(e)
                    XCTAssertEqual(try log.current(),published ? back : j)
                    XCTAssertEqual(try log.interrupted(),published ? nil : back)
                    if !published { try log.append(back,expecting:j) }
                    XCTAssertNil(try log.interrupted())
                    XCTAssertEqual(try log.current(),back)
                }
                try pair.move()
                XCTAssertEqual(try pair.current().phase,.restored)
                XCTAssertEqual(try Pair.item(pair.visible),pair.job.old)
                XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath:pair.journal.path).sorted(),
                               (0..<4).map{"\($0).record"})
            }
        }
    }
    func testActualExitBeforeAndAfterBothSwaps() throws {
        for reverse in [false,true] {
            for e in L.Edge.allCases {
                try testPair { pair,dir in
                    if reverse { try pair.move(); try pair.prepareReversal() }
                    let op = reverse ? "reverse":"forward"
                    try stop(Input(job:pair.job,operation:op,edge:String(describing:e)),at:dir)
                    let occurred=[L.Edge.swapped,.synced,.recorded].contains(e)
                    XCTAssertEqual(try Pair.item(pair.visible),occurred != reverse ? pair.job.next:pair.job.old)
                    if e != .recorded { try pair.move() }
                    XCTAssertEqual(try pair.current().phase,reverse ? .restored:.exchanged)
                    XCTAssertThrowsError(try pair.move())
                    XCTAssertEqual(try Pair.item(pair.visible),reverse ? pair.job.old:pair.job.next)
                    XCTAssertEqual(try Pair.item(pair.hidden),reverse ? pair.job.next:pair.job.old)
                }
            }
        }
    }
    func testARecreatedDraftCannotBeResumedOrRemovedEvenWithTheOriginalBytes() throws {
        try testPair { pair,dir in
            try pair.move()
            try stop(Input(job:pair.job,operation:"log",edge:"written"),at:dir)
            let draft=pair.journal.appendingPathComponent(".writing-"+pair.job.id.uuidString)
            let held=dir.appendingPathComponent("saved")
            let fm=FileManager.default
            try fm.moveItem(at:draft,to:held)
            try fm.copyItem(at:held,to:draft)
            XCTAssertThrowsError(try pair.current())
            XCTAssertThrowsError(try pair.prepareReversal())
            XCTAssertEqual(try Data(contentsOf:held),try Data(contentsOf:draft))
            XCTAssertEqual(try Pair.item(pair.visible),pair.job.next)
        }
    }
}
