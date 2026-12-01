import Foundation

/// Optional direct Google Drive upload backend via `rclone` (bypasses macOS FileProvider).
/// Uses fixed trusted binary paths and strict remote validation (no shell invocation).
enum RcloneCloudBackend {
    static let remoteKey = "ntRcloneAppsRemote"
    static let defaultChunkSize = "128M"
    static let defaultTransfers = 4

    static let trustedBinaryPaths = [
        "/opt/homebrew/bin/rclone",
        "/usr/local/bin/rclone",
    ]

    static func findBinary(fileManager: FileManager = .default) -> String? {
        for path in trustedBinaryPaths where fileManager.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    /// Validates an rclone remote target such as `gdrive:Native Tactics/Apps`.
    /// Rejects flags, path traversal, shell metacharacters, and control characters.
    static func validateRemote(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 256 else { return nil }
        guard !trimmed.hasPrefix("-") else { return nil }
        guard let colon = trimmed.firstIndex(of: ":") else { return nil }
        let remoteName = String(trimmed[..<colon])
        let remotePath = String(trimmed[trimmed.index(after: colon)...])
        guard !remoteName.isEmpty, remoteName.count <= 64 else { return nil }
        let validNameChars = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-")
        guard let first = remoteName.unicodeScalars.first,
              CharacterSet.alphanumerics.contains(first),
              remoteName.unicodeScalars.allSatisfy({ validNameChars.contains($0) }) else {
            return nil
        }
        let forbidden = CharacterSet(charactersIn: "`$;|&<>\"'\\\n\r\t\0")
        guard remotePath.unicodeScalars.allSatisfy({ !forbidden.contains($0) && $0.value >= 0x20 }) else {
            return nil
        }
        let segments = remotePath.split(separator: "/")
        if segments.contains("..") { return nil }
        return trimmed
    }

    static func configuredRemote() -> String? {
        guard let raw = UserDefaults.standard.string(forKey: remoteKey) else { return nil }
        return validateRemote(raw)
    }

    static func buildCopyArgs(sourceDir: URL, remote: String, filesFrom: URL) -> [String] {
        [
            "copy",
            sourceDir.path,
            remote,
            "--files-from", filesFrom.path,
            "--drive-chunk-size", defaultChunkSize,
            "--transfers", "\(defaultTransfers)",
            "--retries", "10",
            "--retries-sleep", "15s",
            "--stats", "2s",
            "--stats-one-line",
            "-v",
        ]
    }

    /// Parses an rclone `--stats-one-line` line like:
    /// `1.234 GiB / 9.876 GiB, 12%, 14.5 MiB/s, ETA 10m12s`
    static func parseProgressLine(_ line: String) -> (fraction: Double?, summary: String)? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.contains("%"), trimmed.contains("/") else { return nil }
        var fraction: Double?
        if let pctRange = trimmed.range(of: #"(\d{1,3})%"#, options: .regularExpression) {
            let digits = trimmed[pctRange].dropLast()
            if let pct = Int(digits) {
                fraction = min(1.0, max(0.0, Double(pct) / 100.0))
            }
        }
        // Strip leading timestamp if present (e.g. `2026/12/01 22:10:00 INFO  : `)
        let clean: String
        if let sep = trimmed.range(of: " : ") {
            clean = String(trimmed[sep.upperBound...]).trimmingCharacters(in: .whitespaces)
        } else {
            clean = trimmed
        }
        return (fraction, clean)
    }

    /// Uploads a specific list of files from `sourceDir` directly to `remote` via `rclone`.
    static func uploadFiles(
        binaryPath: String,
        sourceDir: URL,
        fileNames: [String],
        remote: String,
        progress: ((Double?, String) -> Void)? = nil
    ) throws {
        guard let validRemote = validateRemote(remote) else {
            throw CloudAppStore.StoreError.invalid
        }
        let listURL = sourceDir.appendingPathComponent(".rclone-files-\(UUID().uuidString).txt")
        let listBody = fileNames.joined(separator: "\n") + "\n"
        try listBody.write(to: listURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: listURL) }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: binaryPath)
        proc.arguments = buildCopyArgs(sourceDir: sourceDir, remote: validRemote, filesFrom: listURL)
        let errPipe = Pipe()
        proc.standardError = errPipe
        proc.standardOutput = FileHandle.nullDevice

        var lastErrorLine = ""
        let lock = NSLock()
        var pendingBuffer = ""
        errPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else { return }
            lock.lock()
            pendingBuffer += chunk
            let parts = pendingBuffer.components(separatedBy: CharacterSet.newlines)
            pendingBuffer = parts.last ?? ""
            let lines = parts.dropLast()
            lock.unlock()
            for line in lines {
                if let parsed = parseProgressLine(line) {
                    progress?(parsed.fraction, "rclone: \(parsed.summary)")
                } else if line.contains("ERROR") || line.contains("Failed") {
                    lock.lock(); lastErrorLine = line.trimmingCharacters(in: .whitespaces); lock.unlock()
                }
            }
        }

        try proc.run()
        while proc.isRunning {
            if CloudAppStore.isUploadCancelled() {
                proc.terminate()
                proc.waitUntilExit()
                errPipe.fileHandleForReading.readabilityHandler = nil
                throw CloudAppStore.StoreError.cancelled
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
        proc.waitUntilExit()
        errPipe.fileHandleForReading.readabilityHandler = nil

        guard proc.terminationStatus == 0 else {
            lock.lock(); let err = lastErrorLine; lock.unlock()
            throw CloudAppStore.StoreError.io(
                err.isEmpty ? "rclone exited with status \(proc.terminationStatus)" : "rclone: \(err)"
            )
        }
    }
}
