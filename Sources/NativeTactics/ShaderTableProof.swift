import CryptoKit
import Darwin
import Foundation

/// Prove which NVN tables the signed full build actually packaged.
/// A profile can generate its map at build time, so never require a repository copy.
enum ShaderTableProof {
    static let key = "DMNVNTablesV1"
    private static let stages: Set<String> = ["vertex", "hull", "domain", "geometry", "pixel", "compute", "task", "mesh", "raytracing"]

    static func stamp(_ app: URL, plist: inout [String: Any]) {
        // Vulkan and GL packs have no DMChain. Never reject a full build for lack
        // of a proof: an ineligible or unrecognised layout only disables fast reuse.
        plist[key] = plist["DMChain"] is String ? inspect(app, parse: true) : nil
    }

    static func reusable(_ app: URL, plist: [String: Any]) -> Bool {
        guard plist["DMChain"] is String, let expected = plist[key] as? [String: String] else { return false }
        return inspect(app, parse: false) == expected
    }

    private static func inspect(_ app: URL, parse: Bool) -> [String: String]? {
        let root = open(app.path, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW)
        guard root >= 0 else { return nil }
        defer { close(root) }
        let res = openat(root, "Contents/Resources", O_DIRECTORY | O_NOFOLLOW_ANY | O_RDONLY | O_CLOEXEC)
        guard res >= 0 else { return nil }
        defer { close(res) }
        var st = stat()
        let runtime = fstatat(res, "nvn-compiler", &st, AT_SYMLINK_NOFOLLOW) == 0
        guard runtime ? st.st_mode & S_IFMT == S_IFDIR : errno == ENOENT else { return nil }
        var results = ["runtime": runtime ? "1" : "0"]
        let flags = O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY
        var prefixes = [""]
        let programs = openat(res, "dm/programs.tsv", flags)
        if programs >= 0 {
            defer { close(programs) }
            guard fstat(programs, &st) == 0, st.st_mode & S_IFMT == S_IFREG,
                  st.st_size > 0, st.st_size <= 1 << 20,
                  let bytes = try? FileHandle(fileDescriptor: programs, closeOnDealloc: false).readToEnd(),
                  bytes.count == st.st_size, let text = String(data: bytes, encoding: .utf8) else { return nil }
            results["programs.tsv"] = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            var ids = Set<UInt8>()
            for row in text.split(whereSeparator: \.isNewline) where !row.hasPrefix("#") {
                let columns = row.split(separator: "\t", omittingEmptySubsequences: false)
                guard let first = columns.first, let id = UInt8(first), String(id) == first,
                      ids.insert(id).inserted else { return nil }
                let prefix = id == 0 ? "" : "p\(id)/"
                let maps = columns.filter { $0.hasPrefix("DM_NVN_SHMAP=") }
                guard maps.count == 1, maps.first == "DM_NVN_SHMAP=@R@/dm/\(prefix)shader_map.tsv" else { return nil }
                if id != 0 { prefixes.append(prefix) }
            }
            guard ids.contains(0), ids.count > 1 else { return nil }
        } else if errno != ENOENT {
            return nil
        }
        for prefix in prefixes {
            for file in ["shader_map.tsv", "shader_facts.tsv"] {
                let map = file == "shader_map.tsv"
                let fd = openat(res, "dm/" + prefix + file, flags)
                // pack_app.py only requires runtime compiler tables for program 0.
                if fd < 0 && errno == ENOENT && !map && (!runtime || !prefix.isEmpty) { continue }
                guard fd >= 0 else { return nil }
                defer { close(fd) }
                guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG,
                      let hash = digest(fd, size: st.st_size, map: map, parse: parse) else { return nil }
                results[prefix + file] = hash
            }
        }
        return results
    }

    private static func digest(_ fd: Int32, size: off_t, map: Bool, parse: Bool) -> String? {
        var hash = SHA256(), count: off_t = 0, entries = 0
        var buffer = [UInt8](repeating: 0, count: 65536), line = Data()
        func accept() -> Bool {
            defer { line.removeAll(keepingCapacity: true) }
            if line.last == 13 { line.removeLast() }
            guard let text = String(data: line, encoding: .utf8), !text.contains("\0") else { return false }
            if text.isEmpty || text.hasPrefix("#") { return true }
            let columns = text.split(separator: "\t", maxSplits: map ? 4 : 1, omittingEmptySubsequences: false)
            if map && columns.first == "package" && columns.count == 5 && columns[1] == "index" { return true }
            guard columns.count == (map ? 5 : 2) else { return false }
            let key = columns[map ? 3 : 0]
            guard key.utf8.count == 16, key.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return false }
            if map {
                guard !columns[0].isEmpty, UInt64(columns[1]) != nil, stages.contains(String(columns[2])) else { return false }
            } else {
                guard (try? JSONSerialization.jsonObject(with: Data(columns[1].utf8))) is [String: Any] else { return false }
            }
            entries += 1
            return true
        }
        while true {
            let n = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if n < 0 && errno == EINTR { continue }
            guard n >= 0 else { return nil }
            if n == 0 { break }
            count += off_t(n)
            guard count <= size else { return nil }
            buffer.withUnsafeBytes { hash.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0[..<n])) }
            if !parse { continue }
            var start = 0
            while start < n {
                let end = buffer[start..<n].firstIndex(of: 10) ?? n
                guard line.count + end - start <= 1 << 20 else { return nil }
                line.append(contentsOf: buffer[start..<end])
                if end < n && !accept() { return nil }
                start = end + 1
            }
        }
        guard count == size else { return nil }
        if parse && (!accept() || (map && entries == 0)) { return nil }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

extension ShaderTableProof {
    static func selfTest(in tmp: URL) throws -> Bool {
        let fm = FileManager.default
        let app = tmp.appendingPathComponent("Synthetic-\(UUID().uuidString).app")
        defer { try? fm.removeItem(at: app) }
        let res = app.appendingPathComponent("Contents/Resources")
        let dm = res.appendingPathComponent("dm")
        let map = dm.appendingPathComponent("shader_map.tsv")
        let compiler = res.appendingPathComponent("nvn-compiler")
        let facts = dm.appendingPathComponent("shader_facts.tsv")
        try fm.createDirectory(at: dm, withIntermediateDirectories: true)
        let header = "package\tindex\tstage\tdm_ctl_sha16\tsource\n"
        let row = "pkg.bin\t0\tcompute\tabcd1234abcd1234\t/Src\n"
        let data = Data((header + row).utf8)
        let properties: [String: Any] = ["DMChain": "abcdef012345"]
        func full() -> [String: Any] { var p = properties; stamp(app, plist: &p); return p }
        // No reference profile or repo, only the tables actually packed by a full build.
        guard full()[key] == nil else { return false }
        try Data(header.utf8).write(to: map)
        guard full()[key] == nil else { return false }
        var vk = [String: Any]()
        stamp(app, plist: &vk)
        guard vk.isEmpty else { return false }
        try Data((header + "pkg.bin\t0\tbad\tabcd1234abcd1234\t/Src\n").utf8).write(to: map)
        guard full()[key] == nil else { return false }
        try data.write(to: map)
        guard !reusable(app, plist: properties) else { return false } // older unproven build
        let proof = full()
        guard reusable(app, plist: proof) else { return false }
        let stampTime = try fm.attributesOfItem(atPath: map.path)[.modificationDate] as! Date
        try Data((header + row.replacingOccurrences(of: "/Src", with: "/Bad")).utf8).write(to: map)
        try fm.setAttributes([.modificationDate: stampTime], ofItemAtPath: map.path)
        guard !reusable(app, plist: proof) else { return false }
        try fm.removeItem(at: map)
        guard !reusable(app, plist: proof) else { return false }
        let substitute = app.appendingPathComponent("outside.tsv")
        try data.write(to: substitute)
        try fm.createSymbolicLink(at: map, withDestinationURL: substitute)
        guard !reusable(app, plist: proof), full()[key] == nil else { return false }
        try fm.removeItem(at: map)
        try data.write(to: map)
        try fm.createDirectory(at: compiler, withIntermediateDirectories: false)
        guard full()[key] == nil else { return false }
        for bad in ["missing tab", "abcd1234abcd1234\t{", "abcd1234abcd1234\t[]", "wrong\t{}"] {
            try Data(bad.utf8).write(to: facts)
            guard full()[key] == nil else { return false }
        }
        try Data("# no computed facts\n".utf8).write(to: facts)
        let empty = full()
        guard reusable(app, plist: empty) else { return false }
        try Data("abcd1234abcd1234\t{\"local\":[1,2,3],\"shared\":0}".utf8).write(to: facts)
        guard !reusable(app, plist: empty) else { return false }
        let known = full()
        let persisted = try PropertyListSerialization.data(fromPropertyList: known, format: .xml, options: 0)
        let decoded = try PropertyListSerialization.propertyList(from: persisted, format: nil) as! [String: Any]
        guard reusable(app, plist: decoded) else { return false }
        try fm.removeItem(at: facts)
        guard !reusable(app, plist: decoded) else { return false }
        try fm.removeItem(at: compiler)
        try Data(("#" + String(repeating: "a", count: 65525) + "\n" + row).utf8).write(to: map)
        let single = full()
        guard reusable(app, plist: single) else { return false }
        let index = dm.appendingPathComponent("programs.tsv")
        let manifest = (0...2).map { id in
            let prefix = id == 0 ? "" : "p\(id)/"
            return "\(id)\texe=@C@/MacOS/dmhost\tDM_NVN_SHMAP=@R@/dm/\(prefix)shader_map.tsv"
        }.joined(separator: "\n")
        try Data(manifest.utf8).write(to: index)
        guard full()[key] == nil, !reusable(app, plist: single) else { return false }
        for prefix in ["p1", "p2"] {
            let folder = dm.appendingPathComponent(prefix)
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            try data.write(to: folder.appendingPathComponent("shader_map.tsv"))
        }
        let multi = full()
        guard reusable(app, plist: multi) else { return false }
        let p2 = dm.appendingPathComponent("p2/shader_map.tsv")
        try Data((header + row.replacingOccurrences(of: "pkg.bin", with: "alt.bin")).utf8).write(to: p2)
        guard !reusable(app, plist: multi) else { return false }
        try fm.removeItem(at: p2)
        try fm.createSymbolicLink(at: p2, withDestinationURL: dm.appendingPathComponent("p1/shader_map.tsv"))
        guard !reusable(app, plist: multi), full()[key] == nil else { return false }
        try fm.removeItem(at: p2)
        try data.write(to: p2)
        try Data(manifest.replacingOccurrences(of: "/p2/", with: "/p1/").utf8).write(to: index)
        return full()[key] == nil && !reusable(app, plist: multi)
    }
}
