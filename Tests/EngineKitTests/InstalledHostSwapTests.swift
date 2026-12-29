import Darwin
import Foundation
import XCTest
@testable import NativeTactics

final class InstalledHostSwapTests: XCTestCase {
    private typealias Lease = InstalledLibraryLease
    private static let key = "NT_TEST_HOST_SWAP_CHILD"
    private let fm = FileManager.default
    private enum Fault: Error { case isolation }

    // swapHost unconditionally takes a lock under Paths.support. Give precisely
    // this invocation its own process and data root, without changing global env.
    func testSwapHostReadersAndRenamedDirectories() throws {
        if let id = ProcessInfo.processInfo.environment[Self.key] {
            try worker(id)
            return
        }
        // A missing child environment must never spawn another copy.
        guard !URL(fileURLWithPath: fm.currentDirectoryPath).lastPathComponent.hasPrefix("hostswap-") else {
            throw Fault.isolation
        }
        let id = UUID().uuidString
        let folder = fm.temporaryDirectory.appendingPathComponent("hostswap-\(id).noindex", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let resolved = try XCTUnwrap(realpath(folder.path, nil))
        defer { free(resolved) }
        let root = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
        let identity = try directoryID(root)
        defer {
            if (try? directoryID(root)) == identity { try? fm.removeItem(at: root) }
            else { XCTFail("Fixture root changed") }
        }
        let temp = root.appendingPathComponent("tmp", isDirectory: true)
        try mkdirPrivate(temp)
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        child.arguments = ["xctest", "-XCTest",
                           "EngineKitTests.InstalledHostSwapTests/testSwapHostReadersAndRenamedDirectories",
                           Bundle(for: Self.self).bundleURL.path]
        child.currentDirectoryURL = root
        var env = ProcessInfo.processInfo.environment.filter {
            ["PATH", "LANG", "DEVELOPER_DIR", "DYLD_FRAMEWORK_PATH", "DYLD_LIBRARY_PATH"].contains($0.key)
        }
        env[Self.key] = id
        env["TMPDIR"] = temp.path
        env["NT_DATA_DIR"] = root.appendingPathComponent("support").path
        env["NATIVETACTICS_CLOUD_DIR"] = root.appendingPathComponent("cloud").path
        child.environment = env
        child.standardInput = FileHandle.nullDevice
        let log = root.appendingPathComponent("child.txt")
        try Data().write(to: log, options: .withoutOverwriting)
        let stream = try FileHandle(forWritingTo: log)
        defer { try? stream.close() }
        child.standardOutput = stream
        child.standardError = stream
        try child.run()
        child.waitUntilExit()
        guard child.terminationReason == .exit, child.terminationStatus == 0,
              (try? Data(contentsOf: root.appendingPathComponent("done"))) == Data(id.utf8) else {
            let tail = String(decoding: try Data(contentsOf: log).suffix(1400), as: UTF8.self)
            XCTFail("Isolated host swap failed (\(child.terminationStatus)) \(tail)")
            return
        }
    }

    private func mkdirPrivate(_ url: URL) throws {
        guard mkdir(url.path, 0o700) == 0 else { throw Fault.isolation }
    }

    private func directoryID(_ url: URL) throws -> InstalledExchange.Identity {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW_ANY)
        guard fd >= 0 else { throw Fault.isolation }
        defer { close(fd) }
        return try InstalledExchange.Identity.directory(fd)
    }

    private func worker(_ id: String) throws {
        let root = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
        let support = root.appendingPathComponent("support", isDirectory: true)
        let cloud = root.appendingPathComponent("cloud", isDirectory: true)
        let env = ProcessInfo.processInfo.environment
        guard UUID(uuidString: id)?.uuidString == id, root.lastPathComponent == "hostswap-\(id).noindex",
              let tmp = env["TMPDIR"], URL(fileURLWithPath: tmp).path == root.appendingPathComponent("tmp").path,
              env["NT_DATA_DIR"] == support.path, Paths.envSupport == support.path,
              env["NATIVETACTICS_CLOUD_DIR"] == cloud.path,
              case .envOverride(let selected) = Paths.mode, selected.path == support.path else {
            throw Fault.isolation
        }
        _ = try directoryID(root)
        try mkdirPrivate(support)
        try mkdirPrivate(cloud)
        var hostPassed = false
        try SelfTest.checkFastHostCompatibility(in: root.resolvingSymlinksInPath()) { name, success in
            XCTAssertTrue(success, name)
            if name == "verified host replacement advances only the host revision" { hostPassed = success }
        }
        XCTAssertTrue(hostPassed)
        let app = root.appendingPathComponent("Fixture.app", isDirectory: true)
        try mkdirPrivate(app)
        let direct = try FastHostUpdater.writerURL(app)
        XCTAssertEqual(direct.path, app.resolvingSymlinksInPath().path)
        XCTAssertEqual(try InstalledPlayLease.canonical(direct.path).path, app.path)
        let link = root.appendingPathComponent("Other.app")
        try fm.createSymbolicLink(at: link, withDestinationURL: app)
        XCTAssertThrowsError(try FastHostUpdater.writerURL(link))
        try fm.removeItem(at: link)
        XCTAssertThrowsError(try FastHostUpdater.writerURL(link))
        func write(_ url: URL, _ text: String) throws {
            try Data(text.utf8).write(to: url.appendingPathComponent("host.txt"))
        }
        func read(_ url: URL) throws -> String {
            try String(contentsOf: url.appendingPathComponent("host.txt"), encoding: .utf8)
        }
        try write(app, "old")
        let initial = try Lease.hostIdentity(at: app)
        func rejectWhileReading() throws {
            var prepared = false, reachedCommit = false
            XCTAssertThrowsError(try Lease.swapHost(at: app, expected: initial, canReplace: {
                reachedCommit = true
                return true
            }) { copy in
                try write(copy, "new")
                prepared = true
            })
            XCTAssertTrue(prepared)
            XCTAssertFalse(reachedCommit)
            XCTAssertEqual(try directoryID(app), initial)
            XCTAssertEqual(try read(app), "old")
            XCTAssertFalse(try fm.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix(".nt-fast-update-") })
        }
        do {
            let play = try InstalledPlayLease(reading: app.path)
            defer { withExtendedLifetime(play) {} }
            try rejectWhileReading()
            try play.verify(app.path)
        }
        do {
            let build = try Lease(reading: app)
            defer { withExtendedLifetime(build) {} }
            try rejectWhileReading()
            try build.check()
        }

        // A positive control rules out an unrelated error in the staging or lock path.
        var staged: URL?
        var protected = false
        try Lease.swapHost(at: app, expected: initial, canReplace: {
            guard let staged else { return false }
            protected = [app, staged].allSatisfy {
                (try? InstalledPlayLease(reading: $0.path)) == nil && (try? Lease(reading: $0)) == nil
            }
            return protected
        }) { copy in
            staged = copy
            try write(copy, "new")
        }
        XCTAssertTrue(protected)
        XCTAssertEqual(try read(app), "new")
        let current = try Lease.hostIdentity(at: app)
        XCTAssertNotEqual(current, initial)
        XCTAssertTrue(try InstalledPlayLease(reading: app.path).matches(app.path))
        XCTAssertThrowsError(try Lease.swapHost(at: app, expected: initial, canReplace: { true }) { _ in
            XCTFail("Stale approval reached preparation")
        })

        // Identical bytes under a replacement name must not authorize the swap.
        let displaced = root.appendingPathComponent("Original.app", isDirectory: true)
        var replacement: InstalledExchange.Identity?
        XCTAssertThrowsError(try Lease.swapHost(at: app, expected: current, canReplace: {
            do {
                try self.fm.moveItem(at: app, to: displaced)
                try self.mkdirPrivate(app)
                try write(app, "new")
                replacement = try self.directoryID(app)
                return true
            } catch {
                XCTFail("Could not replace the test name: \(error)")
                return false
            }
        }) { try write($0, "unauthorized") })
        let different = try XCTUnwrap(replacement)
        XCTAssertNotEqual(different, current)
        XCTAssertEqual(try directoryID(app), different)
        XCTAssertEqual(try directoryID(displaced), current)
        XCTAssertEqual(try read(app), "new")
        XCTAssertEqual(try read(displaced), "new")

        // A foreign staging tree must not be deleted on failure.
        var other: URL?
        XCTAssertThrowsError(try Lease.swapHost(at: app, expected: different, canReplace: {
            XCTFail("Substituted candidate reached commit")
            return true
        }) { copy in
            try self.fm.moveItem(at: copy, to: root.appendingPathComponent("Detached.app"))
            try self.mkdirPrivate(copy)
            try write(copy, "foreign")
            other = copy
        })
        XCTAssertEqual(try read(XCTUnwrap(other)), "foreign")
        XCTAssertEqual(try directoryID(app), different)
        XCTAssertEqual(try read(app), "new")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: support.path), ["cloud-sync.lock"])
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: cloud.path).isEmpty)
        try Data(id.utf8).write(to: root.appendingPathComponent("done"), options: .withoutOverwriting)
    }
}
