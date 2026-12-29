import CryptoKit
import Darwin
import Foundation

/// A format-1 record is additive. Its absence never changes package imports.
/// The app supplies only the image and signed digests, not executable tools.
struct InstalledAppInput {
    typealias X = InstalledExtraction
    typealias Evidence = InstalledBuild.Evidence
    static let recordPath = "Contents/Resources/dm/nt_local_inputs.v1"
    static let receiptPath = "Contents/Resources/dm/build_receipt.json"
    static let gameContents = "Contents/PlugIns/GameData.bundle/Contents"
    static let imagePath = gameContents + "/Resources/romfs.img"
    static let gameSeal = gameContents + "/_CodeSignature/CodeResources"
    static let appSeal = "Contents/_CodeSignature/CodeResources"
    static let info = "Contents/Info.plist"
    static let paths = ["", "Contents", "Contents/Resources/dm", info, recordPath, receiptPath, gameSeal, appSeal, imagePath]

    let app: URL
    let evidence: Evidence
    let receipt: BuildReceipt
    let stageSeal: InstalledStages.Seal?
    private let stamps: [String:X.Stamp]
    var image: URL { app.appendingPathComponent(Self.imagePath) }

    private static func small(_ url: URL, max: Int64 = 2 << 20) throws -> Data {
        try X.bytes(url,nextTo:X.Stamp.path(url),max:max,keep:true).data
    }

    private static func plist(_ url: URL) throws -> [String:Any] {
        let data = try small(url)
        guard let value = try PropertyListSerialization.propertyList(from:data,format:nil) as? [String:Any] else {
            throw X.invalid
        }
        return value
    }

    private static func stamp(_ app: URL) throws -> [String:X.Stamp] {
        try X.canonical(app)
        var out: [String:X.Stamp] = [:]
        var tracked=paths
        let marker=app.appendingPathComponent(InstalledStages.marker)
        var st=stat()
        if lstat(marker.path,&st)==0 { tracked.append(InstalledStages.marker) }
        else if errno != ENOENT { throw X.invalid }
        for name in tracked {
            let item = name.isEmpty ? app : app.appendingPathComponent(name)
            try X.canonical(item)
            out[name] = try X.Stamp.path(item)
        }
        return out
    }

    static func verifySignature(_ app: URL) throws {
        var adhoc = false
        guard Sh.run(["/usr/bin/codesign","--verify","--deep","--strict",app.path]) == 0,
              Sh.run(["/usr/bin/codesign","--display","--verbose=2",app.path],onLine:{
                  if $0 == "Signature=adhoc" { adhoc = true }
              }) == 0, adhoc else { throw X.invalid }
    }

    static func checkImage(in app: URL, expected record: Evidence) throws {
        let image = app.appendingPathComponent(imagePath)
        let resources = image.deletingLastPathComponent()
        try X.canonical(image)
        let bytes = try X.Stamp.path(image)
        guard record.valid, !bytes.isDirectory, bytes.bytes == record.imageBytes,
              try X.names(resources,stamp:X.Stamp.path(resources)) == ["romfs.img"],
              let files = try plist(app.appendingPathComponent(gameSeal))["files2"] as? [String:[String:Any]],
              files.count == 1, let sha = files["Resources/romfs.img"]?["hash2"] as? Data,
              X.hex(sha) == record.imageSHA256 else { throw X.invalid }
    }

    private static func checkSeals(_ app: URL, _ record: Evidence) throws {
        try checkImage(in:app, expected:record)
        guard let seals = try plist(app.appendingPathComponent(appSeal))["files2"] as? [String:[String:Any]],
              seals["PlugIns/GameData.bundle"]?["cdhash"] is Data else { throw X.invalid }
        for path in [recordPath,receiptPath] {
            let key = String(path.dropFirst("Contents/".count))
            let data = try small(app.appendingPathComponent(path))
            guard let sha = seals[key]?["hash2"] as? Data,
                  sha == Data(SHA256.hash(data:data)) else { throw X.invalid }
        }
    }

    static func read(_ app: URL, expected title: String, version: String) throws -> Self {
        guard app.pathExtension == "app", InstalledBuild.isTitle(title) else { throw X.invalid }
        let marks = try stamp(app)
        guard let record = Evidence.parse(try small(app.appendingPathComponent(recordPath),max:256)),
              record.title == title, record.version == version else { throw X.invalid }
        let info = try plist(app.appendingPathComponent(Self.info))
        guard info["DMTitleID"] as? String == title,
              info["CFBundleIdentifier"] as? String == "org.nxnative." + title.lowercased(),
              info["DMProgramIDsByIndexV1"] == nil else { throw X.invalid }
        try checkSeals(app,record)
        try verifySignature(app)
        guard NxNativeVerify.staticCheck(app:app.path,expectedTitleID:title) == nil,
              case .valid(let receipt) = BuildReceiptStore.readAndVerify(app:app),
              receipt.titleID == title, receipt.schemaVersion == 2,
              let versionLabel = receipt.gameVersion, !versionLabel.isEmpty,
              info["CFBundleShortVersionString"] as? String == versionLabel,
              let guest = receipt.guest, guest.addonNameDigests.isEmpty,
              guest.programs.count == 1, guest.programs.first?.index == 0,
              InstalledBuild.Selection(action:.installed,title:title,version:version,
                  programs:guest.programs.compactMap(\.programID),addons:guest.addonCount,
                  packageInputs:[],signingIdentity:nil,dataSealMatches:true).allowed,
              marks == (try stamp(app)) else { throw X.invalid }
        var optional:InstalledStages.Seal?
        if marks[InstalledStages.marker] != nil {
            let key=String(InstalledStages.marker.dropFirst("Contents/".count))
            let value=try small(app.appendingPathComponent(InstalledStages.marker),max:384)
            guard let seals=try plist(app.appendingPathComponent(appSeal))["files2"] as? [String:[String:Any]],
                  let sha=seals[key]?["hash2"] as? Data, sha==Data(SHA256.hash(data:value)),
                  try stamp(app)==marks else { throw X.invalid }
            if let chain=receipt.shaders?.dmshChain {
                optional=InstalledStages.Seal.parse(value,for:record,chain:chain)
            }
        }
        return Self(app:app,evidence:record,receipt:receipt,stageSeal:optional,stamps:marks)
    }

    func check() throws {
        guard try Self.stamp(app) == stamps else { throw X.invalid }
    }

    /// The caller owns an unpublished app. Never add, replace or sign anything in
    /// the original application. On error the enclosing transaction discards staging.
    static func validatedReceipt(_ app: URL, evidence: Evidence) throws -> BuildReceipt {
        try checkImage(in:app, expected:evidence)
        let info=try plist(app.appendingPathComponent(Self.info))
        guard case .valid(let receipt) = BuildReceiptStore.readAndVerify(app:app),
              info["DMTitleID"] as? String == evidence.title,
              info["CFBundleIdentifier"] as? String == "org.nxnative." + evidence.title.lowercased(),
              info["DMProgramIDsByIndexV1"] == nil,
              let display=receipt.gameVersion,!display.isEmpty,
              info["CFBundleShortVersionString"] as? String==display,
              receipt.titleID == evidence.title, receipt.schemaVersion == 2,
              let guest = receipt.guest, guest.addonCount == 0, guest.addonNameDigests.isEmpty,
              guest.programs.count == 1, guest.programs[0].index == 0,
              guest.programs[0].programID == evidence.title else { throw X.invalid }
        return receipt
    }

    @discardableResult
    static func writeIntoStaging(_ app: URL, evidence: Evidence, stages:InstalledStages.Seal? = nil,
                                 required:Bool = true, expected:BuildReceipt) throws -> Bool {
        let receipt=try validatedReceipt(app,evidence:evidence)
        // Stage capture can take minutes. Refuse even a different valid
        // receipt if it isn't the one that authorized this capture.
        guard receipt==expected else { throw X.invalid }
        var optional:Data?
        if let stages,let chain=receipt.shaders?.dmshChain,
           InstalledStages.Seal.parse(stages.encoded,for:evidence,chain:chain)==stages {
            optional=stages.encoded
        }
        let folder=app.appendingPathComponent(recordPath).deletingLastPathComponent()
        let written=try InstalledMarkers.install(in:folder,record:evidence.encoded,optional:optional)
        guard written || !required else { throw X.invalid }
        return written
    }
}
