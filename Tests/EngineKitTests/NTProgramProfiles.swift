import Foundation
import XCTest
@testable import NativeTactics

final class NTProgramProfiles: XCTestCase {
    let parent = "0100D0B00FB74000"
    let one = "0100D0B00FB74001"
    let two = "0100D0B00FB74002"
    private var declaration: String { "programs\t1=\(one) 2=\(two)" }
    private let installed = "0\tlabel=launcher\n1\tlabel=first\tDM_PROGRAM=1\n2\tlabel=second\tDM_PROGRAM=2\n"

    private func scan(_ definition: String, _ rows: String?, link: Bool = false) throws -> Set<String>? {
        let fm = FileManager.default
        let box = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("programs-" + UUID().uuidString)
        let root = box.appendingPathComponent("kit")
        let app = box.appendingPathComponent("fixture.app")
        let profile = root.appendingPathComponent("dm/games/\(parent)/game.tsv")
        let file = app.appendingPathComponent("Contents/Resources/dm/programs.tsv")
        try fm.createDirectory(at: profile.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: box) }
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(("# profile\ntitle_id\t\(parent)\n" + definition + "\n").utf8).write(to: profile)
        let target = link ? box.appendingPathComponent("other.tsv") : file
        if let rows { try Data(rows.utf8).write(to: target) }
        if link { try fm.createSymbolicLink(at: file, withDestinationURL: target) }
        return SelectiveProfileUpdate.relatedProgramTIDs(titleID: parent, app: app, root: root)
    }

    func testRealOrdinalsLinkToChildTitles() throws {
        XCTAssertEqual(try scan(declaration, installed), [parent, one, two])
        XCTAssertEqual(try scan("", nil), [parent])
        let child = try XCTUnwrap(try scan(declaration, installed))
        XCTAssertFalse(child.isDisjoint(with: [one]))
        XCTAssertFalse(child.isDisjoint(with: [two]))
        XCTAssertTrue(child.isDisjoint(with: ["010085500130A000"]))
    }

    func testClassifyOnlyDeclaredChildrenWithCompleteMapping() throws {
        let ids = try XCTUnwrap(try scan(declaration, installed))
        let changes = [
            (sha: "a", date: "", subject: "Other", files: ["dm/games/010085500130A000/game.tsv"]),
            (sha: "b", date: "", subject: "Parent", files: ["games/\(parent)/game.tsv"]),
            (sha: "c", date: "", subject: "Child", files: ["dm/games/\(two)/patches.py"]),
            (sha: "d", date: "", subject: "Shared", files: ["dm/games/game.py"]),
            (sha: "e", date: "", subject: "Other child", files: ["dm/games/0100D0B00FB74003/game.tsv"])
        ]
        let known = EngineUpdateChecker.classify(commits: changes, titleID: parent, multiProgram: true, related: ids)
        XCTAssertEqual(known.profile.map(\.sha), ["b", "c", "d"])
        let unknown = EngineUpdateChecker.classify(commits: changes, titleID: parent, multiProgram: true)
        XCTAssertEqual(unknown.profile.map(\.sha), ["a", "b", "c", "d", "e"])
    }

    func testUnknownChildrenOrIncompleteProgramListNeverExempt() throws {
        for rows in [nil, "", "0\tlabel=launcher\n", installed + "2\tDM_PROGRAM=2\n",
                     installed + "3\tDM_PROGRAM=3\n", installed.replacingOccurrences(of: "DM_PROGRAM=1", with: "DM_PROGRAM=2"),
                     installed.replacingOccurrences(of: "DM_PROGRAM=2", with: "DM_PROGRAM=2\tDM_PROGRAM=2"),
                     installed.replacingOccurrences(of: "DM_PROGRAM=1", with: "DM_PROGRAM=\(one)"),
                     installed.replacingOccurrences(of: "label=launcher", with: "DM_PROGRAM=0")] {
            XCTAssertNil(try scan(declaration, rows))
        }
        XCTAssertNil(try scan("", installed))
        XCTAssertNil(try scan(declaration, installed, link: true))
        XCTAssertNil(try scan("", nil, link: true))
    }

    func testDuplicateOrUnknownProfileMappingsNeverExempt() throws {
        for definition in [
            declaration + "\n" + declaration, declaration + "\ntitle_id\t" + parent,
            "programs\t1=\(one) 1=\(two)", "programs\t1=\(one) 2=\(one)",
            "programs\t0=\(one) 2=\(two)", "programs\t1=\(one) 2=\(parent)",
            "programs\t1=\(one) 2=NO", "programs 1=\(one)", "programs\t\(one) \(two)",
            "programs\t1=\(one) 02=\(two)", "programs\t1=\(one) 2=\(two)\tdisabled"
        ] {
            XCTAssertNil(try scan(definition, installed), definition)
        }
    }
}

final class NTTransitionProof: XCTestCase {
    typealias Stamp = SelectiveProfileUpdate.ParsedHostStamp
    let game = "010085500130A000"
    let old = String(repeating: "1", count: 64)
    let new = String(repeating: "2", count: 64)
    let path = "derived-nxnative/.nt-host-stamp"
    private var item: String { "games/\(game)/game.tsv" }

    private func recipe(_ digest: String, extra: String = "") -> Stamp? {
        let upstream = String(repeating: "a", count: 40)
        let text = "upstream=\(upstream)\nlayer=nt-host-v1\npatch sample.json sha256=\(old)\npayload \(item) sha256=\(digest)\n" + extra
        return Stamp.parse(data: Data(text.utf8))
    }

    func testDuplicateAndMalformedStamps() throws {
        XCTAssertNotNil(recipe(old))
        XCTAssertNil(recipe(old, extra: "patch sample.json sha256=\(old)\n"))
        XCTAssertNil(recipe(old, extra: "payload \(item) sha256=\(new)\n"))
        XCTAssertNil(recipe(new + "0"))
        XCTAssertNil(recipe(old, extra: "unknown shared sha256=\(new)"))
        for key in ["header \(item)", "payload games/../\(item)", "payload \(item).bak",
                    "payload games/010085500130a000/game.tsv"] {
            XCTAssertNil(SelectiveProfileUpdate.singleGameProfilePayloadTID(fromStampKey: key))
        }
    }

    func testScopeIncludesOnlyMatchingInputAndOutputPlusNonRuntimeTests() throws {
        let previous = try XCTUnwrap(recipe(old)), current = try XCTUnwrap(recipe(new))
        let input = "nt-host/" + item, output = "derived-nxnative/dm/" + item
        let shared = "derived-nxnative/dm/host/loader.c"
        let first = [path: old, input: old, output: old, shared: old]
        let second = [path: new, input: new, output: new, shared: old, "nt-host/tests/test_profile.py": new]
        func accepts(_ other: [String: String]) -> Bool {
            SelectiveProfileUpdate.profileOnlyChanges(old: first, new: other, previous: previous,
                                                       current: current, tids: [game])
        }
        XCTAssertTrue(accepts(second))
        for key in [path, input, output, shared] {
            var removed = second
            removed[key] = nil
            XCTAssertFalse(accepts(removed))
        }
        for key in ["nt-host/apply_nt_host.py", "nt-host/tests/not_a_test.py", "nt-host/tests/test_a.py/bin",
                    "derived-nxnative/dm/games/other/game.tsv", shared, input, output] {
            var other = second
            other[key] = String(repeating: "e", count: 64)
            XCTAssertFalse(accepts(other))
        }
    }
}
