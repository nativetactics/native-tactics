import Foundation
import XCTest
@testable import NativeTactics

final class NTBatchFreshness: XCTestCase {
    private let fm = FileManager.default
    private let header = "dm/gfx/nvn/dmsh_chain.h"
    private let first = "111111111111", second = "222222222222"

    @discardableResult
    private func git(_ repo: URL, _ args: String...) throws -> String {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", repo.path, "-c", "user.name=Test", "-c", "user.email=test@example.invalid"] + args
        p.environment = ["PATH": "/usr/bin:/bin", "HOME": repo.deletingLastPathComponent().path,
                         "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_OPTIONAL_LOCKS": "0",
                         "GIT_ALLOW_PROTOCOL": "file", "GIT_TERMINAL_PROMPT": "0", "LC_ALL": "C",
                         "GIT_AUTHOR_DATE": "1700000000 +0000", "GIT_COMMITTER_DATE": "1700000000 +0000"]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = pipe
        p.standardError = pipe
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard p.terminationReason == .exit && p.terminationStatus == 0 else {
            throw NSError(domain: "NTBatchFreshness", code: Int(p.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: "\(args): \(text)"])
        }
        return text
    }

    private func write(_ file: URL, _ text: String) throws {
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    private func chain(_ value: String) -> String { "#define DMSH_CHAIN \"\(value)\"\n" }

    private func fixture(_ path: URL? = nil, label: String = "base", linked: Bool = false) throws -> URL {
        let repo: URL
        if let path { repo = path } else {
            let tmp = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("nt-fresh-\(UUID())", isDirectory: true)
            try fm.createDirectory(at: tmp, withIntermediateDirectories: false)
            addTeardownBlock { try FileManager.default.removeItem(at: tmp) }
            repo = tmp.appendingPathComponent("repo", isDirectory: true)
        }
        try fm.createDirectory(at: repo, withIntermediateDirectories: false)
        try git(repo, "init", "-q", "--object-format=sha1", "-b", "main")
        try write(repo.appendingPathComponent("tracked"), label)
        let h = repo.appendingPathComponent(header)
        if linked {
            let target = repo.deletingLastPathComponent().appendingPathComponent("target.h")
            try write(target, chain(first))
            try fm.createDirectory(at: h.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: h, withDestinationURL: target)
        } else { try write(h, chain(first)) }
        try git(repo, "add", ".")
        try git(repo, "commit", "-qm", label)
        return repo
    }

    private func checkDirty(_ repo: URL, file: URL) throws {
        let s = EngineUpdateBatchSession(), data = try Data(contentsOf: file)
        let head = try XCTUnwrap(s.captureAndChain(at: repo)?.source.revision)
        try write(file, "unstaged without touching the parent index")
        XCTAssertFalse(try git(repo, "status", "--porcelain=v1", "--untracked-files=no", "--ignore-submodules=none").isEmpty)
        XCTAssertNil(s.captureAndChain(at: repo))
        try data.write(to: file)
        XCTAssertEqual(s.captureAndChain(at: repo)?.source.revision, head)
    }

    func testUnstagedFileAndRecovery() throws {
        let r = try fixture()
        try checkDirty(r, file: r.appendingPathComponent("tracked"))
    }

    func testDirtySubmoduleAndRecovery() throws {
        let r = try fixture()
        let child = try fixture(r.appendingPathComponent("sub", isDirectory: true), label: "child")
        try write(r.appendingPathComponent(".gitmodules"), "[submodule \"sub\"]\n\tpath = sub\n\turl = ./sub\n")
        try git(r, "add", ".gitmodules")
        try git(r, "update-index", "--add", "--cacheinfo", "160000", git(child, "rev-parse", "HEAD"), "sub")
        try git(r, "commit", "-qm", "gitlink")
        try checkDirty(r, file: child.appendingPathComponent("tracked"))
    }

    func testHeadMovesInCommonDirWithoutIndexOrTreeChange() throws {
        let r = try fixture(), s = EngineUpdateBatchSession()
        // One checkout. Keep its HEAD and index private, with refs and objects in commondir.
        let local = r.appendingPathComponent(".git"), common = r.deletingLastPathComponent().appendingPathComponent("common")
        try fm.createDirectory(at: common, withIntermediateDirectories: false)
        for name in ["objects", "refs", "config"] {
            try fm.moveItem(at: local.appendingPathComponent(name), to: common.appendingPathComponent(name))
        }
        try write(local.appendingPathComponent("commondir"), common.path + "\n")
        let old = try git(r, "rev-parse", "HEAD")
        let next = try git(r, "commit-tree", "HEAD^{tree}", "-p", old, "-m", "same tree")
        XCTAssertEqual(s.captureAndChain(at: r)?.source.revision, old)
        try git(r, "update-ref", "HEAD", next, old)
        XCTAssertEqual(EngineBuildSource.capture(at: r)?.revision, next)
        XCTAssertEqual(s.captureAndChain(at: r)?.source.revision, next)
        try git(r, "update-ref", "HEAD", old, next)
        XCTAssertEqual(s.captureAndChain(at: r)?.source.revision, old)
    }

    func testChainSymlinkTargetChangesAndRecoversFromReadError() throws {
        let r = try fixture(linked: true), s = EngineUpdateBatchSession()
        let target = r.deletingLastPathComponent().appendingPathComponent("target.h")
        XCTAssertEqual(s.captureAndChain(at: r)?.expectedChain, first)
        try write(target, chain(second))
        XCTAssertEqual(s.captureAndChain(at: r)?.expectedChain, second)
        try fm.removeItem(at: target)
        XCTAssertNil(s.captureAndChain(at: r)?.expectedChain)
        let cold = EngineUpdateBatchSession()
        XCTAssertNil(cold.captureAndChain(at: r)?.expectedChain)
        try write(target, chain(first))
        XCTAssertEqual(cold.captureAndChain(at: r)?.expectedChain, first)
        XCTAssertEqual(s.captureAndChain(at: r)?.expectedChain, first)
    }

    func testShortSHAIsRevalidatedWhenNewLooseObjectMakesItAmbiguous() throws {
        let r = try fixture(), s = EngineUpdateBatchSession()
        let tree = try git(r, "hash-object", "-t", "tree", "-w", "--stdin")
        let file = r.deletingLastPathComponent().appendingPathComponent("object")
        func insert(_ n: Int) throws -> String {
            let who = "Test <test@example.invalid> 1700000000 +0000"
            try write(file, "tree \(tree)\nauthor \(who)\ncommitter \(who)\n\nfixture-\(n)\n")
            return try git(r, "hash-object", "-w", "-t", "commit", file.path)
        }
        let a = try insert(2785), prefix = "3fae8bb"
        XCTAssertTrue(a.hasPrefix(prefix))
        XCTAssertNotNil(s.captureAndChain(at: r))
        XCTAssertEqual(s.resolve(prefix, in: r), a)
        let b = try insert(40047)
        XCTAssertTrue(b.hasPrefix(prefix) && a != b)
        XCTAssertNil(EngineBuildSource.resolve(prefix, in: r))
        XCTAssertNil(s.resolve(prefix, in: r))
        XCTAssertEqual(s.resolve(a, in: r), a)
    }

    private func checkPairs(_ s: EngineUpdateBatchSession, _ r: URL, _ a: String, _ b: String, valid: Bool) {
        XCTAssertEqual(s.resolve(a, in: r), valid ? a : nil)
        XCTAssertEqual(s.isAncestor(a, of: b, in: r), valid)
        XCTAssertEqual(s.diffPaths(from: a, to: b, in: r), valid ? ["tracked"] : nil)
        let args = ["log", "--name-only", "--date=short", "--pretty=format:\u{1E}%h\u{1F}%ad\u{1F}%s"]
        let log = s.parsedLog(from: a, to: b, in: r, historyArgs: args, parse: EngineUpdateChecker.parseGitLog)
        XCTAssertEqual(log?.map(\.subject), valid ? ["next"] : nil)
    }

    func testRepositoryReplacementAtSamePathDropsOldObjectsAndPairs() throws {
        let r = try fixture(), s = EngineUpdateBatchSession()
        let a = try git(r, "rev-parse", "HEAD")
        try write(r.appendingPathComponent("tracked"), "new text")
        try git(r, "commit", "-qam", "next")
        let b = try git(r, "rev-parse", "HEAD")
        XCTAssertEqual(s.captureAndChain(at: r)?.source.revision, b)
        checkPairs(s, r, a, b, valid: true)
        try fm.moveItem(at: r, to: r.deletingLastPathComponent().appendingPathComponent("retired"))
        _ = try fixture(r, label: "replacement")
        XCTAssertEqual(s.captureAndChain(at: r)?.source.revision, try git(r, "rev-parse", "HEAD"))
        checkPairs(s, r, a, b, valid: false)
    }

    func testShallowBoundaryChangesWhileHeadIsUnchanged() throws {
        let r = try fixture(), s = EngineUpdateBatchSession()
        let old = try git(r, "rev-parse", "HEAD")
        try write(r.appendingPathComponent("tracked"), "new")
        try git(r, "commit", "-qam", "new")
        let current = try git(r, "rev-parse", "HEAD")
        let shallow = r.appendingPathComponent(".git/shallow")
        try write(shallow, current + "\n")
        XCTAssertEqual(s.captureAndChain(at: r)?.source.revision, current)
        XCTAssertFalse(s.isAncestor(old, of: current, in: r))
        XCTAssertEqual(s.captureAndChain(at: r)?.source.revision, current)
        XCTAssertEqual(s.metrics.captureCacheHits, 1)
        try fm.removeItem(at: shallow)
        XCTAssertEqual(s.captureAndChain(at: r)?.source.revision, current)
        XCTAssertTrue(s.isAncestor(old, of: current, in: r))
    }

    func testTransientGitFailureDoesNotPoisonNextCheck() throws {
        let r = try fixture(), s = EngineUpdateBatchSession()
        let a = try git(r, "rev-parse", "HEAD")
        try write(r.appendingPathComponent("tracked"), "next")
        try git(r, "commit", "-qam", "next")
        let b = try git(r, "rev-parse", "HEAD")
        XCTAssertEqual(s.captureAndChain(at: r)?.source.revision, b)
        let config = r.appendingPathComponent(".git/config"), data = try Data(contentsOf: config)
        try write(config, "[invalid section\n")
        XCTAssertNil(EngineBuildSource.capture(at: r))
        XCTAssertNil(s.captureAndChain(at: r))
        checkPairs(s, r, a, b, valid: false)
        try data.write(to: config)
        checkPairs(s, r, a, b, valid: true)
        XCTAssertEqual(s.captureAndChain(at: r)?.source.revision, b)
    }
}
