import Foundation
import CryptoKit
import Darwin

/// A change of engine can reuse the data of exactly one explicitly selected release.
/// The import wizard never infers this request from a filename or version number.
enum InstalledBuild {
    static var unavailable: BuildError {
        .message(L.build("Local data could not be verified. Import the original files to rebuild.",
                         "Не удалось проверить локальные данные. Для сборки импортируйте исходные файлы."))
    }

    struct Selection: Equatable {
        enum Action: Equatable { case installed, packages }
        let action: Action
        let title: String
        let version: String     // Version of the extracted content, never the displayed release string.
        let programs: [String]
        let addons: Int
        let packageInputs: [String]
        let signingIdentity: String?
        let dataSealMatches: Bool

        var allowed: Bool {
            guard action == .installed, packageInputs.isEmpty, (signingIdentity ?? "-") == "-",
                  programs == [title], addons == 0, dataSealMatches, InstalledBuild.isTitle(title),
                  version.first == "v", let n = UInt32(version.dropFirst()), version == "v\(n)"
            else { return false }
            return true
        }
    }

    static func isTitle(_ value: String) -> Bool {
        value.utf8.count == 16 && value != "0000000000000000"
            && value.utf8.allSatisfy { (48...57).contains($0) || (65...70).contains($0) }
    }

    static func validSHA(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// The hash covers the release identity, all files and directories in the single extraction,
    /// including the actual image, without including paths to the user's data.
    struct Evidence: Equatable {
        let title: String
        let version: String
        let extractionSHA256: String
        let imageSHA256: String
        let imageBytes: Int64
        var valid: Bool {
            Selection(action:.installed,title:title,version:version,programs:[title],addons:0,packageInputs:[],
                      signingIdentity:nil,dataSealMatches:true).allowed
                && InstalledBuild.validSHA(extractionSHA256) && InstalledBuild.validSHA(imageSHA256)
                && (32...(Int64(1) << 39)).contains(imageBytes)
        }

        // A deliberately small single canonical record. Reject extra lines, whitespace and aliases.
        var encoded: Data {
            Data("NT-LOCAL-1\t\(title)\t\(version)\t\(extractionSHA256)\t\(imageSHA256)\t\(imageBytes)\n".utf8)
        }
        static func parse(_ bytes: Data) -> Evidence? {
            guard bytes.count <= 256, bytes.last == 10, bytes.allSatisfy({ $0 < 128 }),
                  let body = String(bytes:bytes.dropLast(),encoding:.utf8)
            else { return nil }
            let parts = body.split(separator:"\t",omittingEmptySubsequences:false).map(String.init)
            guard parts.count == 6, parts[0] == "NT-LOCAL-1", let n = Int64(parts[5]) else { return nil }
            let rec = Evidence(title:parts[1], version:parts[2], extractionSHA256:parts[3],
                               imageSHA256:parts[4], imageBytes:n)
            return rec.valid && rec.encoded == bytes ? rec : nil
        }
    }
}
