import Foundation
import Darwin

/// Optional direct cloud transfer backend via `rclone` (bypasses macOS FileProvider).
/// Uses fixed trusted binary paths, strict remote validation (no shell invocation),
/// and automatic per-provider tuning (`drive`, `onedrive`, `dropbox`, `s3`, `b2`, `yandex`, `iclouddrive`, etc.).
enum RcloneCloudBackend {
    static let remoteKey = "ntRcloneAppsRemote"
    static let chunkSizeKey = "ntRcloneChunkSize"
    static let defaultChunkSize = "32M"
    static let defaultTransfers = 4
    static let chunkSizeOptions = ["auto", "8M", "16M", "32M", "64M", "128M"]

    struct TransferProfile: Equatable {
        let backendType: String
        let chunkFlag: String?
        let recommendedChunk: String?
        let transfers: Int
        let tpsLimit: Int?
        let extraArgs: [String]
    }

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
        guard raw.rangeOfCharacter(from: CharacterSet.controlCharacters.union(.newlines)) == nil else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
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

    static func validateChunkSize(_ raw: String?) -> String {
        guard let raw else { return "auto" }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return chunkSizeOptions.contains(trimmed) ? trimmed : "auto"
    }

    static func configuredChunkSize() -> String {
        validateChunkSize(UserDefaults.standard.string(forKey: chunkSizeKey))
    }

    static func shouldUseRclone(for provider: CloudProvider, backendType: String?) -> Bool {
        switch (provider, backendType) {
        case (.googleDrive, "drive"), (.icloud, "iclouddrive"): return true
        default: return false
        }
    }

    /// Take one configuration snapshot per upload/download. Unknown or mismatched types use FileProvider.
    static func configuredTransfer() -> (binaryPath: String, remote: String, backendType: String)? {
        guard let binary = findBinary(), let remote = configuredRemote(),
              let backend = detectBackendType(binaryPath: binary, remote: remote) else { return nil }
        return (binary, remote, backend)
    }

    /// Parses `rclone listremotes --long` output (e.g. `gdrive: drive`) into `[remoteName: backendType]`.
    static func parseRemotesMap(from output: String) -> [String: String] {
        var result: [String: String] = [:]
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 2 else { continue }
            let rawName = String(parts[0])
            guard rawName.hasSuffix(":") else { continue }
            let name = String(rawName.dropLast())
            guard !name.isEmpty else { continue }
            result[name] = parts[1].lowercased()
        }
        return result
    }

    /// Parses `rclone listremotes --long` output (e.g. `gdrive: drive`) to find the backend type for `remoteName`.
    static func parseBackendType(from output: String, remoteName: String) -> String? {
        parseRemotesMap(from: output)[remoteName]
    }

    /// Returns the backend type if `remote` (e.g. `gdrive:Native Tactics/Apps`) matches an existing configured remote.
    static func configuredBackendType(for remote: String, in remotes: [String: String]) -> String? {
        guard let valid = validateRemote(remote), let colon = valid.firstIndex(of: ":") else { return nil }
        let name = String(valid[..<colon])
        return remotes[name]
    }

    /// Queries `rclone listremotes --long` to list configured remotes and their backend types (no secrets exposed).
    static func listConfiguredRemotes(binaryPath: String) -> [String: String] {
        let proc = Process()
        let pipe = Pipe()
        proc.executableURL = URL(fileURLWithPath: binaryPath)
        proc.arguments = ["listremotes", "--long"]
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return [:] }
            return parseRemotesMap(from: String(decoding: data, as: UTF8.self))
        } catch {
            return [:]
        }
    }

    /// Queries `rclone listremotes --long` to identify the provider type for `remote` (no secrets exposed).
    static func detectBackendType(binaryPath: String, remote: String) -> String? {
        configuredBackendType(for: remote, in: listConfiguredRemotes(binaryPath: binaryPath))
    }

    /// Recommended transfer tuning profile per rclone backend for 64 MiB archive parts.
    static func profile(forBackendType rawType: String?) -> TransferProfile {
        let type = (rawType ?? "generic").lowercased()
        switch type {
        case "drive":
            return TransferProfile(
                backendType: "drive",
                chunkFlag: "--drive-chunk-size",
                recommendedChunk: "32M",
                transfers: 4,
                tpsLimit: nil,
                extraArgs: []
            )
        case "onedrive":
            // OneDrive requires chunks to be a multiple of 320 KiB (20M = 64 * 320 KiB).
            return TransferProfile(
                backendType: "onedrive",
                chunkFlag: "--onedrive-chunk-size",
                recommendedChunk: "20M",
                transfers: 3,
                tpsLimit: 5,
                extraArgs: []
            )
        case "dropbox":
            return TransferProfile(
                backendType: "dropbox",
                chunkFlag: "--dropbox-chunk-size",
                recommendedChunk: "32M",
                transfers: 4,
                tpsLimit: nil,
                extraArgs: []
            )
        case "s3":
            return TransferProfile(
                backendType: "s3",
                chunkFlag: "--s3-chunk-size",
                recommendedChunk: "16M",
                transfers: 8,
                tpsLimit: nil,
                extraArgs: ["--s3-upload-concurrency", "4"]
            )
        case "b2":
            return TransferProfile(
                backendType: "b2",
                chunkFlag: "--b2-chunk-size",
                recommendedChunk: "32M",
                transfers: 8,
                tpsLimit: nil,
                extraArgs: []
            )
        case "yandex", "mailru", "protondrive", "mega", "pcloud":
            return TransferProfile(
                backendType: type,
                chunkFlag: nil,
                recommendedChunk: nil,
                transfers: 2,
                tpsLimit: 4,
                extraArgs: []
            )
        case "iclouddrive":
            return TransferProfile(
                backendType: "iclouddrive",
                chunkFlag: nil,
                recommendedChunk: nil,
                transfers: 2,
                tpsLimit: 3,
                extraArgs: []
            )
        case "sftp", "smb", "webdav", "local":
            return TransferProfile(
                backendType: type,
                chunkFlag: nil,
                recommendedChunk: nil,
                transfers: 6,
                tpsLimit: nil,
                extraArgs: []
            )
        default:
            return TransferProfile(
                backendType: type,
                chunkFlag: nil,
                recommendedChunk: nil,
                transfers: defaultTransfers,
                tpsLimit: nil,
                extraArgs: []
            )
        }
    }

    static func buildCopyArgs(
        source: String,
        destination: String,
        filesFrom: URL,
        backendType: String? = "drive",
        chunkSizeOverride: String? = nil
    ) -> [String] {
        let prof = profile(forBackendType: backendType)
        var args = [
            "copy",
            source,
            destination,
            "--files-from", filesFrom.path,
            "--transfers", "\(prof.transfers)",
        ]
        if let chunkFlag = prof.chunkFlag {
            let chosen = validateChunkSize(chunkSizeOverride)
            let effective = (chosen != "auto") ? chosen : (prof.recommendedChunk ?? defaultChunkSize)
            args.append(contentsOf: [chunkFlag, effective])
        }
        if let tps = prof.tpsLimit {
            args.append(contentsOf: ["--tpslimit", "\(tps)"])
        }
        args.append(contentsOf: prof.extraArgs)
        args.append(contentsOf: [
            "--retries", "10",
            "--retries-sleep", "15s",
            "--stats", "2s",
            "--stats-one-line",
            "-v",
        ])
        return args
    }

    /// Backwards-compatible wrapper for upload callers/tests.
    static func buildCopyArgs(sourceDir: URL, remote: String, filesFrom: URL, backendType: String? = "drive", chunkSizeOverride: String? = nil) -> [String] {
        buildCopyArgs(source: sourceDir.path, destination: remote, filesFrom: filesFrom, backendType: backendType, chunkSizeOverride: chunkSizeOverride)
    }

    struct ParsedProgress: Equatable {
        let fraction: Double?
        let completedFiles: Int?
        let totalFiles: Int?
        let rawSummary: String
    }

    /// Parses an rclone `--stats-one-line` line like:
    /// `320 MiB / 9.451 GiB, 3%, 177 B/s, ETA 1y39w8h (xfr#1/152)`
    static func parseProgressLine(_ line: String) -> ParsedProgress? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.contains("%"), trimmed.contains("/") else { return nil }
        var fraction: Double?
        if let pctRange = trimmed.range(of: #"(\d{1,3})%"#, options: .regularExpression) {
            let digits = trimmed[pctRange].dropLast()
            if let pct = Int(digits) {
                fraction = min(1.0, max(0.0, Double(pct) / 100.0))
            }
        }
        var doneFiles: Int?
        var totalFiles: Int?
        if let xfrRange = trimmed.range(of: #"xfr#(\d+)/(\d+)"#, options: .regularExpression) {
            let sub = trimmed[xfrRange].dropFirst(4) // drop "xfr#"
            let parts = sub.split(separator: "/")
            if parts.count == 2, let d = Int(parts[0]), let t = Int(parts[1]), t > 0 {
                doneFiles = d
                totalFiles = t
            }
        }
        let clean: String
        if let sep = trimmed.range(of: " : ") {
            clean = String(trimmed[sep.upperBound...]).trimmingCharacters(in: .whitespaces)
        } else {
            clean = trimmed
        }
        return ParsedProgress(fraction: fraction, completedFiles: doneFiles, totalFiles: totalFiles, rawSummary: clean)
    }

    /// Formats a smooth, human-readable progress string without rclone's erratic instantaneous ETA spikes.
    static func formatSmoothedProgress(
        parsed: ParsedProgress,
        backendLabel: String,
        elapsedSeconds: Double,
        totalBytes: Int64,
        totalFileCount: Int
    ) -> (fraction: Double?, status: String) {
        let effectiveTotal = parsed.totalFiles ?? totalFileCount
        let done = parsed.completedFiles ?? 0
        let fileFraction: Double? = (effectiveTotal > 0 && done > 0) ? min(1.0, Double(done) / Double(effectiveTotal)) : nil
        let fraction = fileFraction ?? parsed.fraction
        let pct = Int(((fraction ?? 0) * 100.0).rounded())

        var parts: [String] = []
        if effectiveTotal > 1 {
            parts.append("\(done)/\(effectiveTotal) (\(pct)%)")
        } else {
            parts.append("\(pct)%")
        }

        // Compute honest average speed & ETA from completed files (avoids buffer pre-read spikes).
        if done > 0, effectiveTotal > 0, totalBytes > 0, elapsedSeconds >= 3.0 {
            let avgBytesDone = Double(totalBytes) * Double(done) / Double(effectiveTotal)
            let bytesPerSec = avgBytesDone / elapsedSeconds
            if bytesPerSec >= 10_240 { // >= 10 KB/s
                let speedStr = ByteCountFormatter.string(fromByteCount: Int64(bytesPerSec), countStyle: .file) + "/s"
                parts.append(speedStr)
                let remainingBytes = max(0.0, Double(totalBytes) - avgBytesDone)
                let etaSec = remainingBytes / bytesPerSec
                if etaSec >= 1, etaSec <= 48 * 3600 {
                    parts.append("~\(formatDuration(etaSec))")
                }
            }
        }

        let label = backendLabel.isEmpty ? "rclone" : "rclone (\(backendLabel))"
        return (fraction, "\(label): " + parts.joined(separator: " · "))
    }

    private static func formatDuration(_ seconds: Double) -> String {
        let total = max(1, Int(seconds.rounded()))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return "\(h)h \(m)m" }
        if m > 0 { return "\(m)m \(s)s" }
        return "\(s)s"
    }

    // A cancelled copy may still be exiting after the caller has returned.
    private static let copyGate = DispatchSemaphore(value: 1)

    /// One waiter owns this child. A Process termination handler could reap it between
    /// checking isRunning and signalling its PID. Never signal after waitpid collected it.
    private static func copyStatus(_ binary: String, _ args: [String], stderr: FileHandle) throws -> Int32 {
        guard copyGate.wait(timeout: .now()) == .success else { throw CloudAppStore.StoreError.busy }
        var pendingChild: pid_t?
        defer {
            if let child = pendingChild {
                // Keep the gate until our own child exits, even when signalling failed.
                DispatchQueue.global(qos: .utility).async {
                    while waitpid(child, nil, 0) < 0 && errno == EINTR {}
                    copyGate.signal()
                }
            } else {
                copyGate.signal()
            }
        }
        func check(_ code: Int32) throws {
            if code != 0 { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
        }
        // Native Tactics has no SIGCHLD handler or other waiter for this child.
        var disposition = sigaction()
        guard sigaction(SIGCHLD, nil, &disposition) == 0,
              disposition.__sigaction_u.__sa_handler == nil, disposition.sa_flags & SA_NOCLDWAIT == 0
        else { throw POSIXError(.ECHILD) }

        var actions: posix_spawn_file_actions_t?
        try check(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }
        var attrs: posix_spawnattr_t?
        try check(posix_spawnattr_init(&attrs))
        defer { posix_spawnattr_destroy(&attrs) }
        try check(posix_spawnattr_setflags(&attrs, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT)))
        try check(posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0))
        try check(posix_spawn_file_actions_adddup2(&actions, stderr.fileDescriptor, STDERR_FILENO))
        try check(posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0))

        var argv = ([binary] + args).map { strdup($0) }
        defer { argv.forEach { free($0) } }
        guard !argv.contains(where: { $0 == nil }) else { throw POSIXError(.ENOMEM) }
        argv.append(nil)
        var pid: pid_t = -1
        guard !CloudAppStore.isUploadCancelled() else { throw CloudAppStore.StoreError.cancelled }
        try check(posix_spawn(&pid, binary, &actions, &attrs, argv, environ))
        try? stderr.close()
        guard pid > 0 else { throw POSIXError(.ECHILD) }
        pendingChild = pid

        var status: Int32 = 0
        var deadline: ContinuousClock.Instant?
        var forced = false
        while true {
            let result = waitpid(pid, &status, WNOHANG)
            if result == pid {
                pendingChild = nil
                guard deadline == nil, !CloudAppStore.isUploadCancelled() else { throw CloudAppStore.StoreError.cancelled }
                let signal = status & 0x7f
                return signal == 0 ? (status >> 8) & 0xff : (128 + signal)
            }
            if result < 0 {
                if errno == EINTR { continue }
                if errno == ECHILD { pendingChild = nil }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .ECHILD)
            }
            if let until = deadline {
                if ContinuousClock.now >= until {
                    if forced { throw CloudAppStore.StoreError.cancelled }
                    if kill(pid, SIGKILL) < 0 && errno != ESRCH {
                        throw CloudAppStore.StoreError.io(L.t(
                            "Could not stop rclone. Wait for it to exit before retrying.",
                            "Не удалось остановить rclone. Дождитесь его завершения перед повторной передачей."))
                    }
                    forced = true
                    deadline = .now + .seconds(2)
                }
            } else if CloudAppStore.isUploadCancelled() {
                let sent = kill(pid, SIGTERM) == 0
                deadline = .now + .seconds(sent ? 2 : 0)
            }
            Thread.sleep(forTimeInterval: deadline == nil ? 0.2 : 0.05)
        }
    }

    private static func runCopy(
        binaryPath: String,
        source: String,
        destination: String,
        fileNames: [String],
        listDirectory: URL,
        backendType: String,
        totalBytes: Int64,
        progress: ((Double?, String) -> Void)?
    ) throws {
        let listURL = listDirectory.appendingPathComponent(".rclone-files-\(UUID().uuidString).txt")
        let listBody = fileNames.joined(separator: "\n") + "\n"
        try listBody.write(to: listURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: listURL) }

        let chunkOverride = configuredChunkSize()
        let args = buildCopyArgs(
            source: source,
            destination: destination,
            filesFrom: listURL,
            backendType: backendType,
            chunkSizeOverride: chunkOverride
        )

        let errPipe = Pipe()
        let eofSem = DispatchSemaphore(value: 0)
        var eofSignaled = false
        defer { errPipe.fileHandleForReading.readabilityHandler = nil }

        var lastErrorLine = ""
        let lock = NSLock()
        var pendingBuffer = ""
        let startedAt = Date()
        let backendLabel = backendType
        errPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                lock.lock()
                let tail = pendingBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
                pendingBuffer = ""
                if !tail.isEmpty && (tail.contains("ERROR") || tail.contains("Failed")) {
                    lastErrorLine = tail
                }
                let shouldSignal = !eofSignaled
                eofSignaled = true
                lock.unlock()
                handle.readabilityHandler = nil
                if shouldSignal { eofSem.signal() }
                return
            }
            guard let chunk = String(data: data, encoding: .utf8) else { return }
            lock.lock()
            pendingBuffer += chunk
            let parts = pendingBuffer.components(separatedBy: CharacterSet.newlines)
            pendingBuffer = parts.last ?? ""
            let lines = parts.dropLast()
            lock.unlock()
            for line in lines {
                if let parsed = parseProgressLine(line) {
                    let smoothed = formatSmoothedProgress(
                        parsed: parsed,
                        backendLabel: backendLabel,
                        elapsedSeconds: Date().timeIntervalSince(startedAt),
                        totalBytes: totalBytes,
                        totalFileCount: fileNames.count
                    )
                    progress?(smoothed.fraction, smoothed.status)
                } else if line.contains("ERROR") || line.contains("Failed") {
                    lock.lock(); lastErrorLine = line.trimmingCharacters(in: .whitespaces); lock.unlock()
                }
            }
        }

        let status = try copyStatus(binaryPath, args, stderr: errPipe.fileHandleForWriting)
        _ = eofSem.wait(timeout: .now() + .seconds(2))
        guard status == 0 else {
            lock.lock(); let rawError = lastErrorLine; lock.unlock()
            let err = DiagnosticReport.scrub(rawError)
            throw CloudAppStore.StoreError.io(
                err.isEmpty ? "rclone exited with status \(status)" : "rclone: \(err)"
            )
        }
    }

    /// Uploads a specific list of files from `sourceDir` directly to `remote` via `rclone`.
    static func uploadFiles(
        binaryPath: String,
        sourceDir: URL,
        fileNames: [String],
        remote: String,
        backendType: String,
        totalBytes: Int64 = 0,
        progress: ((Double?, String) -> Void)? = nil
    ) throws {
        guard let validRemote = validateRemote(remote) else {
            throw CloudAppStore.StoreError.invalid
        }
        try runCopy(
            binaryPath: binaryPath,
            source: sourceDir.path,
            destination: validRemote,
            fileNames: fileNames,
            listDirectory: sourceDir,
            backendType: backendType,
            totalBytes: totalBytes,
            progress: progress
        )
    }

    /// Downloads a specific list of files from `remote` directly into `destinationDir` via `rclone`.
    static func downloadFiles(
        binaryPath: String,
        remote: String,
        backendType: String,
        fileNames: [String],
        destinationDir: URL,
        totalBytes: Int64 = 0,
        progress: ((Double?, String) -> Void)? = nil
    ) throws {
        guard let validRemote = validateRemote(remote) else {
            throw CloudAppStore.StoreError.invalid
        }
        try runCopy(
            binaryPath: binaryPath,
            source: validRemote,
            destination: destinationDir.path,
            fileNames: fileNames,
            listDirectory: destinationDir,
            backendType: backendType,
            totalBytes: totalBytes,
            progress: progress
        )
    }
}
