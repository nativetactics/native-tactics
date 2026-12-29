import XCTest
import Darwin
import Foundation
@testable import NativeTactics

final class InstalledExchangeTests:XCTestCase {
    typealias E=InstalledExchange
    typealias Log=InstalledExchangeLog
    enum Fault:Error { case stop }
    func withLog(_ body:(URL) throws -> Void) throws {
        let fm=FileManager.default
        let url=fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:url,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? fm.removeItem(at:url) }
        let resolved=try XCTUnwrap(realpath(url.path,nil))
        defer { free(resolved) }
        let base=URL(fileURLWithPath:String(cString:resolved),isDirectory:true)
        let root=base.appendingPathComponent("journal",isDirectory:true)
        try fm.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        try body(root)
    }

    func testExchangeLogForwardAndReversal() throws {
        let j=job()
        for path:[E.Phase] in [[.prepared,.exchanged,.confirmed,.retiring,.complete],
                              [.prepared,.exchanged,.reverting,.restored]] {
            try withLog { root in
                var previous:E.Journal?
                for phase in path {
                    let log=try Log(root:root,job:j)
                    if let p=previous { XCTAssertEqual(try log.current(),p) }
                    else { XCTAssertThrowsError(try log.current()) }
                    XCTAssertThrowsError(try Log(root:root,job:j))
                    let next=journal(j,phase)
                    try log.append(next,expecting:previous)
                    XCTAssertEqual(try log.current(),next)
                    XCTAssertThrowsError(try log.append(next,expecting:previous))
                    previous=next
                }
                XCTAssertEqual(try Log(root:root,job:j).current(),previous)
                XCTAssertThrowsError(try Log(root:root,job:job(false,false)).current())
            }
        }
    }
    func testExchangeLogInterruptionsPreserveRecoverablePrefix() throws {
        let j=job()
        for event in Log.Event.allCases {
            try withLog { root in
                let first=journal(j,.prepared), second=journal(j,.exchanged)
                do {
                    let log=try Log(root:root,job:j)
                    try log.append(first,expecting:nil)
                    XCTAssertThrowsError(try log.append(second,expecting:first) { if $0==event { throw Fault.stop } }) {
                        XCTAssertTrue($0 is Fault)
                    }
                }
                let reopened=try Log(root:root,job:j)
                let recorded=event == .renamed || event == .committed
                let current=try reopened.current()
                XCTAssertEqual(current,recorded ? second:first)
                let action=E.next(current,seen(j,false),expected:j)
                XCTAssertEqual(action,recorded ? .checkInstalled:.recordExchange)
                XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath:root.path).count,recorded ? 2:1)
            }
        }
    }
    func testOneLostFinalConfirmationCanBeRecomputedButHolesAndUnknownMarksStop() throws {
        for problem in 0..<4 {
            try withLog { root in
                let j=job()
                let a=journal(j,.prepared),b=journal(j,.exchanged),c=journal(j,.reverting)
                do {
                    let log=try Log(root:root,job:j)
                    try log.append(a,expecting:nil)
                    try log.append(b,expecting:a)
                    try log.append(c,expecting:b)
                }
                let parent=root.deletingLastPathComponent()
                let base="org.nativetactics.exchange.v1."+j.id.uuidString+"."
                let attr=base+["2","1","root","2"][problem]
                XCTAssertEqual(removexattr(parent.path,attr,0),0)
                if problem==3 {
                    let bad=Data(repeating:0x62,count:64)
                    XCTAssertEqual(bad.withUnsafeBytes { setxattr(parent.path,attr,$0.baseAddress,$0.count,0,XATTR_CREATE) },0)
                }
                let recovered=try Log(root:root,job:j)
                if problem==0 {
                    XCTAssertEqual(try recovered.current(),c)
                    XCTAssertEqual(getxattr(parent.path,attr,nil,0,0,0),64)
                    try FileManager.default.removeItem(at:root.appendingPathComponent("2.record"))
                    XCTAssertThrowsError(try recovered.current())
                } else {
                    XCTAssertThrowsError(try recovered.current())
                    XCTAssertThrowsError(try recovered.append(journal(j,.restored),expecting:c))
                }
            }
        }
    }

    func testBothLegalPathsRejectEveryDeletedTailOfCompletedJournal() throws {
        let paths:[[E.Phase]] = [[.prepared,.exchanged,.reverting,.restored],
                                 [.prepared,.exchanged,.confirmed,.retiring,.complete]]
        for path in paths {
            for cut in 0..<path.count {
                try withLog { root in
                    let j=job()
                    do {
                        let log=try Log(root:root,job:j)
                        var prior:E.Journal?
                        for phase in path {
                            let next=journal(j,phase)
                            try log.append(next,expecting:prior)
                            prior=next
                        }
                    }
                    for n in cut..<path.count {
                        try FileManager.default.removeItem(at:root.appendingPathComponent("\(n).record"))
                    }
                    let log=try Log(root:root,job:j)
                    XCTAssertThrowsError(try log.current())
                    let previous=cut==0 ? nil : journal(j,path[cut-1])
                    XCTAssertThrowsError(try log.append(journal(j,path[cut]),expecting:previous))
                }
            }
        }
    }
    func testExchangeLogRechecksCorruptOrForeignFiles() throws {
        let j=job()
        for mutation in 1...8 {
            try withLog { root in
                let log=try Log(root:root,job:j)
                let first=journal(j,.prepared), second=journal(j,.exchanged)
                try log.append(first,expecting:nil)
                try log.append(second,expecting:first)
                let fm=FileManager.default
                let one=root.appendingPathComponent("0.record")
                let two=root.appendingPathComponent("1.record")
                var data=try Data(contentsOf:one)
                switch mutation {
                case 1:data[10]^=1;try data.write(to:one)
                case 2:try data.dropLast().write(to:one)
                case 3:try fm.removeItem(at:one)
                case 4:try data.write(to:two)
                case 5:try fm.setAttributes([.posixPermissions:0o644],ofItemAtPath:two.path)
                case 6:try fm.linkItem(at:one,to:root.deletingLastPathComponent().appendingPathComponent("foreign"))
                case 7:try fm.createSymbolicLink(at:root.appendingPathComponent("2.record"),withDestinationURL:one)
                default:try Data().write(to:root.appendingPathComponent(".writing-interrupted"))
                }
                XCTAssertThrowsError(try log.current())
                XCTAssertThrowsError(try log.append(journal(j,.confirmed),expecting:second))
            }
        }
    }
    func testExchangeLogRefusesSplicedProofAndOutOfOrderRecord() throws {
        try withLog { root in
            let j=job(), log=try Log(root:root,job:j)
            let first=journal(j,.prepared), second=journal(j,.exchanged), ok=journal(j,.confirmed)
            XCTAssertThrowsError(try log.append(second,expecting:nil))
            try log.append(first,expecting:nil)
            XCTAssertThrowsError(try log.append(ok,expecting:first))
            try log.append(second,expecting:first)
            try log.append(ok,expecting:second)
            let changed=E.Journal(job:j,phase:.retiring,proof:proof(j,restored:value(101)))
            XCTAssertTrue(changed.valid)
            XCTAssertThrowsError(try log.append(changed,expecting:ok))
            XCTAssertThrowsError(try log.append(journal(j,.reverting),expecting:ok))
            XCTAssertEqual(try log.current(),ok)
        }
    }
    func testExchangeLogLeavesForeignSubstitutionsUntouched() throws {
        try withLog { root in
            let j=job(), log=try Log(root:root,job:j)
            let data=Data([2,4,8]),fm=FileManager.default
            var foreign:URL?
            XCTAssertThrowsError(try log.append(journal(j,.prepared),expecting:nil) { event in
                if event == .synced {
                    let temp=try XCTUnwrap(fm.contentsOfDirectory(at:root,includingPropertiesForKeys:nil).first)
                    try fm.removeItem(at:temp)
                    try data.write(to:temp,options:.withoutOverwriting)
                    foreign=temp
                }
            })
            XCTAssertEqual(try Data(contentsOf:XCTUnwrap(foreign)),data)
            XCTAssertFalse(fm.fileExists(atPath:root.appendingPathComponent("0.record").path))
        }
    }
    let token=UUID()
    func value(_ i:UInt64,_ digest:Character="a",volume:Int32=3) -> E.Item {
        .init(object:.init(volume:volume,inode:i,generation:0,born:7,nanos:1),
              content:String(repeating:digest,count:64))
    }
    func job(_ previous:Bool=true,_ equal:Bool=false) -> E.Transaction {
        .init(id:token,title:"010123456789ABCD",old:value(11),next:value(12,equal ? "a" : "b"),
              previous:previous ? value(10,"d") : nil,archive:value(13,"f"),accepted:value(11,"e").content)
    }
    func proof(_ j:E.Transaction,installed:E.Item?=nil,restored:E.Item?=nil,archive:E.Item?=nil,
               id:UUID?=nil,accepted:String?=nil,boot:Bool=true,sign:Bool=true) -> E.Proof {
        .init(id:id ?? j.id,installed:installed ?? j.next,restored:restored ?? value(30),
              archive:archive ?? j.archive,accepted:accepted ?? j.accepted,launched:boot,signaturesChecked:sign)
    }
    func journal(_ j:E.Transaction,_ phase:E.Phase) -> E.Journal {
        E.Journal(job:j,phase:phase,proof:[.confirmed,.retiring,.complete].contains(phase) ? proof(j) : nil)
    }
    func seen(_ j:E.Transaction,_ before:Bool,prior:Bool=true,stage:Bool=true,
              writer:Bool=true,idle:Bool=true,intact:Bool=true) -> E.Observed {
        .init(visible:before ? j.old : j.next,hidden:stage ? (before ? j.next : j.old) : nil,
              previous:prior ? j.previous : nil,archive:j.archive,exclusive:writer,readersIdle:idle,intact:intact)
    }
    func testCrashWindows() throws {
        for prior in [true,false] { for equal in [true,false] {
            let j=job(prior,equal)
            let x=seen(j,true),y=seen(j,false),z=seen(j,false,prior:false),end=seen(j,false,prior:false,stage:false)
            func action(_ p:E.Phase,_ state:E.Observed) -> E.Action {
                E.next(journal(j,p),state,expected:j)
            }
            XCTAssertEqual(action(.prepared,x),.exchange)
            XCTAssertEqual(action(.prepared,y),.recordExchange)
            XCTAssertEqual(action(.exchanged,y),.checkInstalled)
            XCTAssertEqual(action(.exchanged,x),.hold)
            XCTAssertEqual(action(.reverting,x),.recordRestored)
            XCTAssertEqual(action(.reverting,y),.reverse)
            XCTAssertEqual(action(.restored,x),.checkRestored)
            XCTAssertEqual(action(.restored,y),.hold)
            XCTAssertEqual(action(.confirmed,y),.beginRetirement)
            XCTAssertEqual(action(.retiring,y),prior ? .retirePrevious : .retireHidden)
            XCTAssertEqual(action(.retiring,z),.retireHidden)
            XCTAssertEqual(action(.retiring,end),.recordComplete)
            XCTAssertEqual(action(.complete,end),.finished)
            XCTAssertEqual(action(.complete,y),.hold)
            XCTAssertEqual(E.next(nil,x,expected:j),.hold)
            XCTAssertEqual(E.next(nil,y,expected:j),.hold)
            if prior {
                XCTAssertEqual(action(.confirmed,z),.hold)
                XCTAssertEqual(action(.prepared,z),.hold)
                XCTAssertEqual(action(.retiring,seen(j,false,stage:false)),.hold)
            }
        }}
    }
    func testSameHashDoesNotAuthorizeUnknownObjectOrRecycledID() {
        let j=job(true,true), foreign=value(256), recycled=E.Item(object:.init(volume:3,inode:11,generation:1,
           born:9,nanos:1),content:j.old.content)
        for phase in E.Phase.allCases {
            for stranger in [foreign,recycled,value(11,"a",volume:5),value(11,"f")] {
                let triples:[(E.Item,E.Item?,E.Item?,E.Item)]=[
                    (stranger,j.next,j.previous,j.archive),(j.next,stranger,j.previous,j.archive),
                    (j.next,j.old,stranger,j.archive),(j.next,j.old,j.previous,stranger),
                    (j.next,j.next,j.previous,j.archive),(j.old,j.old,j.previous,j.archive)]
                for (a,b,c,d) in triples {
                    let s=E.Observed(visible:a,hidden:b,previous:c,archive:d,exclusive:true,readersIdle:true,intact:true)
                    XCTAssertEqual(E.next(journal(j,phase),s,expected:j),.hold)
                }
            }
        }
    }
    func testInvalidJournalAndApproval() {
        let j=job(true,true)
        for p in [nil,proof(j,installed:j.old),proof(j,restored:j.old),proof(j,restored:value(30,"e")),
                  proof(j,archive:j.next),proof(j,id:UUID()),proof(j,accepted:""),proof(j,boot:false),proof(j,sign:false)] {
            for phase in [E.Phase.confirmed,.retiring,.complete] {
                let bad=E.Journal(job:j,phase:phase,proof:p)
                XCTAssertFalse(bad.valid)
                XCTAssertEqual(E.next(bad,seen(j,false),expected:j),.hold)
            }
        }
        let invalid=E.Journal(job:j,phase:.prepared,proof:proof(j))
        XCTAssertFalse(invalid.valid)
        XCTAssertEqual(E.next(journal(j,.prepared),seen(j,false),expected:job(false,true)),.hold)
        XCTAssertFalse(E.Transaction(id:token,title:j.title,old:j.old,next:j.old,previous:j.previous,
                                     archive:j.archive,accepted:j.accepted).valid)
        XCTAssertFalse(E.Transaction(id:token,title:j.title,old:j.old,next:value(12,"a",volume:4),
                                     previous:nil,archive:j.archive,accepted:j.accepted).valid)
        XCTAssertFalse(E.Transaction(id:token,title:j.title,old:j.old,next:j.next,
                                     previous:j.archive,archive:j.archive,accepted:j.accepted).valid)
    }
    func testLeaseUncertaintyBlocksEveryAction() {
        let j=job()
        for phase in E.Phase.allCases {
            for before in [true,false] { for prior in [true,false] { for stage in [true,false] {
                for (a,b,c) in [(false,true,true),(true,false,true),(true,true,false)] {
                    let view=seen(j,before,prior:prior,stage:stage,writer:a,idle:b,intact:c)
                    XCTAssertEqual(E.next(journal(j,phase),view,expected:j),.hold)
                }
            }}}
        }
    }
    func testReusedInodesAreNotIndependentCopies() {
        let j=job()
        let recycled=E.Item(object:.init(volume:3,inode:11,generation:1,born:44,nanos:1),content:j.old.content)
        XCTAssertNotEqual(recycled,j.old)
        XCTAssertFalse(proof(j,restored:recycled).proves(j))
        XCTAssertFalse(E.Transaction(id:token,title:j.title,old:j.old,next:j.next,
                                     previous:recycled,archive:j.archive,accepted:j.accepted).valid)
    }

    func testReadersObserveOnlyPinnedTreeWhileWriterWaitsForLease() throws {
        let fm=FileManager.default
        let dir=fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? fm.removeItem(at:dir) }
        let fd=open(dir.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW)
        guard fd >= 0 else { throw E.invalid }
        defer { close(fd) }
        for (name,byte) in [("active",UInt8(1)),("hidden",UInt8(2))] {
            XCTAssertEqual(mkdirat(fd,name,0o700),0)
            for f in ["first","second"] {
                try Data([byte]).write(to:dir.appendingPathComponent(name+"/"+f),options:.withoutOverwriting)
            }
        }
        func get(_ base:Int32,_ name:String) -> UInt8? {
            let f=openat(base,name,O_RDONLY|O_NOFOLLOW_ANY)
            guard f>=0 else { return nil }
            defer { close(f) }
            var x:UInt8=0
            return read(f,&x,1)==1 ? x : nil
        }
        let writer=openat(fd,".",O_RDONLY|O_DIRECTORY)
        let other=openat(fd,".",O_RDONLY|O_DIRECTORY)
        let reader=openat(fd,"active",O_DIRECTORY|O_NOFOLLOW|O_RDONLY)
        defer { close(reader);close(other);close(writer) }
        XCTAssertEqual(flock(fd,LOCK_SH|LOCK_NB),0)
        XCTAssertEqual(flock(other,LOCK_SH|LOCK_NB),0)
        XCTAssertNotEqual(flock(writer,LOCK_EX|LOCK_NB),0)
        let before=get(fd,"active/first")
        XCTAssertEqual(before,1)
        // A noncooperating writer ignores advisory locks.
        XCTAssertEqual(renameatx_np(fd,"active",fd,"hidden",UInt32(RENAME_SWAP)),0)
        XCTAssertEqual(get(fd,"active/second"),2)
        XCTAssertEqual(get(reader,"second"),before)
        XCTAssertEqual(flock(fd,LOCK_UN),0)
        XCTAssertNotEqual(flock(writer,LOCK_EX|LOCK_NB),0)
        XCTAssertEqual(flock(other,LOCK_UN),0)
        XCTAssertEqual(flock(writer,LOCK_EX|LOCK_NB),0)
        // A pinned directory alone cannot prevent an external deletion.
        XCTAssertEqual(unlinkat(fd,"hidden/second",0),0)
        XCTAssertNil(get(reader,"second"))
    }

    func testEveryNominalAndCorruptLayout() {
        // Independent, positively enumerated reachable states. Slotted items
        // intentionally share payloads so byte-only comparisons cannot pass.
        let j=job(true,true), foreign=value(55)
        let choices:[E.Item?]=[nil,j.old,j.next,j.previous,j.archive,foreign]
        var counts=[String:Int](), cases=0
        for phase in E.Phase.allCases {
            for x in choices.compactMap({$0}) { for y in choices { for z in choices {
                for a in choices.compactMap({$0}) {
                    let observed=E.Observed(visible:x,hidden:y,previous:z,archive:a,exclusive:true,readersIdle:true,intact:true)
                    let decision=E.next(journal(j,phase),observed,expected:j)
                    let label=[phase.rawValue,String(describing:decision)].joined(separator:"/")
                    cases+=1
                    if decision != .hold {
                        counts[label,default:0]+=1
                        XCTAssertEqual(a,j.archive)
                        XCTAssertEqual(x, [.exchange,.recordRestored,.checkRestored].contains(decision) ? j.old : j.next)
                        if [.exchange,.recordRestored,.checkRestored].contains(decision) { XCTAssertEqual(y,j.next) }
                        else if ![.recordComplete,.finished].contains(decision) { XCTAssertEqual(y,j.old) }
                        else { XCTAssertNil(y) }
                        if [.retireHidden,.recordComplete,.finished].contains(decision) { XCTAssertNil(z) }
                        else { XCTAssertEqual(z,j.previous) }
                    }
                }
            }}}
        }
        XCTAssertEqual(cases,6300)
        XCTAssertEqual(counts,[
            "prepared/exchange":1, "prepared/recordExchange":1, "exchanged/checkInstalled":1,
            "reverting/reverse":1, "reverting/recordRestored":1, "restored/checkRestored":1,
            "confirmed/beginRetirement":1,"retiring/retirePrevious":1,"retiring/retireHidden":1,
            "retiring/recordComplete":1,"complete/finished":1
        ])
    }
    func testOnDiskExchangeUsesIdentityAndChecksName() throws {
        let fm=FileManager.default
        let dir=fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? fm.removeItem(at:dir) }
        let fd=open(dir.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW)
        XCTAssertGreaterThanOrEqual(fd,0)
        defer { close(fd) }
        for name in ["active","hidden"] {
            XCTAssertEqual(mkdirat(fd,name,0o700),0)
            try Data([1]).write(to:dir.appendingPathComponent(name+"/same"),options:.withoutOverwriting)
        }
        let left=try E.Identity.child("active",of:fd),right=try E.Identity.child("hidden",of:fd)
        XCTAssertNotEqual(left,right)
        let reader=openat(fd,"active",O_DIRECTORY|O_NOFOLLOW|O_RDONLY)
        defer { close(reader) }
        XCTAssertEqual(try E.Identity.directory(reader),left)
        XCTAssertEqual(renameatx_np(fd,"active",fd,"hidden",UInt32(RENAME_SWAP)),0)
        XCTAssertEqual(try E.Identity.child("active",of:fd),right)
        XCTAssertEqual(try E.Identity.child("hidden",of:fd),left)
        XCTAssertEqual(try E.Identity.directory(reader),left)
        XCTAssertEqual(symlinkat("active",fd,"alias"),0)
        for n in ["", ".", "..", "active/same", "alias", "active\u{0}suffix", "foo:bar", "a\\b"] {
            XCTAssertThrowsError(try E.Identity.child(n,of:fd))
        }
        XCTAssertEqual(renameatx_np(fd,"active",fd,"hidden",UInt32(RENAME_SWAP)),0)
        XCTAssertEqual(try E.Identity.child("active",of:fd),left)
        XCTAssertEqual(try E.Identity.child("hidden",of:fd),right)
    }
}
