import CryptoKit
import Foundation

/// A click on "prepare" must never trigger a regular import, an in-place
/// installation or a different engine update. This object holds a reader.
final class InstalledUpdateTicket {
    typealias X = InstalledExtraction
    typealias E = InstalledExchange
    let choice: InstalledUpdateInput
    let source: EngineBuildSource
    let slotKey: String
    private let displayed: EngineUpdateReport

    init(entry: LibraryEntry, displayed: EngineUpdateReport) throws {
        guard displayed.updateAction == .openBuilder,
              let source = displayed.checkedSource,
              displayed.revalidate(for:entry, now:displayed) == .builder,
              Self.valid(source) else { throw X.invalid }
        let choice = try InstalledUpdateInput.select(entry)
        guard choice.title == displayed.titleID.uppercased() else { throw X.invalid }
        let whereTo = try InstalledExchangeBarrier.leaf(for:URL(fileURLWithPath:choice.path))
        slotKey = X.hex(SHA256.hash(data:Data(whereTo.utf8)))
        self.source = source
        self.choice = choice
        self.displayed = displayed
    }

    private static func valid(_ source:EngineBuildSource) -> Bool {
        guard source.root.isFileURL,source.repo.isFileURL,
              [40,64].contains(source.revision.utf8.count),
              source.revision.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              source.patchRecipe == "stock" || InstalledBuild.validSHA(source.patchRecipe)
        else { return false }
        return true
    }

    enum Step: Equatable { case current, prepare }

    func step(entry: LibraryEntry, fresh: EngineUpdateReport?) throws -> Step {
        try choice.verify(entry)
        switch displayed.revalidate(for:entry,now:fresh) {
        case .current: return .current
        case .builder: return .prepare
        case .fast,.refresh: throw X.invalid
        }
    }

    /// The stable slot key groups attempts by visible name, even if the
    /// source object or engine changed. Only this second value selects a run.
    func binding(chain:String) throws -> String {
        guard InstalledStages.validChain(chain) else { throw X.invalid }
        let item = choice.identity
        let fields = ["NT-LOCAL-JOB-1",choice.path,choice.title,choice.version,
                      choice.displayVersion,choice.fingerprint,
                      "\(item.volume):\(item.inode):\(item.generation):\(item.born):\(item.nanos)",
                      source.repo.path,source.root.path,source.revision,source.patchRecipe,chain]
        // Binary paths can be Unicode-equivalent in Swift but different at the filesystem.
        var digest=SHA256()
        for field in fields {
            let bytes=Data(field.utf8)
            digest.update(data:Data("\(bytes.count):".utf8))
            digest.update(data:bytes)
        }
        return X.hex(digest.finalize())
    }

    func request(_ plan: InstalledRebuild.Prepared, compat:Compat, entry:LibraryEntry) throws -> BuildRequest {
        try choice.verify(entry,input:plan.input)
        var request=plan.request(compat:compat)
        request.requiredSource=source
        guard plan.permits(request) else { throw X.invalid }
        return request
    }

    /// Also used after reopening a completed local preparation. No discovery
    /// of similarly named .app folders and no trust in status flags alone.
    func verifyCandidate(_ app:URL, chain:String, entry:LibraryEntry) throws -> E.Identity {
        try choice.verify(entry)
        let visible=URL(fileURLWithPath:choice.path,isDirectory:true)
        guard app.lastPathComponent.utf8.elementsEqual(visible.lastPathComponent.utf8),
              InstalledStages.validChain(chain) else { throw X.invalid }
        let lease = try InstalledLibraryLease(reading:app)
        guard lease.identity.volume == choice.identity.volume,
              !lease.identity.aliases(choice.identity) else { throw X.invalid }
        let actual=try InstalledAppInput.read(app,expected:choice.title,version:choice.version)
        let receipt=actual.receipt
        guard actual.evidence==choice.evidence,
              receipt.gameVersion==choice.displayVersion,
              receipt.host.engineKitID==source.managedKitID,
              receipt.host.upstreamSHA==source.revision, receipt.guest?.upstreamSHA==source.revision,
              receipt.host.patchRecipe==source.patchRecipe, receipt.guest?.patchRecipe==source.patchRecipe,
              receipt.shaders?.dmshChain==chain else { throw X.invalid }
        try actual.check()
        try choice.verify(entry)
        try lease.check()
        return lease.identity
    }
}
