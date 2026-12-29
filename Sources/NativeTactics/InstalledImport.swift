import Darwin
import Foundation

/// Only a managed first build can produce an optional extraction for later
/// updates. In particular, a path supplied as --work is never an authority.
enum InstalledImport {
    typealias X=InstalledExtraction
    static let variable="NT_IMPORT_WITNESS_V1"
    static let external=["DMSH_CAS","DMSH_CAS_SHARED","DMSH_PREFILL"]

    static func environment(_ source:[String:String], token:String?, local:Bool) -> [String:String] {
        var result=source
        result.removeValue(forKey:variable)
        if local {
            result=ShaderSnapshotPolicy.unscoped(result)
            for name in external { result.removeValue(forKey:name) }
        } else if let token,validToken(token),external.allSatisfy({ source[$0]==nil }) {
            result[variable]=token
        }
        return result
    }

    static func validToken(_ value:String) -> Bool {
        value.utf8.count==32 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    struct Witness:Equatable {
        let title,version,hash:String
        static func parse(_ bytes:Data,token:String,title:String,selected:String?) -> Self? {
            guard validToken(token),InstalledBuild.isTitle(title),bytes.count<=256,
                  bytes.last==10,let line=String(data:bytes.dropLast(),encoding:.ascii) else { return nil }
            let fields=line.split(separator:"\t",omittingEmptySubsequences:false).map(String.init)
            guard fields.count==5,fields[0]=="NT-IMPORT-1",fields[1]==token,fields[2]==title,
                  fields[3].first=="v",let n=UInt32(fields[3].dropFirst()),fields[3]=="v\(n)",
                  selected==nil || selected==String(n),InstalledBuild.validSHA(fields[4]) else { return nil }
            return Self(title:title,version:fields[3],hash:fields[4])
        }
    }

    static func eligible(_ r:BuildRequest,managed:Bool,work:String) -> Bool {
        #if NT_TEST_CLI
        let owned=(managed && r.checkoutOverride==nil) ||
           (r.checkoutOverride != nil && r.verifiedResourceSource==nil && {
                if case .envOverride = Paths.mode { return true };return false
           }())
        #else
        let owned=managed && r.checkoutOverride==nil
        #endif
        guard owned,!Paths.mode.isPortableOrCustom,!Paths.mode.isOffline,
              r.installed==nil,r.work==nil,r.engineOut==nil,r.enginePath==nil,
              r.dlc.isEmpty,r.compat.buildable,r.compat.extraArgs.isEmpty,
              (r.macSign ?? "-")=="-",InstalledBuild.isTitle(r.titleID),
              r.effectiveBundleID=="org.nxnative."+r.titleID.lowercased(),
              r.workDirRoot==Paths.defaultWorkDirRoot.path,
              work==Builder.workDir(r), work.hasPrefix(Paths.defaultWorkDirRoot.path+"/nxnative/"+r.titleID+"_"),
              let engine=r.compat.engine, engine.id=="nxnative",
              engine.command==["{python}","{engine}/scripts/build_ipa_from_nsp.py","{base}","--platform","mac-app","--progress","json"],
              let data=try? Data(contentsOf:Paths.resources.appendingPathComponent("engines/nxnative.json")),
              let stock=try? JSONDecoder().decode(EngineManifest.self,from:data), engine==stock else { return false }
        if r.update != nil {
            guard let raw=Builder.selectedUpdateVersion(r),let ver=UInt32(raw),String(ver)==raw else { return false }
        }
        let paths=[r.base]+(r.update.map { [$0] } ?? [])
        guard paths.allSatisfy({ $0.hasPrefix("/") && ["nsp","nsz","xci","xcz"].contains(($0 as NSString).pathExtension.lowercased()) }),
              NxNativeInput.kind(r.base) == .switch1 else { return false }
        var previous=stat()
        return lstat(r.outApp,&previous) != 0 && errno==ENOENT
    }

    static func begin(_ request:BuildRequest,managed:Bool,work:String) -> Session? {
        guard eligible(request,managed:managed,work:work) else { return nil }
        return try? Session(new:URL(fileURLWithPath:work,isDirectory:true),title:request.titleID,
                            selected:Builder.selectedUpdateVersion(request),store:.application)
    }

    /// The caller has validated the work volume. Keep the driver's ordinary
    /// persistent directory; only the one-time receipt is removed when done.
    final class Session {
        private let folder:Int32
        private let work:URL,store:InstalledStore
        private let title:String, selected:String?
        let token:String
        var filename:String { "nt_import_\(token).tsv" }
        private var consumed=false
        private var issued=false
        init(new work:URL,title:String,selected:String?,store:InstalledStore) throws {
            guard InstalledBuild.isTitle(title) else { throw X.invalid }
            let root=work.deletingLastPathComponent()
            try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true,
                                                     attributes:[.posixPermissions:0o700])
            try X.canonical(root)
            let parent=try X.directory(root)
            defer { close(parent) }
            guard mkdirat(parent,work.lastPathComponent,0o700)==0 else { throw X.invalid }
            let fd=try X.directory(work)
            guard flock(fd,LOCK_EX|LOCK_NB)==0 else { close(fd);throw X.invalid }
            self.folder=fd
            self.work=work
            self.title=title
            self.selected=selected
            self.store=store
            token=UUID().uuidString.replacingOccurrences(of:"-",with:"").lowercased()
        }

        func check() throws {
            try X.canonical(work)
            let st=try X.Stamp.descriptor(folder)
            guard st==((try X.Stamp.path(work))),st.mode & 0o077==0 else { throw X.invalid }
        }

        func launchToken() -> String? {
            var st=stat()
            guard !issued,!consumed else { return nil }
            let fresh=(try? check()) != nil &&
                fstatat(folder,filename,&st,AT_SYMLINK_NOFOLLOW) != 0 && errno==ENOENT
            // The driver takes its own flock on this directory in a separate
            // process. Retain the identity descriptor but release our lock first.
            guard flock(folder,LOCK_UN)==0, fresh else { return nil }
            issued=true
            return token
        }

        func consume() throws -> Witness {
            guard issued,!consumed,flock(folder,LOCK_EX|LOCK_NB)==0 else { throw X.invalid }
            consumed=true
            try check()
            let path=work.appendingPathComponent(filename)
            let before=try X.Stamp.path(path)
            let bytes=try X.bytes(path,nextTo:before,max:256,keep:true).data
            guard let parsed=Witness.parse(bytes,token:token,title:title,selected:selected) else { throw X.invalid }
            try check()
            guard try X.Stamp.path(path)==before,unlinkat(folder,filename,0)==0 else { throw X.invalid }
            return parsed
        }

        static func requireSame(_ observed:BuildReceiptReadResult,as expected:BuildReceipt) throws {
            guard case .valid(let current)=observed, current==expected else {
                throw BuildReceiptError.ioFailed("receipt.staging")
            }
        }

        func finish(app:URL,engine:URL,verified:BuildReceipt?,stop:()->Bool) throws -> Bool {
            guard !stop() else { throw X.invalid }
            guard let verified else { return false }
            if try captureIfSupported(app:app,engine:engine,expected:verified,stop:stop) { return true }
            // Optional cache misses must not hide a changed receipt during extraction.
            guard !stop() else { throw X.invalid }
            try Self.requireSame(BuildReceiptStore.readAndVerify(app:app),as:verified)
            return false
        }

        private func captureIfSupported(app:URL,engine:URL,expected:BuildReceipt,stop:()->Bool) throws -> Bool {
            let capture:X.Snapshot
            let seal:InstalledStages.Seal?
            let receipt:BuildReceipt
            do {
                let proof=try consume()
                let root=work.appendingPathComponent("extract").appendingPathComponent(proof.version)
                capture=try X.scan(root,title:title,version:proof.version,stop:stop)
                guard capture.record.extractionSHA256==proof.hash else { return false }
                receipt=try InstalledAppInput.validatedReceipt(app,evidence:capture.record)
                try Self.requireSame(.valid(receipt),as:expected)
                let file=engine.appendingPathComponent("dm/games/\(title)/game.tsv")
                let bytes=try X.bytes(file,nextTo:X.Stamp.path(file),max:1<<20,keep:true,stop:stop).data
                guard let display=receipt.gameVersion, let body=String(data:bytes,encoding:.utf8),
                      InstalledRebuild.profileAgrees(body,version:proof.version,display:display) else { return false }
                try check()
                let archived=try store.persist(capture,stop:stop)
                guard archived.record==capture.record else { return false }
                seal=try InstalledStages.capture(work,record:capture.record,chain:receipt.shaders?.dmshChain,
                                                 store:store,stop:stop)
                try archived.check()
                try capture.check()
                try check()
            } catch let error as BuildReceiptError {
                throw error
            } catch {
                if stop() { throw X.invalid }
                return false
            }
            guard !stop() else { throw X.invalid }
            // Past this boundary a dirty app is a build error, not a cache miss.
            return try InstalledAppInput.writeIntoStaging(app,evidence:capture.record,stages:seal,
                                                          required:false,expected:expected)
        }
        deinit {
            if !consumed { _ = try? consume() }
            close(folder)
        }
    }
}
