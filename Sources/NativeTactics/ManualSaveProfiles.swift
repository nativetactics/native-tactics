import Foundation
import Darwin

/// A snapshot for a manual operation, never an editor for the game's account registry.
struct ManualSaveProfiles: Equatable {
    struct Slot: Equatable {
        let number: Int
        let nickname: String?
        let directory: URL

        var label: String {
            if number == 0 { return L.t("Game save", "Сохранение игры") }
            let title = L.t("Player \(number)", "Игрок \(number)")
            return nickname.map { "\(title) — \($0)" } ?? title
        }
    }

    enum Problem: LocalizedError {
        case registry, path, changed, mixed, destination

        var errorDescription: String? {
            switch self {
            case .registry:
                return L.t("The game’s player registry could not be read. Check the profiles in the game launcher.",
                           "Не удалось прочитать реестр игроков. Проверьте профили в окне запуска игры.")
            case .path:
                return L.t("Could not confirm the save folder. Check the game’s save settings.",
                           "Не удалось определить папку сохранений. Проверьте настройки игры.")
            case .changed:
                return L.t("The save folder or profiles changed. Select the player again.",
                           "Папка сохранений или профили изменились. Выберите игрока заново.")
            case .mixed:
                return L.t("Choose a folder or archive containing one player’s save. A player registry or multiple profiles cannot be imported together.",
                           "Выберите папку или архив с сохранением одного игрока. Реестр и несколько профилей вместе импортировать нельзя.")
            case .destination:
                return L.t("Save the ZIP outside the game's save folders.", "Сохраните ZIP вне папок с сохранениями игры.")
            }
        }
    }

    let slots: [Slot]
    /// Nil means the launcher choice is ambiguous. Never substitute slot 1 in the UI.
    let preferred: Int?
    private let registry: Data?

    static func load(for entry: LibraryEntry) throws -> Self {
        guard GameDataPaths.engine(of: entry) == .nxnative else {
            guard let save = GameDataPaths.saveDirectory(for: entry) else { throw Problem.path }
            return Self(slots: [Slot(number: 0, nickname: nil, directory: save)], preferred: 0, registry: nil)
        }
        guard let id = entry.titleID, CloudGate.title(id) else { throw Problem.path }
        let root = Paths.nxNativeDataRoot.appendingPathComponent(id, isDirectory: true)
        let saved: String?
        if Paths.mode.isPortableOrCustom {
            saved = readPortableAccountUser(in: root)
        } else {
            saved = entry.bundleID.isEmpty ? nil :
                CFPreferencesCopyAppValue("account.user" as CFString, entry.bundleID as CFString) as? String
        }
        return try read(app: URL(fileURLWithPath: entry.path), titleRoot: root, savedUser: saved)
    }

    static func readPortableAccountUser(in titleRoot: URL) -> String? {
        let plist = titleRoot.appendingPathComponent("launcher-prefs.plist")
        guard let data = try? Data(contentsOf: plist), data.count <= (1 << 20),
              let dict = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            return nil
        }
        return dict["account.user"] as? String
    }

    /// The macOS launcher reads the local env before the bundled one. Its relative
    /// paths are relative to the title's support folder, never the wizard's cwd.
    static func read(app: URL, titleRoot: URL, savedUser: String?) throws -> Self {
        var env: [String: String] = [:]
        let resources = app.appendingPathComponent("Contents/Resources")
        let bundled = resources.appendingPathComponent("dm/env.txt")
        var files = [titleRoot.appendingPathComponent("env.txt"), bundled]
        // Older packs stored their env at the resource root.
        let legacy = !FileManager.default.fileExists(atPath: bundled.path)
        if legacy {
            files += ["env.txt", "nativetactics-env.txt"].map { resources.appendingPathComponent($0) }
        }
        for file in files {
            guard let data = try smallFile(file, limit: 1 << 20) else { continue }
            guard let text = String(data: data, encoding: .utf8), !text.contains("\0") else { throw Problem.path }
            for raw in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
                guard raw.utf8.count < 4096 else { throw Problem.path }
                let line = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \t\r"))
                guard let eq = line.firstIndex(of: "=") else { continue }
                let key = line[..<eq].trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
                if (key == "DM_SAVE" || key == "DM_USER"), env[key] == nil {
                    env[key] = String(line[line.index(after: eq)...])
                }
            }
        }
        if legacy, env["DM_SAVE"] == nil, let data = try smallFile(resources.appendingPathComponent("launcher.json"), limit: 1 << 20),
           let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any], let fallback = obj["env"] as? [String: String] {
            env["DM_SAVE"] = fallback["DM_SAVE"]
            if env["DM_USER"] == nil { env["DM_USER"] = fallback["DM_USER"] }
        }
        let raw = env["DM_SAVE"].flatMap { $0.isEmpty ? nil : $0 } ?? "save"
        guard !raw.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
              !raw.trimmingCharacters(in: CharacterSet(charactersIn: "/")).isEmpty,
              !raw.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { throw Problem.path }
        let base = (raw.hasPrefix("/") ? URL(fileURLWithPath: raw, isDirectory: true)
                    : titleRoot.appendingPathComponent(raw, isDirectory: true)).standardizedFileURL
        guard base.path != "/", base.path != titleRoot.standardizedFileURL.path,
              !titleRoot.standardizedFileURL.path.hasPrefix(base.path + "/") else { throw Problem.path }
        try CloudGate.noLinks(base)
        let registryURL = URL(fileURLWithPath: base.path + ".users")
        let data: Data?
        do { data = try smallFile(registryURL, limit: 2047) } catch { throw Problem.registry }
        let (mask, names) = try parse(data)
        let slots = (1...8).compactMap { number -> Slot? in
            guard mask & (1 << (number - 1)) != 0 else { return nil }
            let path = number == 1 ? base : URL(fileURLWithPath: base.path + "_user\(number)", isDirectory: true)
            return Slot(number: number, nickname: names[number], directory: path)
        }
        let choice = env["DM_USER"].flatMap { $0.isEmpty ? nil : $0 } ?? savedUser
        let preferred: Int?
        if let choice { preferred = slots.first(where: { String($0.number) == choice })?.number }
        else { preferred = slots.count == 1 ? 1 : nil }
        return Self(slots: slots, preferred: preferred, registry: data)
    }

    private static func smallFile(_ url: URL, limit: Int) throws -> Data? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw Problem.path
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG,
              st.st_size >= 0, st.st_size <= limit else { throw Problem.path }
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count == st.st_size else { throw Problem.path }
        return data
    }

    // hle_account_users.c: bit 0 is mandatory. v2 can carry a UTF-8 nickname
    // for a registered player. A broken registry is different from a missing one.
    private static func parse(_ data: Data?) throws -> (Int, [Int: String]) {
        guard let data else { return (1, [:]) }
        guard let text = String(data: data, encoding: .utf8), !text.contains("\0") else { throw Problem.registry }
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        guard let header = lines.first else { throw Problem.registry }
        let fields = header.split(whereSeparator: { $0 == " " || $0 == "\t" })
        guard fields.count == 2, ["nxnative-users-1", "nxnative-users-2"].contains(String(fields[0])),
              let mask = Int(fields[1], radix: 16), (1...255).contains(mask), mask & 1 == 1 else { throw Problem.registry }
        var names: [Int: String] = [:]
        for line in lines.dropFirst() {
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
            guard fields[0] == "nxnative-users-2", parts.count == 3, parts[0] == "name",
                  parts[1].utf8.count == 1, let n = Int(parts[1]), (1...8).contains(n),
                  mask & (1 << (n - 1)) != 0, names[n] == nil,
                  (1...32).contains(parts[2].utf8.count), parts[2].first != " ", parts[2].last != " ",
                  !parts[2].unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else { throw Problem.registry }
            names[n] = String(parts[2])
        }
        return (mask, names)
    }

    func checked(_ slot: Slot, current: Self) throws -> URL {
        guard self == current, slots.contains(slot) else { throw Problem.changed }
        try CloudGate.noLinks(slot.directory)
        return slot.directory
    }

    func validateExport(to destination: URL) throws {
        let path = destination.standardizedFileURL.path
        try CloudGate.noLinks(destination)
        for slot in slots {
            let root = slot.directory.standardizedFileURL.path
            if path.caseInsensitiveCompare(root) == .orderedSame ||
                path.range(of: root + "/", options: [.caseInsensitive, .anchored]) != nil {
                throw Problem.destination
            }
        }
    }

    /// Matches the adjacent nxnative slots and the nested UID/user layouts
    /// supported by the importer. Never infer a player from a display name.
    static func singleProfile(_ paths: [String]) throws {
        var directories = Set<String>(), owners = [String: String](), ids = Set<String>()
        for path in paths {
            let parts = path.lowercased().split(separator: "/")
            guard parts.count < 8 else { throw SaveTransfer.TransferError.unsafeFile(path) }
            guard let last = parts.last, !last.hasSuffix(".users") else { throw Problem.mixed }
            var prefix = ""
            for i in parts.indices.dropLast() {
                let part = parts[i]
                prefix += "/" + part
                directories.insert(prefix)
                if part.count > 6, let digit = part.last, ("2"..."8").contains(digit), part.dropLast().hasSuffix("_user") {
                    let base = String(prefix.dropLast(6))
                    if let seen = owners[base], seen != prefix { throw Problem.mixed }
                    owners[base] = prefix
                }
                if part.utf8.count == 32, part.allSatisfy(\.isHexDigit), parts[i + 1] == "user" {
                    ids.insert(String(parts[i]))
                }
            }
            if ids.count > 1 { throw Problem.mixed }
        }
        guard directories.isDisjoint(with: owners.keys) else { throw Problem.mixed }
    }
}
