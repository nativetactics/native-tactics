import XCTest
import CryptoKit
import Darwin
import Foundation
@testable import NativeTactics

final class InstalledLibraryLeaseTests: XCTestCase {
    typealias L = InstalledLibraryLease
    typealias E = InstalledExchange
    typealias X = InstalledExtraction
    typealias Log = InstalledExchangeLog
    enum Interrupt: Error { case power }

    struct Pair {
        let visible, hidden, rollback, journal: URL
        let job: E.Transaction
        init(_ dir: URL) throws {
            func folder(_ at: URL) throws -> URL {
                try FileManager.default.createDirectory(at: at, withIntermediateDirectories: false,
                                                         attributes: [.posixPermissions: 0o700])
                return at
            }
            func make(_ at: URL, _ byte: UInt8) throws -> URL {
                let root = try folder(at)
                try Data([byte]).write(to: root.appendingPathComponent("payload"))
                return root
            }
            let name = "Fixture.app"
            visible = try make(folder(dir.appendingPathComponent("live")).appendingPathComponent(name), 1)
            hidden = try make(folder(dir.appendingPathComponent("stage")).appendingPathComponent(name), 2)
            rollback = try make(dir.appendingPathComponent("rollback"), 3)
            journal = try folder(hidden.deletingLastPathComponent().appendingPathComponent("journal"))
            job = try E.Transaction(id:UUID(), title:"010123456789ABCD", old:Self.item(visible),
                                    next:Self.item(hidden), previous:nil, archive:Self.item(rollback),
                                    accepted:String(repeating:"a",count:64))
            let log = try Log(root:journal, job:job)
            try log.append(.init(job:job,phase:.prepared,proof:nil), expecting:nil)
        }
        static func item(_ dir:URL) throws -> E.Item {
            let fd = try X.directory(dir)
            defer { close(fd) }
            let file = dir.appendingPathComponent("payload")
            return try E.Item(object:E.Identity.directory(fd),
                              content:X.hex(SHA256.hash(data:Data(contentsOf:file))))
        }
        func seen() throws -> E.Observed {
            try .init(visible:Self.item(visible), hidden:Self.item(hidden), previous:nil,
                      archive:Self.item(rollback), exclusive:true, readersIdle:true, intact:true)
        }
        func current() throws -> E.Journal { try Log(root:journal,job:job).current() }
        func prepareReversal() throws {
            let log = try Log(root:journal,job:job)
            let before = try log.current()
            try log.append(.init(job:job,phase:.reverting,proof:nil),expecting:before)
        }
        @discardableResult
        func move(idle: () throws -> Bool = { true }, edge:(L.Edge)throws -> Void = {_ in}) throws -> E.Journal {
            let log = try Log(root:journal,job:job)
            return try L.exchange(visible,hidden,log:log,observe:seen,idle:idle,edge:edge)
        }
    }

    private func testPair(_ body: (Pair) throws -> Void) throws {
        let fm = FileManager.default
        let raw = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:raw,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? fm.removeItem(at:raw) }
        let path = try XCTUnwrap(realpath(raw.path,nil))
        defer { free(path) }
        try body(try Pair(URL(fileURLWithPath:String(cString:path),isDirectory:true)))
    }

    func testSharedReadersBlockOnlyTheirOwnWriter() throws {
        try testPair { pair in
            var one:L? = try L(reading:pair.visible,expected:pair.job.old.object)
            var two:L? = try L(reading:pair.visible)
            XCTAssertThrowsError(try pair.move())
            try one?.check()
            one = nil
            XCTAssertThrowsError(try pair.move())
            try two?.check()
            try self.testPair { other in XCTAssertEqual(try other.move().phase,.exchanged) }
            two = nil
            var three:L? = try L(reading:pair.hidden)
            XCTAssertThrowsError(try pair.move())
            try three?.check()
            three = nil
            var visited = [L.Edge]()
            try pair.move(edge: { edge in
                visited.append(edge)
                XCTAssertThrowsError(try L(reading:pair.visible))
                XCTAssertThrowsError(try L(reading:pair.hidden))
            })
            XCTAssertEqual(visited,L.Edge.allCases)
            XCTAssertThrowsError(try L(reading:pair.visible,expected:pair.job.old.object))
            // The new directory is present but has not passed launch and rollback checks.
            XCTAssertThrowsError(try L(reading:pair.visible))
            XCTAssertEqual(try Pair.item(pair.visible).object,pair.job.next.object)
            XCTAssertThrowsError(try pair.move())
        }
    }

    func testRealReaderInAnotherProcessMustFinishBeforeExchange() throws {
        try testPair { pair in
            let child = Process()
            let gate = Pipe(), signal = Pipe()
            child.executableURL = URL(fileURLWithPath:"/usr/bin/python3")
            child.arguments = ["-IB","-c","""
                import os, sys, fcntl, select
                fd = os.open(sys.argv[1], os.O_DIRECTORY|os.O_RDONLY|os.O_NOFOLLOW)
                fcntl.flock(fd, fcntl.LOCK_SH|fcntl.LOCK_NB)
                def read():
                    with open(sys.argv[1] + '/payload','rb') as src: return src.read()
                before = read()
                os.write(1,b'1')
                if not select.select([0],[],[],8)[0] or os.read(0,1)!=b'x': sys.exit(8)
                if read()!=before or before!=bytes([1]): sys.exit(9)
                os.close(fd)
                """, pair.visible.path]
            child.standardInput=gate
            child.standardOutput=signal
            try child.run()
            defer {
                if child.isRunning {
                    try? gate.fileHandleForWriting.close()
                    child.waitUntilExit()
                }
            }
            var ready=pollfd(fd:signal.fileHandleForReading.fileDescriptor,events:Int16(POLLIN),revents:0)
            guard Darwin.poll(&ready,1,7000)==1 else { return XCTFail("reader never joined") }
            XCTAssertEqual(try signal.fileHandleForReading.read(upToCount:1),Data([49]))
            do {
                let reader=try L(reading:pair.visible)
                XCTAssertThrowsError(try pair.move())
                try reader.check()
            }
            XCTAssertThrowsError(try pair.move())
            try gate.fileHandleForWriting.write(contentsOf:Data([120]))
            child.waitUntilExit()
            XCTAssertEqual(child.terminationStatus,0)
            XCTAssertEqual(try pair.move().phase,.exchanged)
        }
    }

    func testRecoveryAtAllExchangeAndReturnEdges() throws {
        for reverse in [false,true] {
            for cut in L.Edge.allCases {
                try testPair { pair in
                    if reverse { try pair.move(); try pair.prepareReversal() }
                    var hits=0
                    XCTAssertThrowsError(try pair.move(edge:{ event in
                        if event == cut { hits+=1; throw Interrupt.power }
                    }))
                    XCTAssertEqual(hits,1)
                    let final:E.Phase = reverse ? .restored : .exchanged
                    var swaps=0
                    if try pair.current().phase != final {
                        try pair.move(edge:{ if $0 == .swapped { swaps+=1 } })
                    }
                    XCTAssertEqual(swaps,[L.Edge.acquired,.inspected].contains(cut) ? 1 : 0)
                    XCTAssertEqual(try pair.current().phase,final)
                    XCTAssertEqual(try Pair.item(pair.visible),reverse ? pair.job.old : pair.job.next)
                    XCTAssertEqual(try Pair.item(pair.hidden),reverse ? pair.job.next : pair.job.old)
                    XCTAssertThrowsError(try pair.move())
                }
            }
        }
    }

    func testBusyApplicationAtEachGuardStopsOrPreservesJournal() throws {
        for n in 1...4 {
            try testPair { pair in
                var count=0
                XCTAssertThrowsError(try pair.move(idle:{ count+=1; return count != n }))
                XCTAssertEqual(count,n)
                XCTAssertEqual(try pair.current().phase,.prepared)
                XCTAssertEqual(try Pair.item(pair.visible),n==4 ? pair.job.next : pair.job.old)
                if n>=3 { XCTAssertThrowsError(try L(reading:pair.visible)) }
                XCTAssertEqual(try pair.move().phase,.exchanged)
                XCTAssertEqual(try Pair.item(pair.visible),pair.job.next)
            }
        }
    }

    func testReaderDetectsExternalReplacementAndSymlinks() throws {
        try testPair { pair in
            let held = try L(reading:pair.visible)
            let sibling=pair.visible.deletingLastPathComponent().appendingPathComponent("local-link")
            try FileManager.default.createSymbolicLink(at:sibling,withDestinationURL:pair.visible)
            XCTAssertThrowsError(try L(reading:sibling))
            XCTAssertEqual(renamex_np(pair.visible.path,pair.hidden.path,UInt32(RENAME_SWAP)),0)
            XCTAssertThrowsError(try held.check())
            XCTAssertThrowsError(try pair.move())
            XCTAssertEqual(try pair.current().phase,.prepared)
        }
    }

    func testWrongTreeAndMissingArchiveHaltBeforeSwap() throws {
        for n in 0...2 {
            try testPair { pair in
                let payload = pair.rollback.appendingPathComponent("payload")
                if n==0 { try Data([99]).write(to:payload) }
                if n==1 { try FileManager.default.removeItem(at:payload) }
                if n==2 { XCTAssertEqual(chmod(pair.hidden.deletingLastPathComponent().path,0o755),0) }
                XCTAssertThrowsError(try pair.move())
                XCTAssertEqual(try Pair.item(pair.visible),pair.job.old)
                if n==2 {
                    // This is now also the journal's private parent. Its evidence
                    // must not be trusted while the directory is shared.
                    XCTAssertThrowsError(try pair.current())
                    XCTAssertEqual(chmod(pair.hidden.deletingLastPathComponent().path,0o700),0)
                }
                XCTAssertEqual(try pair.current().phase,.prepared)
            }
        }
    }

    func testMutationInsideUnmovedFolderBetweenInspectionAndExchange() throws {
        for at in 0..<3 {
            try testPair { pair in
                let target=[pair.visible,pair.hidden,pair.rollback][at]
                XCTAssertThrowsError(try pair.move(edge:{ point in
                    if point == .inspected {
                        try Data([4]).write(to:target.appendingPathComponent("payload"))
                    }
                }))
                XCTAssertEqual(try Pair.item(pair.visible).object,pair.job.old.object)
                XCTAssertEqual(try Pair.item(pair.hidden).object,pair.job.next.object)
                XCTAssertEqual(try pair.current().phase,.prepared)
            }
        }
    }

    func testTruncatingAValidRestorationCannotRepublishTheCancelledBuild() throws {
        for count in 0...3 {
            try testPair { pair in
                try pair.move()
                try pair.prepareReversal()
                try pair.move()
                XCTAssertEqual(try pair.current().phase,.restored)
                for n in count..<4 {
                    try FileManager.default.removeItem(at:pair.journal.appendingPathComponent("\(n).record"))
                }
                XCTAssertThrowsError(try pair.current())
                XCTAssertThrowsError(try pair.move())
                XCTAssertThrowsError(try Log(root:pair.journal,job:pair.job).append(
                    .init(job:pair.job,phase:.prepared,proof:nil),expecting:nil))
                XCTAssertEqual(try Pair.item(pair.visible),pair.job.old)
                XCTAssertEqual(try Pair.item(pair.hidden),pair.job.next)
            }
        }
    }

    func testCorruptEarlierRecordDuringWriteStopsBeforePublication() throws {
        try testPair { pair in
            try pair.move()
            let log = try Log(root:pair.journal,job:pair.job)
            let before = try log.current()
            let intent = E.Journal(job:pair.job,phase:.reverting,proof:nil)
            XCTAssertThrowsError(try log.append(intent,expecting:before) { event in
                if event == .synced {
                    let url=pair.journal.appendingPathComponent("0.record")
                    let file=try FileHandle(forWritingTo:url)
                    defer { try? file.close() }
                    try file.write(contentsOf:Data([65]))
                }
            })
            XCTAssertFalse(FileManager.default.fileExists(atPath:pair.journal.appendingPathComponent("2.record").path))
            XCTAssertThrowsError(try log.current())
        }
    }
    func testInterveningNameChangeIsNotAnInstructionToSwapSomethingElse() throws {
        try testPair { pair in
            let alt = pair.hidden.appendingPathExtension("other")
            XCTAssertThrowsError(try pair.move(edge:{ point in
                if point == .inspected {
                    try FileManager.default.moveItem(at:pair.hidden,to:alt)
                    try FileManager.default.createDirectory(at:pair.hidden,withIntermediateDirectories:false)
                }
            }))
            XCTAssertEqual(try pair.current().phase,.prepared)
            XCTAssertEqual(try Pair.item(pair.visible),pair.job.old)
            XCTAssertEqual(try Pair.item(alt),pair.job.next)
        }
    }
}
