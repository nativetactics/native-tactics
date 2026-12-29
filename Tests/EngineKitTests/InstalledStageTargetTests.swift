import XCTest
import Foundation
@testable import NativeTactics

extension InstalledStagesTests {
    typealias Target = InstalledStageTarget

    func testSkipIncompatibleBeforeReadingAnyLibraryOrPSO() throws {
        try library()
        try pso()
        let seal=try XCTUnwrap(try S.capture(work,record:record,chain:chain,store:store))
        XCTAssertEqual(seal.hashes.count,3)
        var fontReads=0
        let baseline=try S.candidates(seal,store:store,record:record,groups:[.fonts],
                                      stop:{ fontReads+=1; return false })
        XCTAssertEqual(baseline.map(\.group),[.fonts])
        for wanted in [nil, "", "INVALID_ID", "abcdef022345",chain+" "] as [String?] {
            var n=0
            let filtered=try S.forBuild(seal,store:store,record:record,target:wanted,
                                        stop:{ n+=1; return false })
            XCTAssertEqual(filtered.map(\.group),[.fonts])
            XCTAssertEqual(n,fontReads)
        }
        let same=try S.forBuild(seal,store:store,record:record,target:chain)
        XCTAssertEqual(same.map(\.group),[.fonts,.libraries,.pipelines])
        XCTAssertThrowsError(try S.forBuild(seal,store:store,record:record,target:nil,stop:{true}))
        let other=S.Seal(binding:String(repeating:"0",count:64),chain:chain,hashes:seal.hashes)
        XCTAssertThrowsError(try S.forBuild(other,store:store,record:record,target:chain))
    }
    func testDriverHeaderGrammar() throws {
        let line="#define DMSH_CHAIN \"\(chain)\""
        XCTAssertEqual(try Target.chainInHeader(Data(("// generated\n// second\n"+line+"\n").utf8)), chain)
        for text in ["",line,line+"\n"+line+"\n","#if 0\n"+line+"\n#endif\n",
                     "// escaped\\\n"+line+"\n"," "+line+"\n",line+" // alias\n",
                     line.uppercased()+"\n",line+"\u{0}\n",line+" \n",String(repeating:"/",count:16384)+"\n"+line+"\n"] {
            XCTAssertThrowsError(try Target.chainInHeader(Data(text.utf8)))
        }
    }
    func testReplacedFileEvenWhenChainDidNotChange() throws {
        let data=Data("#define DMSH_CHAIN \"\(chain)\"\n".utf8)
        try put(Target.relativePath,bytes:data)
        let header=work.appendingPathComponent(Target.relativePath)
        let captured=try Target.read(work)
        XCTAssertEqual(captured.chain,chain)
        XCTAssertNoThrow(try captured.verify(work))
        XCTAssertNoThrow(try captured.verifyOutput(chain))
        XCTAssertThrowsError(try captured.verifyOutput(nil))
        XCTAssertThrowsError(try captured.verifyOutput("abcdef011235"))
        try data.write(to:header,options:.atomic)
        XCTAssertThrowsError(try captured.verify(work))
        XCTAssertThrowsError(try captured.verifyOutput(chain))
        try fm.removeItem(at:header)
        let file=dest.appendingPathComponent("header")
        try data.write(to:file)
        try fm.createSymbolicLink(at:header,withDestinationURL:file)
        XCTAssertThrowsError(try Target.read(work))
    }
    func testSelectedKitMatchesActualLocation() throws {
        let patch="patches/99z_shader_chain_header.json"
        let definition="#define DMSH_CHAIN \"\(chain)\""
        let fields:[String:Any]=["file":Target.relativePath,"replacements":[["new":definition]]]
        try put(patch,bytes:JSONSerialization.data(withJSONObject:fields))
        let base=dir.appendingPathComponent("Engine")
        try make(base)
        let kit=EngineKitStore(base:base,trust:.application,bundledLayer:work)
        let checkout=base.appendingPathComponent("upstream-nxnative")
        try make(checkout)
        XCTAssertTrue(EngineKitStore.owns(checkout,base:base))
        XCTAssertEqual(try Target.select(checkout:checkout,store:kit),chain)
        let wrong=base.appendingPathComponent("Kits/"+String(repeating:"a",count:64)+"/upstream-nxnative")
        try make(wrong)
        XCTAssertTrue(EngineKitStore.owns(wrong,base:base))
        XCTAssertThrowsError(try Target.select(checkout:wrong,store:kit))
        let bad:[String:Any]=["file":"other","replacements":[["new":definition]]]
        try JSONSerialization.data(withJSONObject:bad).write(to:work.appendingPathComponent(patch),options:.atomic)
        XCTAssertThrowsError(try Target.select(checkout:checkout,store:kit))
        let absent=EngineKitStore(base:base,trust:.application,bundledLayer:nil)
        XCTAssertNil(try Target.select(checkout:checkout,store:absent))
    }
}
