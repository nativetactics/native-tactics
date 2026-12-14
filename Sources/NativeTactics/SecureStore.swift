import Foundation
import CryptoKit
import Security
import Darwin

enum SecureError: LocalizedError {
    case unavailable, invalid, io
    var errorDescription: String? {
        switch self {
        case .unavailable: return L.t("Storage key unavailable; keys need to be chosen again. Unlock the login keychain and retry, or reset setup.", "Ключ хранилища недоступен; укажите ключи заново. Разблокируйте связку входа и повторите либо сбросьте настройку.")
        case .invalid: return L.t("Encrypted storage failed authentication; choose the files again.", "Проверка зашифрованного хранилища не пройдена; выберите файлы заново.")
        case .io: return L.t("Private storage operation failed.", "Ошибка частного хранилища.")
        }
    }
}

/// Legacy login-keychain ACL deliberately permits all apps to decrypt: ad-hoc updates change cdhash.
/// This protects copied files, not other software running under the same macOS account.
enum SecureStore {
    static let fm = FileManager.default
    static var memoryTestKey: SymmetricKey?
    static var memoryTest: Bool { CommandLine.arguments.contains("--self-test") }

    static let header = Data([0x53,0x54,0x4d,0x53,0x45,0x43,0,1])
    static let mutex = NSRecursiveLock()
    static var service: String {
        let env = ProcessInfo.processInfo.environment
        return env["NATIVETACTICS_KEYCHAIN_SERVICE"] ?? env["SWITCHTOMAC_KEYCHAIN_SERVICE"]
            ?? (Paths.usingLegacySupport ? "local.switchtomac.storage-key" : "local.nativetactics.storage-key")
    }
    static var hasTestKeychainEnv: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["NATIVETACTICS_TEST_KEYCHAIN"] != nil || env["SWITCHTOMAC_TEST_KEYCHAIN"] != nil
    }
    /// Optional passwordless ephemeral keychain for tests when the real login keychain is locked.
    /// Never accepted outside an explicit support sandbox with a test-only service and the OS temp tree.
    static var testKeychainPath: String? {
        let env = ProcessInfo.processInfo.environment
        guard Paths.envSupport != nil,
              (service.hasPrefix("local.nativetactics.test-s4-") || service.hasPrefix("local.switchtomac.test-s4-")),
              let p = env["NATIVETACTICS_TEST_KEYCHAIN"] ?? env["SWITCHTOMAC_TEST_KEYCHAIN"],
              URL(fileURLWithPath: p).standardizedFileURL.path.hasPrefix(fm.temporaryDirectory.standardizedFileURL.path + "/"),
              p.range(of: "^[A-Za-z0-9_./-]+$", options: .regularExpression) != nil else { return nil }
        return p
    }
    private static func openVerifiedTestKeychain() -> SecKeychain? {
        guard let path = testKeychainPath, fm.fileExists(atPath: path) else { return nil }
        var keychain: SecKeychain?
        guard SecKeychainOpen(path, &keychain) == errSecSuccess, let keychain else { return nil }
        return keychain
    }
    /// Build a Keychain query bound to a single opened test keychain whenever a test keychain env is set.
    /// Fails closed (throws) instead of falling back to the default login keychain search list.
    static func makeQuery() throws -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "v1", kSecAttrSynchronizable as String: false]
        if hasTestKeychainEnv {
            guard let keychain = openVerifiedTestKeychain() else { throw SecureError.unavailable }
            q[kSecMatchSearchList as String] = [keychain]
        }
        return q
    }
    /// /usr/bin/security is an Apple-signed, stable keychain client. Modern macOS adds a cdhash
    /// partition even to an any-app ACL created with SecItemAdd; using the stable system client
    /// for both creation and retrieval avoids binding the item to each ad-hoc wizard build.
    /// Secret input/output stays in anonymous pipes and is never placed in argv or logs.
    private static func keychainTool(_ arguments: [String], input: Data? = nil) throws -> Data {
        guard !hasTestKeychainEnv || openVerifiedTestKeychain() != nil else { throw SecureError.unavailable }
        var login: SecKeychain?; var state: SecKeychainStatus = 0
        let openStatus = testKeychainPath.map { SecKeychainOpen($0, &login) } ?? SecKeychainCopyDefault(&login)
        guard openStatus == errSecSuccess, let login,
              SecKeychainGetStatus(login, &state) == errSecSuccess, state & 1 != 0 else { throw SecureError.unavailable }
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/security"); p.arguments = arguments + ((arguments != ["-i"]) ? (testKeychainPath.map { [$0] } ?? []) : [])
        // Treat interactive client output as untrusted: an echoed add command must never be captured.
        let out = Pipe(), pipe = Pipe()
        p.standardOutput = input == nil ? out : FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.standardInput = input == nil ? FileHandle.nullDevice : pipe.fileHandleForReading
        try p.run()
        if let input { try pipe.fileHandleForWriting.write(contentsOf: input); try pipe.fileHandleForWriting.close() }
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async { p.waitUntilExit(); done.signal() }
        guard done.wait(timeout: .now() + 10) == .success else {
            kill(p.processIdentifier, SIGKILL); throw SecureError.unavailable
        }
        let output = input == nil ? out.fileHandleForReading.readDataToEndOfFile() : Data()
        guard p.terminationStatus == 0 else { throw SecureError.unavailable }; return output
    }
    static func key(create: Bool = false) throws -> SymmetricKey {
        mutex.lock(); defer { mutex.unlock() }
        if memoryTest {
            if let memoryTestKey { return memoryTestKey }
            guard create else { throw SecureError.unavailable }
            for folder in ["keys","firmware"] {
                if let e = fm.enumerator(at: Paths.localSupport.appendingPathComponent(folder),includingPropertiesForKeys:nil), e.allObjects.compactMap({ $0 as? URL }).contains(where: { $0.pathExtension.lowercased() == "enc" }) { throw SecureError.unavailable }
            }
            let generated = SymmetricKey(size:.bits256); memoryTestKey = generated; return generated
        }
        guard service.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil else { throw SecureError.unavailable }
        // Attribute lookup does not access secret data or invoke authentication UI.
        var q = try makeQuery(); q[kSecReturnAttributes as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?; let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound && create {
            for folder in ["keys", "firmware"] {
                let u = Paths.localSupport.appendingPathComponent(folder)
                if let e = fm.enumerator(at: u, includingPropertiesForKeys: nil), e.allObjects.compactMap({ $0 as? URL }).contains(where: { $0.pathExtension.lowercased() == "enc" }) { throw SecureError.unavailable }
            }
            let generated = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            let encoded = generated.map { String(format: "%02x", $0) }.joined()
            // security's interactive mode keeps the random value out of the process argument list.
            let destination = testKeychainPath.map { " " + $0 } ?? ""
            let command = "add-generic-password -A -s \(service) -a v1 -w \(encoded)\(destination)\n"
            _ = try keychainTool(["-i"], input: Data(command.utf8))
        } else if status != errSecSuccess { throw SecureError.unavailable }
        let output = try keychainTool(["find-generic-password", "-s", service, "-a", "v1", "-w"])
        let encoded = String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard encoded.count == 64, encoded.allSatisfy(\.isHexDigit) else { throw SecureError.unavailable }
        var data = Data(); var index = encoded.startIndex
        while index < encoded.endIndex {
            let next = encoded.index(index, offsetBy: 2)
            guard let byte = UInt8(encoded[index..<next], radix: 16) else { throw SecureError.unavailable }
            data.append(byte); index = next
        }
        return SymmetricKey(data: data)
    }
    @discardableResult static func deleteKey() -> Bool {
        mutex.lock(); defer { mutex.unlock() }
        if memoryTest {
            if hasTestKeychainEnv && openVerifiedTestKeychain() == nil { return false }
            memoryTestKey = nil; return true
        }
        guard let q = try? makeQuery() else { return false }
        let s = SecItemDelete(q as CFDictionary); return s == errSecSuccess || s == errSecItemNotFound
    }
    static func checkParents(_ u: URL) throws {
        var p = u.standardizedFileURL
        while p.path != "/" {
            var info = stat()
            if lstat(p.path, &info) == 0, info.st_mode & S_IFMT == S_IFLNK {
                let aliases = ["/var": "private/var", "/tmp": "private/tmp", "/etc": "private/etc"]
                let target = try fm.destinationOfSymbolicLink(atPath: p.path)
                guard let expected = aliases[p.path], target == expected || target == "/" + expected else { throw SecureError.io }
            }
            p.deleteLastPathComponent()
        }
    }
    static func privateDir(_ u: URL) throws {
        try checkParents(u)
        try fm.createDirectory(at: u, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try checkParents(u)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: u.path)
    }
    static func atomic(_ data: Data, to u: URL, mode: Int = 0o600) throws {
        try privateDir(u.deletingLastPathComponent())
        let tmp = u.deletingLastPathComponent().appendingPathComponent(".stm-\(UUID().uuidString).tmp")
        let fd = open(tmp.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, mode_t(mode))
        guard fd >= 0 else { throw SecureError.io }
        defer { close(fd); try? fm.removeItem(at: tmp) }
        try data.withUnsafeBytes { ptr in
            var n = 0
            while n < ptr.count { let k = Darwin.write(fd, ptr.baseAddress!.advanced(by: n), ptr.count - n); guard k > 0 else { throw SecureError.io }; n += k }
        }
        guard fsync(fd) == 0, rename(tmp.path, u.path) == 0 else { throw SecureError.io }
        let parent = open(u.deletingLastPathComponent().path, O_RDONLY); if parent >= 0 { fsync(parent); close(parent) }
    }
    static func store(_ data: Data, at u: URL) throws {
        let sealed = try AES.GCM.seal(data, using: key(create: true), authenticating: header)
        guard let combined = sealed.combined else { throw SecureError.invalid }
        try atomic(header + combined, to: u)
    }
    static func encryptedPath(_ u: URL) -> Bool {
        u.pathExtension.lowercased() == "enc" || u.resolvingSymlinksInPath().pathExtension.lowercased() == "enc"
    }
    static func read(_ u: URL) throws -> Data {
        let data = try Data(contentsOf: u)
        if !encryptedPath(u) { return data }
        guard data.starts(with: header) else { throw SecureError.invalid }
        let k = try key()
        do { return try AES.GCM.open(AES.GCM.SealedBox(combined: data.dropFirst(header.count)), using: k, authenticating: header) }
        catch { throw SecureError.invalid }
    }
    static var tempRoot: URL { fm.temporaryDirectory.appendingPathComponent("native-tactics-secure-\(getuid())") }
    static func cleanupStale() {
        try? privateDir(tempRoot)
        for dir in (try? fm.contentsOfDirectory(at: tempRoot, includingPropertiesForKeys: nil)) ?? [] {
            // A live process holds this flock throughout its scope; never remove another wizard's plaintext.
            let fd = open(dir.appendingPathComponent(".lock").path, O_RDWR | O_NOFOLLOW)
            if fd >= 0 { if flock(fd, LOCK_EX | LOCK_NB) == 0 { try? fm.removeItem(at: dir) }; close(fd) }
            else {
                let parts = dir.lastPathComponent.split(separator: "-")
                if parts.count >= 3, let pid = Int32(parts[1]), kill(pid, 0) != 0 && errno == ESRCH { try? fm.removeItem(at: dir) }
            }
        }
    }
    static func withPlaintext<T>(_ paths: [String], _ body: ([String]) throws -> T) throws -> T {
        try privateDir(tempRoot)
        var template = Array(tempRoot.appendingPathComponent("scope-\(getpid())-XXXXXX").path.utf8CString)
        guard let c = mkdtemp(&template) else { throw SecureError.io }
        let dir = URL(fileURLWithPath: String(cString: c)); try privateDir(dir)
        let fd = open(dir.appendingPathComponent(".lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { try? fm.removeItem(at: dir); throw SecureError.io }
        flock(fd, LOCK_EX)
        defer { try? fm.removeItem(at: dir); flock(fd, LOCK_UN); close(fd) }
        var out: [String] = []
        for (i, path) in paths.enumerated() {
            let u = URL(fileURLWithPath: path); var isDir: ObjCBool = false
            if fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue,
               let names = try? fm.contentsOfDirectory(atPath: path), names.contains(where: { $0.lowercased().hasSuffix(".enc") }) {
                try checkParents(u)
                let dst = dir.appendingPathComponent("dir-\(i)"); try privateDir(dst)
                var seen = Set<String>()
                for name in names where !name.hasPrefix(".stm-") {
                    let src = u.appendingPathComponent(name)
                    var info = stat()
                    guard lstat(src.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { throw SecureError.io }
                    let logical = name.lowercased().hasSuffix(".enc") ? String(name.dropLast(4)) : name
                    guard seen.insert(logical.lowercased()).inserted else { throw SecureError.invalid }
                    try atomic(read(src), to: dst.appendingPathComponent(logical))
                }
                out.append(dst.path)
            } else if encryptedPath(u) {
                let dst = dir.appendingPathComponent("\(i)-" + u.deletingPathExtension().lastPathComponent)
                try atomic(read(u), to: dst); out.append(dst.path)
            } else { out.append(path) }
        }
        return try body(out)
    }
    static let launchID = UUID().uuidString
    /// Tests can simulate separate launches explicitly; production always uses one ID per process.
    static func launch(invocation: String = launchID) {
        cleanupStale()
        let support = Paths.localSupport
        let fd = open(support.appendingPathComponent("secure-migration.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return }; defer { flock(fd, LOCK_UN); close(fd) }; guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { return }
        let old = ((try? fm.contentsOfDirectory(at: support, includingPropertiesForKeys: nil)) ?? []).filter { $0.lastPathComponent.hasPrefix("keys.migrating-") }
        for dir in old {
            do {
                try privateDir(dir)
                let marker = dir.appendingPathComponent(".migration-launch")
                guard let prior = try? String(contentsOf: marker), prior != invocation else {
                    if !fm.fileExists(atPath: marker.path) { try atomic(Data(invocation.utf8), to: marker) }
                    continue
                }
                guard Setup.keysProblem() == nil,
                      Setup.load().firmwareFiles.isEmpty || Setup.firmwareProblem() == nil else { continue }
                if fm.fileExists(atPath: Setup.titleKeysPath) { _ = try read(URL(fileURLWithPath: Setup.titleKeysPath)) }
                guard let en = fm.enumerator(at: dir, includingPropertiesForKeys: nil) else { throw SecureError.io }
                var count = 0
                for case let u as URL in en {
                    let rel = String(u.path.dropFirst(dir.path.count + 1))
                    if rel == ".migration-launch" { continue }
                    var info = stat(); guard lstat(u.path, &info) == 0 else { throw SecureError.io }
                    if info.st_mode & S_IFMT == S_IFDIR { guard ["keys", "firmware"].contains(rel) else { throw SecureError.io }; continue }
                    let parts = rel.split(separator: "/")
                    guard parts.count == 2, ["keys", "firmware"].contains(String(parts[0])),
                          info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
                          try read(support.appendingPathComponent(rel + ".enc")) == Data(contentsOf: u) else { throw SecureError.invalid }
                    count += 1
                }
                if count > 0 { try fm.removeItem(at: dir) }
            } catch { print("[stm-secure] rollback retained; validation unavailable") }
        }
        let rollback = support.appendingPathComponent("keys.migrating-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString)")
        for folder in ["keys", "firmware"] {
            let dir = support.appendingPathComponent(folder)
            for u in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
                guard !u.lastPathComponent.lowercased().hasSuffix(".enc"), !u.lastPathComponent.hasPrefix("."),
                      folder == "firmware" || ["prod.keys", "title.keys"].contains(u.lastPathComponent) else { continue }
                do {
                    try checkParents(u)
                    var info = stat(); guard lstat(u.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { throw SecureError.io }
                    let data = try Data(contentsOf: u), encrypted = u.appendingPathExtension("enc")
                    if !fm.fileExists(atPath: encrypted.path) { try store(data, at: encrypted) }
                    guard try read(encrypted) == data else { throw SecureError.invalid }
                    let exitEnv = ProcessInfo.processInfo.environment
                    if testKeychainPath != nil && (exitEnv["NATIVETACTICS_TEST_EXIT_AFTER_ENCRYPTION"] == "1" || exitEnv["SWITCHTOMAC_TEST_EXIT_AFTER_ENCRYPTION"] == "1") { _exit(87) }
                    try privateDir(rollback)
                    try atomic(Data(invocation.utf8), to: rollback.appendingPathComponent(".migration-launch"))
                    let dst = rollback.appendingPathComponent(folder); try privateDir(dst)
                    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: u.path)
                    try fm.moveItem(at: u, to: dst.appendingPathComponent(u.lastPathComponent))
                    print("[stm-secure] migrated one file")
                } catch { print("[stm-secure] migration failed; plaintext retained") }
            }
        }
    }
}
