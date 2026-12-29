import Darwin
import Foundation

/// A preparation produces one hidden copy for separate acceptance. There is
/// no switch, upload, download, cloud sync, library mutation or game launch.
enum InstalledPreparation {
    typealias Slot=InstalledCandidateSlot
    typealias X=InstalledExtraction
    typealias Result=InstalledCandidateResult
    typealias Choice=InstalledUpdateTicket

    static let folder=".nt-candidates-v1.noindex"

    enum Outcome: Equatable {
        case current
        case prepared(UUID)
        case recovered(UUID)
    }
    enum Failure:Error { case interrupted, change, unavailable, cleanup, build(Int32) }
    enum Phase { case checking, inputs, building, verifying }

    /// The callback owns the right to start a builder only in the create arm.
    /// The committed ticket in the recovery arm is deliberately read-only.
    static func route<T>(_ slot:Slot, create:(URL) throws -> T,
                         recover:(Slot.Ticket,URL) throws -> T) throws -> T {
        switch try slot.state() {
        case .empty: return try create(slot.vacantDirectory())
        case .draft: throw Failure.interrupted
        case .resume(let job): return try recover(job,slot.directory(job))
        }
    }

    /// Blocking. Fetch the row from the UI again at each important boundary.
    static func run(_ ticket:Choice, builder:Builder, current:@escaping () throws -> LibraryEntry,
                    phase:@escaping (Phase)->Void, progress:@escaping (Double)->Void) throws -> Outcome {
        guard !Thread.isMainThread else { throw Failure.unavailable }
        phase(.checking)
        let pick=ticket.choice
        let visible=URL(fileURLWithPath:pick.path,isDirectory:true)
        let store=EngineKitStore.application
        let compat=EngineRegistry().compat(applicationID:pick.title,preferredEngine:"nxnative")
        guard compat.buildable,compat.extraArgs.isEmpty,let engine=compat.engine,engine.id=="nxnative",
              engine.available,let root=EngineUpdateChecker.buildRoot(for:engine) else { throw Failure.unavailable }
        let checkout=URL(fileURLWithPath:engine.path,isDirectory:true)
        guard let lease=try store.buildLease(for:checkout) else { throw Failure.unavailable }
        defer { withExtendedLifetime(lease) {} }
        func row() throws -> LibraryEntry {
            let item=try current()
            guard !builder.cancelled,
                  item.path.utf8.elementsEqual(pick.path.utf8),
                  EngineUpdateChecker.buildRoot(for:engine)==root,
                  checkout.path.utf8.elementsEqual(engine.path.utf8)
            else { throw Failure.change }
            try pick.verify(item)
            return item
        }
        let initial=try row()
        guard LibraryIndex.verifiedEntry(for:initial.path,expectedBundleID:initial.bundleID,
                                         expectedEngine:initial.engine,expectedTitleID:pick.title) != nil
        else { throw Failure.change }
        let fresh=EngineUpdateChecker.inspect(entry:initial,buildRootOverride:root)
        if try ticket.step(entry:row(),fresh:fresh) == .current { return .current }
        guard let chain=try InstalledStageTarget.select(checkout:checkout,store:store)
        else { throw Failure.unavailable }
        let target=try InstalledStageTarget.read(root)
        guard target.chain==chain, ticket.source==EngineBuildSource.capture(at:root)
        else { throw Failure.change }
        let originCode=try Result.code(visible)
        let base=try InstalledStore.subdirectory(visible.deletingLastPathComponent(),folder,create:true)
        let gate=try Slot.Gate(base)
        let slot=try Slot(gate,key:ticket.slotKey,source:pick.identity,binding:ticket.binding(chain:chain),create:true)
        func verify(_ job:Slot.Ticket,_ action:Result.Action) throws {
            phase(.verifying)
            let parent=try slot.directory(job)
            let path=parent.appendingPathComponent(visible.lastPathComponent,isDirectory:true)
            let newCode=try Result.code(path)
            let id=try ticket.verifyCandidate(path,chain:chain,entry:row())
            try target.verify(root)
            guard ticket.source==EngineBuildSource.capture(at:root),
                  originCode == (try Result.code(visible)), newCode == (try Result.code(path))
            else { throw Failure.change }
            _=try row()
            try Result.check(action,slot:slot,job:job,name:visible.lastPathComponent,
                             target:id,original:originCode,candidate:newCode)
        }
        return try route(slot,create:{ vacant in
            phase(.inputs)
            #if NT_TEST_CLI
            // In the bench binary permits() requires the exact locked checkout.
            let selected:String?=checkout.path
            #else
            let selected:String?=nil
            #endif
            let opt=InstalledRebuild.Options(app:pick.path,title:pick.title,version:pick.version,
                                             out:vacant.path,engine:selected)
            var one:Slot.Attempt?
            var cleanup:InstalledRebuild.Prepared?
            do {
                let plan=try InstalledRebuild.Prepared.make(opt,store:.application,target:target,expected:chain,
                    begin:{ input in
                        try pick.verify(row(),input:input)
                        try target.verify(root)
                        guard one==nil,ticket.source==EngineBuildSource.capture(at:root),
                              originCode == (try Result.code(visible)) else { throw Failure.change }
                        let attempt=try slot.reserve()
                        one=attempt
                        return attempt.job
                    },stop:{ builder.cancelled })
                cleanup=plan
                guard let dispatch=one else { throw Failure.change }
                let job=dispatch.job
                guard try slot.directory(job).path.utf8.elementsEqual(plan.options.out.utf8)
                else { throw Failure.change }
                let request=try ticket.request(plan,compat:compat,entry:row())
                let selection=try BuildOutput(request.outApp,createOnly:true)
                try target.verify(root)
                phase(.building)
                let status=try dispatch.handoff(stop:{ builder.cancelled }) {
                    builder.run(request,selection:selection) { _,fraction in
                        if let fraction,fraction.isFinite { progress(min(1,max(0,fraction))) }
                    }
                }
                guard status==0 else { throw Failure.build(status) }
                try verify(job,.seal)
                try plan.clean()
                return .prepared(job.id)
            } catch {
                var failed=false
                do { try cleanup?.clean() } catch { failed=true }
                do { try one?.withdrawIfUnsent() } catch { failed=true }
                if failed { throw Failure.cleanup }
                throw error
            }
        }, recover:{ job,_ in
            // A crash may leave an unsigned or fully copied but uncommitted
            // result. Do not repair, reseal or relaunch on appearance alone.
            do {
                try store.checkBuild(at:checkout)
                let input=try InstalledAppInput.read(visible,expected:pick.title,version:pick.version)
                try pick.verify(row(),input:input)
                try verify(job,.verify)
                try input.check()
                return .recovered(job.id)
            } catch { throw Failure.interrupted }
        })
    }
}
