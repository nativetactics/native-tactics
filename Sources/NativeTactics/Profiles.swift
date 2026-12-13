import Foundation
import CryptoKit

/// Free-form JSON for profile sections the app passes through without interpreting yet (memory, system, quirks…).
indirect enum JSONValue: Codable, Hashable {
    case string(String), number(Double), bool(Bool), array([JSONValue]), object([String: JSONValue]), null
    init(from d: Decoder) throws {
        let c = try d.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }
    func encode(to e: Encoder) throws {
        var c = e.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s); case .number(let n): try c.encode(n); case .bool(let b): try c.encode(b)
        case .array(let a): try c.encode(a); case .object(let o): try c.encode(o); case .null: try c.encodeNil()
        }
    }
}

/// Per-title profile (Resources/profiles/<TitleID>.json or ~/Library/Application Support/NativeTactics/profiles/).
/// Format is modelled to also hold nxnative-style game.tsv data later (see README, "Формат профиля").
struct GameProfile: Codable, Hashable {
    struct Modules: Codable, Hashable { var main: String?; var sdk: String?; var extra: [String: String]? }
    struct Build: Codable, Hashable { var version: String; var display: String?; var role: String?; var modules: Modules? }
    struct Graphics: Codable, Hashable { var api: String?; var async_shaders: Bool?; var render_scale: Double?; var metalfx: Bool?
        /// ship the recorded shader corpus (Corpus) in the app; default on when a corpus exists
        var shader_corpus: Bool? }
    struct Pacing: Codable, Hashable { var fps_target: Int?; var allow_120: Bool? }
    struct DLC: Codable, Hashable { var title_id: String; var name: String? }
    struct Status: Codable, Hashable { var level: String; var tested: String?; var notes: String? }
    /// Title-specific additions to the generic engine build (paths are relative to the profiles folder the JSON came from).
    struct RomfsPatch: Codable, Hashable { var patch: String; var romfs: String; var into: String }
    struct AppOverlay: Codable, Hashable {
        var notes: String?
        var engine_overlay: String?        // copied over a derived engine checkout (the engine checkout itself is never changed)
        var engine_base_commit: String?    // engine commit the overlay was made against (warning only)
        var romfs_patches: [RomfsPatch]?   // tools/romfs_patch.py apply: rebuilt from the player's own RomFS, no game files shipped
        var info_plist: [String: String]?
    }
    var schema: Int?
    var title_id: String; var name: String
    var engine: String              // engine family: hle-native | las | wonder | …
    var engine_manifest: String?    // id of the manifest in Resources/engines that builds it
    var build_mode: String?         // profile | any-game | manual
    var builds: [Build]?
    var memory: [String: JSONValue]?; var system: [String: JSONValue]?
    var graphics: Graphics?; var pacing: Pacing?
    var patches: [JSONValue]?; var quirks: [String: JSONValue]?
    var env: [String: String]?
    var dlc: [DLC]?
    var status: Status?
    var app_overlay: AppOverlay?

    /// system.game_env: runtime settings the built app applies at start (the player's environment still wins).
    var gameEnv: [String: String]? {
        guard case .object(let o)? = system?["game_env"] else { return nil }
        var out: [String: String] = [:]
        for (k, v) in o {
            switch v {
            case .string(let s): out[k] = s
            case .number(let n): out[k] = Int(exactly: n).map { String($0) } ?? String(n)
            case .bool(let b): out[k] = b ? "1" : "0"
            default: break
            }
        }
        return out
    }
    var statusLabel: String {
        switch status?.level ?? "" {
        case "playable": return L.t("playable", "играбельно")
        case "boots": return L.t("boots", "запускается")
        case "ingame": return L.t("in-game", "в игре")
        case "broken": return L.t("broken", "не работает")
        default: return status?.level ?? "—"
        }
    }
}

final class ProfileStore {
    static let shared = ProfileStore()
    private(set) var profiles: [String: GameProfile] = [:]
    /// Folder each profile was loaded from (app_overlay paths are relative to it).
    private(set) var dirs: [String: URL] = [:]
    /// Full-file SHA-256 prefix (includes game_env / parameters), for work-cache keys.
    private(set) var fingerprints: [String: String] = [:]
    init() { reload() }
    func reload() {
        var out: [String: GameProfile] = [:]; var from: [String: URL] = [:]; var fps: [String: String] = [:]
        let roots = [Paths.resources.appendingPathComponent("profiles"), Paths.sub("profiles")]
        for dir in roots {
            let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            for f in files.sorted(by: { $0.path < $1.path }) where f.pathExtension == "json" {
                // Achievement rules share this directory and have their own schema.
                guard !f.lastPathComponent.hasSuffix(".achievements.json") else { continue }
                do {
                    let data = try Data(contentsOf: f)
                    let p = try JSONDecoder().decode(GameProfile.self, from: data)
                    let id = p.title_id.uppercased()
                    out[id] = p; from[id] = dir
                    let dig = SHA256.hash(data: data)
                    // Full 32-byte SHA-256 as 64 hex chars (R49: do not truncate to 16 bytes).
                    fps[id] = dig.map { String(format: "%02x", $0) }.joined()
                }
                catch { FileHandle.standardError.write("profile \(f.lastPathComponent): \(error)\n".data(using: .utf8)!) }
            }
        }
        profiles = out; dirs = from; fingerprints = fps
    }
    func dir(_ titleID: String) -> URL? { dirs[titleID.uppercased()] }
    func profile(_ titleID: String) -> GameProfile? { profiles[titleID.uppercased()] }
    func fingerprint(_ titleID: String) -> String? { fingerprints[titleID.uppercased()] }
}
