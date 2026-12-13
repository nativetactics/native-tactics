import Foundation

/// Check *before* inserting into a Swift dictionary, which would silently merge
/// canonically equivalent names. The receiving volume may also ignore case.
struct SavePathIndex {
    // A nonempty value records the original directory component. An empty
    // value records a file, which may never double as a directory or be repeated.
    private var seen: [String: String] = [:]

    mutating func insert(_ relative: String) throws {
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
        var prefix = ""
        for i in parts.indices {
            let component = String(parts[i])
            guard !component.isEmpty else { throw CloudError.invalid }
            prefix += "/" + component.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
            let leaf = i == parts.count - 1
            if let original = seen[prefix] {
                guard !leaf, original.utf8.elementsEqual(component.utf8) else { throw CloudError.invalid }
            } else {
                seen[prefix] = leaf ? "" : component
            }
        }
    }

    static func validate(_ files: [String: Data]) throws {
        var index = SavePathIndex()
        for path in files.keys { try index.insert(path) }
    }
}
