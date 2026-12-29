import Darwin
import Foundation
import XCTest
@testable import NativeTactics

final class InstalledUpdateInputTests: XCTestCase {
    private let id = "0100123456789ABC"
    private let fm = FileManager.default
    private typealias Pick = InstalledUpdateInput

    private func record(_ version: String = "v42", title: String? = nil) -> Data {
        InstalledBuild.Evidence(title: title ?? id, version: version,
            extractionSHA256: String(repeating: "1", count: 64),
            imageSHA256: String(repeating: "a", count: 64), imageBytes: 64).encoded
    }

    private func fixture(_ test: (LibraryEntry, URL, URL) throws -> Void) throws {
        let tmp = fm.temporaryDirectory.appendingPathComponent("input-" + UUID().uuidString)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: tmp) }
        let name = try XCTUnwrap(realpath(tmp.path, nil))
        defer { free(name) }
        let app = URL(fileURLWithPath: String(cString: name), isDirectory: true).appendingPathComponent("Test.app")
        let marker = app.appendingPathComponent(InstalledAppInput.recordPath)
        let info = app.appendingPathComponent(InstalledAppInput.info)
        try fm.createDirectory(at: marker.deletingLastPathComponent(), withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        let row = LibraryEntry(path: app.path, title: "Test", bundleID: "org.nxnative." + id.lowercased(),
                               titleID: id, engine: "nxnative")
        let header = ["CFBundleIdentifier": row.bundleID, "CFBundleExecutable": "nxnative", "DMTitleID": id,
                      "CFBundleDisplayName": row.title, "CFBundleName": "Fallback", "CFBundleShortVersionString": "9.2"]
        try PropertyListSerialization.data(fromPropertyList: header, format: .binary, options: 0).write(to: info)
        try record().write(to: marker)
        try test(row, marker, info)
    }

    private typealias Ticket = InstalledUpdateTicket
    private func report(_ rev:String=String(repeating:"a",count:40),
                        recipe:String=String(repeating:"b",count:64)) -> EngineUpdateReport {
        let url=fm.temporaryDirectory
        let src=EngineBuildSource(repo:url,root:url,revision:rev,patchRecipe:recipe)
        return EngineUpdateReport(gameTitle:"Test",titleID:id,builtCommit:"111111111",builtDate:nil,
                  latestCommit:"aaaaaaaaa",totalCommits:1,profileCommits:[],hostCommits:[],
                  shaderCommits:[],requiresFullRebuild:true,checkedSource:src)
    }

    func testTicketOnlyFromAnExplicitRebuild() throws {
        try fixture { row,_,_ in
            let report=self.report()
            let ticket=try Ticket(entry:row,displayed:report)
            XCTAssertEqual(try ticket.step(entry:row,fresh:report),.prepare)
            XCTAssertThrowsError(try ticket.step(entry:row,fresh:nil))
            var other=report
            other.checkedSource=nil
            XCTAssertThrowsError(try ticket.step(entry:row,fresh:other))
            XCTAssertThrowsError(try Ticket(entry:row,displayed:other))
            other=report
            other.requiresFullRebuild=false
            XCTAssertEqual(try ticket.step(entry:row,fresh:other),.current)
            XCTAssertThrowsError(try Ticket(entry:row,displayed:other))
            XCTAssertThrowsError(try Ticket(entry:row,displayed:self.report("aaaaaaaaa")))
            XCTAssertThrowsError(try Ticket(entry:row,displayed:self.report(recipe:"v9")))
        }
    }

    func testTicketSlotUnchangedEvenWhenAResultCannotBeReused() throws {
        try fixture { row,marker,_ in
            let ticket=try Ticket(entry:row,displayed:report())
            let chain="abc123456789"
            let original=try ticket.binding(chain:chain)
            XCTAssertTrue(InstalledBuild.validSHA(ticket.slotKey))
            XCTAssertTrue(InstalledBuild.validSHA(original))
            XCTAssertThrowsError(try ticket.binding(chain:""))
            XCTAssertNotEqual(original,try ticket.binding(chain:"abc123456788"))
            let same=try Ticket(entry:row,displayed:report())
            XCTAssertEqual(try same.binding(chain:chain),original)
            let changed=[report(String(repeating:"a",count:39)+"0"),report(recipe:"stock")]
            for other in changed {
                let selection=try Ticket(entry:row,displayed:other)
                XCTAssertEqual(selection.slotKey,ticket.slotKey)
                XCTAssertNotEqual(try selection.binding(chain:chain),original)
                XCTAssertThrowsError(try ticket.step(entry:row,fresh:other))
            }
            try record().write(to:marker,options:.atomic)
            let swapped=try Ticket(entry:row,displayed:report())
            XCTAssertEqual(swapped.slotKey,ticket.slotKey)
            XCTAssertNotEqual(try swapped.binding(chain:chain),original)
            XCTAssertThrowsError(try ticket.step(entry:row,fresh:report()))
        }
    }

    func testCandidateCannotBeItsOwnSource() throws {
        try fixture { row,_,_ in
            let ticket=try Ticket(entry:row,displayed:report())
            let app=URL(fileURLWithPath:row.path,isDirectory:true)
            XCTAssertThrowsError(try ticket.verifyCandidate(app,chain:"abc123456789",entry:row))
        }
    }

    func testChoiceDoesNotRequireImageOrReceipt() throws {
        try fixture { row, marker, _ in
            for v in ["v0", "v42", "v4294967295"] {
                try record(v).write(to: marker)
                let pin = try Pick.select(row)
                XCTAssertEqual(pin.path, row.path)
                XCTAssertEqual(pin.title, id)
                XCTAssertEqual(pin.version, v)
                XCTAssertEqual(pin.displayVersion, "9.2")
                XCTAssertEqual(pin.evidence.encoded, record(v))
                XCTAssertNoThrow(try pin.verify(row))
            }
        }
    }

    func testMissingMalformedOversizedOrUnrelatedMarker() throws {
        try fixture { row, marker, _ in
            try fm.removeItem(at: marker)
            XCTAssertThrowsError(try Pick.select(row))
            for bad in [record("42"), record("v042"), record("v4294967296"), record() + Data([10]),
                        record(title: "0100123456789ABD"), Data(repeating: 65, count: 257)] {
                try bad.write(to: marker)
                XCTAssertThrowsError(try Pick.select(row))
            }
        }
    }

    func testRecheckCurrentRow() throws {
        try fixture { row, _, _ in
            let pick = try Pick.select(row)
            let changes: [(inout LibraryEntry) -> Void] = [
                { $0.hidden = true }, { $0.engine = nil }, { $0.titleID = nil },
                { $0.bundleID += ".other" }, { $0.cloudOriginUnverified = true },
                { $0.path += "/." }, { $0.title = "Wrong" }
            ]
            for change in changes {
                var other = row
                change(&other)
                XCTAssertThrowsError(try pick.verify(other))
                XCTAssertThrowsError(try Pick.select(other))
            }
        }
    }

    func testTitleAndHeaderMustDescribeTheSameGame() throws {
        try fixture { row, _, info in
            let data = try Data(contentsOf: info)
            let p = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
            for key in ["DMTitleID", "CFBundleExecutable", "CFBundleIdentifier", "CFBundleDisplayName",
                        "DMProgramIDsByIndexV1", "CFBundleShortVersionString"] {
                var invalid = p
                invalid[key] = key == "CFBundleShortVersionString" ? "" : "bad"
                try PropertyListSerialization.data(fromPropertyList: invalid, format: .xml, options: 0).write(to: info)
                XCTAssertThrowsError(try Pick.select(row))
            }
        }
    }

    func testByteIdenticalReplacementCannotInheritSelection() throws {
        try fixture { row, _, _ in
            let pick = try Pick.select(row)
            let old = row.url.deletingLastPathComponent().appendingPathComponent("old")
            try fm.moveItem(at: row.url, to: old)
            try fm.copyItem(at: old, to: row.url)
            let other = try Pick.select(row)
            XCTAssertEqual(pick.evidence, other.evidence)
            XCTAssertNotEqual(pick.identity, other.identity)
            XCTAssertThrowsError(try pick.verify(row))
        }
    }

    func testInPlaceMarkerHeaderAndPathAliases() throws {
        try fixture { row, marker, info in
            let pick = try Pick.select(row)
            try record().write(to: marker, options: .atomic)
            XCTAssertThrowsError(try pick.verify(row))
            let again = try Pick.select(row)
            try Data(contentsOf: info).write(to: info, options: .atomic)
            XCTAssertThrowsError(try again.verify(row))
            let link = marker.appendingPathExtension("other")
            try fm.linkItem(at: marker, to: link)
            XCTAssertThrowsError(try Pick.select(row))
            try fm.removeItem(at: marker)
            try fm.createSymbolicLink(at: marker, withDestinationURL: link)
            XCTAssertThrowsError(try Pick.select(row))
        }
    }

    func testAppAliasAndOversizedInfo() throws {
        try fixture { row, _, info in
            let alias = row.url.deletingLastPathComponent().appendingPathComponent("Alias.app")
            try fm.createSymbolicLink(at: alias, withDestinationURL: row.url)
            var other = row
            other.path = alias.path
            XCTAssertThrowsError(try Pick.select(other))
            let fd = open(info.path, O_WRONLY | O_CLOEXEC | O_NOFOLLOW_ANY)
            guard fd >= 0 else { throw InstalledBuild.unavailable }
            defer { close(fd) }
            XCTAssertEqual(ftruncate(fd, (2 << 20) + 1), 0)
            XCTAssertThrowsError(try Pick.select(row))
        }
    }

    func testOriginAndSealedParentAreRechecked() throws {
        for cloud in [true, false] {
            try fixture { row, _, _ in
                let choice = try Pick.select(row)
                let path = cloud ? row.path : row.url.deletingLastPathComponent().path
                let name = cloud ? "local.nativetactics.cloud-origin-unverified" : "org.nativetactics.exchange.v1.test"
                var byte: UInt8 = 1
                guard setxattr(path, name, &byte, 1, 0, XATTR_NOFOLLOW) == 0 else { throw InstalledBuild.unavailable }
                XCTAssertThrowsError(try choice.verify(row))
                XCTAssertThrowsError(try Pick.select(row))
            }
        }
    }

    func testReaderLivesUntilReleaseAndRefusesPendingExchange() throws {
        try fixture { row, _, _ in
            let fd = open(row.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard fd >= 0 else { throw InstalledBuild.unavailable }
            defer { close(fd) }
            do {
                let pick = try Pick.select(row)
                XCTAssertNotEqual(flock(fd, LOCK_EX | LOCK_NB), 0)
                let parent = row.url.deletingLastPathComponent()
                try Data().write(to: parent.appendingPathComponent(InstalledExchangeBarrier.leaf(for: row.url)))
                XCTAssertThrowsError(try pick.verify(row))
                XCTAssertThrowsError(try Pick.select(row))
            }
            XCTAssertEqual(flock(fd, LOCK_EX | LOCK_NB), 0)
        }
    }
}
