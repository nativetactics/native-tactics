import Darwin
import Foundation
import XCTest
@testable import NativeTactics

final class InstalledPreparedResumeTests: XCTestCase {
    private typealias Pair = InstalledLibraryLeaseTests.Pair
    private typealias Log = InstalledExchangeLog
    private typealias Gate = InstalledExchangeBarrier
    private typealias Lease = InstalledLibraryLease
    private let fm = FileManager.default
    private enum Stop: Error { case interruption }

    private func fixture(_ body: (Pair, URL) throws -> Void) throws {
        let raw = fm.temporaryDirectory.appendingPathComponent("nt-resume-" + UUID().uuidString)
        try fm.createDirectory(at: raw, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: raw) }
        let physical = try XCTUnwrap(realpath(raw.path, nil))
        defer { free(physical) }
        let root = URL(fileURLWithPath: String(cString: physical), isDirectory: true)
        try body(Pair(root), root)
    }

    private func master(_ pair: Pair) -> URL {
        pair.journal.deletingLastPathComponent().appendingPathComponent(".busy-" + pair.job.id.uuidString)
    }

    private func marker(_ pair: Pair) throws -> URL {
        try pair.visible.deletingLastPathComponent().appendingPathComponent(Gate.leaf(for: pair.visible))
    }

    private struct Witness: Equatable {
        let device: dev_t
        let inode: ino_t
        let bytes: Data
        init(_ url: URL, links: nlink_t) throws {
            let stamp = try InstalledExtraction.Stamp.path(url, allowPair: true)
            XCTAssertEqual(stamp.count, links)
            device = stamp.volume
            inode = stamp.inode
            bytes = try Data(contentsOf: url)
        }
    }

    private func held(_ pair: Pair) throws -> Witness {
        let log = try Log(root: pair.journal, job: pair.job)
        try Gate(pair.visible, log: log).held()
        let witness = try Witness(master(pair), links: 2)
        XCTAssertEqual(witness.bytes.count, 32)
        XCTAssertEqual(try Witness(marker(pair), links: 2), witness)
        XCTAssertThrowsError(try Lease(reading: pair.visible))
        XCTAssertThrowsError(try InstalledPlayLease(reading: pair.visible.path))
        XCTAssertThrowsError(try Lease.finish(pair.visible, log: log, observe: pair.seen, accepted: { _ in
            XCTFail("Unconfirmed journal requested approval")
            return false
        }))
        return witness
    }

    private func pause(_ pair: Pair, at probe: Int = 3) throws -> Witness {
        var calls = 0
        XCTAssertThrowsError(try pair.move(idle: { calls += 1; return calls != probe }))
        XCTAssertEqual(calls, probe)
        XCTAssertEqual(try pair.current().phase, .prepared)
        XCTAssertEqual(try Pair.item(pair.visible), probe == 3 ? pair.job.old : pair.job.next)
        XCTAssertEqual(try Pair.item(pair.hidden), probe == 3 ? pair.job.next : pair.job.old)
        return try held(pair)
    }

    private func resume(_ pair: Pair, witness: Witness, swaps: Int) throws {
        var operations = 0
        let result = try pair.move(edge: { if $0 == .swapped { operations += 1 } })
        XCTAssertEqual(operations, swaps)
        XCTAssertEqual(result.phase, .exchanged)
        XCTAssertEqual(try pair.current(), result)
        XCTAssertEqual(try Pair.item(pair.visible), pair.job.next)
        XCTAssertEqual(try Pair.item(pair.hidden), pair.job.old)
        XCTAssertThrowsError(try pair.move())
        XCTAssertEqual(try held(pair), witness)
    }

    func testSealedPairAndInterruptionAfterRecordingBothStayClosed() throws {
        for stopAfterRecord in [false, true] {
            try fixture { pair, _ in
                XCTAssertEqual(try pair.current().phase, .prepared)
                try Gate.requireAvailable(pair.visible)
                XCTAssertThrowsError(try InstalledPlayLease(reading: pair.hidden.path))
                var swaps = 0, records = 0
                let move = {
                    try pair.move(edge: { edge in
                        if edge == .swapped { swaps += 1 }
                        if edge == .recorded {
                            records += 1
                            if stopAfterRecord { throw Stop.interruption }
                        }
                    })
                }
                if stopAfterRecord { XCTAssertThrowsError(try move()) }
                else { XCTAssertEqual(try move().phase, .exchanged) }
                XCTAssertEqual(swaps, 1)
                XCTAssertEqual(records, 1)
                XCTAssertEqual(try pair.current().phase, .exchanged)
                XCTAssertEqual(try Pair.item(pair.visible), pair.job.next)
                XCTAssertEqual(try Pair.item(pair.hidden), pair.job.old)
                let witness = try held(pair)
                XCTAssertThrowsError(try pair.move())
                XCTAssertEqual(try held(pair), witness)
            }
        }
    }

    func testRepeatThirdIdleFailureKeepsTheSameGateAndSwapsOnce() throws {
        try fixture { pair, _ in
            let witness = try pause(pair)
            XCTAssertEqual(try pause(pair), witness)
            try resume(pair, witness: witness, swaps: 1)
        }
    }

    func testPrivateWitnessBeforeLinkIsReusedWithoutReplacingIt() throws {
        try XCTSkipIf(geteuid() == 0)
        try fixture { pair, _ in
            let parent = pair.visible.deletingLastPathComponent()
            let file = try marker(pair)
            do {
                XCTAssertEqual(chmod(parent.path, 0o500), 0)
                defer { XCTAssertEqual(chmod(parent.path, 0o700), 0) }
                try XCTSkipIf(access(parent.path, W_OK) == 0)
                // Deny only publication of the hard link, leaving the private witness intact.
                XCTAssertThrowsError(try pair.move())
                XCTAssertEqual(try pair.current().phase, .prepared)
                XCTAssertEqual(try Pair.item(pair.visible), pair.job.old)
                XCTAssertFalse(fm.fileExists(atPath: file.path))
            }
            let privateOnly = try Witness(master(pair), links: 1)
            XCTAssertEqual(privateOnly.bytes.count, 32)
            XCTAssertEqual(try pause(pair), privateOnly)
            try resume(pair, witness: privateOnly, swaps: 1)
        }
    }

    func testIdleAfterRenameAndSyncInterruptionsOnlyRecordTheExchange() throws {
        try fixture { pair, _ in
            let witness = try pause(pair, at: 4)
            try resume(pair, witness: witness, swaps: 0)
        }
        for cut in [Lease.Edge.swapped, .synced] {
            try fixture { pair, _ in
                let witness = try pause(pair)
                XCTAssertThrowsError(try pair.move(edge: { if $0 == cut { throw Stop.interruption } }))
                XCTAssertEqual(try pair.current().phase, .prepared)
                XCTAssertEqual(try Pair.item(pair.visible), pair.job.next)
                XCTAssertEqual(try held(pair), witness)
                try resume(pair, witness: witness, swaps: 0)
            }
        }
    }

    func testAnotherPairAndAnotherJobCannotTakeOverTheGate() throws {
        try fixture { pair, _ in
            try fixture { other, _ in
                let first = try pause(pair)
                let second = try pause(other)
                do {
                    let log = try Log(root: pair.journal, job: pair.job)
                    for (left, right) in [(other.visible, pair.hidden), (pair.visible, other.hidden),
                                          (other.visible, other.hidden)] {
                        XCTAssertThrowsError(try Lease.exchange(left, right, log: log, observe: pair.seen,
                                                                idle: { true }))
                    }
                }
                XCTAssertThrowsError(try Log(root: pair.journal, job: other.job).current())
                for (p, witness) in [(pair, first), (other, second)] {
                    XCTAssertEqual(try p.current().phase, .prepared)
                    XCTAssertEqual(try Pair.item(p.visible), p.job.old)
                    XCTAssertEqual(try Pair.item(p.hidden), p.job.next)
                    XCTAssertEqual(try held(p), witness)
                }
                try resume(pair, witness: first, swaps: 1)
                XCTAssertEqual(try held(other), second)
            }
        }
    }

    func testSameBytesAtAnotherInodeAndChangedBytesAtSameInodeArePreserved() throws {
        for position in 0..<3 {
            for newObject in [true, false] {
                try fixture { pair, root in
                    let witness = try pause(pair)
                    let victim = [pair.visible, pair.hidden, pair.rollback][position]
                    let expected = try Pair.item(victim)
                    let saved = root.appendingPathComponent("preserved")
                    if newObject {
                        try fm.moveItem(at: victim, to: saved)
                        try fm.copyItem(at: saved, to: victim)
                    } else {
                        try Data([42]).write(to: victim.appendingPathComponent("payload"))
                    }
                    let changed = try Pair.item(victim)
                    XCTAssertEqual(changed.object == expected.object, !newObject)
                    XCTAssertEqual(changed.content == expected.content, newObject)
                    XCTAssertThrowsError(try pair.move())
                    XCTAssertEqual(try Pair.item(victim), changed)
                    if newObject { XCTAssertEqual(try Pair.item(saved), expected) }
                    XCTAssertEqual(try pair.current().phase, .prepared)
                    XCTAssertEqual(try held(pair), witness)
                }
            }
        }
    }

    func testTruncatedOrForeignWitnessIsNeverAdoptedOrDeleted() throws {
        for length in [0, 7, 32] {
            try fixture { pair, _ in
                let url = master(pair)
                try Data(repeating: 3, count: length).write(to: url, options: .withoutOverwriting)
                XCTAssertEqual(chmod(url.path, 0o600), 0)
                let saved = try Witness(url, links: 1)
                XCTAssertThrowsError(try pair.move())
                XCTAssertEqual(try Witness(url, links: 1), saved)
                XCTAssertFalse(fm.fileExists(atPath: try marker(pair).path))
                XCTAssertEqual(try Pair.item(pair.visible), pair.job.old)
                XCTAssertEqual(try Pair.item(pair.hidden), pair.job.next)
                XCTAssertEqual(try pair.current().phase, .prepared)
            }
        }
    }
}
