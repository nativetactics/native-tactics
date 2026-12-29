import Foundation
import CryptoKit

/// A short-lived choice made explicitly in the update sheet. Never cache it on a card.
/// Keep this reader alive through verify(_:input:). Prepared owns the next reader.
final class InstalledUpdateInput {
    private typealias X = InstalledExtraction
    private struct Header: Equatable {
        let evidence: InstalledBuild.Evidence
        let label, digest: String
        let app, info, record: X.Stamp
    }
    private let lease: InstalledLibraryLease
    private let header: Header

    var path: String { lease.origin.path }
    var title: String { evidence.title }
    var version: String { evidence.version }
    var displayVersion: String { header.label }
    var evidence: InstalledBuild.Evidence { header.evidence }
    var identity: InstalledExchange.Identity { lease.identity }

    // A selector for an existing candidate, never sufficient to accept it.
    // Include the stamp of the chosen directory as well as both small inputs.
    // Renaming another identical installation into its place invalidates it.
    var fingerprint: String {
        var digest=SHA256()
        digest.update(data:evidence.encoded)
        digest.update(data:Data(header.digest.utf8))
        for item in [header.app,header.info,header.record] {
            let id="\(item.volume):\(item.inode):\(item.mode):\(item.bytes):\(item.count)"
            let clocks="\(item.changeSec):\(item.changeNS):\(item.modSec):\(item.modNS)"
            digest.update(data:Data("\n\(id):\(clocks)".utf8))
        }
        return X.hex(digest.finalize())
    }

    static func select(_ entry: LibraryEntry) throws -> InstalledUpdateInput {
        try InstalledUpdateInput(entry)
    }

    private init(_ entry: LibraryEntry) throws {
        guard entry.path.hasPrefix("/"), !entry.path.utf8.contains(0),
              !entry.hidden, entry.engine == "nxnative", entry.cloudOriginUnverified != true
        else { throw X.invalid }
        let app = URL(fileURLWithPath: entry.path, isDirectory: true)
        guard app.path.utf8.elementsEqual(entry.path.utf8), app.pathExtension == "app",
              !app.lastPathComponent.dropLast(4).contains(".app") else { throw X.invalid }
        let pin = try InstalledLibraryLease(reading: app)
        header = try Self.readHeader(entry, pin)
        lease = pin
    }

    /// Pass the current row after a dialog or an asynchronous wait.
    func verify(_ entry: LibraryEntry) throws {
        guard try Self.readHeader(entry, lease) == header else { throw X.invalid }
    }

    /// The caller obtains input from Prepared.make, which already invokes InstalledAppInput.read.
    func verify(_ entry: LibraryEntry, input: InstalledAppInput) throws {
        guard input.app.path.utf8.elementsEqual(path.utf8), input.evidence == evidence,
              input.receipt.titleID == title, input.receipt.gameVersion == displayVersion
        else { throw X.invalid }
        try verify(entry)
        try input.check()
        try lease.check()
    }

    private static func readHeader(_ entry: LibraryEntry, _ pin: InstalledLibraryLease) throws -> Header {
        let app = pin.origin
        guard entry.path.utf8.elementsEqual(app.path.utf8), !entry.hidden, entry.engine == "nxnative",
              entry.cloudOriginUnverified != true, let id = entry.titleID, InstalledBuild.isTitle(id),
              entry.bundleID == "org.nxnative." + id.lowercased() else { throw X.invalid }
        try pin.check()
        try InstalledExchangeSeal.requirePublicParent(app.deletingLastPathComponent())
        let appStamp = try X.Stamp.path(app)
        let record = app.appendingPathComponent(InstalledAppInput.recordPath)
        let info = app.appendingPathComponent(InstalledAppInput.info)
        let marker = try X.Stamp.path(record)
        guard let evidence = InstalledBuild.Evidence.parse(try X.bytes(record, nextTo: marker, max: 256, keep: true).data),
              evidence.title == id else { throw X.invalid }
        let stamp = try X.Stamp.path(info)
        let bytes = try X.bytes(info, nextTo: stamp, max: 2 << 20, keep: true)
        guard let p = try PropertyListSerialization.propertyList(from: bytes.data, format: nil) as? [String: Any],
              p["CFBundleExecutable"] as? String == "nxnative", p["DMTitleID"] as? String == id,
              p["CFBundleIdentifier"] as? String == entry.bundleID, p["DMProgramIDsByIndexV1"] == nil,
              let label = p["CFBundleShortVersionString"] as? String, !label.isEmpty else { throw X.invalid }
        // Same display-name precedence as LibraryIndex.detect, without its component scan.
        let name = [p["CFBundleDisplayName"] as? String, p["CFBundleName"] as? String]
            .compactMap { $0 }.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            ?? app.deletingPathExtension().lastPathComponent
        guard entry.title == name, !CloudAppStore.hasUnverifiedOrigin(at: app),
              try X.Stamp.path(info) == stamp, try X.Stamp.path(record) == marker,
              try X.Stamp.path(app) == appStamp else { throw X.invalid }
        try InstalledExchangeSeal.requirePublicParent(app.deletingLastPathComponent())
        try pin.check()
        return Header(evidence: evidence, label: label, digest: bytes.hash,
                      app: appStamp, info: stamp, record: marker)
    }
}
