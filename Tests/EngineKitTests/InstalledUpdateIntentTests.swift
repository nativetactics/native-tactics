import Foundation
import XCTest
@testable import NativeTactics

final class InstalledUpdateIntentTests:XCTestCase {
    typealias Report=EngineUpdateReport
    let id="010123456789ABCD"
    let root=FileManager.default.temporaryDirectory
    var entry:LibraryEntry {
        LibraryEntry(path:root.path,title:"sample",bundleID:"org.example.fixture",titleID:id,engine:"nxnative")
    }
    var source:EngineBuildSource {
        EngineBuildSource(repo:root,root:root,revision:String(repeating:"a",count:40),patchRecipe:"v1")
    }
    var current:Report {
        Report(gameTitle:"sample",titleID:id,builtCommit:"111111111",builtDate:nil,latestCommit:"aaaaaaaaa",
               totalCommits:4,profileCommits:[],hostCommits:[],shaderCommits:[],checkedSource:source)
    }
    var fast:Report {
        Report(gameTitle:"sample",titleID:id,builtCommit:"111111111",builtDate:nil,latestCommit:"aaaaaaaaa",
               totalCommits:4,profileCommits:[],hostCommits:[.init(sha:"aaaaaaaaa",date:"",subject:"host")],
               shaderCommits:[],fastSource:source,checkedSource:source)
    }
    var builder:Report {
        var r=current
        r.requiresFullRebuild=true
        return r
    }
    func testPreparationCannotFollowChangedRowsAndBusyCloudImports() throws {
        let row=entry
        func check(_ entries:[LibraryEntry],_ presented:String?, _ busy:String?=nil) throws -> String {
            try FastHostUpdater.localRow(row,rows:entries,presented:presented,busy:busy).path
        }
        XCTAssertEqual(try check([row],row.path),row.path)
        XCTAssertEqual(try check([row],row.path,"010000000000AAAA"),row.path)
        XCTAssertThrowsError(try check([row],nil))
        XCTAssertThrowsError(try check([],row.path))
        XCTAssertThrowsError(try check([row,row],row.path))
        XCTAssertThrowsError(try check([row],row.path,id.lowercased()))
        var changed=row
        changed.hidden=true
        XCTAssertThrowsError(try check([changed],row.path))
        changed=row
        changed.cloudOriginUnverified=true
        XCTAssertThrowsError(try check([changed],row.path))
    }

    func testFreshCurrentSuppressesBothStaleButtons() {
        for old in [builder,fast,current] {
            XCTAssertEqual(old.revalidate(for:entry,now:current),.current)
            XCTAssertEqual(old.revalidate(for:entry,now:nil),.refresh)
        }
    }
    func testNoEscalationWhenActionOrProofChanges() {
        XCTAssertEqual(fast.revalidate(for:entry,now:fast),.fast(source))
        XCTAssertEqual(builder.revalidate(for:entry,now:builder),.builder)
        XCTAssertEqual(fast.revalidate(for:entry,now:builder),.refresh)
        XCTAssertEqual(builder.revalidate(for:entry,now:fast),.refresh)
        var lost=fast
        lost.fastSource=nil
        XCTAssertEqual(fast.revalidate(for:entry,now:lost),.refresh)
    }
    func testFullRevisionRecipeAndRootAreBound() {
        for other in [
            EngineBuildSource(repo:root,root:root,revision:String(source.revision.dropLast())+"b",patchRecipe:"v1"),
            EngineBuildSource(repo:root,root:root,revision:source.revision,patchRecipe:"v2"),
            EngineBuildSource(repo:root,root:root.appendingPathComponent("two"),revision:source.revision,patchRecipe:"v1")
        ] {
            var changed=builder
            changed.checkedSource=other
            XCTAssertEqual(builder.revalidate(for:entry,now:changed),.refresh)
            var mismatch=fast
            mismatch.fastSource=other
            XCTAssertEqual(mismatch.revalidate(for:entry,now:mismatch),.refresh)
        }
        var unknown=builder
        unknown.checkedSource=nil
        XCTAssertEqual(unknown.revalidate(for:entry,now:unknown),.refresh)
    }
    func testNoSubstitutionOrMissingEntry() {
        var other=entry
        other.titleID="010123456789ABCE"
        XCTAssertEqual(fast.revalidate(for:other,now:fast),.refresh)
        XCTAssertEqual(builder.revalidate(for:other,now:current),.refresh)
        other=entry
        other.path=root.appendingPathComponent(UUID().uuidString).path
        XCTAssertEqual(builder.revalidate(for:other,now:builder),.refresh)
        other=entry
        other.engine="legacy"
        XCTAssertEqual(fast.revalidate(for:other,now:fast),.refresh)
    }
}
