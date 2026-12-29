import Darwin
import Foundation
import XCTest
@testable import NativeTactics

final class InstalledCandidateSlotTests: XCTestCase {
    typealias Slot = InstalledCandidateSlot
    let fm = FileManager.default
    let key = String(repeating: "1", count: 64)
    let binding = String(repeating: "a", count: 64)

    private func testRoot(_ body: (URL, Slot.ID) throws -> Void) throws {
        let temp = fm.temporaryDirectory.appendingPathComponent("slot-" + UUID().uuidString)
        try fm.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: temp) }
        let p = try XCTUnwrap(realpath(temp.path, nil))
        defer { free(p) }
        let parent = URL(fileURLWithPath: String(cString: p), isDirectory: true)
        let root = try InstalledStore.subdirectory(parent, "root", create: true, exclusive: true)
        let source = try InstalledStore.subdirectory(parent, "source", create: true, exclusive: true)
        let fd = try InstalledExtraction.directory(source)
        defer { close(fd) }
        try body(root, Slot.ID.directory(fd))
    }

    private func openSlot(_ root: URL, _ source: Slot.ID, _ bind: String? = nil) throws -> Slot {
        try Slot(Slot.Gate(root), key: key, source: source, binding: bind ?? binding, create: true)
    }

    func testSigningIdentityForTwoDifferentSystemTools() throws {
        typealias Result = InstalledCandidateResult
        let a=URL(fileURLWithPath:"/bin/echo"),b=URL(fileURLWithPath:"/bin/cat")
        XCTAssertEqual(try Result.code(a),try Result.code(a))
        XCTAssertNotEqual(try Result.code(a),try Result.code(b))
    }

    func testResultMustBeCompletedOnceAndRecoveredByIdentity() throws {
        try testRoot { root,source in
            typealias Result = InstalledCandidateResult
            let a=Data(repeating:1,count:20), b=Data(repeating:2,count:20)
            var handle:Slot?=try openSlot(root,source)
            let job=try XCTUnwrap(handle).start()
            let dir=try XCTUnwrap(handle).directory(job)
            let name="Test.app"
            let before=try InstalledStore.subdirectory(dir,name,create:true,exclusive:true)
            let fd=try InstalledExtraction.directory(dir)
            defer { close(fd) }
            let item=try Slot.ID.child(name,of:fd)
            func run(_ action:Result.Action,_ old:Data,_ new:Data,_ target:Slot.ID) throws {
                try Result.check(action,slot:XCTUnwrap(handle),job:job,name:name,target:target,
                                 original:old,candidate:new)
            }
            XCTAssertThrowsError(try Result.code(before))
            XCTAssertThrowsError(try run(.verify,a,b,item))
            XCTAssertThrowsError(try run(.seal,a,b,source))
            XCTAssertThrowsError(try run(.seal,Data(),b,item))
            try run(.seal,a,b,item)
            XCTAssertThrowsError(try run(.seal,a,b,item))
            XCTAssertThrowsError(try InstalledExchangeSeal.requirePublicParent(dir))
            handle=nil
            handle=try openSlot(root,source)
            try run(.verify,a,b,item)
            XCTAssertThrowsError(try run(.verify,b,a,item))
            XCTAssertThrowsError(try run(.verify,a,a,item))
            XCTAssertThrowsError(try run(.verify,b,b,item))
            try fm.moveItem(at:before,to:root.appendingPathComponent("moved.app"))
            _=try InstalledStore.subdirectory(dir,name,create:true,exclusive:true)
            let after=try Slot.ID.child(name,of:fd)
            XCTAssertThrowsError(try run(.verify,a,b,item))
            XCTAssertThrowsError(try run(.verify,a,b,after))
            XCTAssertThrowsError(try run(.seal,a,b,after))
            XCTAssertThrowsError(try XCTUnwrap(handle).start())
        }
    }

    func testNoSecondPreparationFromAnyRecordedPrefix() throws {
        typealias Run=InstalledPreparation
        try testRoot { root,source in
            let handle=try openSlot(root,source)
            var prepares=0,recoveries=0
            func run() throws -> UUID {
                try Run.route(handle,create:{ dir in
                    prepares+=1
                    let opt=InstalledRebuild.Options(app:"/Input.app",title:"010000000000AAAA",
                                                       version:"v20",out:dir.path,engine:nil)
                    let initial=try InstalledExtraction.Stamp.path(dir)
                    let job=try handle.start()
                    let (result,stamp)=try InstalledRebuild.Prepared.selectedOutput(opt,parent:initial,job:job)
                    XCTAssertEqual(stamp.inode,job.directory.inode)
                    XCTAssertEqual(result.app,opt.app)
                    XCTAssertEqual(result.title,opt.title)
                    XCTAssertEqual(result.version,opt.version)
                    XCTAssertNil(result.engine)
                    XCTAssertEqual(result.out,try handle.directory(job).path)
                    let unexpected=try handle.directory(job).appendingPathComponent("file")
                    try Data("foreign".utf8).write(to:unexpected)
                    XCTAssertThrowsError(try InstalledRebuild.Prepared.selectedOutput(opt,parent:initial,job:job))
                    return job.id
                },recover:{ job,folder in
                    recoveries+=1
                    XCTAssertEqual(folder,try handle.directory(job))
                    return job.id
                })
            }
            let id=try run()
            XCTAssertEqual(try run(),id)
            XCTAssertEqual(try run(),id)
            XCTAssertEqual(prepares,1)
            XCTAssertEqual(recoveries,2)
        }
    }

    func testFailureBeforeStartingDoesNotUseSlotAndDraftStopsBothPaths() throws {
        try testRoot { root,source in
            let handle=try openSlot(root,source)
            let once: () throws -> Int = {
                try InstalledPreparation.route(handle,create:{ _ in throw Slot.Failure.invalid },
                                                recover:{ _,_ in XCTFail(); return 2 })
            }
            XCTAssertThrowsError(try once())
            XCTAssertEqual(try handle.state(),.empty)
            XCTAssertThrowsError(try handle.start { if $0 == .directory { throw Slot.Failure.invalid } })
            XCTAssertEqual(try handle.state(),.draft)
            XCTAssertThrowsError(try InstalledPreparation.route(handle,create:{ _ in XCTFail();return 1 },
                   recover:{ _,_ in XCTFail();return 2 }))
        }
    }

    func testOnlyLiveOwnerCanWithdrawBeforeHandoff() throws {
        try testRoot { root,source in
            let slot=try openSlot(root,source)
            let attempt=try slot.reserve()
            XCTAssertThrowsError(try attempt.handoff(stop:{ true }) { XCTFail() })
            XCTAssertTrue(try attempt.withdrawIfUnsent())
            XCTAssertFalse(try attempt.withdrawIfUnsent())
            XCTAssertEqual(try slot.state(),.empty)
            let next=try slot.reserve()
            XCTAssertNotEqual(attempt.job.id,next.job.id)
            XCTAssertThrowsError(try attempt.handoff(stop:{ false }) { XCTFail() })
            XCTAssertEqual(try next.handoff(stop:{ false }) { 3 },3)
            XCTAssertFalse(try next.withdrawIfUnsent())
            XCTAssertThrowsError(try next.handoff(stop:{ false }) { XCTFail() })
            XCTAssertEqual(try slot.state(),.resume(next.job))
        }
    }

    func testTransferredErrorCannotBeMisclassifiedAsDeclined() throws {
        try testRoot { root,source in
            let slot=try openSlot(root,source)
            let attempt=try slot.reserve()
            XCTAssertThrowsError(try attempt.handoff(stop:{ false }) {
                XCTAssertFalse(try attempt.withdrawIfUnsent())
                throw Slot.Failure.invalid
            })
            XCTAssertFalse(try attempt.withdrawIfUnsent())
            XCTAssertThrowsError(try slot.reserve())
            XCTAssertEqual(try slot.state(),.resume(attempt.job))
        }
    }

    func testWithdrawalInterruptionsAndUnknownFiles() throws {
        enum Stop:Error { case interrupted }
        for edge in Slot.Retirement.allCases {
            try testRoot { root,source in
                let slot=try openSlot(root,source)
                let attempt=try slot.reserve()
                var reached=false
                XCTAssertThrowsError(try attempt.withdrawIfUnsent { e in
                    if edge==e { reached=true; throw Stop.interrupted }
                })
                XCTAssertTrue(reached)
                XCTAssertFalse(try attempt.withdrawIfUnsent())
                XCTAssertThrowsError(try slot.reserve())
                XCTAssertThrowsError(try slot.state())
            }
        }
        try testRoot { root,source in
            let slot=try openSlot(root,source)
            let attempt=try slot.reserve()
            let sentinel=try slot.directory(attempt.job).appendingPathComponent("unknown")
            try Data([1]).write(to:sentinel)
            XCTAssertThrowsError(try attempt.withdrawIfUnsent())
            XCTAssertEqual(try Data(contentsOf:sentinel),Data([1]))
            XCTAssertThrowsError(try slot.reserve())
        }
    }

    func testOneStartAndReadOnlyResume() throws {
        try testRoot { root, source in
            let value: Slot.Ticket
            do {
                let slot = try openSlot(root, source)
                XCTAssertEqual(try slot.state(), .empty)
                value = try slot.start()
                XCTAssertEqual(try slot.state(), .resume(value))
                XCTAssertThrowsError(try slot.start())
                let place = try slot.directory(value)
                XCTAssertEqual(place.lastPathComponent, value.id.uuidString)
                XCTAssertEqual(try fm.contentsOfDirectory(atPath: place.path), [])
                try Data([1]).write(to: place.appendingPathComponent("not-complete"))
            }
            XCTAssertThrowsError(try openSlot(root, source, String(repeating: "2", count: 64)).state())
            let slot = try openSlot(root, source)
            XCTAssertEqual(try slot.state(), .resume(value))
            XCTAssertThrowsError(try slot.start())
        }
    }

    func testReplacedRootAndSameNameSlot() throws {
        try testRoot { root, source in
            let slot = try openSlot(root, source)
            let ticket = try slot.start()
            let sub = root.appendingPathComponent(key)
            try fm.moveItem(at: sub, to: root.appendingPathComponent("moved"))
            XCTAssertThrowsError(try openSlot(root, source))
            XCTAssertFalse(fm.fileExists(atPath: sub.path))
            _ = try InstalledStore.subdirectory(root, key, create: true, exclusive: true)
            XCTAssertThrowsError(try slot.directory(ticket))
            XCTAssertThrowsError(try openSlot(root, source).start())
            try fm.moveItem(at: root, to: root.deletingLastPathComponent().appendingPathComponent("moved-root"))
            _ = try InstalledStore.subdirectory(root.deletingLastPathComponent(), "root", create: true, exclusive: true)
            XCTAssertThrowsError(try Slot.Gate(root, expected: ticket.root))
            XCTAssertThrowsError(try slot.state())
        }
    }

    func testReplacedChildAndCopiedRecord() throws {
        for child in [true, false] {
            try testRoot { root, source in
                let slot = try openSlot(root, source)
                let ticket = try slot.start()
                let path = child ? try slot.directory(ticket) : root.appendingPathComponent(key + ".started")
                let old = root.appendingPathComponent("saved")
                try fm.moveItem(at: path, to: old)
                try fm.copyItem(at: old, to: path)
                XCTAssertThrowsError(try slot.directory(ticket))
                XCTAssertThrowsError(try slot.start())
            }
        }
    }

    func testMovedRootCannotRebindEvenWithSameIdentity() throws {
        try testRoot { root, source in
            let ticket = try openSlot(root, source).start()
            let moved = root.deletingLastPathComponent().appendingPathComponent("elsewhere")
            try fm.moveItem(at: root, to: moved)
            let other = try openSlot(moved, source)
            XCTAssertThrowsError(try other.directory(ticket))
            XCTAssertThrowsError(try other.start())
        }
    }

    func testUnexpectedCandidateBytesBlockFirstLaunch() throws {
        for edge in [Slot.Edge.synced, .committed] {
            try testRoot { root, source in
                let slot = try openSlot(root, source)
                XCTAssertThrowsError(try slot.start { stage in
                    if stage == edge {
                        let base = root.appendingPathComponent(key)
                        let children = try fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)
                        let folder = try XCTUnwrap(children.first)
                        try Data([1]).write(to: folder.appendingPathComponent("unexpected"))
                    }
                })
                if edge == .synced { XCTAssertEqual(try slot.state(), .draft) }
                else if case .resume = try slot.state() { } else { XCTFail("lost committed pointer") }
                XCTAssertThrowsError(try slot.start())
            }
        }
    }

    func testConflictingRecordCannotBeOverwritten() throws {
        try testRoot { root, source in
            let slot = try openSlot(root, source)
            let path = root.appendingPathComponent(key + ".started")
            XCTAssertThrowsError(try slot.start { stage in
                if stage == .synced { try Data([7]).write(to: path, options: .withoutOverwriting) }
            })
            XCTAssertEqual(try Data(contentsOf: path), Data([7]))
            XCTAssertThrowsError(try slot.start())
        }
    }

    func testBindingPermissionsVolumeAndAliases() throws {
        try testRoot { root, source in
            let gate = try Slot.Gate(root)
            let foreign = Slot.ID(volume: source.volume ^ 1, inode: source.inode, generation: source.generation,
                                  born: source.born, nanos: source.nanos)
            XCTAssertThrowsError(try openSlot(root, foreign))
            XCTAssertThrowsError(try Slot(gate, key: "../bad", source: source, binding: binding, create: true))
            XCTAssertThrowsError(try openSlot(root, source, "bad"))
            try fm.createSymbolicLink(at: root.appendingPathComponent(key), withDestinationURL: root)
            XCTAssertThrowsError(try openSlot(root, source))
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
            XCTAssertThrowsError(try gate.check())
        }
    }

    #if NT_SLOT_PROBE
    private func child(_ root: URL, _ operation: String, _ otherKey: String? = nil) throws -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        p.arguments = ["--slot-probe", root.path, otherKey ?? key, binding, operation]
        p.standardInput = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationReason, .exit)
        return p.terminationStatus
    }

    func testInterprocessLocksAndDistinctSlots() throws {
        try testRoot { root, source in
            do {
                let slot = try openSlot(root, source)
                XCTAssertEqual(try child(root, "shared"), 0)
                XCTAssertEqual(try child(root, "exclusive"), 20)
                XCTAssertEqual(try child(root, "open"), 20)
                XCTAssertEqual(try child(root, "open", String(repeating: "b", count: 64)), 21)
                XCTAssertEqual(try slot.state(), .empty)
            }
            XCTAssertEqual(try child(root, "exclusive"), 0)
            let gate = try Slot.Gate(root, exclusive: true)
            XCTAssertEqual(try child(root, "shared"), 20)
            XCTAssertEqual(try child(root, "exclusive"), 20)
            XCTAssertEqual(try child(root, "open"), 20)
            try gate.check()
        }
    }

    func testCrashAtEveryWriteEdgeAndReopenTwice() throws {
        for (index, edge) in Slot.Edge.allCases.enumerated() {
            try testRoot { root, source in
                XCTAssertEqual(try child(root, "stop-\(index)"), 47)
                let published = edge == .renamed || edge == .committed
                for _ in 0..<2 {
                    XCTAssertEqual(try child(root, "open"), published ? 23 : 22)
                }
                let slot = try openSlot(root, source)
                if case .resume(let ticket) = try slot.state() {
                    XCTAssertTrue(published)
                    _ = try slot.directory(ticket)
                } else {
                    XCTAssertFalse(published)
                    XCTAssertEqual(try slot.state(), .draft)
                }
                XCTAssertThrowsError(try slot.start())
            }
        }
    }
    #endif
}
