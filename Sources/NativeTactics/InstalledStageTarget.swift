import Foundation

/// A stage belongs to a particular translation chain. The source receipt can
/// prove the old bytes, but it does not select the engine that will use them.
struct InstalledStageTarget: Equatable {
    typealias X = InstalledExtraction
    static let relativePath = "dm/gfx/nvn/dmsh_chain.h"
    let path: String
    let chain: String
    private let header: X.Stamp
    private let digest: String

    static func declaration(_ text: String) throws -> String {
        let start = "#define DMSH_CHAIN \""
        guard text.hasPrefix(start), text.last == "\"",
              text.utf8.count == start.utf8.count + 13 else { throw X.invalid }
        let name=String(text.dropFirst(start.count).dropLast())
        guard InstalledStages.validChain(name) else { throw X.invalid }
        return name
    }

    static func chainInHeader(_ data: Data) throws -> String {
        guard data.count <= 16_384, !data.contains(0),
              let body=String(data:data,encoding:.utf8), body.last=="\n"
        else { throw X.invalid }
        // Only accept the generated form, with optional line comments. Refuse
        // alternate definitions, macros, a continuation and conditional text.
        var defs=[String]()
        for line in body.split(separator:"\n") {
            guard !line.contains("\r"), !line.hasSuffix("\\") else { throw X.invalid }
            if !line.hasPrefix("//") { defs.append(String(line)) }
        }
        guard defs.count==1 else { throw X.invalid }
        return try declaration(defs[0])
    }

    static func read(_ root: URL) throws -> Self {
        try X.canonical(root)
        let file=root.appendingPathComponent(relativePath)
        let stamp=try X.Stamp.path(file)
        let raw=try X.bytes(file,nextTo:stamp,max:16_384,keep:true)
        return Self(path:root.path,chain:try chainInHeader(raw.data),header:stamp,digest:raw.hash)
    }

    static func bundledChain(_ layer: URL) throws -> String {
        struct Patch: Decodable {
            struct Change: Decodable { let new: String }
            let file: String
            let replacements: [Change]
        }
        let url=layer.appendingPathComponent("patches/99z_shader_chain_header.json")
        let bytes=try EngineKit.readSmall(url)
        let patch=try JSONDecoder().decode(Patch.self,from:bytes)
        guard patch.file==relativePath,patch.replacements.count==1 else { throw X.invalid }
        return try declaration(patch.replacements[0].new)
    }

    /// The caller holds a shared engine lease throughout selection and build.
    /// Full kit validation still runs in Builder.command before the driver.
    static func select(checkout: URL, store: EngineKitStore) throws -> String? {
        guard EngineKitStore.owns(checkout,base:store.base) else {
            #if NT_TEST_CLI
            // The test launcher carries the corresponding embedded layer.
            if let layer=store.bundledLayer { return try bundledChain(layer) }
            #endif
            return nil
        }
        let id=try store.selection().active
        let actual=checkout.standardizedFileURL.deletingLastPathComponent()
        guard actual.path==store.directory(id).standardizedFileURL.path else { throw X.invalid }
        if id==EngineKit.bundled {
            guard let layer=store.bundledLayer else { return nil }
            return try bundledChain(layer)
        }
        return try store.signedRelease(id).kit.chain
    }

    func verify(_ driver: URL, output: String? = nil) throws {
        guard try Self.read(driver)==self, output==nil || output==chain else { throw X.invalid }
    }
    func verifyOutput(_ value:String?) throws {
        guard let value else { throw X.invalid }
        try verify(URL(fileURLWithPath:path,isDirectory:true),output:value)
    }
}
