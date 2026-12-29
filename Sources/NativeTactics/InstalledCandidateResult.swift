import CryptoKit
import Darwin
import Foundation
import Security

/// A restart may rediscover an already built candidate, never grant it the
/// right to replace a game. Acceptance and the rollback proof are separate.
enum InstalledCandidateResult {
    typealias Slot = InstalledCandidateSlot
    typealias E = InstalledExchange
    typealias X = InstalledExtraction

    // All clients that use requirePublicParent will skip completed private candidates.
    private static let key = "org.nativetactics.exchange.v1.prepared-local"
    private struct Record: Encodable {
        let version: Int
        let job: Slot.Ticket
        let target: E.Identity
        let original, candidate: Data
        let name: Data
    }

    /// The caller also runs InstalledAppInput.read, which actually checks the
    /// code signature and nested data. A signing identifier would survive a
    /// new build. kSecCodeInfoUnique identifies the signed code on this Mac.
    static func code(_ url: URL) throws -> Data {
        var item: SecStaticCode?
        var attributes: CFDictionary?
        let flags=SecCSFlags(rawValue:0)
        guard SecStaticCodeCreateWithPath(url as CFURL,flags,&item) == errSecSuccess,
              let item, SecCodeCopySigningInformation(item,flags,&attributes) == errSecSuccess,
              let info=attributes as? [String:Any],
              let cd=info[kSecCodeInfoUnique as String] as? Data,
              (20...64).contains(cd.count) else { throw X.invalid }
        return cd
    }

    private static func digest(job:Slot.Ticket, name:String, target:E.Identity,
                               original:Data, candidate:Data) throws -> Data {
        guard target.valid, target.volume == job.source.volume, !target.aliases(job.source),
              !target.aliases(job.directory), !target.aliases(job.root), !target.aliases(job.slot),
              (20...64).contains(original.count), (20...64).contains(candidate.count),
              E.component(name), name.hasSuffix(".app"), !name.hasPrefix(".")
        else { throw X.invalid }
        let encoder=JSONEncoder()
        encoder.outputFormatting=[.sortedKeys,.withoutEscapingSlashes]
        let bytes=try encoder.encode(Record(version:1,job:job,target:target,
                                            original:original,candidate:candidate,name:Data(name.utf8)))
        return Data(SHA256.hash(data:bytes))
    }

    enum Action { case seal, verify }

    /// Only call .seal after this process has obtained start(), received a
    /// successful builder exit and verified the resulting application. A
    /// recovered .started file on its own is deliberately insufficient.
    static func check(_ action:Action, slot:Slot, job:Slot.Ticket, name:String,
                      target:E.Identity, original:Data, candidate:Data) throws {
        let expected=try digest(job:job,name:name,target:target,original:original,candidate:candidate)
        let parent=try slot.directory(job)
        let fd=try X.directory(parent)
        defer { close(fd) }
        func anchored() throws {
            guard try slot.directory(job)==parent, try E.Identity.directory(fd)==job.directory,
                  try E.Identity.child(name,of:fd)==target,
                  try X.Stamp.descriptor(fd).mode & 0o7777 == 0o700,
                  try X.names(parent,stamp:X.Stamp.descriptor(fd)).map({ Data($0.utf8) }) == [Data(name.utf8)]
            else { throw X.invalid }
        }
        try anchored()
        if case .seal=action {
            try InstalledExchangeSeal.requirePublicParent(parent)
            let result=expected.withUnsafeBytes { fsetxattr(fd,key,$0.baseAddress,$0.count,0,XATTR_CREATE) }
            guard result==0 else { throw X.invalid }
        }
        guard fsync(fd)==0 else { throw X.invalid }
        var actual=Data(count:expected.count)
        let n=actual.withUnsafeMutableBytes { fgetxattr(fd,key,$0.baseAddress,$0.count,0,0) }
        guard n==expected.count, actual==expected else { throw X.invalid }
        try anchored()
    }
}
