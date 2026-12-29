import CryptoKit
import Foundation

extension InstalledStages {
    /// A clone of a signed cache has different device/inode/ctime values.
    /// nt_pso_binding may refresh them after checking the complete archive.
    /// The portable comparison is never used for lookup or as a storage key.
    private static func relocationRecord(_ name:String, _ tree:Tree,
                                         stop:()->Bool) throws -> Data {
        guard let stamp=tree.entries[name], !stop() else { throw X.invalid }
        let bytes=try X.bytes(tree.root.appendingPathComponent(name),nextTo:stamp,
                              max:16<<20,keep:true,stop:stop)
        let raw=bytes.data
        guard raw.count>65, raw[64]==10, bytes.hash==tree.pipelineHashes[name] else { throw X.invalid }
        let payload=raw.dropFirst(65)
        guard raw.prefix(64).elementsEqual(X.hex(SHA256.hash(data:payload)).utf8),
              var body=try JSONSerialization.jsonObject(with:payload) as? [Any] else { throw X.invalid }

        func identity(_ field:Any, archive:String) throws -> [Int64] {
            guard let id=field as? [Int64],id.count==5,id[0]>0,id[1]>0,id[4]>0,
                  let file=tree.entries[archive], !file.isDirectory, id[2]==file.bytes,
                  id[3]>=0, id[3]/1_000_000_000==file.modSec, id[3]%1_000_000_000==file.modNS,
                  tree.pipelineHashes[archive] != nil else { throw X.invalid }
            return id
        }

        // Accept exactly the producer's compact JSON. This prevents a boolean,
        // floating point number or extra field from disappearing on conversion.
        func encoded(_ value:[Any]) throws -> Data {
            try JSONSerialization.data(withJSONObject:value,options:.withoutEscapingSlashes)
        }
        let leaf=(name as NSString).lastPathComponent
        if leaf.hasPrefix("nt-ix3.") {
            guard body.count==5,var rows=body[4] as? [[Any]],!rows.isEmpty else { throw X.invalid }
            for i in rows.indices {
                guard rows[i].count==5,let file=rows[i][0] as? String else { throw X.invalid }
                rows[i][1]=try identity(rows[i][1],archive:"pso/mac/"+file)
            }
            body[4]=rows
            guard try encoded(body)==payload else { throw X.invalid }
            for i in rows.indices { rows[i][1]=NSNull() }
            body[4]=rows
        } else {
            guard body.count==7,leaf.hasPrefix("nt-group."),leaf.hasSuffix(".json") else { throw X.invalid }
            let arch=leaf.dropFirst("nt-group.".count).dropLast(".json".count)
            let folder=name.dropLast(leaf.count)
            body[3]=try identity(body[3],archive:String(folder)+arch+".mtl4a")
            guard try encoded(body)==payload else { throw X.invalid }
            body[3]=NSNull()
        }
        return try encoded(body)
    }

    /// The driver has already run. Compare its *verified output* against the
    /// exact address it restored. If anything else changed, keep the output
    /// under its own ordinary digest. No mutations to either source directory.
    static func relocated(_ produced:Tree, previous:[Tree], store:Store,
                          stop:()->Bool = { false }) throws -> Tree? {
        guard produced.group == .pipelines, produced.checkedReceipts,
              let restored=previous.first(where: { $0.group == .pipelines }),
              restored.checkedReceipts,restored.root==produced.root,restored.chain==produced.chain,
              restored.evidence==produced.evidence,restored.hash != produced.hash,
              restored.entries.keys==produced.entries.keys,
              restored.pipelineHashes.keys==produced.pipelineHashes.keys else { return nil }

        var different=[String]()
        for (name,hash) in produced.pipelineHashes {
            guard !stop(),let old=restored.entries[name],let now=produced.entries[name] else { throw X.invalid }
            if restored.pipelineHashes[name]==hash {
                guard old.bytes==now.bytes,old.modSec==now.modSec,old.modNS==now.modNS else { return nil }
            } else {
                guard name.hasPrefix("pso/mac-work/nt-ix3.") ||
                        (name.hasPrefix("pso/mac-work/batches.") && name.contains("/nt-group.")) else { return nil }
                different.append(name)
            }
        }
        guard !different.isEmpty else { return nil }

        // Reopen the original store by its signed hash. The former working
        // directory is now owned by the producer and cannot witness old bytes.
        let saved=try load(store,record:produced.evidence,group:.pipelines,
                           digest:restored.hash,chain:produced.chain,stop:stop)
        guard saved.checkedReceipts, saved.root != produced.root,
              saved.pipelineHashes==restored.pipelineHashes else { return nil }
        for name in different {
            guard try relocationRecord(name,saved,stop:stop)==relocationRecord(name,produced,stop:stop)
            else { return nil }
        }
        try saved.check()
        try produced.check()
        guard !stop() else { throw X.invalid }
        return saved
    }
}
