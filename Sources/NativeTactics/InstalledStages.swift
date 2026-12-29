import CryptoKit
import Darwin
import Foundation

/// A verified snapshot of optional build outputs. It is never a substitute for an
/// extraction. The regular builders must still validate their own keys and inputs.
/// Neither SQLite databases nor executable code are local-stage inputs.
enum InstalledStages {
    typealias X = InstalledExtraction
    typealias E = InstalledBuild.Evidence
    typealias Store = InstalledStore
    static let marker = "Contents/Resources/dm/nt_local_stages.v1"
    static let limit: Int64 = 20 << 30
    static let fonts = Set(["chinese_simplified", "chinese_simplified_ext", "chinese_traditional",
                            "korean", "nintendo_ext", "standard"].map { "font/" + $0 + ".ttf" })
    static let tables = Set(["README.md","c1_full.tsv","cb_extent.tsv","game.tsv","geo_pairs.tsv",
                             "pso_manifest.tsv.gz","pso_pairs.tsv","shader_facts.tsv","shader_map.tsv","shader_pairs.tsv"])
    // Auto-generated profiles need not contain the documentation. The build
    // can select a prewarm manifest by the rewritten main's 128-bit build ID.
    // Keep every recognized file in the digest on both capture and restore.
    static let requiredTables = tables.subtracting(["README.md"])
    static func profileTable(_ name:String) -> Bool {
        tables.contains(name) || name=="geo_mesh.tsv" || matches(name,#"pso_build_[0-9a-f]{32}\.tsv\.gz"#)
    }
    // Unsupported formats lose this optional accelerator, never the whole build.
    static let meshLimit:Int64 = 1 << 20
    static func plainMeshPairs(_ data:Data) -> Bool {
        guard data.count <= meshLimit, !data.contains(0), let text=String(data:data,encoding:.utf8)
        else { return false }
        var pairs=Set<String>()
        for line in text.components(separatedBy:"\n") {
            if line.isEmpty || line.hasPrefix("#") { continue }
            let bytes=Array(line.utf8)
            guard bytes.count==33, bytes[16]==9,
                  bytes.enumerated().allSatisfy({ i,b in
                      i==16 || (48...57).contains(b) || (97...102).contains(b)
                  }), pairs.insert(line).inserted else { return false }
        }
        return !pairs.isEmpty
    }
    static let locks:Set<String> = [".mac-work.pso.lock",".mac.pso.lock"]
    enum Group: String, CaseIterable {
        case fonts, libraries, pipelines
        var members: [String] {
            switch self {
            case .fonts: return ["font","font.key"]
            case .libraries: return ["profile","shader"]
            case .pipelines: return ["pso"]
            }
        }
    }

    /// The optional marker and the mandatory record are sealed by the same signature.
    /// No commands, paths or filenames come from this marker.
    struct Seal: Equatable {
        let binding:String
        let chain:String
        let hashes:[Group:String]
        var encoded:Data {
            let fields=["NT-STAGES-1",binding,chain]+Group.allCases.map { hashes[$0] ?? "-" }
            return Data((fields.joined(separator:"\t")+"\n").utf8)
        }
        static func parse(_ bytes:Data, for record:E, chain:String) -> Self? {
            guard bytes.count <= 384, bytes.last == 10, record.valid, validChain(chain),
                  let data=String(data:bytes.dropLast(),encoding:.ascii) else { return nil }
            let fields=data.split(separator:"\t",omittingEmptySubsequences:false).map(String.init)
            guard fields.count == 6 else { return nil }
            var hashes:[Group:String]=[:]
            for (g,k) in zip(Group.allCases,fields.dropFirst(3)) where k != "-" {
                guard InstalledBuild.validSHA(k) else { return nil }
                hashes[g]=k
            }
            let out=Self(binding:Store.key(record),chain:chain,hashes:hashes)
            return !hashes.isEmpty && out.encoded == bytes ? out : nil
        }
    }

    static func validChain(_ n:String) -> Bool {
        n.utf8.count == 12 && n.utf8.allSatisfy{ (48...57).contains($0) || (97...102).contains($0) }
    }
    static func matches(_ value:String,_ pattern:String) -> Bool {
        value.range(of:"\\A(?:"+pattern+")\\z",options:.regularExpression) != nil
    }
    private static let gpu="applegpu_g[0-9]{1,3}[a-z]?"
    private static let batches="pso/mac-work/batches."
    private static let trimTag="trim-[0-9a-f]{12}"
    private static let warmArchive="[0-9a-f]{24}\\.(?:mtl4a|\(trimTag))"

    // mac_pso uses the default part limits. The fifth field is the trimmer's
    // digest, not a path or a promise that every final archive was reduced.
    static func partRecord(_ text:String, limit:Int) -> (count:Int,trim:String)? {
        guard text.utf8.count<=512,text.last=="\n" else { return nil }
        let fields=text.dropLast().split(separator:"\t",omittingEmptySubsequences:false).map(String.init)
        guard fields.count==4 || fields.count==5,let n=Int(fields[0]),n>0,n<=limit,
              fields[0]==String(n),Array(fields[1...3])==["64000","3758096384","3221225472"],
              fields.count==4 || matches(fields[4],trimTag) else { return nil }
        return (n, fields.count==5 ? fields[4] : "")
    }

    private struct External:Decodable {
        let batch:String
        let outputs:[String?]
    }
    private struct WarmKey:Decodable {
        let key:String
        let outputs:[[Int64]]
    }

    // Only the new layouts need additional proof. Reuse scan's full hashes.
    // The device and inode in a receipt can change when a tree is cloned.
    private static func checkRecords(_ root:URL,_ entries:[String:X.Stamp],_ hashes:[String:String],
                                     _ counts:[String:Int],_ folders:[String],_ cuts:[String],
                                     stop:()->Bool) throws {
        let work="pso/mac-work/",out="pso/mac/"
        func data(_ p:String,_ max:Int64 = 16384) throws -> Data {
            guard let stamp=entries[p],!stop() else { throw X.invalid }
            return try X.bytes(root.appendingPathComponent(p),nextTo:stamp,max:max,keep:true,stop:stop).data
        }
        func key(_ p:String) throws -> String {
            let raw=try data(p,65)
            guard raw.count==65,raw.last==10,let k=String(data:raw.dropLast(),encoding:.ascii),
                  InstalledBuild.validSHA(k) else { throw X.invalid }
            return k
        }
        func receipt(_ path:String,_ prefix:String) throws -> [Any] {
            let raw=try data(path,16<<20)
            guard raw.count>65,raw[64]==10 else { throw X.invalid }
            let payload=raw.dropFirst(65)
            guard payload.starts(with:prefix.utf8),
                  raw.prefix(64).elementsEqual(X.hex(SHA256.hash(data:payload)).utf8),
                  let result=try JSONSerialization.jsonObject(with:payload) as? [Any] else { throw X.invalid }
            return result
        }
        func external(_ p:String,_ k:String,_ files:[String],failed:String? = nil) throws {
            guard entries[p] != nil else { return }
            let note=try JSONDecoder().decode(External.self,from:data(p,1<<20))
            let values=try files.map { file -> String? in
                guard let digest=hashes[file] else { throw X.invalid }
                return digest
            }
            guard note.batch==k,note.outputs==values+[failed] else { throw X.invalid }
        }
        func sameHex(_ text:String,_ bytes:Data) -> Bool {
            let alphabet=Array("0123456789abcdef".utf8)
            guard text.utf8.count==2*bytes.count else { return false }
            var input=text.utf8.makeIterator()
            for b in bytes {
                if input.next() != alphabet[Int(b>>4)] || input.next() != alphabet[Int(b & 15)] { return false }
            }
            return true
        }
        for folder in folders {
            let parts=folder.dropFirst(batches.count).split(separator:"/")
            let arch=String(parts[0]),name=String(parts[1]),base=folder+"/"
            let p=base+arch+".mtl4a", marker=base+"key."+arch
            let k=try key(marker)
            let row=try receipt(base+"nt-group."+arch+".json","[1,\"\(name)\",\"\(k)\",")
            guard row.count==7,let id=row[3] as? [Int64],id.count==5,id[2]==entries[p]?.bytes,
                  let edge=row[4] as? String,InstalledBuild.validSHA(edge),let digest=row[5] as? String,
                  digest==hashes[p],row[6] is NSNull else { throw X.invalid }
            try external(marker+".ntp",k,[p])
        }
        for (arch,n) in counts {
            let marker=work+"key."+arch
            let k=try key(marker)
            let record=try receipt(work+"nt-ix3."+arch+".json","[2,\"\(k)\",true,null,[")
            guard record.count==5,let rows=record[4] as? [[Any]],rows.count==n else { throw X.invalid }
            var archives=[String](),indexes=[String]()
            for (i,row) in rows.enumerated() {
                let stem=arch+(n==1 ? "" : String(format:"-part-%02d-of-%02d",i+1,n))
                let name=stem+".mtl4a", index=out+stem+".keys"
                guard row.count==5,(row[0] as? String)==name,let id=row[1] as? [Int64],id.count==5,
                      id[2]==entries[out+name]?.bytes,let digest=row[2] as? String,digest==hashes[out+name],
                      let ix=row[3] as? String,let binding=row[4] as? String else { throw X.invalid }
                let keys=try data(index,8<<20)
                guard keys.count>=16 else { throw X.invalid }
                let count=keys[12..<16].reversed().reduce(0) { ($0<<8)+Int($1) }
                guard keys.starts(with:"DMPSOIX3".utf8),sameHex(ix,keys),
                      keys[8]==(keys.count==16 ? 0 : 1),keys[9..<12].allSatisfy({$0==0}),
                      count==(keys.count-16)/8
                else { throw X.invalid }
                if keys.count>16 {
                    let bound=try data(index+".bind",104)
                    guard bound.starts(with:"DMPSOBD1".utf8),sameHex(binding,bound),
                          bound[8..<40].elementsEqual(SHA256.hash(data:Data(name.utf8))),
                          bound.suffix(32).elementsEqual(SHA256.hash(data:keys)) else { throw X.invalid }
                } else if !matches(binding,"[0-9a-f]{208}") { throw X.invalid }
                archives.append(out+name)
                indexes.append(index)
            }
            try external(marker+".ntp",k,archives+(n>1 ? indexes : []))
        }

        // A prewarm .key records only size and mtime. Require independent byte
        // evidence for the whole input, and the same cut in the public outputs.
        func current(_ path:String,_ state:[Int64]) -> Bool {
            guard let s=entries[path],state.count==2,state[0]==s.bytes else { return false }
            return state[1]/1_000_000_000==Int64(s.modSec) && state[1]%1_000_000_000==Int64(s.modNS)
        }
        var published=[String:Set<String>]()
        for (p,digest) in hashes where p.hasPrefix(out) && p.contains("-prewarm-") && p.hasSuffix(".mtl4a") {
            let arch=String(p.dropFirst(out.count).prefix(while:{$0 != "-"}))
            published[arch,default:[]].insert(digest)
        }
        for path in cuts {
            let arch=String(path.split(separator:"/")[3])
            let base=String(path.dropLast(18))
            let file=base+".mtl4a", failed=base+".failed", note=base+".key.ntp"
            let raw=try JSONDecoder().decode(WarmKey.self,from:data(base+".key"))
            guard InstalledBuild.validSHA(raw.key),raw.outputs.count==2,
                  current(file,raw.outputs[0]),current(failed,raw.outputs[1]),
                  (entries[file]?.bytes ?? 0)>0,entries[failed]?.bytes==0,entries[base+".sparse"]==nil,
                  entries[note] != nil,let omitted=hashes[failed],let digest=hashes[path],
                  published[arch]?.remove(digest) != nil else { throw X.invalid }
            try external(note,raw.key,[file],failed:omitted)
        }
    }

    enum Entry { case include, omit, reject }
    /// Unknown files, extra indexes, dotfiles, scripts and compiler logs from the
    /// cache are rejected. Only the producer can omit known ephemeral entries.
    static func classify(_ path:String, _ dir:Bool, group:Group, producing:Bool, id:String, chain:String) -> Entry {
        var ok=false
        if group == .fonts {
            ok = dir ? path=="font" : (fonts.contains(path) || path=="font.key")
        } else if group == .libraries {
            if dir {
                ok=["shader","shader/pkg","shader/cache","profile","profile/"+id].contains(path)
            } else if producing && ["shader/cache/cas-\(chain).db","shader/cache/c1_guard.memo",
                                    "shader/cache/cb_extent.memo"].contains(path) {
                return .omit
            } else if path.hasPrefix("profile/"+id+"/") {
                ok=profileTable(String(path.dropFirst(9+id.utf8.count)))
            } else {
                ok=["shader/pkg.key","shader/pkg.outputs.key","shader/mac-b-\(chain).key",
                    "shader/cache/b-\(chain).img","profile/\(id).derived.key","profile/\(id).derived.split.key"].contains(path)
                    || matches(path,#"shader/pkg/(vs|hs|ds|gs|ps|cs)_[a-zA-Z0-9_-]{1,140}\.bin"#)
            }
        } else if path.hasPrefix(batches) {
            let parts=path.dropFirst(batches.count).split(separator:"/",omittingEmptySubsequences:false)
            guard let first=parts.first, matches(String(first),gpu) else { return .reject }
            if parts.count==1 { return dir ? .include : .reject }
            guard matches(String(parts[1]),"c?(?!00000)[0-9]{5}") else { return .reject }
            if dir { return parts.count==2 ? .include : .reject }
            guard parts.count==3 else { return .reject }
            let file=String(parts[2])
            if producing && file=="metal-tt.\(first).log" { return .omit }
            ok=["\(first).mtl4a","bases.mtl4-json","key.\(first)","key.\(first).ntp","nt-group.\(first).json"].contains(file)
        } else if dir {
            ok=["pso","pso/mac","pso/mac-work","pso/mac-work/prewarm","pso/mac-work/prewarm/export",
                "pso/mac-work/prewarm/tables"].contains(path)
                || matches(path,"pso/mac-work/prewarm/\(gpu)")
        } else if producing && (["pso/.mac-work.pso.lock","pso/.mac.pso.lock",
                                 "pso/mac-work/prewarm/host.log"].contains(path)
            || matches(path,"pso/mac-work/metal-(pack|tt)\\.\(gpu)\\.log")) {
            return .omit
        } else if path.hasPrefix("pso/mac/") {
            ok=matches(path,"pso/mac/((archive|prebuilt|prewarm|rest_pairs)\\.tsv|\(gpu)(-part-[0-9]{2,4}-of-[0-9]{2,4})?\\.(mtl4a|keys|keys\\.bind)|\(gpu)-prewarm-[0-9]{2,4}\\.(mtl4a|keys))")
        } else if path.hasPrefix("pso/mac-work/prewarm/") {
            ok=matches(path,"pso/mac-work/prewarm/(rows\\.tsv|export/(key|prewarm(\\.published)?\\.tsv|prewarm_export\\.json)|tables/(shader_map|c1_full|cb_extent)\\.tsv|\(gpu)/([0-9a-f]{24}\\.(failed|key|mtl4a|\(trimTag)|sparse|key\\.ntp)|batch-[0-9]{2,4}\\.(keys|members)))")
        } else {
            ok=matches(path,"pso/mac-work/(run\\.key|bases\\.mtl4-json|key\\.\(gpu)(?:\\.ntp)?|parts\\.\(gpu)|nt-ix3\\.\(gpu)\\.json)")
        }
        return ok ? .include : .reject
    }

    /// Only known public/work counterparts. Two names alone cannot justify a pair.
    static func matchedPSOPair(_ paths:[String]) -> Bool {
        guard paths.count==2,let output=paths.first(where:{$0.hasPrefix("pso/mac/")}),
              let auxiliary=paths.first(where:{$0.hasPrefix("pso/mac-work/")}) else { return false }
        if output=="pso/mac/prewarm.tsv" {
            return auxiliary=="pso/mac-work/prewarm/export/prewarm.published.tsv"
        }
        let parts=output.dropFirst(8).components(separatedBy:"-prewarm-")
        guard parts.count==2,matches(parts[0],"applegpu_g[0-9]{1,3}[a-z]?") else { return false }
        let name=parts[1].components(separatedBy:".")
        guard name.count==2, matches(name[0],"[0-9]{2,4}") else { return false }
        let prefix="pso/mac-work/prewarm/\(parts[0])/"
        switch name[1] {
        case "keys":
            return auxiliary==prefix+"batch-"+name[0]+".keys"
        case "mtl4a":
            return auxiliary.hasPrefix(prefix) && matches(String(auxiliary.dropFirst(prefix.count)),warmArchive)
        default: return false
        }
    }

    /// The driver rewrites these in the next work directory. Its two fast keys
    /// include the original library path and inode. The root compiler script
    /// embeds paths to the old library. Retain all batch keys and witnesses.
    /// Existing stored trees, including legacy ones, always hash every entry.
    static let pipelineScratch:Set<String> = [
        "pso/mac-work/run.key",
        "pso/mac-work/bases.mtl4-json",
        "pso/mac-work/prewarm/rows.tsv",
        "pso/mac-work/prewarm/tables/shader_map.tsv",
        "pso/mac-work/prewarm/tables/c1_full.tsv",
        "pso/mac-work/prewarm/tables/cb_extent.tsv",
        "pso/mac-work/prewarm/export/key",
        "pso/mac-work/prewarm/export/prewarm_export.json",
        "pso/mac-work/prewarm/export/prewarm.tsv",
        "pso/mac-work/prewarm/export/prewarm.published.tsv"
    ]

    struct Tree {
        let root:URL
        let group:Group
        let evidence:E
        let chain:String
        let entries:[String:X.Stamp]
        let hash:String
        // Included in source race checks even when not copied. In particular,
        // validate both names of a hard-linked published prewarm table.
        var sourceOnly:[String:X.Stamp]=[:]
        // Computed during the mandatory read. Retain the digests for comparing
        // a verified driver output with its original signed pipeline group.
        var pipelineHashes:[String:String]=[:]
        var checkedReceipts=false
        func check() throws {
            try X.canonical(root)
            for listing in [entries,sourceOnly] {
                for (name,stamp) in listing {
                    guard try X.Stamp.path(root.appendingPathComponent(name),allowPair:stamp.count==2)==stamp
                    else { throw X.invalid }
                }
            }
        }
    }

    /// Validate the complete names emitted by pso_offline.py. Render and compute
    /// batches are numbered independently. Published parts can merge many batches.
    private static func checkPipelines(_ root:URL,_ entries:[String:X.Stamp],_ hashes:[String:String],
                                       chain:String,stop:()->Bool) throws -> Bool {
        let out="pso/mac/", work="pso/mac-work/"
        func present(_ path:String) -> Bool { entries[path].map { !$0.isDirectory && $0.bytes>0 } ?? false }
        func text(_ path:String) throws -> String {
            guard let stamp=entries[path],present(path) else { throw X.invalid }
            let bytes=try X.bytes(root.appendingPathComponent(path),nextTo:stamp,max:16384,keep:true,stop:stop)
            guard let value=String(data:bytes.data,encoding:.utf8) else { throw X.invalid }
            return value
        }
        func number(_ n:Int) -> String { n<10 ? "0\(n)" : String(n) }
        guard entries["pso/mac-work"]?.isDirectory==true,
              try text(out+"prebuilt.tsv").hasPrefix("chain\t\(chain)\n") else { throw X.invalid }
        let archive=try text(out+"archive.tsv").components(separatedBy:"\n")
        // mac_pso uses the stock pso_offline batch sizes. A different layout is a miss.
        func batchCount(_ field:String,_ size:Int) throws -> Int {
            let rows=archive.filter { $0.hasPrefix(field+"\t") }
            guard rows.count==1,let count=Int(rows[0].dropFirst(field.count+1)),count>=0,
                  rows[0]==field+"\t"+String(count) else { throw X.invalid }
            return count==0 ? 0 : (count-1)/size+1
        }
        let render=try batchCount("bases",1000), compute=try batchCount("compute",16)
        let total=render+compute
        guard total<=entries.count else { throw X.invalid }
        var counts=[String:Int](), actual=Set<String>(), expected=Set<String>()
        var folders=[String](),warm=[String:Int](),cuts=[String]()
        var formats=Set<String>(),cutFormats=Set<String>()
        var directory=false,external=false
        for (path,stamp) in entries {
            if path.hasPrefix(out),!path.hasSuffix(".tsv") {
                guard present(path) else { throw X.invalid }
                let name=String(path.dropFirst(out.count))
                actual.insert(name)
                if name.contains("-prewarm-"),name.hasSuffix(".mtl4a") {
                    let arch=String(name.prefix(while:{$0 != "-"}))
                    warm[arch,default:0]+=1
                }
            } else if path.hasPrefix(work+"parts.") {
                let arch=String(path.dropFirst((work+"parts.").count))
                guard let fields=partRecord(try text(path),limit:total),
                      present(work+"key."+arch),present(work+"nt-ix3."+arch+".json") else { throw X.invalid }
                formats.insert(fields.trim)
                counts[arch]=fields.count
            } else if path.hasPrefix(work+"key.") || path.hasPrefix(work+"nt-ix3.") {
                let arch=path.split(separator:".")[1]
                guard present(work+"parts."+String(arch)) else { throw X.invalid }
                if path.hasSuffix(".ntp") { external=true }
            } else if path.hasPrefix(work+"prewarm/"),path.contains(".trim-") {
                guard present(path),let suffix=path.split(separator:".").last else { throw X.invalid }
                cuts.append(path)
                cutFormats.insert(String(suffix))
            } else if stamp.isDirectory,path.hasPrefix(batches) {
                let parts=path.dropFirst(batches.count).split(separator:"/")
                let arch=String(parts[0])
                guard total>0,present(work+"parts."+arch) else { throw X.invalid }
                directory=true
                if parts.count==1 { continue }
                let folder=path+"/"
                guard present(folder+arch+".mtl4a"),present(folder+"key."+arch),
                      present(folder+"nt-group."+arch+".json"),let index=Int(parts[1].suffix(5)),
                      index<=(parts[1].hasPrefix("c") ? compute : render)
                else { throw X.invalid }
                if entries[folder+"key."+arch+".ntp"] != nil { external=true }
                folders.append(path)
            }
        }
        let archs=counts.keys.sorted()
        let files=archs.compactMap { arch in counts[arch].map { "\(arch) \($0)" } }
        let split=counts.values.contains(where:{$0>1})
        // Each GPU and batch number has one canonical path. Count after bounding
        // the indices to catch missing last batches as well as interior gaps.
        let strict=external || (total==1 && directory) || formats.contains(where:{!$0.isEmpty}) || !cuts.isEmpty
        guard formats.count<=1,cutFormats.count<=1,
              cuts.isEmpty || formats.isEmpty || formats==cutFormats,
              !actual.isEmpty,(total==0)==archs.isEmpty,
              folders.count==((total>1 || strict) ? total*archs.count : 0),
              counts.values.reduce(0,+)<=actual.count/2,
              archive.filter({$0.hasPrefix("arch\t")}) == ["arch\t"+archs.joined(separator:" ")],
              archive.filter({$0.hasPrefix("files\t")}) == (split ? ["files\t"+files.joined(separator:" ")] : [])
        else { throw X.invalid }
        for arch in archs {
            guard let n=counts[arch], !stop() else { throw X.invalid }
            for i in 1...n {
                let stem=n==1 ? arch : arch+"-part-"+number(i)+"-of-"+number(n)
                expected.insert(stem+".mtl4a")
                expected.insert(stem+".keys")
                // nt_pso_binding._publish omits the binding for a header-only index.
                guard let size=entries[out+stem+".keys"]?.bytes,size>=16,size<=8<<20,
                      (size-16)%8==0 else { throw X.invalid }
                if size>16 {
                    guard entries[out+stem+".keys.bind"]?.bytes==104 else { throw X.invalid }
                    expected.insert(stem+".keys.bind")
                }
            }
        }
        for (arch,n) in warm {
            guard (archs.isEmpty || counts[arch] != nil),!stop() else { throw X.invalid }
            for i in 0..<n {
                let stem=arch+"-prewarm-"+number(i)
                expected.insert(stem+".mtl4a")
                if present(out+stem+".keys") { expected.insert(stem+".keys") }
            }
        }
        if entries[out+"prewarm.tsv"] != nil {
            let rows=try text(out+"prewarm.tsv").components(separatedBy:"\n")
            guard let count=warm.values.first,warm.values.allSatisfy({$0==count}),
                  rows.filter({$0.hasPrefix("files\t")})==["files\t\(count)"] else { throw X.invalid }
        }
        guard actual==expected else { throw X.invalid }
        if strict { try checkRecords(root,entries,hashes,counts,folders,cuts,stop:stop) }
        return strict
    }

    /// Each selected root has a fixed grammar. Directory timestamps and inode
    /// numbers are local race checks. File mtimes are also part of PSO identity.
    static func scan(_ root:URL, _ group:Group, record:E, chain:String, producer:Bool=false,
                     previous:Tree?=nil, stop:()->Bool = { false }) throws -> Tree {
        guard record.valid, validChain(chain), !stop() else { throw X.invalid }
        try X.canonical(root)
        let top=try X.Stamp.path(root)
        guard top.isDirectory else { throw X.invalid }
        var entries:[String:X.Stamp]=[:], pairs:[ino_t:[String]]=[:]
        var hashes=[String:String]()
        let id=record.title
        var sum:Int64=0
        var fingerprint=SHA256()
        func field(_ v:String) { fingerprint.update(data:Data((String(v.utf8.count)+":"+v).utf8)) }
        field("NT-STAGE-TREE-1");field(group.rawValue);field(Store.key(record));field(chain)
        func visit(_ path:String,_ depth:Int) throws {
            guard !stop(),depth<10,entries.count<16384,path.utf8.count<512 else { throw X.invalid }
            let url=root.appendingPathComponent(path)
            let stamp=try X.Stamp.path(url,allowPair:producer && group == .pipelines)
            guard stamp.volume==top.volume else { throw X.invalid }
            // Some driver revisions keep the previous image and its companion
            // key. Ignore only the exact, still-unchanged pair from this restore.
            // This exception cannot be used when reading a saved cache.
            if producer,group == .libraries,let old=previous,old.group==group,
               old.root.path==root.path,old.chain != chain,old.evidence==record,
               validChain(old.chain),!stamp.isDirectory,old.entries[path]==stamp,
               path=="shader/cache/b-\(old.chain).img" || path=="shader/mac-b-\(old.chain).key" {
                return
            }
            switch classify(path,stamp.isDirectory,group:group,producing:producer,id:id,chain:chain) {
            case .reject: throw X.invalid
            case .omit:
                guard !stamp.isDirectory, stamp.count==1,
                      !path.hasSuffix(".log") || path.hasSuffix("/host.log") || stamp.bytes==0
                else { throw X.invalid }
                return
            case .include: break
            }
            guard entries.updateValue(stamp,forKey:path)==nil else { throw X.invalid }
            let local = producer && group == .pipelines && !stamp.isDirectory && pipelineScratch.contains(path)
            if !local { field(stamp.isDirectory ? "D" : "F");field(path) }
            if stamp.isDirectory {
                let hidden:Set<String> = producer && path=="pso" ? locks : []
                for item in try X.names(url,stamp:stamp,knownHidden:hidden) {
                    try visit(path+"/"+item,depth+1)
                }
            } else {
                guard stamp.bytes>=0,stamp.bytes<=limit-sum,stamp.modNS>=0,stamp.modNS<1_000_000_000
                else { throw X.invalid }
                sum+=stamp.bytes
                if stamp.count==2 { pairs[stamp.inode,default:[]].append(path) }
                let mesh=group == .libraries && path=="profile/\(id)/geo_mesh.tsv"
                let value=try X.bytes(url,nextTo:stamp,max:mesh ? meshLimit : limit,keep:mesh,stop:stop)
                guard !mesh || plainMeshPairs(value.data) else { throw X.invalid }
                let digest=value.hash
                if !local { field(String(stamp.bytes));field(digest) }
                if group == .pipelines {
                    hashes[path]=digest
                    if !local { field(String(stamp.modSec));field(String(stamp.modNS)) }
                }
            }
        }
        for r in group.members { try visit(r,1) }
        for names in pairs.values {
            guard matchedPSOPair(names),entries[names[0]] == entries[names[1]] else { throw X.invalid }
        }
        func present(_ k:String) -> Bool { entries[k].map{ !$0.isDirectory && $0.bytes>0 } ?? false }
        var checked=false
        switch group {
        case .fonts:
            guard present("font.key"),fonts.allSatisfy(present) else { throw X.invalid }
        case .libraries:
            guard ["shader/pkg.key","shader/pkg.outputs.key","shader/cache/b-\(chain).img",
                   "shader/mac-b-\(chain).key","profile/\(id).derived.key",
                   "profile/\(id).derived.split.key"].allSatisfy(present),
                  requiredTables.allSatisfy({present("profile/\(id)/"+$0)}),
                  entries.keys.filter({$0.hasPrefix("profile/\(id)/")}).allSatisfy(present),
                  entries.keys.contains(where:{$0.hasPrefix("shader/pkg/") && present($0)}) else { throw X.invalid }
        case .pipelines:
            checked=try checkPipelines(root,entries,hashes,chain:chain,stop:stop)
        }
        var sourceOnly=[String:X.Stamp]()
        if producer && group == .pipelines {
            for path in pipelineScratch {
                if let info=entries.removeValue(forKey:path) {
                    guard !info.isDirectory else { throw X.invalid }
                    sourceOnly[path]=info
                }
            }
        }
        let tree=Tree(root:root,group:group,evidence:record,chain:chain,entries:entries,
                      hash:X.hex(fingerprint.finalize()),sourceOnly:sourceOnly,
                      pipelineHashes:checked ? hashes.filter{ entries[$0.key] != nil } : [:],
                      checkedReceipts:checked)
        try tree.check()
        guard try X.Stamp.path(root)==top, !stop() else { throw X.invalid }
        return tree
    }

    /// Only call inside an unpublished scratch directory. Every cloned regular file
    /// is independent, including the two members of a known PSO hard-link pair.
    static func copy(_ source:Tree, to root:URL, stop:()->Bool = { false }) throws -> Tree {
        try source.check()
        try X.canonical(root)
        guard root.path != source.root.path, !root.path.hasPrefix(source.root.path+"/") else { throw X.invalid }
        for key in source.entries.keys.sorted() {
            guard !stop(),let stamp=source.entries[key] else { throw X.invalid }
            let target=root.appendingPathComponent(key)
            if stamp.isDirectory {
                let p=try X.directory(target.deletingLastPathComponent())
                defer { close(p) }
                guard mkdirat(p,target.lastPathComponent,0o700)==0 else { throw X.invalid }
            } else {
                try X.clone(source.root.appendingPathComponent(key),target,stamp)
            }
        }
        let copy=try scan(root,source.group,record:source.evidence,chain:source.chain,stop:stop)
        try source.check()
        guard copy.hash==source.hash else { throw X.invalid }
        return copy
    }
}
