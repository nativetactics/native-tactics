import Foundation
import CryptoKit
import CommonCrypto
import Darwin
import Security

/// Opt-in E2E cloud vault for the user's own prod.keys (+ optional title.keys / firmware NCAs).
/// Lives outside the CloudSync save tree (`NativeTacticsVault`), encrypted with a user passphrase.
enum SetupVault {
    static let magic = Data("NTVAULT1".utf8)
    static let fileName = "setup-vault-v1.ntvault"
    static let kdfName = "PBKDF2-HMAC-SHA256"
    static let productionIterations = 600_000
    static let minIterations = 200_000
    static let maxIterations = 5_000_000
    /// Floor for creating or re-sealing a vault.
    static let minNewPassphraseLength = 12
    /// Older vaults were sealed with an 8-character floor; they must still open.
    static let minLegacyPassphraseLength = 8
    static let maxVaultFileBytes = 128 * 1024 * 1024
    static let maxVaultBytes = maxVaultFileBytes
    static let maxFileBytes = 64 * 1024 * 1024
    static let maxHeaderLen = 64 * 1024
    /// AES-GCM overhead on SecureStore .enc files (STMSEC header + nonce + tag).
    private static let encOverheadAllowance = 128

    struct VaultInfo: Equatable {
        var path: String
        var sizeBytes: Int
        var createdAt: String
        var providerName: String
    }

    enum VaultError: LocalizedError, Equatable {
        case passphraseTooShort
        case missingKeys
        case unavailable
        case wrongPassphraseOrCorrupt
        case invalidPayload
        case tooLarge
        case io
        case pathChanged
        var errorDescription: String? {
            switch self {
            case .passphraseTooShort:
                return L.t("Master passphrase must be at least \(SetupVault.minNewPassphraseLength) characters.", "Мастер-фраза должна быть не короче \(SetupVault.minNewPassphraseLength) символов.")
            case .missingKeys:
                return L.t("Local prod.keys are not set up; nothing to export.", "Локальные prod.keys не настроены; экспортировать нечего.")
            case .unavailable:
                return L.t("Cloud vault folder is unavailable. Enable iCloud Drive or Google Drive, or turn on cloud sync in settings.",
                           "Папка облачного сейфа недоступна. Включите iCloud Drive или Google Диск, либо облако в настройках.")
            case .wrongPassphraseOrCorrupt:
                return L.t("Wrong passphrase or the vault file is corrupt.", "Неверная мастер-фраза или файл сейфа повреждён.")
            case .invalidPayload:
                return L.t("Vault payload failed safety checks.", "Содержимое сейфа не прошло проверки безопасности.")
            case .tooLarge:
                return L.t("Vault exceeds the size limit.", "Сейф превышает допустимый размер.")
            case .io:
                return L.t("Vault file operation failed.", "Ошибка операции с файлом сейфа.")
            case .pathChanged:
                return L.t("Cloud vault location changed since it was shown. Refresh and try again.",
                           "Расположение облачного сейфа изменилось с момента показа. Обновите и повторите.")
            }
        }
    }

    private struct Header: Codable {
        var version: Int
        var kdf: String
        var iterations: Int
        var salt: String
        var createdAt: String
        var wrappedKey: String
        var payloadNonce: String
    }

    private struct Manifest: Codable {
        var keysFingerprint: String
        var prodKeysLength: Int
        var titleKeysLength: Int
        var firmwareVersion: String?
        var firmwareFiles: [FirmwareEntry]
    }

    private struct FirmwareEntry: Codable {
        var name: String
        var size: Int
    }

    /// Self-test hook: runs on Setup.queue just before publishing a restore (after staging is ready).
    static var testing_beforePublish: (() -> Void)?

    static func allVaultTargets() -> [(provider: CloudProvider, dir: URL)] {
        CloudSync.vaultDirectories()
    }

    static func vaultFileURL() -> URL? {
        guard let dir = CloudSync.vaultDirectory() else { return nil }
        return dir.appendingPathComponent(fileName)
    }

    static func exportIterations() -> Int {
        let env = ProcessInfo.processInfo.environment
        if Paths.envSupport != nil,
           let raw = env["NATIVETACTICS_VAULT_ITERATIONS"],
           let n = Int(raw), n >= minIterations, n <= maxIterations {
            return n
        }
        return productionIterations
    }

    /// Existence of the vault file (even if header is corrupt) — separate from successful `info()`.
    static func fileExists(in dir: URL? = nil) -> Bool {
        if let dir {
            return regularVaultExists(at: dir.appendingPathComponent(fileName))
        }
        let targets = allVaultTargets()
        if targets.isEmpty {
            guard let u = vaultFileURL() else { return false }
            return regularVaultExists(at: u)
        }
        return targets.contains { regularVaultExists(at: $0.dir.appendingPathComponent(fileName)) }
    }

    /// Metadata only — never decrypts. Safe without a passphrase.
    /// Without `in:` / `expectedPath`, scans every available vault target and returns the freshest;
    /// `providerName` lists all providers that currently hold a valid vault.
    static func info(in directory: URL? = nil, expectedPath: String? = nil) -> VaultInfo? {
        if let directory {
            return infoAt(directory.appendingPathComponent(fileName), providerName: CloudSync.status().provider.displayName, expectedPath: expectedPath)
        }
        if let expected = expectedPath {
            guard let match = resolveVaultURL(expectedPath: expected) else { return nil }
            return infoAt(match.url, providerName: match.provider.displayName, expectedPath: expected)
        }
        let targets = allVaultTargets()
        guard !targets.isEmpty else {
            guard let opened = try? openVaultRead(expectedPath: nil) else { return nil }
            defer { close(opened.fd); close(opened.dirfd) }
            return parseInfo(opened: opened, providerName: CloudSync.status().provider.displayName)
        }
        var found: [(info: VaultInfo, created: String, provider: String)] = []
        for (provider, dir) in targets {
            guard let one = infoAt(dir.appendingPathComponent(fileName), providerName: provider.displayName, expectedPath: nil) else { continue }
            found.append((one, one.createdAt, provider.displayName))
        }
        guard !found.isEmpty else { return nil }
        found.sort { $0.created > $1.created }
        let best = found[0].info
        let names = Array(Set(found.map(\.provider))).sorted()
        let joined = names.joined(separator: " + ")
        return VaultInfo(path: best.path, sizeBytes: best.sizeBytes, createdAt: best.createdAt, providerName: joined)
    }

    /// Encrypt once and write the same sealed bytes into every enabled vault target.
    static func exportToAllEnabled(passphrase: String, expectedPaths: [String]? = nil) throws -> VaultInfo {
        let targets = allVaultTargets()
        guard !targets.isEmpty else { throw VaultError.unavailable }
        if let expected = expectedPaths, !expected.isEmpty {
            let current = Set(targets.compactMap { t -> String? in
                let u = t.dir.appendingPathComponent(fileName)
                return regularVaultExists(at: u) ? u.standardizedFileURL.path : nil
            })
            for e in expected {
                let want = URL(fileURLWithPath: e).standardizedFileURL.path
                guard current.contains(want) else { throw VaultError.pathChanged }
            }
        }
        let file = try buildSealedVaultFile(passphrase: passphrase)
        for (_, dir) in targets {
            try SecureStore.privateDir(dir)
            try writeAtomic0600(file, to: dir.appendingPathComponent(fileName))
        }
        guard let meta = info() else { throw VaultError.io }
        return meta
    }

    static func export(passphrase: String, in directory: URL? = nil, expectedPath: String? = nil) throws -> VaultInfo {
        guard passphrase.count >= minNewPassphraseLength else { throw VaultError.passphraseTooShort }
        guard Setup.keysProblem() == nil else { throw VaultError.missingKeys }
        let dir: URL
        if let directory {
            dir = directory
        } else {
            guard let d = CloudSync.vaultDirectory() else { throw VaultError.unavailable }
            dir = d
        }
        try SecureStore.privateDir(dir)
        let dest = dir.appendingPathComponent(fileName)
        if let expected = expectedPath {
            let want = URL(fileURLWithPath: expected).standardizedFileURL.path
            guard dest.standardizedFileURL.path == want else { throw VaultError.pathChanged }
        }
        let file = try buildSealedVaultFile(passphrase: passphrase)
        try writeAtomic0600(file, to: dest)
        if let meta = info(in: dir) { return meta }
        guard let meta = info() else { throw VaultError.io }
        return meta
    }

    @discardableResult
    static func restore(passphrase: String, in directory: URL? = nil, expectedPath: String? = nil) throws -> SetupSnapshot {
        guard passphrase.count >= minLegacyPassphraseLength else { throw VaultError.passphraseTooShort }
        let opened = try openVaultRead(in: directory, expectedPath: expectedPath)
        defer { close(opened.fd); close(opened.dirfd) }
        let size = opened.size
        guard size <= maxVaultFileBytes else { throw VaultError.tooLarge }
        guard size >= magic.count + 4 else { throw VaultError.wrongPassphraseOrCorrupt }

        var raw = Data(count: size)
        let got = raw.withUnsafeMutableBytes { ptr -> Int in
            var n = 0
            while n < size {
                let k = Darwin.read(opened.fd, ptr.baseAddress!.advanced(by: n), size - n)
                if k <= 0 { break }
                n += k
            }
            return n
        }
        guard got == size else { throw VaultError.io }
        guard raw.prefix(magic.count) == magic else { throw VaultError.wrongPassphraseOrCorrupt }
        guard let headerLenU = readUInt32BE(raw, at: magic.count) else { throw VaultError.wrongPassphraseOrCorrupt }
        let headerLen = Int(headerLenU)
        guard headerLen > 0, headerLen <= maxHeaderLen, magic.count + 4 + headerLen <= raw.count else { throw VaultError.wrongPassphraseOrCorrupt }
        let headerStart = magic.count + 4
        let headerEnd = headerStart + headerLen
        let headerJSON = raw.subdata(in: headerStart..<headerEnd)
        guard let header = try? JSONDecoder().decode(Header.self, from: headerJSON) else { throw VaultError.wrongPassphraseOrCorrupt }
        guard validateHeaderFields(header),
              let salt = Data(base64Encoded: header.salt), salt.count == 32,
              let wrappedCombined = Data(base64Encoded: header.wrappedKey),
              let payloadNonceData = Data(base64Encoded: header.payloadNonce),
              payloadNonceData.count == 12 else { throw VaultError.wrongPassphraseOrCorrupt }

        let aad = makeAAD(version: header.version, kdf: header.kdf, iterations: header.iterations, salt: salt, createdAt: header.createdAt)
        let kek = try deriveKEK(passphrase: passphrase, salt: salt, iterations: header.iterations)
        let vaultKeyRaw: Data
        do {
            vaultKeyRaw = try AES.GCM.open(AES.GCM.SealedBox(combined: wrappedCombined), using: kek, authenticating: aad)
        } catch {
            throw VaultError.wrongPassphraseOrCorrupt
        }
        guard vaultKeyRaw.count == 32 else { throw VaultError.wrongPassphraseOrCorrupt }
        let vaultKey = SymmetricKey(data: vaultKeyRaw)
        let cipherAndTag = raw.subdata(in: headerEnd..<raw.count)
        guard cipherAndTag.count >= 16 else { throw VaultError.wrongPassphraseOrCorrupt }
        let ciphertext = cipherAndTag.dropLast(16)
        let tag = cipherAndTag.suffix(16)
        let payload: Data
        do {
            let nonce = try AES.GCM.Nonce(data: payloadNonceData)
            payload = try AES.GCM.open(AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag), using: vaultKey, authenticating: aad)
        } catch {
            throw VaultError.wrongPassphraseOrCorrupt
        }

        guard payload.count >= 4 else { throw VaultError.invalidPayload }
        guard let manifestLenU = readUInt32BE(payload, at: 0) else { throw VaultError.invalidPayload }
        let manifestLen = Int(manifestLenU)
        guard manifestLen > 0, 4 + manifestLen <= payload.count else { throw VaultError.invalidPayload }
        let manifestData = payload.subdata(in: 4..<(4 + manifestLen))
        guard let manifest = try? JSONDecoder().decode(Manifest.self, from: manifestData) else { throw VaultError.invalidPayload }
        guard manifest.prodKeysLength > 0, manifest.prodKeysLength <= maxFileBytes,
              manifest.titleKeysLength >= 0, manifest.titleKeysLength <= maxFileBytes else { throw VaultError.invalidPayload }
        try validateFirmwareList(manifest.firmwareFiles)

        var offset = 4 + manifestLen
        let need = manifest.prodKeysLength + manifest.titleKeysLength + manifest.firmwareFiles.reduce(0) { $0 + $1.size }
        guard offset + need == payload.count, need <= maxVaultFileBytes else { throw VaultError.invalidPayload }
        let prod = payload.subdata(in: offset..<(offset + manifest.prodKeysLength))
        offset += manifest.prodKeysLength
        let title = manifest.titleKeysLength > 0 ? payload.subdata(in: offset..<(offset + manifest.titleKeysLength)) : Data()
        offset += manifest.titleKeysLength
        var fw: [(String, Data)] = []
        for entry in manifest.firmwareFiles {
            let blob = payload.subdata(in: offset..<(offset + entry.size))
            offset += entry.size
            guard blob.count == entry.size else { throw VaultError.invalidPayload }
            fw.append((entry.name, blob))
        }
        let fpFull = sha256Hex(prod)
        let want = manifest.keysFingerprint.lowercased()
        if want.count == 16 {
            guard fpFull.hasPrefix(want) else { throw VaultError.invalidPayload }
        } else {
            guard fpFull == want else { throw VaultError.invalidPayload }
        }

        try validateProdKeysInMemory(prod)

        // Fully stage encrypted blobs + settings before touching the live tree.
        let fm = FileManager.default
        let stage = Paths.localSupport.appendingPathComponent("vault-restore-\(UUID().uuidString)")
        try SecureStore.privateDir(stage)
        defer { try? fm.removeItem(at: stage) }
        let keysStage = stage.appendingPathComponent("keys", isDirectory: true)
        let fwStage = stage.appendingPathComponent("firmware", isDirectory: true)
        try SecureStore.privateDir(keysStage)
        try SecureStore.privateDir(fwStage)
        try SecureStore.store(prod, at: keysStage.appendingPathComponent("prod.keys.enc"))
        if !title.isEmpty {
            try SecureStore.store(title, at: keysStage.appendingPathComponent("title.keys.enc"))
        }
        var files: [String: Int] = [:]
        for (name, blob) in fw {
            try SecureStore.store(blob, at: fwStage.appendingPathComponent(name + ".enc"))
            files[name] = blob.count
        }

        var s = Setup.load()
        s.keysFingerprint = String(fpFull.prefix(16))
        guard let prodText = String(data: prod, encoding: .utf8) else { throw VaultError.invalidPayload }
        let parsed = Keys.parseText(prodText, path: "(vault-memory)")
        guard parsed.ok else { throw VaultError.invalidPayload }
        s.keysCount = parsed.count
        s.masterKeyMax = parsed.masterKeys.max().map { String(format: "%02x", $0) }
        s.titleKeys = !title.isEmpty
        s.keysSource = "cloud-vault"
        s.firmwareVersion = manifest.firmwareVersion
        s.firmwareFiles = files
        s.firmwareSource = "cloud-vault"
        s.switch2KeysSkipped = false
        s.updated = ISO8601DateFormatter().string(from: Date())
        let settingsEncoder = JSONEncoder(); settingsEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let settingsData = try? settingsEncoder.encode(s) else { throw VaultError.io }
        let settingsStage = stage.appendingPathComponent("settings.json")
        try SecureStore.atomic(settingsData, to: settingsStage, mode: 0o600)
        guard (try? Data(contentsOf: settingsStage)) == settingsData else { throw VaultError.io }

        testing_beforePublish?()

        let keysDest = Paths.localSubURL("keys")
        let fwDest = Paths.localSubURL("firmware")
        let settingsDest = Setup.settingsURL
        let oldKeys = Paths.localSupport.appendingPathComponent("keys.old-\(UUID().uuidString)")
        let oldFw = Paths.localSupport.appendingPathComponent("firmware.old-\(UUID().uuidString)")
        let oldSettings = Paths.localSupport.appendingPathComponent("settings.old-\(UUID().uuidString)")
        var movedKeys = false, movedFw = false, movedSettings = false
        var installedKeys = false, installedFw = false, installedSettings = false
        do {
            if fm.fileExists(atPath: keysDest.path) {
                try fm.moveItem(at: keysDest, to: oldKeys)
                movedKeys = true
            }
            if fm.fileExists(atPath: fwDest.path) {
                try fm.moveItem(at: fwDest, to: oldFw)
                movedFw = true
            }
            if fm.fileExists(atPath: settingsDest.path) {
                try fm.moveItem(at: settingsDest, to: oldSettings)
                movedSettings = true
            }
            try fm.moveItem(at: keysStage, to: keysDest)
            installedKeys = true
            try fm.moveItem(at: fwStage, to: fwDest)
            installedFw = true
            try fm.copyItem(at: settingsStage, to: settingsDest)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: settingsDest.path)
            installedSettings = true
            // Re-validate settings write via saveStrict path (also honors testing_failNextSaveStrict).
            try Setup.saveStrict(s)
            // In-memory verification BEFORE dropping backups (zero plaintext files in /tmp).
            let liveProd = try SecureStore.read(URL(fileURLWithPath: Setup.keysPath))
            guard liveProd == prod else { throw VaultError.invalidPayload }
            if !files.isEmpty {
                let live = Setup.load()
                guard live.firmwareVersion == manifest.firmwareVersion,
                      live.firmwareFiles == files else { throw VaultError.invalidPayload }
                for (name, size) in files {
                    let u = Setup.firmwareDir.appendingPathComponent(name + ".enc")
                    var st = stat()
                    guard lstat(u.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { throw VaultError.invalidPayload }
                    let plain = try SecureStore.read(u)
                    guard plain.count == size else { throw VaultError.invalidPayload }
                }
            }
        } catch {
            // Roll back ONLY what was installed/moved; never delete untouched live files or failed-rollback backups.
            if installedKeys { try? fm.removeItem(at: keysDest) }
            if installedFw { try? fm.removeItem(at: fwDest) }
            if installedSettings { try? fm.removeItem(at: settingsDest) }
            if movedKeys, fm.fileExists(atPath: oldKeys.path), !fm.fileExists(atPath: keysDest.path) {
                _ = try? fm.moveItem(at: oldKeys, to: keysDest)
            }
            if movedFw, fm.fileExists(atPath: oldFw.path), !fm.fileExists(atPath: fwDest.path) {
                _ = try? fm.moveItem(at: oldFw, to: fwDest)
            }
            if movedSettings, fm.fileExists(atPath: oldSettings.path), !fm.fileExists(atPath: settingsDest.path) {
                _ = try? fm.moveItem(at: oldSettings, to: settingsDest)
            }
            if error is VaultError { throw error }
            throw VaultError.io
        }
        // Drop backups only after confirmed publish + in-memory verification.
        try? fm.removeItem(at: oldKeys)
        try? fm.removeItem(at: oldFw)
        try? fm.removeItem(at: oldSettings)
        return WizardModel.computeSetupSnapshot(accepted: true)
    }

    static func delete(in directory: URL? = nil, expectedPath: String? = nil) throws {
        let url: URL
        if let directory {
            url = directory.appendingPathComponent(fileName)
        } else if let expected = expectedPath, let match = resolveVaultURL(expectedPath: expected) {
            url = match.url
        } else {
            guard let u = vaultFileURL() else { throw VaultError.unavailable }
            url = u
        }
        if let expected = expectedPath {
            let want = URL(fileURLWithPath: expected).standardizedFileURL.path
            guard url.standardizedFileURL.path == want else { throw VaultError.pathChanged }
        }
        try unlinkVaultFile(at: url)
    }

    /// Remove `setup-vault-v1.ntvault` from every available vault target where it exists.
    static func deleteAll(expectedPaths: [String]? = nil) throws {
        let targets = allVaultTargets()
        guard !targets.isEmpty else { throw VaultError.unavailable }
        let existing = targets.compactMap { t -> URL? in
            let u = t.dir.appendingPathComponent(fileName)
            return regularVaultExists(at: u) ? u : nil
        }
        if let expected = expectedPaths, !expected.isEmpty {
            let paths = Set(existing.map { $0.standardizedFileURL.path })
            for e in expected {
                let want = URL(fileURLWithPath: e).standardizedFileURL.path
                guard paths.contains(want) else { throw VaultError.pathChanged }
            }
        }
        guard !existing.isEmpty else { return }
        for url in existing {
            try unlinkVaultFile(at: url)
        }
    }

    // MARK: - Helpers

    private struct OpenedVault {
        var dirfd: Int32
        var fd: Int32
        var url: URL
        var size: Int
    }

    private static func regularVaultExists(at url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG
    }

    private static func resolveVaultURL(expectedPath: String) -> (provider: CloudProvider, url: URL)? {
        let want = URL(fileURLWithPath: expectedPath).standardizedFileURL.path
        for (provider, dir) in allVaultTargets() {
            let url = dir.appendingPathComponent(fileName)
            if url.standardizedFileURL.path == want { return (provider, url) }
        }
        if let u = vaultFileURL(), u.standardizedFileURL.path == want {
            return (CloudSync.status().provider, u)
        }
        return nil
    }

    private static func freshestVaultURL() -> (provider: CloudProvider, url: URL)? {
        var best: (provider: CloudProvider, url: URL, created: String)?
        for (provider, dir) in allVaultTargets() {
            let url = dir.appendingPathComponent(fileName)
            guard let meta = infoAt(url, providerName: provider.displayName, expectedPath: nil) else { continue }
            if best == nil || meta.createdAt > best!.created {
                best = (provider, url, meta.createdAt)
            }
        }
        if let best { return (best.provider, best.url) }
        if let u = vaultFileURL(), regularVaultExists(at: u) {
            return (CloudSync.status().provider, u)
        }
        return nil
    }

    private static func infoAt(_ url: URL, providerName: String, expectedPath: String?) -> VaultInfo? {
        if let expected = expectedPath {
            let want = URL(fileURLWithPath: expected).standardizedFileURL.path
            guard url.standardizedFileURL.path == want else { return nil }
        }
        guard let opened = try? openVaultURL(url) else { return nil }
        defer { close(opened.fd); close(opened.dirfd) }
        return parseInfo(opened: opened, providerName: providerName)
    }

    private static func parseInfo(opened: OpenedVault, providerName: String) -> VaultInfo? {
        let size = opened.size
        guard size >= magic.count + 4, size <= maxVaultFileBytes else { return nil }
        var prefix = Data(count: magic.count + 4)
        let got = prefix.withUnsafeMutableBytes { Darwin.read(opened.fd, $0.baseAddress, magic.count + 4) }
        guard got == magic.count + 4, prefix.prefix(magic.count) == magic else { return nil }
        guard let headerLen = readUInt32BE(prefix, at: magic.count).map(Int.init),
              headerLen > 0, headerLen <= maxHeaderLen,
              magic.count + 4 + headerLen <= size else { return nil }
        var headerBytes = Data(count: headerLen)
        let hg = headerBytes.withUnsafeMutableBytes { Darwin.read(opened.fd, $0.baseAddress, headerLen) }
        guard hg == headerLen, let header = try? JSONDecoder().decode(Header.self, from: headerBytes) else { return nil }
        guard validateHeaderFields(header) else { return nil }
        return VaultInfo(path: opened.url.path, sizeBytes: size, createdAt: header.createdAt, providerName: providerName)
    }

    private static func unlinkVaultFile(at url: URL) throws {
        let dir = url.deletingLastPathComponent()
        let dirfd = open(dir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard dirfd >= 0 else { throw VaultError.unavailable }
        defer { close(dirfd) }
        var dst = stat()
        guard fstat(dirfd, &dst) == 0, (dst.st_mode & S_IFMT) == S_IFDIR else { throw VaultError.unavailable }
        var st = stat()
        let rc = fstatat(dirfd, fileName, &st, AT_SYMLINK_NOFOLLOW)
        if rc != 0 {
            if errno == ENOENT { return }
            throw VaultError.io
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else { throw VaultError.io }
        guard unlinkat(dirfd, fileName, 0) == 0 || errno == ENOENT else { throw VaultError.io }
    }

    private static func openVaultRead(in directory: URL? = nil, expectedPath: String? = nil) throws -> OpenedVault {
        let url: URL
        if let directory {
            url = directory.appendingPathComponent(fileName)
            if let expected = expectedPath {
                let want = URL(fileURLWithPath: expected).standardizedFileURL.path
                guard url.standardizedFileURL.path == want else { throw VaultError.pathChanged }
            }
        } else if let expected = expectedPath {
            guard let match = resolveVaultURL(expectedPath: expected) else { throw VaultError.pathChanged }
            url = match.url
        } else if let best = freshestVaultURL() {
            url = best.url
        } else {
            throw VaultError.unavailable
        }
        return try openVaultURL(url)
    }

    private static func openVaultURL(_ url: URL) throws -> OpenedVault {
        let dir = url.deletingLastPathComponent()
        let dirfd = open(dir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard dirfd >= 0 else { throw VaultError.unavailable }
        var dst = stat()
        guard fstat(dirfd, &dst) == 0, (dst.st_mode & S_IFMT) == S_IFDIR else {
            close(dirfd)
            throw VaultError.unavailable
        }
        let fd = openat(dirfd, fileName, O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else {
            close(dirfd)
            throw VaultError.io
        }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            close(fd); close(dirfd)
            throw VaultError.io
        }
        let size = Int(st.st_size)
        guard size >= 0, size <= maxVaultFileBytes else {
            close(fd); close(dirfd)
            throw VaultError.tooLarge
        }
        return OpenedVault(dirfd: dirfd, fd: fd, url: url, size: size)
    }

    /// Build sealed vault file bytes (encrypt once for multi-target write).
    private static func buildSealedVaultFile(passphrase: String) throws -> Data {
        guard passphrase.count >= minNewPassphraseLength else { throw VaultError.passphraseTooShort }
        guard Setup.keysProblem() == nil else { throw VaultError.missingKeys }

        let prod = try readBoundedSecure(URL(fileURLWithPath: Setup.keysPath))
        guard !prod.isEmpty else { throw VaultError.missingKeys }
        var title = Data()
        if FileManager.default.fileExists(atPath: Setup.titleKeysPath) {
            title = try readBoundedSecure(URL(fileURLWithPath: Setup.titleKeysPath))
        }
        let state = Setup.load()
        var fwBlobs: [(String, Data)] = []
        var total = prod.count + title.count
        var seenNames = Set<String>()
        for (name, size) in state.firmwareFiles.sorted(by: { $0.key < $1.key }) {
            try validateFirmwareName(name)
            let key = name.lowercased()
            guard seenNames.insert(key).inserted else { throw VaultError.invalidPayload }
            guard size >= 0, size <= maxFileBytes else { throw VaultError.invalidPayload }
            let encURL = Setup.firmwareDir.appendingPathComponent(name + ".enc")
            try assertRegularFileSize(encURL, maxBytes: maxFileBytes + encOverheadAllowance)
            let blob = try readBoundedSecure(encURL)
            guard blob.count == size else { throw VaultError.invalidPayload }
            total += blob.count
            guard total <= maxVaultFileBytes else { throw VaultError.tooLarge }
            fwBlobs.append((name, blob))
        }

        let fingerprint = sha256Hex(prod)
        let manifest = Manifest(
            keysFingerprint: fingerprint,
            prodKeysLength: prod.count,
            titleKeysLength: title.count,
            firmwareVersion: state.firmwareVersion,
            firmwareFiles: fwBlobs.map { FirmwareEntry(name: $0.0, size: $0.1.count) }
        )
        let manifestJSON = try JSONEncoder().encode(manifest)
        var payload = Data()
        appendUInt32BE(UInt32(manifestJSON.count), to: &payload)
        payload.append(manifestJSON)
        payload.append(prod)
        payload.append(title)
        for (_, blob) in fwBlobs { payload.append(blob) }
        guard payload.count <= maxVaultFileBytes else { throw VaultError.tooLarge }

        let iterations = exportIterations()
        var salt = Data(count: 32)
        try fillRandom(&salt)
        var vaultKeyRaw = Data(count: 32)
        try fillRandom(&vaultKeyRaw)
        let vaultKey = SymmetricKey(data: vaultKeyRaw)
        let kek = try deriveKEK(passphrase: passphrase, salt: salt, iterations: iterations)
        let createdAt = ISO8601DateFormatter().string(from: Date())
        let aad = makeAAD(version: 1, kdf: kdfName, iterations: iterations, salt: salt, createdAt: createdAt)

        let wrapped = try AES.GCM.seal(vaultKeyRaw, using: kek, authenticating: aad)
        guard let wrappedCombined = wrapped.combined else { throw VaultError.io }
        let sealed = try AES.GCM.seal(payload, using: vaultKey, authenticating: aad)
        let nonceData = Data(sealed.nonce)

        let header = Header(
            version: 1,
            kdf: kdfName,
            iterations: iterations,
            salt: salt.base64EncodedString(),
            createdAt: createdAt,
            wrappedKey: wrappedCombined.base64EncodedString(),
            payloadNonce: nonceData.base64EncodedString()
        )
        let headerJSON = try JSONEncoder().encode(header)
        guard headerJSON.count <= maxHeaderLen else { throw VaultError.io }

        var file = Data()
        file.append(magic)
        appendUInt32BE(UInt32(headerJSON.count), to: &file)
        file.append(headerJSON)
        file.append(sealed.ciphertext)
        file.append(sealed.tag)
        guard file.count <= maxVaultFileBytes else { throw VaultError.tooLarge }
        return file
    }

    private static func validateHeaderFields(_ header: Header) -> Bool {
        guard header.version == 1 else { return false }
        guard header.kdf == kdfName else { return false }
        guard header.iterations >= minIterations, header.iterations <= maxIterations else { return false }
        guard Data(base64Encoded: header.salt) != nil else { return false }
        guard Data(base64Encoded: header.wrappedKey) != nil else { return false }
        guard Data(base64Encoded: header.payloadNonce) != nil else { return false }
        return true
    }

    private static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        let b0 = UInt32(data[offset])
        let b1 = UInt32(data[offset + 1])
        let b2 = UInt32(data[offset + 2])
        let b3 = UInt32(data[offset + 3])
        return (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
    }

    private static func appendUInt32BE(_ value: UInt32, to data: inout Data) {
        data.append(UInt8((value >> 24) & 0xff))
        data.append(UInt8((value >> 16) & 0xff))
        data.append(UInt8((value >> 8) & 0xff))
        data.append(UInt8(value & 0xff))
    }

    private static func assertRegularFileSize(_ url: URL, maxBytes: Int) throws {
        var st = stat()
        guard lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { throw VaultError.io }
        guard st.st_size >= 0, Int(st.st_size) <= maxBytes else { throw VaultError.tooLarge }
    }

    private static func readBoundedSecure(_ url: URL) throws -> Data {
        try assertRegularFileSize(url, maxBytes: maxFileBytes + encOverheadAllowance)
        let data = try SecureStore.read(url)
        guard data.count <= maxFileBytes else { throw VaultError.tooLarge }
        return data
    }

    private static func fillRandom(_ data: inout Data) throws {
        let rc = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!) }
        guard rc == errSecSuccess else { throw VaultError.io }
    }

    private static func deriveKEK(passphrase: String, salt: Data, iterations: Int) throws -> SymmetricKey {
        var out = Data(count: 32)
        let status = out.withUnsafeMutableBytes { outBytes -> Int32 in
            passphrase.withCString { passPtr in
                salt.withUnsafeBytes { saltBytes in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passPtr,
                        passphrase.utf8.count,
                        saltBytes.bindMemory(to: UInt8.self).baseAddress,
                        salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        UInt32(iterations),
                        outBytes.bindMemory(to: UInt8.self).baseAddress,
                        32
                    )
                }
            }
        }
        guard status == kCCSuccess else { throw VaultError.io }
        return SymmetricKey(data: out)
    }

    private static func makeAAD(version: Int, kdf: String, iterations: Int, salt: Data, createdAt: String) -> Data {
        var aad = Data()
        aad.append(magic)
        aad.append(UInt8((UInt32(version) >> 24) & 0xff))
        aad.append(UInt8((UInt32(version) >> 16) & 0xff))
        aad.append(UInt8((UInt32(version) >> 8) & 0xff))
        aad.append(UInt8(UInt32(version) & 0xff))
        aad.append(Data(kdf.utf8))
        aad.append(0)
        aad.append(UInt8((UInt32(iterations) >> 24) & 0xff))
        aad.append(UInt8((UInt32(iterations) >> 16) & 0xff))
        aad.append(UInt8((UInt32(iterations) >> 8) & 0xff))
        aad.append(UInt8(UInt32(iterations) & 0xff))
        aad.append(salt)
        aad.append(Data(createdAt.utf8))
        return aad
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func validateFirmwareName(_ name: String) throws {
        guard !name.isEmpty,
              name == (name as NSString).lastPathComponent,
              !name.contains("/"),
              !name.contains("\\"),
              !name.contains("\0"),
              !name.contains(".."),
              name != "." && name != ".." else { throw VaultError.invalidPayload }
    }

    private static func validateFirmwareList(_ list: [FirmwareEntry]) throws {
        var seen = Set<String>()
        var total = 0
        for e in list {
            try validateFirmwareName(e.name)
            let key = e.name.lowercased()
            guard seen.insert(key).inserted else { throw VaultError.invalidPayload }
            guard e.size >= 0, e.size <= maxFileBytes else { throw VaultError.invalidPayload }
            total += e.size
            guard total <= maxVaultFileBytes else { throw VaultError.tooLarge }
        }
    }

    private static func validateProdKeysInMemory(_ prod: Data) throws {
        guard let text = String(data: prod, encoding: .utf8) else { throw VaultError.invalidPayload }
        let r = Keys.parseText(text, path: "(vault-memory)")
        guard r.ok else { throw VaultError.invalidPayload }
    }

    private static func writeAtomic0600(_ data: Data, to dest: URL) throws {
        try SecureStore.privateDir(dest.deletingLastPathComponent())
        let tmp = dest.deletingLastPathComponent().appendingPathComponent(".ntvault-\(UUID().uuidString).tmp")
        let fd = open(tmp.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw VaultError.io }
        defer { close(fd); try? FileManager.default.removeItem(at: tmp) }
        try data.withUnsafeBytes { ptr in
            var n = 0
            while n < ptr.count {
                let k = Darwin.write(fd, ptr.baseAddress!.advanced(by: n), ptr.count - n)
                guard k > 0 else { throw VaultError.io }
                n += k
            }
        }
        guard fchmod(fd, 0o600) == 0, fsync(fd) == 0 else { throw VaultError.io }
        guard data.count <= maxVaultFileBytes else { throw VaultError.tooLarge }
        guard rename(tmp.path, dest.path) == 0 else { throw VaultError.io }
        let parent = open(dest.deletingLastPathComponent().path, O_RDONLY)
        if parent >= 0 { fsync(parent); close(parent) }
    }

    /// Self-test helper: write a sealed vault from an arbitrary inner payload (for negative cases).
    /// Only active when `Paths.envSupport` is set (self-test sandbox).
    static func testing_writeSealedPayload(passphrase: String, payload: Data, iterations: Int? = nil) throws {
        guard Paths.envSupport != nil else { throw VaultError.io }
        guard passphrase.count >= minLegacyPassphraseLength else { throw VaultError.passphraseTooShort }
        guard let dir = CloudSync.vaultDirectory() else { throw VaultError.unavailable }
        try SecureStore.privateDir(dir)
        let dest = dir.appendingPathComponent(fileName)
        let iters = iterations ?? exportIterations()
        var salt = Data(count: 32); try fillRandom(&salt)
        var vaultKeyRaw = Data(count: 32); try fillRandom(&vaultKeyRaw)
        let vaultKey = SymmetricKey(data: vaultKeyRaw)
        let kek = try deriveKEK(passphrase: passphrase, salt: salt, iterations: iters)
        let createdAt = ISO8601DateFormatter().string(from: Date())
        let aad = makeAAD(version: 1, kdf: kdfName, iterations: iters, salt: salt, createdAt: createdAt)
        let wrapped = try AES.GCM.seal(vaultKeyRaw, using: kek, authenticating: aad)
        guard let wrappedCombined = wrapped.combined else { throw VaultError.io }
        let sealed = try AES.GCM.seal(payload, using: vaultKey, authenticating: aad)
        let header = Header(
            version: 1, kdf: kdfName, iterations: iters,
            salt: salt.base64EncodedString(), createdAt: createdAt,
            wrappedKey: wrappedCombined.base64EncodedString(),
            payloadNonce: Data(sealed.nonce).base64EncodedString()
        )
        let headerJSON = try JSONEncoder().encode(header)
        var file = Data(); file.append(magic)
        appendUInt32BE(UInt32(headerJSON.count), to: &file)
        file.append(headerJSON)
        file.append(sealed.ciphertext)
        file.append(sealed.tag)
        guard file.count <= maxVaultFileBytes else { throw VaultError.tooLarge }
        try writeAtomic0600(file, to: dest)
    }

    /// Self-test helper: build length-prefixed manifest + concatenated blobs.
    static func testing_buildPayload(manifestJSON: Data, blobs: [Data]) -> Data {
        var payload = Data()
        appendUInt32BE(UInt32(manifestJSON.count), to: &payload)
        payload.append(manifestJSON)
        for b in blobs { payload.append(b) }
        return payload
    }

    /// Self-test: rewrite vault header JSON field while keeping ciphertext (AAD must fail).
    static func testing_rewriteHeaderField(at path: String, mutate: (inout [String: Any]) -> Void) throws {
        guard Paths.envSupport != nil else { throw VaultError.io }
        let raw = try Data(contentsOf: URL(fileURLWithPath: path))
        guard raw.count >= magic.count + 4, raw.prefix(magic.count) == magic,
              let headerLen = readUInt32BE(raw, at: magic.count).map(Int.init),
              headerLen > 0, magic.count + 4 + headerLen <= raw.count else { throw VaultError.io }
        let headerStart = magic.count + 4
        let headerEnd = headerStart + headerLen
        let headerJSON = raw.subdata(in: headerStart..<headerEnd)
        guard var obj = try JSONSerialization.jsonObject(with: headerJSON) as? [String: Any] else { throw VaultError.io }
        mutate(&obj)
        let newHeader = try JSONSerialization.data(withJSONObject: obj)
        guard newHeader.count <= maxHeaderLen else { throw VaultError.io }
        let rest = raw.subdata(in: headerEnd..<raw.count)
        var out = Data()
        out.append(magic)
        appendUInt32BE(UInt32(newHeader.count), to: &out)
        out.append(newHeader)
        out.append(rest)
        try out.write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}
