import Darwin
import Foundation

/// Deliberately separate from normal imports. This command never changes the
/// selected source app and does not infer a local build from missing packages.
enum InstalledRebuild {
    static let mode = "--rebuild-installed"
    typealias X = InstalledExtraction

    /// A successful tool exit is insufficient. Only the exact driver chosen
    /// before launch may finish and authorize publication of this local copy.
    struct Finalization {
        private let source: EngineBuildSource
        private var finished = false

        init(_ value: EngineBuildSource?, expected: EngineBuildSource? = nil) throws {
            guard let value, expected == nil || value == expected else { throw X.invalid }
            source = value
        }

        mutating func record(host: String?, guest: String?, hostRecipe: String?, guestRecipe: String?,
                             kitID:String? = nil) throws {
            guard !finished, host == source.revision, guest == source.revision,
                  kitID == source.managedKitID,
                  hostRecipe == source.patchRecipe, guestRecipe == source.patchRecipe else { throw X.invalid }
            finished = true
        }

        func requirePublish(read: (URL) -> EngineBuildSource? = EngineBuildSource.capture) throws {
            guard finished, read(source.root) == source else { throw X.invalid }
        }
    }

    static func isRequested(_ args: [String]) -> Bool {
        args.contains(where:{ $0.hasPrefix(mode) || $0.hasPrefix("--local-package") })
    }

    static func run(_ args: [String]) -> Int32 {
        #if NT_TEST_CLI
        let isTest = true
        #else
        let isTest = false
        #endif
        guard let options=try? Options.parse(args,testBuild:isTest) else {
            CLI.say("usage: NativeTactics --cli --rebuild-installed APP --title TITLE_ID --local-package vN --out EMPTY_DIR")
            return 64
        }
        do {
            let compat=EngineRegistry.shared.compat(applicationID:options.title,preferredEngine:"nxnative",
                                                     enginePathOverride:options.engine)
            guard compat.buildable, let engine=compat.engine, engine.id == "nxnative" else { throw X.invalid }
            let checkout=URL(fileURLWithPath:options.engine ?? engine.path,isDirectory:true)
            let kit=EngineKitStore.application
            let lease=try kit.buildLease(for:checkout)
            defer { withExtendedLifetime(lease) {} }
            let expected=try InstalledStageTarget.select(checkout:checkout,store:kit)
            let initial=URL(fileURLWithPath:engine.preferredBuildPath(from:checkout.path),isDirectory:true)
            let snapshot=try? InstalledStageTarget.read(initial)
            let target=snapshot?.chain==expected ? snapshot : nil
            CLI.say(L.build("Checking the selected local release","Проверка выбранной локальной версии"))
            let plan=try Prepared.make(options,store:.application,target:target,expected:expected)
            let request=plan.request(compat:compat)
            guard plan.permits(request) else { throw X.invalid }
            CLI.say("[local] \(options.title) \(options.version) OK")
            CLI.say("[local] staged candidates: " + plan.restored.map(\.group.rawValue).joined(separator:","))
            let status=Builder().run(request) { line,_ in CLI.say(line) }
            do { try plan.clean() }
            catch {
                CLI.say(L.build("Could not remove the temporary build folder.","Не удалось убрать временную папку сборки."))
                return status == 0 ? 75 : status
            }
            return status
        } catch {
            CLI.say(InstalledBuild.unavailable.localizedDescription)
            return 65
        }
    }

    struct Options: Equatable {
        let app, title, version, out: String
        let engine: String?

        static func parse(_ args: [String], testBuild: Bool) throws -> Self {
            var fields: [String:String] = [:]
            let required = Set([mode, "--title", "--local-package", "--out"])
            guard args.first == "--cli", args.count == (testBuild ? 11 : 9) else { throw X.invalid }
            for i in stride(from:1,to:args.count,by:2) {
                let key = args[i], value = args[i+1]
                guard required.contains(key) || (testBuild && key == "--engine-path"),
                      fields[key] == nil, !value.isEmpty, !value.hasPrefix("-"),
                      !value.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 })
                else { throw X.invalid }
                fields[key] = value
            }
            guard let app = fields[mode], let out = fields["--out"], let title = fields["--title"],
                  let version = fields["--local-package"], app.hasSuffix(".app"),
                  InstalledBuild.Selection(action:.installed,title:title,version:version,
                    programs:[title],addons:0,packageInputs:[],signingIdentity:nil,dataSealMatches:true).allowed
            else { throw X.invalid }
            for path in [app,out,fields["--engine-path"]].compactMap({$0}) {
                guard path.hasPrefix("/"), !path.contains("//"), !path.contains("/./"),
                      !path.contains("/../"), !path.contains("{"), !path.contains("}"),
                      path != "/", URL(fileURLWithPath:path).standardizedFileURL.path == path else { throw X.invalid }
            }
            return Self(app:app,title:title,version:version,out:out,engine:fields["--engine-path"])
        }
    }

    /// Build IDs alone can alias two different releases. Require the exact version
    /// and display label from the target profile before calling the package driver.
    static func profileAgrees(_ body: String, version: String, display: String) -> Bool {
        guard !display.isEmpty else { return false }
        let rows = body.split(separator:"\n").map {
            $0.split(separator:"\t",omittingEmptySubsequences:false).map(String.init)
        }
        let selected = rows.filter { $0.first == "package" }
        let entries = rows.filter { $0.first == "build" && $0.count >= 2 && $0[1] == version }
        return selected == [["package",version]] && entries.count == 1
            && entries[0].count > 3 && entries[0][2] == display
    }

    final class Prepared {
        let input: InstalledAppInput
        let archive: X.Snapshot
        let ready: X.Snapshot
        let restored: [InstalledStages.Tree]
        private let target: InstalledStageTarget?
        private let expected: String?
        private var driver: InstalledStageTarget?
        private let store: InstalledStore
        let options: Options
        private let scratch: InstalledStore.PrivateDirectory
        private let lease: Int32
        private let sourceLease: InstalledLibraryLease
        var root: URL { scratch.url }
        private let outputRoot: X.Stamp

        private init(_ options: Options, source: InstalledAppInput, archive: X.Snapshot,
                     prepared: X.Snapshot, scratch: InstalledStore.PrivateDirectory,
                     lease: Int32, sourceLease: InstalledLibraryLease,
                     destination: X.Stamp, restored:[InstalledStages.Tree], store:InstalledStore,
                     target: InstalledStageTarget?, expected:String?) {
            self.target=target
            self.expected=expected
            self.store=store
            self.options=options
            self.input=source
            self.archive=archive
            self.ready=prepared
            self.scratch=scratch
            self.lease=lease
            self.sourceLease=sourceLease
            self.outputRoot=destination
            self.restored=restored
        }

        /// A local UI job may narrow an empty private output directory to its
        /// one fresh UUID child. Do that only *after* verifying and staging
        /// the complete input, so an unavailable local package burns no slot.
        static func selectedOutput(_ options: Options, parent:X.Stamp,
                                   job:InstalledCandidateSlot.Ticket) throws -> (Options, X.Stamp) {
            let folder=URL(fileURLWithPath:options.out,isDirectory:true)
            let fd=try X.directory(folder)
            defer { close(fd) }
            guard try InstalledExchange.Identity.directory(fd)==job.slot,
                  job.slot.volume==parent.volume,job.slot.inode==parent.inode,
                  parent.mode & 0o7777 == 0o700, !job.slot.aliases(job.directory),
                  try InstalledExchange.Identity.child(job.id.uuidString,of:fd)==job.directory
            else { throw X.invalid }
            let dir=try InstalledStore.subdirectory(folder,job.id.uuidString,create:false)
            let token=try X.Stamp.path(dir)
            guard token.inode==job.directory.inode, token.volume==parent.volume,
                  try X.names(dir,stamp:token).isEmpty,
                  try InstalledExchange.Identity.child(job.id.uuidString,of:fd)==job.directory
            else { throw X.invalid }
            return (Options(app:options.app,title:options.title,version:options.version,
                            out:dir.path,engine:options.engine),token)
        }

        static func make(_ options: Options, store: InstalledStore, target:InstalledStageTarget?, expected:String?,
                         begin: ((InstalledAppInput) throws -> InstalledCandidateSlot.Ticket)? = nil,
                         stop: () -> Bool = { false }) throws -> Prepared {
            guard target==nil || target?.chain==expected else { throw X.invalid }
            let app = URL(fileURLWithPath:options.app)
            let destination = URL(fileURLWithPath:options.out,isDirectory:true)
            try X.canonical(app)
            try X.canonical(destination)
            let output = destination.appendingPathComponent(app.lastPathComponent)
            let parent = try X.Stamp.path(destination)
            guard parent.isDirectory, parent.volume == (try X.Stamp.path(app)).volume,
                  app.lastPathComponent != ".app", !app.lastPathComponent.hasPrefix("."),
                  app.lastPathComponent.dropLast(4).range(of:".app") == nil else { throw X.invalid }
            try BuildFilePlan.requireSeparate(output:output.path,inputs:[app.path])
            for component in [InstalledStore.folder,"local-work-v1","staging","Engine"] {
                let area=store.base.appendingPathComponent(component).path
                try BuildFilePlan.requireSeparate(output:area,inputs:[app.path,output.path])
            }
            try unused(output.path)
            let base = try InstalledStore.subdirectory(store.base,"local-work-v1",create:true)
            let title = try InstalledStore.subdirectory(base,options.title,create:true)
            let fd = try X.directory(title)
            var attached = false
            defer { if !attached { close(fd) } }
            guard flock(fd,LOCK_EX|LOCK_NB)==0, !stop() else { throw X.invalid }
            let sourceLease = try InstalledLibraryLease(reading: app)
            try InstalledExchangeSeal.requirePublicParent(app.deletingLastPathComponent())
            let source = try InstalledAppInput.read(app,expected:options.title,version:options.version)
            try sourceLease.check()
            let saved = try store.load(source.evidence,stop:stop)
            var temp = try InstalledStore.PrivateDirectory(in:title)
            var restored=[InstalledStages.Tree]()
            if let seal=source.stageSeal {
                let accepted=try InstalledStages.forBuild(seal,store:store,record:source.evidence,
                                                          target:target?.chain,stop:stop)
                do {
                    restored=try InstalledStages.restore(accepted,in:temp.url,stop:stop)
                } catch {
                    // A partial copy is never handed to the driver. On cancellation stop here.
                    try temp.discard()
                    guard !stop() else { throw X.invalid }
                    try source.check()
                    try saved.check()
                    temp=try InstalledStore.PrivateDirectory(in:title)
                }
            }
            let folder = try InstalledStore.subdirectory(temp.url,"extract",create:true,exclusive:true)
            let ready = try X.copy(saved,to:folder.appendingPathComponent(options.version),image:source.image,stop:stop)
            try source.check()
            let chosen:(Options,X.Stamp)
            if let begin {
                try sourceLease.check()
                try saved.check()
                try ready.check()
                guard !stop(),try X.Stamp.path(destination)==parent else { throw X.invalid }
                let job=try begin(source)
                guard job.source==sourceLease.identity else { throw X.invalid }
                chosen=try selectedOutput(options,parent:parent,job:job)
            } else { chosen=(options,parent) }
            let result = Prepared(chosen.0,source:source,archive:saved,prepared:ready,scratch:temp,lease:fd,
                                  sourceLease:sourceLease,destination:chosen.1,restored:restored,store:store,
                                  target:target,expected:expected)
            attached=true
            try result.check(beforeLaunch:true)
            return result
        }
        private static func unused(_ path:String) throws {
            var current=stat()
            guard lstat(path,&current) != 0, errno==ENOENT else { throw X.invalid }
        }

        func check(beforeLaunch: Bool) throws {
            try sourceLease.check()
            try scratch.check()
            try InstalledExchangeSeal.requirePublicParent(input.app.deletingLastPathComponent())
            try input.check()
            try archive.check()
            let dir = URL(fileURLWithPath:options.out, isDirectory:true)
            try X.canonical(dir)
            let current = try X.Stamp.path(dir)
            guard current.isDirectory, current.volume == outputRoot.volume, current.inode == outputRoot.inode,
                  current.mode == outputRoot.mode else { throw X.invalid }
            try Self.unused(dir.appendingPathComponent(input.app.lastPathComponent).path)
            guard beforeLaunch else { return }
            try ready.check()
            let extract = ready.root.deletingLastPathComponent()
            for tree in restored {
                try tree.check()
                guard tree.root==root,tree.evidence==input.evidence,
                      input.stageSeal?.hashes[tree.group]==tree.hash else { throw X.invalid }
            }
            let members=(["extract"] + restored.flatMap(\.group.members)).sorted()
            guard try X.names(root,stamp:X.Stamp.path(root)) == members,
                  try X.names(extract,stamp:X.Stamp.path(extract)) == [options.version]
            else { throw X.invalid }
        }

        func permits(_ r: BuildRequest) -> Bool {
            let id = options.title
            guard r.keys.isEmpty, r.titleKeys == nil, r.firmware == nil,
                  r.base == root.path, r.work == root.path, r.titleID == id, r.appName == input.app.lastPathComponent,
                  r.originalInputs == [options.app], r.outDir == options.out, r.update == nil,
                  r.dlc.isEmpty, r.updateVersion == nil, r.bundleID == nil, r.dataDir == nil,
                  r.enginePath == nil, (r.macSign ?? "-") == "-", r.compat.buildable, r.compat.extraArgs.isEmpty,
                  let e = r.compat.engine, e.id == "nxnative",
                  let data = try? Data(contentsOf:Paths.resources.appendingPathComponent("engines/nxnative.json")),
                  let stock = try? JSONDecoder().decode(EngineManifest.self,from:data),
                  e == stock else { return false }
            #if NT_TEST_CLI
            return r.verifiedResourceSource == nil && r.checkoutOverride == options.engine
            #else
            return options.engine == nil && (r.checkoutOverride.map({ $0 == e.path }) ?? true)
            #endif
        }

        func requireDriver(at root: String) throws {
            let actual=try InstalledStageTarget.read(URL(fileURLWithPath:root,isDirectory:true))
            guard expected==nil || expected==actual.chain, driver==nil || driver==actual else { throw X.invalid }
            if restored.contains(where: { $0.group != .fonts }) {
                guard target==actual, input.stageSeal?.chain==actual.chain else { throw X.invalid }
            }
            let path = URL(fileURLWithPath:root).appendingPathComponent("dm/games/\(options.title)/game.tsv")
            let bytes = try X.bytes(path,nextTo:X.Stamp.path(path),max:1<<20,keep:true).data
            guard let display = input.receipt.gameVersion, let body = String(data:bytes,encoding:.utf8),
                  InstalledRebuild.profileAgrees(body,version:options.version,display:display) else { throw X.invalid }
            driver=actual
        }

        func requireCommand(_ args: [String]) throws {
            func matches(_ name: String, _ expected: String) -> Bool {
                let ids = args.indices.filter { args[$0] == name }
                guard let first = ids.first, ids.count == 1, first+1 < args.count else { return false }
                return args[first+1] == expected
            }
            guard args.count > 2, args[2] == root.path, matches("--work-dir",root.path),
                  matches("--package",options.version), matches("--title-id",options.title),
                  Set(["--aoc-dir","--keys","--update","--program-index"]).isDisjoint(with:args)
            else { throw X.invalid }
        }

        func request(compat: Compat) -> BuildRequest {
            var r = BuildRequest(keys:"",titleKeys:nil,firmware:nil,base:root.path,update:nil,
                                 outDir:options.out,appName:input.app.lastPathComponent,work:root.path,
                                 compat:compat,titleID:options.title,checkoutOverride:options.engine,
                                 originalInputs:[options.app])
            r.installed = self
            return r
        }
        func clean() throws { try scratch.discard() }
        /// A -> B -> C: capture B's actual groups after a driver change. A stale
        /// candidate from A never acquires the identity of B by relabelling.
        func finish(_ app:URL,verified:BuildReceipt?,stop:()->Bool) throws -> BuildReceipt {
            try check(beforeLaunch:false)
            try ready.checkAfterPacking()
            let receipt:BuildReceipt
            if let verified { receipt=verified }
            else {
                guard case .valid(let value)=BuildReceiptStore.readAndVerify(app:app) else { throw X.invalid }
                receipt=value
            }
            guard ready.record==input.evidence,
                  receipt.titleID==input.evidence.title,
                  receipt.gameVersion==input.receipt.gameVersion else { throw X.invalid }
            guard let driver else { throw X.invalid }
            try driver.verifyOutput(receipt.shaders?.dmshChain)
            try InstalledAppInput.checkImage(in:app,expected:ready.record)
            let seal=try InstalledStages.capture(root,record:ready.record,chain:receipt.shaders?.dmshChain,
                                                 store:store,previous:restored,stop:stop)
            try ready.checkAfterPacking()
            try check(beforeLaunch:false)
            guard !stop() else { throw X.invalid }
            try driver.verifyOutput(receipt.shaders?.dmshChain)
            try InstalledAppInput.writeIntoStaging(app,evidence:ready.record,stages:seal,expected:receipt)
            return receipt
        }
        deinit { try? clean(); close(lease) }
    }
}
