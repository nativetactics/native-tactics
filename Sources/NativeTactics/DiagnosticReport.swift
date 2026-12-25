import Foundation
import Metal
import Darwin

/// Thread-safe per-user rolling log for Native Tactics (~/Library/Logs/NativeTactics/launcher.log).
/// Rotates into `launcher.log.1` when exceeding `maxBytes` (2 MiB). Never sends anything over the network.
final class RollingLog: @unchecked Sendable {
    static let shared = RollingLog()
    static let maxBytes = 2 << 20

    private let lock = NSLock()
    private var fd: Int32 = -1
    private var currentSize = 0
    private var logPath: String?

    static var logsDir: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/NativeTactics", isDirectory: true)
    }
    static var reportsDir: URL {
        logsDir.appendingPathComponent("reports", isDirectory: true)
    }

    private init() {}

    private func ensureOpenLocked() {
        guard fd < 0 else { return }
        let dir = Self.logsDir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent("launcher.log").path
        let opened = Darwin.open(path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)
        guard opened >= 0 else { return }
        fd = opened
        logPath = path
        var st = stat()
        currentSize = fstat(fd, &st) == 0 ? Int(st.st_size) : 0
    }

    func log(_ message: String) {
        var tv = timeval()
        gettimeofday(&tv, nil)
        var sec = tv.tv_sec
        var parts = tm()
        localtime_r(&sec, &parts)
        let line = String(
            format: "%04d-%02d-%02d %02d:%02d:%02d.%03d %@\n",
            parts.tm_year + 1900, parts.tm_mon + 1, parts.tm_mday,
            parts.tm_hour, parts.tm_min, parts.tm_sec, Int(tv.tv_usec) / 1000,
            DiagnosticReport.scrub(message)
        )
        let data = Data(line.utf8)
        lock.lock()
        defer { lock.unlock() }
        ensureOpenLocked()
        guard fd >= 0 else { return }
        data.withUnsafeBytes { ptr in
            var off = 0
            while off < ptr.count {
                let n = Darwin.write(fd, ptr.baseAddress! + off, ptr.count - off)
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { break }
                off += n
            }
        }
        currentSize += data.count
        if currentSize > Self.maxBytes, let path = logPath {
            Darwin.close(fd)
            fd = -1
            _ = Darwin.rename(path, path + ".1")
            currentSize = 0
        }
    }

    /// Reads up to `maxBytes` from the tail of `launcher.log` (prepending `.1` if needed).
    static func tail(maxBytes: Int = 256 << 10) -> String? {
        let base = logsDir.appendingPathComponent("launcher.log").path
        let fm = FileManager.default
        let cur = fm.contents(atPath: base)
        let prev = fm.contents(atPath: base + ".1")
        guard cur != nil || prev != nil else { return nil }
        var buf = cur ?? Data()
        if buf.count < maxBytes, let older = prev {
            let need = maxBytes - buf.count
            buf = older.suffix(need) + buf
        }
        if buf.count > maxBytes {
            buf = buf.suffix(maxBytes)
            if let nl = buf.firstIndex(of: 0x0A) {
                buf = buf.suffix(from: buf.index(after: nl))
            }
        }
        return String(decoding: buf, as: UTF8.self)
    }
}

struct DiagnosticReportResult {
    let zipURL: URL
    let sizeBytes: Int64
    let crashLogCount: Int
    let hasBuildReceipt: Bool
}

/// Local, 100% offline diagnostic & crash report bundler with strict PII scrubbing.
enum DiagnosticReport {
    private static let emailRegex = try! NSRegularExpression(
        pattern: #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#
    )
    private static let tokenRegex = try! NSRegularExpression(
        pattern: #"(?:gh[pous]_[A-Za-z0-9_]{10,}|github_pat_[A-Za-z0-9_]{10,})"#
    )
    private static let bearerRegex = try! NSRegularExpression(
        pattern: #"(?i)\bBearer[ \t]+[^\s,;]+"#
    )
    // Error messages can prefix the HTTP header with a timestamp and component.
    // Discard the whole value, including spaces, without losing the next log line.
    private static let headerRegex = try! NSRegularExpression(
        pattern: #"(?i)\b(X-[A-Z0-9_-]+|(?:Proxy-)?Authorization|(?:Set-)?Cookie)[ \t]*:[^\r\n\u0085\u2028\u2029]*"#
    )
    private static let usersPathRegex = try! NSRegularExpression(
        pattern: #"(?i)(?:/|%2f)Users(?:/|%2f)(?:(?!%2f)(?:%[0-9a-f]{2}|[\p{L}\p{M}0-9._\-]))+"#
    )
    private static let volumesPathRegex = try! NSRegularExpression(
        pattern: #"/Volumes/[^/\r\n"':;]+"#
    )

    /// Removes home paths, external volume names, macOS usernames, email addresses, and auth tokens from text.
    static func scrub(_ text: String, extraRedactions: [String] = []) -> String {
        var s = text
        let home = NSHomeDirectory()
        if !home.isEmpty {
            s = s.replacingOccurrences(of: home, with: "~")
        }
        s = replace(usersPathRegex, in: s, with: "/Users/<user>")
        s = replace(volumesPathRegex, in: s, with: "/Volumes/<volume>")
        s = replace(headerRegex, in: s, with: "$1: <redacted>")
        s = replace(tokenRegex, in: s, with: "<redacted-token>")
        s = replace(bearerRegex, in: s, with: "Bearer <redacted>")
        s = replace(emailRegex, in: s, with: "<email>")

        var secrets = extraRedactions
        let user = NSUserName()
        if user.count >= 3 { secrets.append(user) }
        let full = NSFullUserName()
        if full.count >= 3 { secrets.append(full) }
        // A generated folder or log name can contain a slug or URL-encoded display name.
        var variants = Set<String>()
        for item in secrets where item.count >= 3 {
            let slug = item.split(whereSeparator: \.isWhitespace).joined(separator: "-")
            for name in [item, slug] where name.count >= 3 {
                variants.insert(name)
                if let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) {
                    variants.insert(encoded)
                }
            }
        }
        for item in variants.sorted(by: { $0.count > $1.count }) {
            s = s.replacingOccurrences(of: item, with: "<user>")
        }
        return s
    }

    private static func safeArchiveName(_ original: String, index: Int, fallbackPrefix: String) -> String {
        let scrubbed = scrub(original)
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        let clean = scrubbed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean != ".", clean != ".." else { return "\(fallbackPrefix)-\(index).log" }
        return clean
    }

    private static func replace(_ regex: NSRegularExpression, in text: String, with template: String) -> String {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
    }

    private static func sysctlString(_ name: String) -> String {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 1 else { return "unknown" }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return "unknown" }
        return String(cString: buf)
    }

    private static func loadBuildReceipt() -> [String: Any]? {
        guard let url = Bundle.main.url(forResource: "build.inputs", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return obj
    }

    /// Finds up to `limit` recent (.ips/.crash) reports from ~/Library/Logs/DiagnosticReports
    /// matching Native Tactics or its game runtimes.
    static func recentCrashReports(maxAgeDays: Double = 7, limit: Int = 3, reportsRoot: URL? = nil) -> [URL] {
        let dir = reportsRoot ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/DiagnosticReports", isDirectory: true)
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        let prefixes = ["NativeTactics", "dmhost", "stm-native"]
        let cutoff = Date().addingTimeInterval(-maxAgeDays * 86400)
        var matches: [(URL, Date)] = []
        for url in entries {
            let name = url.lastPathComponent
            let ext = url.pathExtension.lowercased()
            guard ext == "ips" || ext == "crash" else { continue }
            guard prefixes.contains(where: { name.hasPrefix($0) }) else { continue }
            guard let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
                  vals.isRegularFile == true,
                  let mtime = vals.contentModificationDate,
                  mtime >= cutoff else { continue }
            matches.append((url, mtime))
        }
        matches.sort { $0.1 > $1.1 }
        return Array(matches.prefix(limit).map(\.0))
    }

    /// Finds up to `limit` recent game logs from ~/Library/Logs/nxnative (or override dir for tests).
    static func recentGameLogs(maxAgeDays: Double = 14, limit: Int = 5, logsRoot: URL? = nil) -> [URL] {
        let dir = logsRoot ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/nxnative", isDirectory: true)
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        let cutoff = Date().addingTimeInterval(-maxAgeDays * 86400)
        var matches: [(URL, Date)] = []
        for url in entries where url.pathExtension.lowercased() == "log" {
            guard let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
                  vals.isRegularFile == true,
                  let mtime = vals.contentModificationDate,
                  mtime >= cutoff else { continue }
            matches.append((url, mtime))
        }
        matches.sort { $0.1 > $1.1 }
        return Array(matches.prefix(limit).map(\.0))
    }

    private static func engineName(_ value: String?) -> String {
        switch value {
        case "nxnative": return "nxnative"
        case "macnativegames": return "macnativegames"
        default: return "unknown"
        }
    }

    private static func launcherNumber(_ value: Any?) -> String {
        guard let s = value as? String, s.utf8.count <= 32,
              s.range(of: #"^[0-9]+(?:\.[0-9]+){0,3}\z"#, options: .regularExpression) != nil else { return "dev" }
        return s
    }

    // The selection describes future builds only. Never infer a game's kit from this record.
    static func selectedNXNative(store: EngineKitStore, managed: Bool) -> [String: Any] {
        guard managed else { return ["kind": "custom"] }
        guard let active = try? store.selection().active else { return ["kind": "unverified"] }
        if active == EngineKit.bundled { return ["kind": "bundled"] }
        guard let release = try? store.signedRelease(active) else { return ["kind": "unverified"] }
        return ["kind": "signed", "kit_id": release.id, "kit_sequence": release.kit.sequence]
    }

    static func gameSummary(_ entry: LibraryEntry, store: EngineKitStore) -> [String: Any] {
        let id = (entry.titleID ?? "").lowercased()
        let title = EngineKit.isHex(id, 16) ? id.uppercased() : "unknown"
        let engine = engineName(entry.engine)
        let missing = entry.missing
        var row: [String: Any] = [
            "title_id": title, "engine": engine, "cloud_synced": entry.cloudSynced ?? false,
            "missing": missing, "host_build": ["status": "unknown"]
        ]
        guard engine == "nxnative", !missing, title != "unknown", entry.path.hasPrefix("/"),
              entry.url.pathExtension.lowercased() == "app" else { return row }
        let result = BuildReceiptStore.readAndVerify(app: entry.url)
        if case .legacyMissing = result { return row }
        row["host_build"] = ["status": "unverified"]
        guard case .valid(let receipt) = result, receipt.titleID == title,
              let digest = receipt.host.dmhostSHA256, EngineKit.isHex(digest, 64) else { return row }
        // A fast host update can leave guest/shader stages on another revision.
        // Only emit the bounded host fields checked by readAndVerify, never a plist or error.
        let host = receipt.host
        var build: [String: Any] = [
            "status": "dmhost_matched", "dmhost_sha256": digest,
            "kit_status": host.engineKitID == nil ? "unknown" : "unverified",
            "upstream_sha": host.upstreamSHA ?? "unknown", "receipt_kit_id": host.engineKitID ?? "unknown"
        ]
        if let kit = host.engineKitID, let release = try? store.signedRelease(kit) {
            guard release.kit.upstream == host.upstreamSHA, release.kit.patchRecipe == host.patchRecipe else { return row }
            build["kit_status"] = "signed_manifest"
            build["kit_sequence"] = release.kit.sequence
        }
        row["host_build"] = build
        return row
    }

    /// Collects a sanitized offline diagnostic ZIP archive (launcher + recent game logs + crash reports).
    static func collect(
        to destinationURL: URL? = nil,
        includeCrashLogs: Bool = true,
        crashDirOverride: URL? = nil,
        gameLogsDirOverride: URL? = nil
    ) throws -> DiagnosticReportResult {
        let fm = FileManager.default
        let stamp = {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyyMMdd-HHmmss"
            return f.string(from: Date())
        }()

        let outZip: URL
        if let dst = destinationURL {
            var isDir: ObjCBool = false
            if (fm.fileExists(atPath: dst.path, isDirectory: &isDir) && isDir.boolValue) || dst.hasDirectoryPath {
                try fm.createDirectory(at: dst, withIntermediateDirectories: true)
                outZip = dst.appendingPathComponent("nt-report-\(stamp).zip")
            } else {
                try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                outZip = dst
            }
        } else {
            try fm.createDirectory(at: RollingLog.reportsDir, withIntermediateDirectories: true)
            outZip = RollingLog.reportsDir.appendingPathComponent("nt-report-\(stamp).zip")
        }

        let stageParent = fm.temporaryDirectory.appendingPathComponent("nt-diag-\(UUID().uuidString)", isDirectory: true)
        let bundleDir = stageParent.appendingPathComponent("nt-report-\(stamp)", isDirectory: true)
        try fm.createDirectory(at: bundleDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: stageParent) }

        let receipt = loadBuildReceipt()
        let info = Bundle.main.infoDictionary ?? [:]
        let appVer = launcherNumber(info["CFBundleShortVersionString"])
        let buildVer = launcherNumber(info["CFBundleVersion"])
        let gpuName = MTLCreateSystemDefaultDevice()?.name ?? "unavailable"
        let ramGB = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0
        let engines: [[String: Any]] = EngineRegistry.shared.engines.map {
            ["id": engineName($0.id), "available": $0.available, "profiles": $0.titles.count]
        }
        let store = EngineKitStore.application
        let selected = selectedNXNative(store: store, managed: EngineKitStore.Context.current.managed)
        let games: [[String: Any]] = ((try? LibraryIndex.load()) ?? []).map {
            gameSummary($0, store: store)
        }

        var crashCount = 0
        if includeCrashLogs {
            let crashes = recentCrashReports(reportsRoot: crashDirOverride)
            if !crashes.isEmpty {
                let cdir = bundleDir.appendingPathComponent("crashes", isDirectory: true)
                try fm.createDirectory(at: cdir, withIntermediateDirectories: true)
                for src in crashes {
                    guard let raw = try? Data(contentsOf: src) else { continue }
                    let capped = raw.count > (256 << 10) ? raw.prefix(256 << 10) : raw
                    let text = scrub(String(decoding: capped, as: UTF8.self))
                    let safeName = safeArchiveName(src.lastPathComponent, index: crashCount + 1, fallbackPrefix: "crash")
                    let dst = cdir.appendingPathComponent(safeName)
                    try text.write(to: dst, atomically: true, encoding: .utf8)
                    crashCount += 1
                }
            }
        }

        var gameLogCount = 0
        var errorDigestLines: [String] = []
        let gameLogs = recentGameLogs(logsRoot: gameLogsDirOverride)
        if !gameLogs.isEmpty {
            let gdir = bundleDir.appendingPathComponent("game-logs", isDirectory: true)
            try fm.createDirectory(at: gdir, withIntermediateDirectories: true)
            for src in gameLogs {
                guard let raw = try? Data(contentsOf: src) else { continue }
                let maxSlice = 256 << 10
                let sliced: Data
                if raw.count > maxSlice {
                    sliced = raw.prefix(64 << 10) + Data("\n... [trimmed] ...\n".utf8) + raw.suffix(maxSlice - (64 << 10))
                } else {
                    sliced = raw
                }
                let text = scrub(String(decoding: sliced, as: UTF8.self))
                    .split(separator: "\n", omittingEmptySubsequences: false)
                    .filter { !$0.localizedCaseInsensitiveContains("prod.keys") && !$0.localizedCaseInsensitiveContains("title.keys") }
                    .joined(separator: "\n")
                let safeName = safeArchiveName(src.lastPathComponent, index: gameLogCount + 1, fallbackPrefix: "game")
                try text.write(to: gdir.appendingPathComponent(safeName), atomically: true, encoding: .utf8)
                gameLogCount += 1
                for line in text.split(separator: "\n") {
                    let low = line.lowercased()
                    if (low.contains("fatal") || low.contains("signal=") || low.contains("host abort") || low.contains("panic")) &&
                        !low.contains("crash observer initialized") {
                        errorDigestLines.append("\(safeName): \(line)")
                        if errorDigestLines.count >= 200 { break }
                    }
                }
            }
        }
        if !errorDigestLines.isEmpty {
            try (errorDigestLines.joined(separator: "\n") + "\n")
                .write(to: bundleDir.appendingPathComponent("errors.txt"), atomically: true, encoding: .utf8)
        }

        var summary: [String: Any] = [
            "schema": "nativetactics-diagnostic-2",
            "created_at": ISO8601DateFormatter().string(from: Date()),
            "app_version": appVer,
            "launcher_version": appVer,
            "selected_nxnative": selected,
            "bundle_version": buildVer,
            "macos": ProcessInfo.processInfo.operatingSystemVersionString,
            "hw_model": sysctlString("hw.model"),
            "cpu_count": ProcessInfo.processInfo.processorCount,
            "ram_gb": (ramGB * 10).rounded() / 10,
            "metal_gpu": gpuName,
            "game_mode": ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 14 ? "supported" : "unsupported",
            "engines": engines,
            "games_count": games.count,
            "games": games,
            "crash_logs_included": crashCount,
            "game_logs_included": gameLogCount,
        ]
        if let r = receipt {
            summary["build_receipt"] = r
        }

        let summaryData = try JSONSerialization.data(withJSONObject: summary, options: [.prettyPrinted, .sortedKeys])
        let summaryText = scrub(String(decoding: summaryData, as: UTF8.self)) + "\n"
        try summaryText.write(to: bundleDir.appendingPathComponent("summary.json"), atomically: true, encoding: .utf8)

        if let logTail = RollingLog.tail(maxBytes: 256 << 10), !logTail.isEmpty {
            try scrub(logTail).write(to: bundleDir.appendingPathComponent("launcher.log"), atomically: true, encoding: .utf8)
        }

        let readme = """
        Native Tactics — Offline Diagnostic Report
        Generated locally; never uploaded automatically.
        Personal paths (/Users/<user>), usernames, emails, and auth tokens have been scrubbed.
        Files:
          - summary.json   Launcher version and build receipt, hardware, engines, game Title IDs
            selected_nxnative is the current selection for builds.
            games[].host_build identifies the installed dmhost only. dmhost_matched means
            its hash matched the local receipt. receipt_kit_id is a receipt claim only.
            kit_sequence requires a matching signed manifest. When status or kit_status is
            unknown or unverified, never infer missing fields from the selection.
          - launcher.log   Recent Native Tactics launcher log lines (if available)
          - game-logs/     Recent scrubbed game runtime logs (if available)
          - errors.txt     Extracted FATAL / crash / signal lines (if any)
          - crashes/       Recent scrubbed .ips/.crash logs for NativeTactics/dmhost (if any)
        """
        try readme.write(to: bundleDir.appendingPathComponent("README.txt"), atomically: true, encoding: .utf8)

        let tmpZip = outZip.deletingLastPathComponent()
            .appendingPathComponent(".\(outZip.lastPathComponent).tmp.\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tmpZip) }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        proc.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", bundleDir.path, tmpZip.path]
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            throw NSError(domain: "DiagnosticReport", code: Int(proc.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: "ditto failed with exit code \(proc.terminationStatus)"])
        }
        var targetIsDir: ObjCBool = false
        if fm.fileExists(atPath: outZip.path, isDirectory: &targetIsDir) {
            guard !targetIsDir.boolValue else {
                throw NSError(domain: "DiagnosticReport", code: Int(EISDIR),
                              userInfo: [NSLocalizedDescriptionKey: "Refusing to overwrite directory: \(outZip.path)"])
            }
            _ = try fm.replaceItemAt(outZip, withItemAt: tmpZip)
        } else {
            try fm.moveItem(at: tmpZip, to: outZip)
        }

        let attrs = try fm.attributesOfItem(atPath: outZip.path)
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        return DiagnosticReportResult(
            zipURL: outZip,
            sizeBytes: size,
            crashLogCount: crashCount,
            hasBuildReceipt: receipt != nil
        )
    }
}
