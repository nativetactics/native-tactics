import Darwin
import Foundation

import XCTest
@testable import NativeTactics

// Isolated test process. Both provider roots are private disposable directories.
private enum CloudPassFixture {
    typealias Context = CloudSync.SyncContext
    enum Change: String, CaseIterable { case activity, replace, legacyReplace }
    struct Trace: Codable {
        let secondRejected, bridgeRejected, firstUnchanged, secondUnchanged, indexUnchanged: Bool
        let date, seconds, count: Int
        let hidden, synced, favorite: Bool
    }
    enum Failure: Error { case isolation, context, firstPass, localEdit, result }

    static func run(_ change: Change) throws -> Trace {
        let fm = FileManager.default
        let env = ProcessInfo.processInfo.environment
        let home = fm.homeDirectoryForCurrentUser
        // A portable path relative to the test process home round-trips with no special case.
        guard home.isFileURL, home.path != "/" else { throw Failure.isolation }
        let box = home.appendingPathComponent(".nt-pass-\(UUID().uuidString).noindex", isDirectory:true)
        func dir(_ u: URL) throws {
            try fm.createDirectory(at:u, withIntermediateDirectories:false, attributes:[.posixPermissions:0o700])
        }
        try dir(box)
        defer { try? fm.removeItem(at:box) }
        let support = box.appendingPathComponent("support")
        let games = box.appendingPathComponent("fixtures")
        try dir(support)
        try dir(games)
        let settings = ["NT_DATA_DIR":support.path, "NATIVETACTICS_LIBRARY_ROOTS":games.path,
                        "NATIVETACTICS_CLOUD_DIR":box.appendingPathComponent("absent").path,
                        "NATIVETACTICS_CLOUDSTORAGE_DIR":box.appendingPathComponent("offline").path]
        defer {
            for key in settings.keys {
                if let old = env[key] { setenv(key,old,1) } else { unsetenv(key) }
            }
        }
        for (k,v) in settings where setenv(k,v,1) != 0 { throw Failure.isolation }
        guard Paths.envSupport == support.path, Paths.support.path == support.path,
              LibraryIndex.url.deletingLastPathComponent().path == support.path,
              LibraryIndex.roots.map(\.path) == [games.path],
              CloudSync.envCloudDir == settings["NATIVETACTICS_CLOUD_DIR"] else { throw Failure.isolation }

        func openRoot(_ p: CloudProvider) throws -> Context {
            let root = box.appendingPathComponent(p.rawValue)
            try dir(root)
            let fd = open(root.path,O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard fd >= 0 else { throw Failure.context }
            do {
                let s = CloudStatus(enabled:true,provider:p)
                let ctx = Context(status:s,provider:p,root:root,rootFD:fd,rootID:try RootIdentity.ofFD(fd),
                                  scopeKey:CloudSync.scopeKey(root,s),isCanonicalDefaultICloud:false)
                try ctx.verifyRoot()
                return ctx
            } catch { close(fd); throw error }
        }
        let a = try openRoot(.icloud)
        defer { close(a.rootFD) }
        let b = try openRoot(.googleDrive)
        defer { close(b.rootFD) }
        guard a.rootID != b.rootID, a.scopeKey != b.scopeKey else { throw Failure.context }
        func file(_ c:Context) -> URL { c.root.appendingPathComponent("library.json") }
        func row(_ key:String, _ seconds:Double) -> LibraryEntry {
            LibraryEntry(path:games.appendingPathComponent(key+".app").path, title:key,
                         bundleID:"local.nativetactics.fixture."+key, titleID:nil, engine:"macnativegames",
                         addedAt:Date(timeIntervalSince1970:10), lastPlayed:Date(timeIntervalSince1970:seconds))
        }
        var x = row("X",100)
        x.localCardID = change == .legacyReplace ? nil : UUID()
        x.playTimeSeconds = 80
        x.favorite = true
        let first = row("First",50), second = row("Second",60)
        var stale = row("X",300)
        stale.hidden = true
        for e in [x,first,second] {
            guard let p = CloudSync.portable(e)["path"] as? String,
                  (p as NSString).expandingTildeInPath == e.path else { throw Failure.isolation }
        }
        try LibraryIndex.save([x])
        try CloudSync.json([CloudSync.portable(first)]).write(to:file(a),options:.atomic)
        let bInitial = try CloudSync.json([second,first,stale].map(CloudSync.portable))
        try bInitial.write(to:file(b),options:.atomic)

        let state = CloudSync.LibraryPass()
        func pass(_ c:Context, _ direction:String) throws -> Bool {
            do {
                try CloudSync.library(direction:direction,ctx:c,pass:state)
                return false
            } catch CloudError.changed { return true }
        }
        guard try !pass(a,"auto") else { throw Failure.firstPass }
        let aWritten = try Data(contentsOf:file(a))
        let imported = try LibraryIndex.load()
        guard imported.count == 2, let firstID = imported.first(where: { $0.bundleID == first.bundleID })?.localCardID,
              let original = imported.first(where: { $0.bundleID == x.bundleID }),
              original.cloudSynced != true, original.localCardID == x.localCardID else { throw Failure.firstPass }
        if change == .activity {
            var next = imported
            guard let i = next.firstIndex(where:{ $0.bundleID == x.bundleID }) else { throw Failure.localEdit }
            next[i].addSession(seconds:15,endedAt:Date(timeIntervalSince1970:400))
            try LibraryIndex.save(next)
        } else {
            // A exported X but did not import X. A full scan can therefore really remove X.
            let prior = try LibraryIndex.scan()
            guard prior.count == 1, prior[0].localCardID == firstID else { throw Failure.localEdit }
            let contents = URL(fileURLWithPath:x.path).appendingPathComponent("Contents")
            try fm.createDirectory(at:contents,withIntermediateDirectories:true)
            let info = ["CFBundleIdentifier":x.bundleID,"CFBundleExecutable":"NativeTactics","CFBundleName":x.title]
            try PropertyListSerialization.data(fromPropertyList:info,format:.xml,options:0)
                .write(to:contents.appendingPathComponent("Info.plist"),options:.atomic)
            try LibraryIndex.add(x.path)
        }
        let before = try LibraryIndex.load()
        guard let current = before.first(where:{ $0.bundleID == x.bundleID }), current.localCardID != nil,
              (current.localCardID == x.localCardID) == (change == .activity) else { throw Failure.localEdit }
        let index = try Data(contentsOf:LibraryIndex.url)
        let bFailed = try pass(b,"auto")
        if bFailed {
            guard try Data(contentsOf:LibraryIndex.url) == index, try Data(contentsOf:file(b)) == bInitial else {
                throw Failure.result
            }
        }
        // A succeeded, so the real multi-provider branch attempts its final push even if B failed.
        let bridgeFailed = try pass(a,"push")
        let final = try LibraryIndex.load()
        guard final.first(where:{ $0.bundleID == first.bundleID })?.localCardID == firstID,
              let result = final.first(where:{ $0.bundleID == x.bundleID }), result.localCardID == current.localCardID
        else { throw Failure.result }
        let finalA = try Data(contentsOf:file(a)), finalB = try Data(contentsOf:file(b))
        for bytes in [aWritten,finalA,finalB] {
            guard let payload = try JSONSerialization.jsonObject(with:bytes) as? [[String:Any]],
                  payload.allSatisfy({ $0["localCardID"] == nil && $0["playTimeSeconds"] == nil && $0["favorite"] == nil })
            else { throw Failure.result }
        }
        if !bFailed && !bridgeFailed {
            guard finalA == finalB, final.count == 3 else { throw Failure.result }
        }
        return Trace(secondRejected:bFailed,bridgeRejected:bridgeFailed,firstUnchanged:aWritten == finalA,
                     secondUnchanged:bInitial == finalB,indexUnchanged:try Data(contentsOf:LibraryIndex.url) == index,
                     date:Int(result.lastPlayed?.timeIntervalSince1970 ?? 0),seconds:Int(result.playTimeSeconds ?? 0),
                     count:final.count,hidden:result.hidden,synced:result.cloudSynced == true,favorite:result.isFavorite)
    }
}

final class CloudPassScopeTests: XCTestCase {
    func testOwnRowsAndLocalActivitySurviveBridge() throws {
        let r = try CloudPassFixture.run(.activity)
        XCTAssertFalse(r.secondRejected || r.bridgeRejected)
        XCTAssertEqual(r.count,3)
        XCTAssertEqual(r.date,400)
        XCTAssertEqual(r.seconds,95)
        XCTAssertTrue(r.favorite)
    }
    func testReplacementRejectsSecondImportAndStaleBridge() throws {
        for change in [CloudPassFixture.Change.replace,.legacyReplace] {
            let r = try CloudPassFixture.run(change)
            XCTAssertTrue(r.secondRejected && r.bridgeRejected)
            XCTAssertTrue(r.firstUnchanged && r.secondUnchanged && r.indexUnchanged)
            XCTAssertEqual(r.count,2)
            XCTAssertEqual(r.date,0)
            XCTAssertFalse(r.hidden || r.synced)
        }
    }
}
