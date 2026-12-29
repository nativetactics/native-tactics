import XCTest
import Foundation
@testable import NativeTactics

final class InstalledFinalizationTests: XCTestCase {
    typealias Gate = InstalledRebuild.Finalization
    private func origin(_ patch: String = "7", _ commit: String = "a", _ folder: String = "overlay") -> EngineBuildSource {
        EngineBuildSource(repo: URL(fileURLWithPath: "/sample/tree"), root: URL(fileURLWithPath: "/sample/" + folder),
                          revision: String(repeating: commit, count: 40), patchRecipe: String(repeating: patch, count: 64))
    }

    func testMissingSourceAndUnexpectedSelection() throws {
        XCTAssertThrowsError(try Gate(nil))
        XCTAssertThrowsError(try Gate(nil, expected: origin()))
        for candidate in [origin("8"), origin("7", "c"), origin("7", "a", "moved")] {
            XCTAssertThrowsError(try Gate(candidate, expected: origin()))
        }
        let started = try Gate(origin(), expected: origin())
        XCTAssertThrowsError(try started.requirePublish { _ in self.origin() })
    }

    func testMustMatchBothSidesOfReceiptAndRecheckBeforePublish() throws {
        let good = origin(), other = origin("9", "2")
        for bit in 0...3 {
            for absent in [false, true] {
                var proof = try Gate(good)
                var values: [String?] = [good.revision, good.revision, good.patchRecipe, good.patchRecipe]
                values[bit] = absent ? nil : (bit < 2 ? other.revision : other.patchRecipe)
                XCTAssertThrowsError(try proof.record(host: values[0], guest: values[1],
                                                      hostRecipe: values[2], guestRecipe: values[3]))
                XCTAssertThrowsError(try proof.requirePublish { _ in good })
            }
        }
        var proof = try Gate(good)
        try proof.record(host: good.revision, guest: good.revision, hostRecipe: good.patchRecipe, guestRecipe: good.patchRecipe)
        XCTAssertThrowsError(try proof.record(host: good.revision, guest: good.revision,
                                              hostRecipe: good.patchRecipe, guestRecipe: good.patchRecipe))
        try proof.requirePublish { XCTAssertEqual($0, good.root); return good }
        for changed in [nil, origin("9"), origin("7", "2"), origin("7", "a", "other")] {
            XCTAssertThrowsError(try proof.requirePublish { _ in changed })
        }
    }

    func testBundledReceiptIsNotAReceiptForANamedKit() throws {
        let bundled=origin()
        let id=String(repeating:"9",count:64)
        let repo=EngineLocator.baseRoot.appendingPathComponent("Kits/\(id)/upstream-nxnative",isDirectory:true)
        let kit=EngineBuildSource(repo:repo,root:repo,revision:bundled.revision,patchRecipe:bundled.patchRecipe)
        for value in [bundled,kit] {
            var proof=try Gate(value)
            func record(_ candidate:String?) throws {
                try proof.record(host:value.revision,guest:value.revision,
                                 hostRecipe:value.patchRecipe,guestRecipe:value.patchRecipe,kitID:candidate)
            }
            XCTAssertThrowsError(try record(String(repeating:"f",count:64)))
            XCTAssertThrowsError(try record(value==kit ? nil : id))
            XCTAssertThrowsError(try proof.requirePublish { _ in value })
            try record(value==kit ? id : nil)
            try proof.requirePublish { _ in value }
        }
    }

    func testRepatchAndSourceUpdateMustExcludeBuilds() throws {
        let fm=FileManager.default
        let base=fm.temporaryDirectory.appendingPathComponent("lease-" + UUID().uuidString,isDirectory:true)
        let trust=EngineKit.Trust(publicKey:Data(),launcherVersion:"0.4.39")
        let store=EngineKitStore(base:base,trust:trust,bundledLayer:nil)
        let upstream=base.appendingPathComponent("upstream-nxnative",isDirectory:true)
        let derived=base.appendingPathComponent("derived-nxnative",isDirectory:true)
        let kit=base.appendingPathComponent("Kits/"+String(repeating:"1",count:64)+"/upstream-nxnative")
        defer { try? fm.removeItem(at:base) }
        do {
            let first=try XCTUnwrap(store.maintenanceLease(for:upstream))
            defer { withExtendedLifetime(first) {} }
            XCTAssertThrowsError(try store.buildLease(for:derived))
            XCTAssertThrowsError(try store.maintenanceLease(for:upstream))
            XCTAssertTrue(try store.maintenanceLease(for:derived,using:first) === first)
            XCTAssertThrowsError(try store.maintenanceLease(for:kit,using:first))
        }
        do {
            let a=try XCTUnwrap(store.buildLease(for:upstream))
            let b=try XCTUnwrap(store.buildLease(for:derived))
            defer { withExtendedLifetime((a,b)) {} }
            XCTAssertThrowsError(try store.maintenanceLease(for:derived))
            XCTAssertThrowsError(try store.maintenanceLease(for:upstream))
        }
        XCTAssertNotNil(try store.maintenanceLease(for:derived))
        XCTAssertThrowsError(try store.maintenanceLease(for:kit))
        try fm.createSymbolicLink(at:upstream,withDestinationURL:base)
        XCTAssertThrowsError(try store.maintenanceLease(for:upstream))
    }

    private func maintenanceFixture(_ body:(EngineKitStore, EngineKitStore.Context, URL) throws -> Void) throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("engine-switch-"+UUID().uuidString, isDirectory:true)
        try fm.createDirectory(at:root,withIntermediateDirectories:false)
        defer { try? fm.removeItem(at:root) }
        let base = root.appendingPathComponent("A",isDirectory:true)
        let store = EngineKitStore(base:base,trust:EngineKit.Trust(publicKey:Data(),launcherVersion:"0.4.39"),bundledLayer:nil)
        try body(store,.init(base:base,configured:nil),base.appendingPathComponent("upstream-nxnative",isDirectory:true))
    }

    func testSwitchBeforeWriterDoesNotCreateOrFallBackToExternal() throws {
        try maintenanceFixture { store, context, upstream in
            let other = EngineKitStore.Context(base:store.base.deletingLastPathComponent().appendingPathComponent("B"),configured:nil)
            let plan = try EngineKitStore.Maintenance(store:store, context:context, upstream:upstream, allowExternalRepair:true)
            XCTAssertThrowsError(try plan.acquire(in:other))
            XCTAssertThrowsError(try EngineKitStore.Maintenance(store:store, context:other, upstream:upstream))
            XCTAssertThrowsError(try plan.acquire(in:.init(base:context.base,configured:upstream.path)))
            XCTAssertFalse(FileManager.default.fileExists(atPath:store.base.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath:other.base.path))
        }
    }

    func testFirstInstallHoldsSameWriterThroughPublication() throws {
        try maintenanceFixture { store, context, upstream in
            let plan = try EngineKitStore.Maintenance(store:store, context:context, upstream:upstream)
            let writer = try plan.acquire(in:context)
            XCTAssertTrue(plan.valid(writer, in:context))
            XCTAssertThrowsError(try store.buildLease(for:plan.derived))
            XCTAssertThrowsError(try store.maintenanceLease(for:upstream))
            let next = EngineKitStore.Context(base:context.base.deletingLastPathComponent().appendingPathComponent("B"),configured:nil)
            XCTAssertFalse(plan.valid(writer, in:next))
            XCTAssertFalse(plan.valid(writer, in:.init(base:context.base,configured:"/other")))
            let fm = FileManager.default
            try fm.createSymbolicLink(at:plan.derived,withDestinationURL:store.base)
            XCTAssertFalse(plan.valid(writer, in:context))
            try fm.removeItem(at:plan.derived)
            XCTAssertTrue(plan.valid(writer, in:context))
            let lock = store.base.appendingPathComponent(".engine-update.lock")
            try fm.moveItem(at:lock,to:lock.appendingPathExtension("old"))
            try Data().write(to:lock)
            XCTAssertFalse(plan.valid(writer, in:context))
        }
    }

    func testUnexpectedSourceAndSignedKitCannotSelectManagedOutput() throws {
        try maintenanceFixture { store, context, upstream in
            for path in ["other","derived-nxnative","Kits/"+String(repeating:"0",count:64)+"/upstream-nxnative"] {
                let source = store.base.appendingPathComponent(path,isDirectory:true)
                XCTAssertThrowsError(try EngineKitStore.Maintenance(store:store,context:context,upstream:source,allowExternalRepair:true))
            }
            let fm = FileManager.default
            try fm.createDirectory(at:upstream,withIntermediateDirectories:true)
            let link = store.base.deletingLastPathComponent().appendingPathComponent("alias",isDirectory:true)
            try fm.createSymbolicLink(at:link,withDestinationURL:store.base)
            XCTAssertThrowsError(try EngineKitStore.Maintenance(store:store,context:context,
                upstream:link.appendingPathComponent("upstream-nxnative"),allowExternalRepair:true))
        }
    }

    func testExplicitExternalRepairUsesItsOwnSiblingLock() throws {
        try maintenanceFixture { store, _, _ in
            let external = store.base.deletingLastPathComponent().appendingPathComponent("custom",isDirectory:true)
            let upstream = external.appendingPathComponent("upstream-nxnative",isDirectory:true)
            try FileManager.default.createDirectory(at:upstream,withIntermediateDirectories:true)
            let context = EngineKitStore.Context(base:store.base,configured:upstream.path)
            XCTAssertThrowsError(try EngineKitStore.Maintenance(store:store,context:context,upstream:upstream))
            let plan = try EngineKitStore.Maintenance(store:store,context:context,upstream:upstream,allowExternalRepair:true)
            let writer = try plan.acquire(in:context)
            let other = EngineKitStore(base:external,trust:store.trust,bundledLayer:nil)
            XCTAssertThrowsError(try other.buildLease(for:plan.derived))
            XCTAssertThrowsError(try store.maintenanceLease(for:plan.derived,using:writer))
            XCTAssertTrue(plan.valid(writer,in:context))
            XCTAssertFalse(FileManager.default.fileExists(atPath:store.base.path))
        }
    }

    func testStoppedBeforeCommandDoesNotAttemptRepair() throws {
        let input = BuildRequest(keys:"",base:"unused",outDir:"",appName:"fixture",compat:.none)
        XCTAssertThrowsError(try Builder.command(input,shouldStop:{ true })) { XCTAssertTrue($0 is CancellationError) }
    }

    func testBuildPathDecisionRechecksRevisionAfterRepairOrCommit() throws {
        try maintenanceFixture { store, _, upstream in
            let fm = FileManager.default
            try fm.createDirectory(at:upstream, withIntermediateDirectories:true)
            let script = "example.py"
            let engine = EngineManifest(id:"nxnative",name:"Test",default_path:upstream.path,
                                        check_file:script,command:[],options:[:],titles:[])
            let derived = store.base.appendingPathComponent("derived-nxnative", isDirectory:true)
            func git(_ args: String...) throws -> String {
                var result = ""
                let command = ["/usr/bin/git", "-C", upstream.path, "-c", "core.hooksPath=/dev/null",
                               "-c","commit.gpgsign=false","-c","user.name=Fixture","-c","user.email=test@example.invalid"] + args
                let status = Sh.run(command, env:["PATH":"/usr/bin:/bin","GIT_CONFIG_GLOBAL":"/dev/null","GIT_CONFIG_NOSYSTEM":"1"]) { result = $0 }
                guard status == 0 else { throw EngineKit.Failure.sources }
                return result
            }
            func expected(_ value: String?, file: StaticString = #filePath, line: UInt = #line) {
                switch engine.checkedBuildPath(from:upstream.path) {
                case .ready(let path): XCTAssertEqual(value,path,file:file,line:line)
                case .stale: XCTAssertNil(value,file:file,line:line)
                }
            }
            _ = try git("init","--template=","-q")
            _ = try git("commit","--allow-empty","-qm","fixture")
            expected(upstream.path)
            try fm.createDirectory(at:derived, withIntermediateDirectories:false)
            try Data().write(to:derived.appendingPathComponent(script))
            expected(nil)
            func repair() throws {
                let head = try git("rev-parse","HEAD")
                let stamp = "upstream=\(head)\nlayer=nt-host\npatch test sha256="+String(repeating:"9",count:64)+"\n"
                try Data(stamp.utf8).write(to:derived.appendingPathComponent(".nt-host-stamp"),options:.atomic)
            }
            try repair()
            expected(derived.path)
            _ = try git("commit","--allow-empty","-qm","next")
            expected(nil)
            try repair()
            expected(derived.path)
            try fm.removeItem(at:derived.appendingPathComponent(script))
            expected(nil)
        }
    }

    func testMissingAndMalformedStampDoNotAuthorizeInstalledBuild() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("fake-overlay-\(UUID().uuidString)")
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        XCTAssertThrowsError(try Gate(EngineBuildSource.capture(at: folder)))
        try Data("upstream=partial\n".utf8).write(to: folder.appendingPathComponent(".nt-host-stamp"))
        XCTAssertThrowsError(try Gate(EngineBuildSource.capture(at: folder)))
    }
}
