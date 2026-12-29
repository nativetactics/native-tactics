import CryptoKit
import Darwin
import Foundation

extension InstalledStages {
    /// Publish only the output of this run. An old hash is never copied forward
    /// as a substitute for a group the new driver could not produce or validate.
    static func capture(_ root:URL, record:E, chain:String?, store:Store, previous:[Tree]=[],
                        stop:()->Bool = { false }) throws -> Seal? {
        guard !stop() else { throw X.invalid }
        guard record.valid, let chain, validChain(chain) else { return nil }
        var saved=[Tree]()
        for g in Group.allCases {
            guard !stop() else { throw X.invalid }
            do {
                let produced=try scan(root,g,record:record,chain:chain,producer:true,
                                      previous:previous.first { $0.group==g },stop:stop)
                if let original=try? relocated(produced,previous:previous,store:store,stop:stop) {
                    saved.append(original)
                    continue
                }
                guard !stop() else { throw X.invalid }
                let checked=try persist(produced,store:store,stop:stop)
                guard checked.group==g, checked.evidence==record, checked.hash==produced.hash,
                      checked.chain==chain else { continue }
                saved.append(checked)
            } catch {
                // This is a cache miss. An interrupted build must still stop.
                if stop() { throw X.invalid }
            }
        }
        var hashes=[Group:String]()
        for tree in saved {
            guard !stop() else { throw X.invalid }
            if (try? tree.check()) != nil { hashes[tree.group]=tree.hash }
        }
        guard !hashes.isEmpty else { return nil }
        return Seal(binding:Store.key(record),chain:chain,hashes:hashes)
    }

    /// Stage stores use different roots and locks from the required local inputs.
    /// No consumer ever treats a content hash discovered by enumeration as trusted.
    static func folder(_ store:Store, record:E, group:Group, create:Bool) throws -> URL {
        guard record.valid else { throw X.invalid }
        let base=try Store.subdirectory(store.base,"local-stages-v1",create:create)
        let parent=try Store.subdirectory(base,record.title,create:create)
        return try Store.subdirectory(parent,group.rawValue,create:create)
    }

    static func load(_ store:Store, record:E, group:Group, digest:String, chain:String,
                     stop:()->Bool = { false }) throws -> Tree {
        guard InstalledBuild.validSHA(digest) else { throw X.invalid }
        let parent=try folder(store,record:record,group:group,create:false)
        let url=try Store.subdirectory(parent,digest,create:false)
        let top=try X.Stamp.path(url)
        guard try X.names(url,stamp:top)==group.members else { throw X.invalid }
        let tree=try scan(url,group,record:record,chain:chain,stop:stop)
        guard tree.hash==digest,try X.Stamp.path(url)==top else { throw X.invalid }
        return tree
    }

    /// The caller must be the producer of a fresh, verified package build. This
    /// code must not be used to enroll a directory supplied in a command line.
    static func persist(_ source:Tree, store:Store, stop:()->Bool = { false }) throws -> Tree {
        try source.check()
        let parent=try folder(store,record:source.evidence,group:source.group,create:true)
        let fd=try X.directory(parent)
        defer { close(fd) }
        guard !stop(),flock(fd,LOCK_EX|LOCK_NB)==0 else { throw X.invalid }
        var st=stat()
        if fstatat(fd,source.hash,&st,AT_SYMLINK_NOFOLLOW) != 0 {
            guard errno==ENOENT else { throw X.invalid }
            let temp=try Store.PrivateDirectory(in:parent)
            let staged=try copy(source,to:temp.url,stop:stop)
            try staged.check()
            try source.check()
            guard !stop(),try X.Stamp.descriptor(fd)==X.Stamp.path(parent) else { throw X.invalid }
            try temp.publish(to:parent,key:source.hash)
        }
        let result=try load(store,record:source.evidence,group:source.group,digest:source.hash,
                            chain:source.chain,stop:stop)
        try source.check()
        return result
    }

    static func candidates(_ seal:Seal, store:Store, record:E, groups:[Group]=Group.allCases, stop:()->Bool = {false}) throws -> [Tree] {
        guard Seal.parse(seal.encoded,for:record,chain:seal.chain)==seal else { throw X.invalid }
        var result=[Tree]()
        for group in groups {
            if let hash=seal.hashes[group],
               let tree=try? load(store,record:record,group:group,digest:hash,chain:seal.chain,stop:stop) {
                result.append(tree)
            }
            if stop() { throw X.invalid }
        }
        return result
    }

    /// Do not even scan a prior generation's libraries on the fast path.
    /// An independent font candidate remains subject to the driver's own key.
    static func forBuild(_ seal:Seal, store:Store, record:E, target:String?,
                         stop:()->Bool = {false}) throws -> [Tree] {
        let groups:[Group] = target==seal.chain ? Group.allCases : [.fonts]
        return try candidates(seal,store:store,record:record,groups:groups,stop:stop)
    }

    /// The tree of the engine may change. The copied keys are candidates for the
    /// stock driver's checks, never a request to force any stage to count as a hit.
    static func restore(_ source:[Tree], in root:URL, stop:()->Bool = {false}) throws -> [Tree] {
        var result=[Tree]()
        for tree in source {
            if stop() { throw X.invalid }
            result.append(try copy(tree,to:root,stop:stop))
        }
        for item in result { try item.check() }
        return result
    }
}
