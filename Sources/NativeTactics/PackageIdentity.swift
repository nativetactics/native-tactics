import Foundation
import Darwin

/// Compare the selected files themselves. Names and content hashes do not identify packages.
enum PackageIdentity: Hashable {
    case file(dev_t, ino_t)
    case unresolved(String)

    private init(_ path: String) {
        var info = stat()
        if stat(path, &info) == 0, info.st_ino != 0 {
            self = .file(info.st_dev, info.st_ino)
        } else {
            // Keep unavailable paths for the inspector to diagnose.
            self = .unresolved(path)
        }
    }

    static func unique(_ paths: [String], excluding selected: [String] = []) -> [String] {
        var seen = Set(selected.map(PackageIdentity.init))
        return paths.filter { seen.insert(PackageIdentity($0)).inserted }
    }
}
