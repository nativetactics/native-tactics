import Foundation
import Darwin

/// Last-session frame pacing summary (p50/p95/GPU/FPS) parsed from the tail of an nxnative log
/// plus passive macOS Game Mode eligibility check from the game's Info.plist (inspired by fxgl/steamac).
enum GamePerfStats {
    struct Summary: Equatable {
        var fps: Double
        var frameP50Ms: Double
        var frameP95Ms: Double?
        var gpuP50Ms: Double?
        var submitP50Ms: Double?

        var compactLine: String {
            var parts = [String(format: "%.1f fps", fps), String(format: "p50 %.1f ms", frameP50Ms)]
            if let p95 = frameP95Ms { parts.append(String(format: "p95 %.1f ms", p95)) }
            if let gpu = gpuP50Ms { parts.append(String(format: "GPU %.1f ms", gpu)) }
            return parts.joined(separator: " · ")
        }
    }

    struct GameModeInfo: Equatable {
        var eligible: Bool
        var detail: String
    }

    private static let maxTailBytes: Int64 = 64 * 1024

    /// Safely read up to the last 64 KiB of a regular log file (no symlink/FIFO hang).
    static func parse(logURL: URL) -> Summary? {
        let fd = open(logURL.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size > 0 else { return nil }
        let start = max(Int64(0), st.st_size - maxTailBytes)
        if start > 0, lseek(fd, off_t(start), SEEK_SET) < 0 { return nil }
        let toRead = Int(min(st.st_size - start, maxTailBytes))
        var buf = [UInt8](repeating: 0, count: toRead)
        var offset = 0
        while offset < toRead {
            let n = buf.withUnsafeMutableBytes { ptr -> Int in
                guard let base = ptr.baseAddress else { return -1 }
                return Darwin.read(fd, base.advanced(by: offset), toRead - offset)
            }
            if n <= 0 { break }
            offset += n
        }
        guard offset > 0 else { return nil }
        let text = String(decoding: buf.prefix(offset), as: UTF8.self)
        return parse(text: text)
    }

    /// Parse the latest `[nvn] timing up to frame` / `[nvn] power up to frame` lines from log text.
    static func parse(text: String) -> Summary? {
        var frameP50: Double?
        var frameP95: Double?
        var submitP50: Double?
        var gpuP50: Double?
        var powerFps: Double?

        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: true).reversed() {
            let line = String(rawLine)
            if frameP50 == nil, line.contains("[nvn] timing up to frame") {
                if let m = firstCapture(#"frame time p50 ([0-9]+(?:\.[0-9]+)?) / p95 ([0-9]+(?:\.[0-9]+)?)"#, in: line) {
                    frameP50 = Double(m[0])
                    frameP95 = m.count > 1 ? Double(m[1]) : nil
                }
                if let m = firstCapture(#"NVN submit\+present p50 ([0-9]+(?:\.[0-9]+)?)"#, in: line) {
                    submitP50 = Double(m[0])
                }
                if let m = firstCapture(#"GPU p50 ([0-9]+(?:\.[0-9]+)?)"#, in: line) {
                    gpuP50 = Double(m[0])
                }
            }
            if powerFps == nil, line.contains("[nvn] power up to frame") {
                if let m = firstCapture(#"\(([0-9]+(?:\.[0-9]+)?) fps\)"#, in: line) {
                    powerFps = Double(m[0])
                }
            }
            if frameP50 != nil && powerFps != nil { break }
        }

        guard let p50 = frameP50, p50 > 0 else { return nil }
        let fps = powerFps ?? (1000.0 / p50)
        return Summary(fps: fps, frameP50Ms: p50, frameP95Ms: frameP95, gpuP50Ms: gpuP50, submitP50Ms: submitP50)
    }

    /// Passive Game Mode eligibility check from the game's Info.plist (activation itself is owned by macOS).
    static func gameMode(forAppPath path: String) -> GameModeInfo {
        let plistURL = URL(fileURLWithPath: path).appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let info = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any] else {
            return GameModeInfo(eligible: false, detail: "Info.plist unavailable")
        }
        return gameMode(from: info)
    }

    static func gameMode(from info: [String: Any]) -> GameModeInfo {
        let cat = info["LSApplicationCategoryType"] as? String
        let ls = info["LSSupportsGameMode"] as? Bool
        let gc = info["GCSupportsGameMode"] as? Bool
        let isGameCategory = cat == "public.app-category.games"
        let explicitFalse = (ls == false) || (gc == false)
        let eligible = !explicitFalse && (ls == true || gc == true || isGameCategory)
        let detail = [
            "LSApplicationCategoryType=\(cat ?? "missing")",
            "LSSupportsGameMode=\(ls.map(String.init) ?? "missing")",
            "GCSupportsGameMode=\(gc.map(String.init) ?? "missing")"
        ].joined(separator: ", ")
        return GameModeInfo(eligible: eligible, detail: detail)
    }

    private static func firstCapture(_ pattern: String, in text: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let m = re.firstMatch(in: text, range: range), m.numberOfRanges > 1 else { return nil }
        var out: [String] = []
        for idx in 1..<m.numberOfRanges {
            let r = m.range(at: idx)
            guard r.location != NSNotFound, let sr = Range(r, in: text) else { continue }
            out.append(String(text[sr]))
        }
        return out.isEmpty ? nil : out
    }
}
