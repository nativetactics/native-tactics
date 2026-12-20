import Foundation
import XCTest
@testable import NativeTactics

final class SelfTestScratchTests: XCTestCase {
    let fm = FileManager.default
    private enum Stop: Error { case synthetic }
    private func underParent(_ run: (URL) throws -> Void) throws {
        let p = fm.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("nt-scratch-tests-\(UUID().uuidString).noindex", isDirectory: true)
        try fm.createDirectory(at: p, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: p) }
        try run(p)
    }

    func testRunsAreIndependentAndRemoveEvenAFailingTest() throws {
        try underParent { p in
            let status = try SelfTest.withScratchDirectory(in: p) { outer in
                XCTAssertEqual(outer.pathExtension, "noindex")
                let mode = try fm.attributesOfItem(atPath: outer.path)[.posixPermissions] as? NSNumber
                XCTAssertEqual(mode?.intValue, 0o700)
                try fm.createDirectory(at: outer.appendingPathComponent("Sample.app"), withIntermediateDirectories: false)
                let other = try SelfTest.withScratchDirectory(in: p) { inner in
                    XCTAssertNotEqual(inner, outer)
                    XCTAssertTrue(fm.fileExists(atPath: outer.path))
                    return 0
                }
                XCTAssertEqual(other, 0)
                XCTAssertEqual(try fm.contentsOfDirectory(atPath: p.path), [outer.lastPathComponent])
                return 1
            }
            XCTAssertEqual(status, 1)
            XCTAssertTrue(try fm.contentsOfDirectory(atPath: p.path).isEmpty)
        }
    }

    func testAThrownTestRemovesOnlyItsOwnDirectory() throws {
        try underParent { p in
            let keep = p.appendingPathComponent("keep")
            try Data([8]).write(to: keep)
            XCTAssertThrowsError(try SelfTest.withScratchDirectory(in: p) { tmp in
                try fm.createSymbolicLink(at: tmp.appendingPathComponent("link"), withDestinationURL: keep)
                throw Stop.synthetic
            }) { XCTAssertTrue($0 is Stop) }
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: p.path), ["keep"])
            XCTAssertEqual(try Data(contentsOf: keep), Data([8]))
        }
    }

    func testReusedIdentifierNeverOpensOrDeletesAnExistingDirectory() throws {
        try underParent { p in
            let id = UUID()
            let status = try SelfTest.withScratchDirectory(in: p, id: id) { outer in
                let file = outer.appendingPathComponent("keep")
                try Data([7]).write(to: file)
                XCTAssertThrowsError(try SelfTest.withScratchDirectory(in: p, id: id) { _ in
                    XCTFail("Opened existing directory")
                    return 1
                }) { guard case SelfTest.ScratchError.create = $0 else { return XCTFail("Unexpected result") } }
                XCTAssertEqual(try Data(contentsOf: file), Data([7]))
                return 0
            }
            XCTAssertEqual(status, 0)
        }
    }

    func testReplacementDirectoryAndLinksAreNotRemoved() throws {
        for symlink in [false, true] {
            try underParent { p in
                let old = p.appendingPathComponent("original")
                let keep = p.appendingPathComponent("keep")
                try fm.createDirectory(at: keep, withIntermediateDirectories: false)
                let file = keep.appendingPathComponent("evidence")
                try Data([1]).write(to: file)
                var replaced: URL?
                XCTAssertThrowsError(try SelfTest.withScratchDirectory(in: p) { temp in
                    replaced = temp
                    try fm.moveItem(at: temp, to: old)
                    if symlink {
                        try fm.createSymbolicLink(at: temp, withDestinationURL: keep)
                    } else {
                        try fm.createDirectory(at: temp, withIntermediateDirectories: false)
                        try Data([9]).write(to: temp.appendingPathComponent("replacement"))
                    }
                    return 0
                }) { guard case SelfTest.ScratchError.changed = $0 else { return XCTFail("Unexpected result") } }
                let replacement = try XCTUnwrap(replaced)
                XCTAssertTrue(fm.fileExists(atPath: old.path))
                XCTAssertTrue(fm.fileExists(atPath: replacement.path))
                XCTAssertEqual(try Data(contentsOf: file), Data([1]))
                if !symlink {
                    XCTAssertEqual(try Data(contentsOf: replacement.appendingPathComponent("replacement")), Data([9]))
                }
            }
        }
    }

    func testFailureToCreateScratchAbortsBeforeRunning() throws {
        try underParent { p in
            let missing = p.appendingPathComponent("missing", isDirectory: true)
            XCTAssertThrowsError(try SelfTest.withScratchDirectory(in: missing) { _ in
                XCTFail("Ran a test without a scratch directory")
                return 0
            }) { guard case SelfTest.ScratchError.create = $0 else { return XCTFail("Unexpected result") } }
            XCTAssertFalse(fm.fileExists(atPath: missing.path))
        }
    }
}
