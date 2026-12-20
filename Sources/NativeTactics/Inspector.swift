import Foundation

/// Game / firmware metadata via Resources/tools/inspect_game.py running on the engine's Python (read-only).
struct GameInfo: Equatable {
    var path: String
    var titleID = "", applicationID = "", role = ""
    var name = "", nameRu = "", publisher = "", displayVersion = ""
    var versionNumber: Int?
    var container = ""
    var icon: String?
    var error: String?
    var inputWarning: String?
    var displayName: String { L.russian && !nameRu.isEmpty ? nameRu : (name.isEmpty ? (path as NSString).lastPathComponent : name) }
    var roleLabel: String {
        switch role {
        case "base": return L.t("base game", "базовая игра")
        case "update": return L.t("update", "обновление")
        case "dlc": return L.t("add-on content (DLC)", "дополнение (DLC)")
        default: return role
        }
    }
}

struct FirmwareInfo { var version: String?; var ncaCount = 0; var fontNCAs = 0; var error: String? }

enum Inspector {
    static func run(_ args: [String], keys: String, iconOut: String? = nil, enginePathOverride: String? = nil) -> [String: Any]? {
        do {
            guard let command = args.first else { return nil }
            return try SecureStore.withPlaintext([keys] + args.dropFirst()) { plain in
                runPlain([command] + plain.dropFirst(), keys: plain[0], iconOut: iconOut, enginePathOverride: enginePathOverride)
            }
        } catch { return ["ok": false, "error": error.localizedDescription] }
    }
    private static func runPlain(_ args: [String], keys: String, iconOut: String?, enginePathOverride: String?) -> [String: Any]? {
        guard let e = EngineRegistry.shared.inspectorEngine(pathOverride: enginePathOverride),
              let py = e.inspectPython(at: enginePathOverride) else { return nil }
        let engineRoot = enginePathOverride ?? e.path
        let tool = Paths.resources.appendingPathComponent("tools/inspect_game.py").path
        var a = [tool, "--engine", engineRoot, "--keys", keys]
        if let iconOut { a += ["--icon-out", iconOut] }
        a += args
        let p = Process(); p.executableURL = URL(fileURLWithPath: py); p.arguments = a
        var env = ProcessInfo.processInfo.environment; env["PYTHONDONTWRITEBYTECODE"] = "1"; p.environment = env
        let out = Pipe(); p.standardOutput = out; p.standardError = Pipe()
        do { try p.run() } catch { return ["ok": false, "error": "\(error)"] }
        let data = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        let line = String(data: data, encoding: .utf8)?.split(separator: "\n").last.map(String.init) ?? ""
        return (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any]
    }

    static func game(_ path: String, keys: String, enginePathOverride: String? = nil) -> GameInfo {
        if NxNativeInput.keysOptional(path) { return NxNativeInput.probe(path) }
        var g = GameInfo(path: path)
        var h: UInt64 = 0xcbf29ce484222325; for b in path.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }   // stable FNV-1a
        let iconName = String(h, radix: 16) + ".jpg"
        let icon = Paths.sub("icons").appendingPathComponent(iconName).path
        guard let j = run(["game", path], keys: keys, iconOut: icon, enginePathOverride: enginePathOverride) else {
            g.error = L.t("no engine with a Python environment for inspection (check Settings)", "нет движка с Python-окружением для чтения (см. Настройки)"); return g
        }
        if let e = j["error"] as? String { g.error = e; return g }
        g.titleID = j["title_id"] as? String ?? ""; g.applicationID = j["application_id"] as? String ?? ""
        g.role = j["role"] as? String ?? ""; g.name = j["name"] as? String ?? ""; g.nameRu = j["name_ru"] as? String ?? ""
        g.publisher = j["publisher"] as? String ?? ""; g.displayVersion = j["display_version"] as? String ?? ""
        g.versionNumber = j["version_number"] as? Int; g.container = j["container"] as? String ?? ""
        g.icon = j["icon"] as? String
        return g
    }

    static func firmware(_ path: String, keys: String, enginePathOverride: String? = nil) -> FirmwareInfo {
        guard let j = run(["firmware", path], keys: keys, enginePathOverride: enginePathOverride) else {
            return FirmwareInfo(error: L.t("inspection unavailable", "чтение недоступно"))
        }
        if let e = j["error"] as? String { return FirmwareInfo(error: e) }
        return FirmwareInfo(version: j["version"] as? String, ncaCount: j["nca_count"] as? Int ?? 0, fontNCAs: j["font_ncas"] as? Int ?? 0)
    }
}

/// Discover packages at the top level and in nested folders, then select them by content role.
/// Shared by the GUI (Model.setGameFolder) and `--cli --game-folder DIR`. Files are only read.
enum GameFolder {
    static func files(_ path: String) -> [String] {
        let root = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
        guard let items = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                                                        options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var top: [String] = [], nested: [String] = []
        for case let item as URL in items where NxNativeInput.packageExts.contains(item.pathExtension.lowercased()) {
            guard let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { continue }
            let isLinkedFile = values.isSymbolicLink == true &&
                (try? item.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            guard values.isRegularFile == true || isLinkedFile else { continue }
            if items.level == 1 { top.append(item.path) }
            else { nested.append(item.path) }
        }
        return PackageIdentity.unique(top.sorted() + nested.sorted())
    }
    static func scan(_ path: String, keys: String, enginePathOverride: String? = nil) -> (base: GameInfo?, update: GameInfo?, dlc: [GameInfo]) {
        var baseG: GameInfo?, updateG: GameInfo?, dlcG: [GameInfo] = []
        var others: [GameInfo] = []
        for f in files(path) {
            let g = Inspector.game(f, keys: keys, enginePathOverride: enginePathOverride)
            guard g.error == nil else { continue }
            if g.role == "base" { if baseG == nil { baseG = g } } else { others.append(g) }
        }
        for g in others where baseG == nil || g.applicationID == baseG!.applicationID {   // another game's update/DLC is ignored
            switch g.role {
            case "update": if updateG == nil || (g.versionNumber ?? 0) > (updateG?.versionNumber ?? 0) { updateG = g }
            case "dlc": if !dlcG.contains(where: { $0.path == g.path }) { dlcG.append(g) }
            default: break
            }
        }
        return (baseG, updateG, dlcG)
    }
}
