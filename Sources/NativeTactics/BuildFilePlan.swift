import Darwin
import Foundation

/// Check before any engine write and again before moving the payload. This is
/// independent of the pinned parent / file identity checks used for publication.
enum BuildFilePlan {
    private static var invalid: BuildError {
        .message(L.build("Choose a separate output folder outside the source and build folders.",
                         "Выберите отдельную папку для результата вне исходных файлов и папки сборки."))
    }

    private struct ID: Hashable {
        let volume: dev_t
        let file: ino_t
        init(_ value: stat) { volume = value.st_dev; file = value.st_ino }
    }

    private struct Path {
        let components: [String]
        let sensitive: Bool
        let id: ID?
        let ancestors: Set<ID>

        init(_ name: String, output: Bool) throws {
            guard !name.isEmpty, !name.utf8.contains(0) else { throw invalid }
            let expanded = (name as NSString).expandingTildeInPath
            let absolute = expanded.hasPrefix("/") ? expanded :
                (FileManager.default.currentDirectoryPath as NSString).appendingPathComponent(expanded)
            var cursor = absolute
            var tail: [String] = []
            var node = stat()
            // Resolve the longest existing parent, not a standardized string that
            // could fold "../" across a symlink before the OS resolves the link.
            while lstat(cursor, &node) != 0 {
                guard errno == ENOENT else { throw invalid }
                let leaf = (cursor as NSString).lastPathComponent
                let up = (cursor as NSString).deletingLastPathComponent
                guard !leaf.isEmpty, leaf != ".", leaf != "..", !up.isEmpty, up != cursor else { throw invalid }
                tail.append(leaf)
                cursor = up
            }
            if output && tail.isEmpty && node.st_mode & S_IFMT != S_IFDIR { throw invalid }
            guard let actual = realpath(cursor, nil) else { throw invalid }
            defer { free(actual) }
            guard let resolved = String(validatingUTF8: actual), stat(resolved, &node) == 0,
                  tail.isEmpty || node.st_mode & S_IFMT == S_IFDIR else { throw invalid }
            let parts = (resolved as NSString).pathComponents + Array(tail.reversed())
            guard parts.count > 1 || !output else { throw invalid }
            components = parts
            id = tail.isEmpty ? ID(node) : nil
            sensitive = (try? URL(fileURLWithPath: resolved).resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?
                .volumeSupportsCaseSensitiveNames == true
            var parents = Set<ID>()
            // Capture both the path containing an input symlink and its target.
            for path in [cursor, resolved] {
                var parent = path
                while true {
                    if stat(parent, &node) == 0 { parents.insert(ID(node)) }
                    let next = (parent as NSString).deletingLastPathComponent
                    if next == parent || next.isEmpty { break }
                    parent = next
                }
            }
            ancestors = parents
        }

        func intersects(_ other: Path) -> Bool {
            if let id, other.ancestors.contains(id) { return true }
            if let target = other.id, ancestors.contains(target) { return true }
            let exact = sensitive && other.sensitive
            return zip(components, other.components).allSatisfy {
                exact ? $0 == $1 : $0.caseInsensitiveCompare($1) == .orderedSame
            }
        }
    }

    static func requireSeparate(output: String, inputs: [String]) throws {
        let target = try Path(output, output: true)
        for name in inputs where !name.isEmpty {
            guard try !target.intersects(Path(name, output: false)) else { throw invalid }
        }
    }

    static func requireDestination(_ request: BuildRequest) throws {
        guard !request.appName.isEmpty, !request.appName.contains("/"), request.appName != ".", request.appName != "..",
              !request.outDir.isEmpty, !request.base.isEmpty else { throw invalid }
        let optional = [request.update, request.titleKeys, request.firmware, request.dataDir, request.work,
                        request.enginePath, request.checkoutOverride]
        // A selected folder may simply contain one .nup and a sibling output.
        // A real dump, on the other hand, is an entire directory input.
        let selected = NxNativeInput.kind(request.base) == .nup ? NxNativeInput.resolvedNUPFile(request.base)?.path : nil
        let paths = [selected ?? request.base, request.keys] + request.dlc + request.originalInputs
        try requireSeparate(output: request.outApp, inputs: paths + optional.compactMap { $0 })
    }

    static func requirePublish(staging: String, final: String) throws {
        var info = stat()
        guard lstat(staging, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { throw invalid }
        try requireSeparate(output: final, inputs: [staging, staging + ".partial"])
    }
}
