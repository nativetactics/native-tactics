import Foundation
import CryptoKit
import Darwin

/// Only called on disposable staging, before signing. Failure cancels publication.
enum MarioOverlay {
    private static let game = "010067300059A000"
    static func matches(_ titleID: String) -> Bool { titleID.uppercased() == game }
    private static let active = "romfs-overlay", disabled = "romfs-overlay.disabled"
    private static let pins = [
        "manifest.tsv": "4ff9a00b841e0a6c3ee46d72f2daae13c611ad385368be700f2854f36bd28708",
        "combined-overlays.json": "4dbef6122782e34a8553e90fc910089d660c4e6ec9090dc3a59cc8e6296db5b3",
        "diff-source.json": "46bfcbddbf73a21572dea294d6a2c1ca19f2629b36323318aafadd4ecb4a0280"
    ]
    private enum Problem: LocalizedError {
        case path, game, data, overlay, flags, changed
        var errorDescription: String? {
            switch self {
            case .path: return L.t("Cannot safely access the local mod. Build to a new app.", "Небезопасный путь к локальному моду. Соберите в новое приложение.")
            case .game: return L.t("The game version or profile differs. Keep the existing app.", "Версия игры или профиль отличаются. Сохраните прежнее приложение.")
            case .data: return L.t("Game data or DLC differ. Build to a new app.", "Данные игры или дополнения отличаются. Соберите в новое приложение.")
            case .overlay: return L.t("Unknown, incomplete or conflicting local mod. Build to a new app.", "Неизвестный, неполный или конфликтующий мод. Соберите в новое приложение.")
            case .flags: return L.t("Conflicting input settings. Replacement stopped.", "Настройки управления конфликтуют. Замена остановлена.")
            case .changed: return L.t("Files changed during the build. Replacement stopped.", "Во время сборки изменились файлы. Замена остановлена.")
            }
        }
    }

    private static func stamp(_ u: URL) throws -> [Int64]? {
        var s = stat()
        if lstat(u.path, &s) != 0 {
            if errno == ENOENT { return nil }
            throw Problem.path
        }
        return [Int64(s.st_dev), Int64(bitPattern: s.st_ino), s.st_size, Int64(s.st_mode),
                Int64(s.st_ctimespec.tv_sec), Int64(s.st_ctimespec.tv_nsec)]
    }
    private static func directory(_ u: URL) throws -> [String] {
        let fd = open(u.path, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW_ANY)
        guard fd >= 0 else { throw Problem.path }
        defer { close(fd) }
        return try FileManager.default.contentsOfDirectory(atPath: u.path).sorted()
    }
    private static func input(_ u: URL, max: Int64 = .max, allowEmpty: Bool = false) throws -> FileHandle {
        let fd = open(u.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
        var s = stat()
        guard fd >= 0, fstat(fd, &s) == 0, (s.st_mode & S_IFMT) == S_IFREG,
              s.st_nlink == 1, (allowEmpty || s.st_size > 0), s.st_size <= max else {
            if fd >= 0 { close(fd) }
            throw Problem.path
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
    private static func small(_ u: URL, allowEmpty: Bool = false) throws -> Data {
        let file = try input(u, max: 1 << 20, allowEmpty: allowEmpty)
        defer { try? file.close() }
        return try file.read(upToCount: 1 << 20) ?? Data()
    }
    private static func digest(_ u: URL, copyingTo dest: URL? = nil, shouldStop: () -> Bool = { false }) throws -> String {
        let src = try input(u)
        defer { try? src.close() }
        var target: FileHandle?
        if let dest {
            let fd = open(dest.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW_ANY, 0o644)
            guard fd >= 0 else { throw Problem.path }
            target = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        }
        var h = SHA256()
        // Never keep Foundation's temporary data alive across a whole game image.
        while true {
            let more = try autoreleasepool { () throws -> Bool in
                guard let block = try src.read(upToCount: 1 << 20), !block.isEmpty else { return false }
                if shouldStop() { throw CancellationError() }
                h.update(data: block)
                try target?.write(contentsOf: block)
                return true
            }
            if !more { break }
        }
        try target?.close()
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func profile(_ c: URL) throws -> (modules: [String], hash: String?) {
        let p = try PropertyListSerialization.propertyList(from: small(c.appendingPathComponent("Info.plist")), format: nil)
        let main = c.appendingPathComponent("Resources/dm/main.fixups.tsv")
        let lines = String(decoding: try small(main), as: UTF8.self).split(whereSeparator: \.isNewline)
        let ids = lines.filter { $0.hasPrefix("# BUILD_ID") }.map { $0.split(whereSeparator: \.isWhitespace) }
        guard let info = p as? [String:Any], info["DMTitleID"] as? String == game,
              info["CFBundleExecutable"] as? String == "nxnative",
              info["CFBundleShortVersionString"] as? String == "1.9.589692",
              ids == [["#", "BUILD_ID", "3b39e0c06b8841f1baf0ea4d54286bfe"]],
              let modules = info["DMModuleFiles"] as? [String], modules.contains("main.fixups.tsv"),
              let required = info["DMRequiredModules"] as? [String], Set(required) == ["main", "sdk", "subsdk0"]
              else { throw Problem.game }
        let hash = info["DMHostProfileSHA256"] as? String
        if info["DMHostProfileSHA256"] != nil, hash?.range(of: #"^[a-f0-9]{64}$"#, options: .regularExpression) == nil {
            throw Problem.game
        }
        return (modules.sorted(), hash)
    }
    private static func gameData(_ c: URL, _ name: String, _ bundle: String, watching watch: inout [URL]) throws -> URL {
        let legacy = c.appendingPathComponent("Resources/" + name)
        let relative = "PlugIns/\(bundle).bundle/Contents/Resources/\(name)"
        let nested = c.appendingPathComponent(relative)
        // Watch both locations, including a currently absent one, until publication.
        watch += [legacy, nested]
        let fd = open(nested.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
        if fd < 0 {
            guard errno == ENOENT else { throw Problem.path }
            // directory() and input() also reject links on the legacy path.
            return legacy
        }
        close(fd)
        // Earlier packs included this exact alias. Never accept two independent copies.
        if try stamp(legacy) != nil {
            guard (try? FileManager.default.destinationOfSymbolicLink(atPath: legacy.path)) == "../" + relative
            else { throw Problem.path }
        }
        return nested
    }
    private static func settings(_ u: URL) throws -> (Data, [String:String]) {
        guard try stamp(u) != nil else { return (Data(), [:]) }
        let bytes = try small(u, allowEmpty: true)
        guard let text = String(data: bytes, encoding: .utf8), !bytes.contains(0) else { throw Problem.flags }
        let keys = ["DM_MARIO_MOUSE", "DM_MARIO_M5C", "DM_MARIO_EXPLORE", "DM_MARIO_COMBAT",
                    "DM_MARIO_CAMERA", "DM_MARIO_P2_GATE", "DM_UI_NATIVE_REQUEST", "STM_UI_NATIVE_REQUEST"]
        var result = [String:String]()
        let padding = CharacterSet(charactersIn: " \t")
        for line in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            guard line.utf8.count < 4095, !line.contains("\r") else { throw Problem.flags }
            let pair = line.trimmingCharacters(in: padding).split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2 else { continue }
            let k = String(pair[0]).trimmingCharacters(in: padding)
            guard k != "DM_ROMFS_OVERLAY" else { throw Problem.flags }
            guard keys.contains(k) else { continue }
            let v = String(pair[1])
            guard (v == "0" || v == "1"), result[k] == nil || result[k] == v else { throw Problem.flags }
            result[k] = v
        }
        return (bytes, result)
    }

    private static func writeSettings(_ data: Data, to out: URL, original: [Int64]?) throws {
        let parent = open(out.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard parent >= 0 else { throw Problem.path }
        defer { close(parent) }
        let tmp = ".controls-" + UUID().uuidString
        let fd = openat(parent, tmp, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o644)
        guard fd >= 0 else { throw Problem.path }
        defer { unlinkat(parent, tmp, 0) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try file.write(contentsOf: data)
        try file.close()
        guard try stamp(out) == original,
              renameat(parent, tmp, parent, out.lastPathComponent) == 0 else { throw Problem.changed }
    }

    typealias Recheck = () throws -> Void
    static func preserve(installed: URL, staging: URL, titleID: String,
                         shouldStop: () -> Bool = { false }) throws -> Recheck? {
        guard matches(titleID) else { return nil }
        do { return try transfer(installed, staging, pins, 241_552_347, shouldStop: shouldStop) }
        catch is CancellationError { throw CancellationError() }
        catch let reason as Problem { throw reason }
        catch { throw Problem.path }
    }
    private static func transfer(_ installed: URL, _ staging: URL, _ anchors: [String:String], _ total: Int64,
                                 shouldStop: () -> Bool = { false }) throws -> Recheck? {
        let old = installed.standardizedFileURL, new = staging.standardizedFileURL
        guard try stamp(old) != nil else { return nil }
        guard old != new, old.pathExtension == "app", new.pathExtension == "app",
              !old.path.hasPrefix(new.path + "/"), !new.path.hasPrefix(old.path + "/") else { throw Problem.path }
        let c = old.appendingPathComponent("Contents"), d = new.appendingPathComponent("Contents")
        let r = c.appendingPathComponent("Resources"), s = d.appendingPathComponent("Resources")
        let names = try directory(r).filter { $0 == active || $0 == disabled }
        guard let name = names.first else { return nil }
        guard names.count == 1, try !directory(s).contains(where: { $0 == active || $0 == disabled }) else { throw Problem.overlay }
        let src = r.appendingPathComponent(name), dst = s.appendingPathComponent(name)
        let env = r.appendingPathComponent("dm/env.txt"), out = s.appendingPathComponent("dm/env.txt")
        var watch = [old, new, r, src, env, c.appendingPathComponent("Info.plist")]
        let rom = try gameData(c, "romfs.img", "GameData", watching: &watch)
        let image = try gameData(d, "romfs.img", "GameData", watching: &watch)
        let a = try gameData(c, "aoc", "AddOnContent", watching: &watch)
        let b = try gameData(d, "aoc", "AddOnContent", watching: &watch)
        let dlc = ["1.img", "2.img", "3.img", "4.img"]
        guard try directory(a) == dlc, try directory(b) == dlc else { throw Problem.data }
        let pairs = [(rom, image)] + dlc.map { (a.appendingPathComponent($0), b.appendingPathComponent($0)) }
        let dirs = ["moria", "moria/sdf", "moria/sdf/nx", "moria/sdf/nx/data"]
        let manifest = src.appendingPathComponent("manifest.tsv")
        guard (try stamp(manifest)?[2] ?? .max) <= (1 << 20),
              try digest(manifest, shouldStop: shouldStop) == anchors["manifest.tsv"] else { throw Problem.overlay }
        var hashes = anchors, bytes: Int64 = 0
        for line in String(decoding: try small(manifest), as: UTF8.self).split(separator: "\n") where !line.hasPrefix("#") {
            let row = line.split(separator: "\t")
            guard row.count == 4, let size = Int64(row[1]), size > 0, size <= total - bytes,
                  row[0].hasPrefix("moria/sdf/nx/data/"), !row[0].contains(".."), hashes[String(row[0])] == nil,
                  try stamp(src.appendingPathComponent(String(row[0])))?[2] == size else { throw Problem.overlay }
            hashes[String(row[0])] = String(row[2])
            bytes += size
        }
        guard hashes.count == 13, bytes == total else { throw Problem.overlay }
        let paths = dirs + Array(hashes.keys)
        for folder in [""] + dirs {
            let expected = paths.filter { ($0 as NSString).deletingLastPathComponent == folder }.map { ($0 as NSString).lastPathComponent }
            guard try directory(src.appendingPathComponent(folder)) == expected.sorted() else { throw Problem.overlay }
        }
        for root in [r, s] { watch.append(root.appendingPathComponent("dm/main.fixups.tsv")) }
        for pair in pairs.dropFirst() { watch += [pair.0, pair.1] } // DLC image files
        watch += paths.map { src.appendingPathComponent($0) }
        let before = try watch.map(stamp)
        let first = try profile(c), second = try profile(d)
        guard first.modules == second.modules, first.hash == nil || first.hash == second.hash else { throw Problem.game }
        let initialSettings = try stamp(out)
        let (_, prior) = try settings(env), (current, chosen) = try settings(out)
        guard chosen.allSatisfy({ prior[$0.key] == $0.value || (prior[$0.key] == nil && $0.value == "0") }) else { throw Problem.flags }
        let additions = prior.keys.sorted().filter { chosen[$0] == nil }.map { "\($0)=\(prior[$0]!)\n" }.joined()
        for (u,v) in pairs {
            guard try stamp(u)?[2] == stamp(v)?[2],
                  try digest(u, shouldStop: shouldStop) == digest(v, shouldStop: shouldStop) else { throw Problem.data }
        }
        for folder in [""] + dirs {
            let path = dst.appendingPathComponent(folder)
            let fd = open(path.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
            guard fd >= 0 else { throw Problem.path }
            defer { close(fd) }
            guard mkdirat(fd, path.lastPathComponent, 0o755) == 0 else { throw Problem.path }
        }
        for (file, hash) in hashes {
            let target = dst.appendingPathComponent(file)
            guard try digest(src.appendingPathComponent(file), copyingTo: target, shouldStop: shouldStop) == hash,
                  try digest(target, shouldStop: shouldStop) == hash else { throw Problem.overlay }
        }
        guard try stamp(out) == initialSettings, try watch.map(stamp) == before else { throw Problem.changed }
        if !additions.isEmpty {
            let separator = current.isEmpty || current.last == 10 ? "" : "\n"
            let data = current + Data((separator + additions).utf8)
            try writeSettings(data, to: out, original: initialSettings)
            guard try small(out) == data else { throw Problem.flags }
        }
        let outputs = ([dst, out, s] + paths.map { dst.appendingPathComponent($0) })
        let after = try outputs.map(stamp)
        let check: Recheck = {
            guard try watch.map(stamp) == before, try outputs.map(stamp) == after else { throw Problem.changed }
        }
        try check()
        return check
    }
}
