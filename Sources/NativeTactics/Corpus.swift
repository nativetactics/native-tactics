import Foundation

/// Recorded shader corpus per title: ~/Library/Application Support/NativeTactics/corpus/<TitleID>/rt-<chain>.
/// A played run's translated shaders (and pipelines) are merged in (`--record-corpus`); every build of the title then
/// ships them in the app (build_app.py --shader-corpus → scripts/seed_from_corpus.py), so the first start needs no
/// translation for anything a recorded run met. Game-derived data: it stays on this Mac, never in a repository.
enum Corpus {
    static let chain = "rt-totk-native-v7-unverified"
    static func dir(_ titleID: String) -> URL { Paths.sub("corpus").appendingPathComponent(titleID.uppercased()).appendingPathComponent(chain) }
    static func shaders(_ titleID: String) -> Int {
        (try? FileManager.default.contentsOfDirectory(atPath: dir(titleID).path))?.filter { $0.hasSuffix(".variants") }.count ?? 0
    }
    /// Merge a data folder's (or a shader cache's) recorded shaders into the title's corpus. Returns (new shaders, total).
    static func record(from data: String, titleID: String) throws -> (added: Int, total: Int) {
        let fm = FileManager.default
        var src = URL(fileURLWithPath: data)
        for c in [src.appendingPathComponent("shader-cache/\(chain)"), src.appendingPathComponent(chain)] where fm.fileExists(atPath: c.path) { src = c; break }
        let names = try fm.contentsOfDirectory(atPath: src.path)
        guard names.contains(where: { $0.hasSuffix(".variants") }) || names.contains("variants") else { throw BuildError.message("no recorded shaders in \(src.path)") }
        let dst = dir(titleID); try fm.createDirectory(at: dst, withIntermediateDirectories: true)
        var added = 0
        for n in names where n.hasSuffix("_b.metal") || n.hasSuffix("_b.json") {
            let t = dst.appendingPathComponent(n)
            if !fm.fileExists(atPath: t.path) { try fm.copyItem(at: src.appendingPathComponent(n), to: t) }
        }
        for n in names where n.hasSuffix(".variants") {
            let t = dst.appendingPathComponent(n)
            guard let new = try? JSONSerialization.jsonObject(with: Data(contentsOf: src.appendingPathComponent(n))) as? [[String: Any]] else { continue }
            var rows = (try? JSONSerialization.jsonObject(with: Data(contentsOf: t))) as? [[String: Any]] ?? []
            if rows.isEmpty { added += 1 }
            var known = Set(rows.compactMap { $0["variant"] as? String })
            for r in new { if let v = r["variant"] as? String, !known.contains(v) { rows.append(r); known.insert(v) } }
            try JSONSerialization.data(withJSONObject: rows, options: [.sortedKeys]).write(to: t, options: .atomic)
        }
        // patched shader variants compiled at play time (variants/<sha256>.metal): precompiled into the app next build
        let vs = src.appendingPathComponent("variants"), vd = dst.appendingPathComponent("variants")
        if let vn = try? fm.contentsOfDirectory(atPath: vs.path) {
            try fm.createDirectory(at: vd, withIntermediateDirectories: true)
            for n in vn where n.hasSuffix(".metal") && n.count == 70 && !fm.fileExists(atPath: vd.appendingPathComponent(n).path) {
                try fm.copyItem(at: vs.appendingPathComponent(n), to: vd.appendingPathComponent(n))
            }
        }
        let pso = "pso_collected.tsv"
        if let new = try? String(contentsOf: src.appendingPathComponent(pso), encoding: .utf8) {
            let t = dst.appendingPathComponent(pso)
            var lines = ((try? String(contentsOf: t, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
            var seen = Set(lines)
            for l in new.split(separator: "\n").map(String.init) where !seen.contains(l) { lines.append(l); seen.insert(l) }
            try (lines.joined(separator: "\n") + "\n").write(to: t, atomically: true, encoding: .utf8)
        }
        return (added, shaders(titleID))
    }
}
