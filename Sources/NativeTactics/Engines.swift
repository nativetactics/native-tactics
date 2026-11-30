import Foundation

struct TitleProfile: Codable, Hashable {
    var title_id: String; var name: String; var status: String?
    var versions: [String]?; var extra_args: [String]?; var notes: String?
}
struct AnyGame: Codable, Hashable {
    var status: String; var extra_args: [String]; var verified: [TitleProfile]?
}
struct ProgressRule: Codable, Hashable { var regex: String; var value: Double }

/// One engine manifest (Resources/engines/*.json, or ~/Library/Application Support/NativeTactics/engines/*.json).
struct EngineManifest: Codable, Hashable, Identifiable {
    var id: String; var name: String; var description: String?
    var default_path: String; var check_file: String?
    var python: String?; var inspect_python: [String]?
    var inputs: [String: String]?
    var command: [String]; var options: [String: [String]]
    var env: [String: String]?; var title_keys_env: String?
    var progress: [ProgressRule]?
    /// "json" = parse --progress json JSONL; omit/regex = legacy ProgressRule regexes.
    var progress_mode: String?
    var titles: [TitleProfile]; var any_game: AnyGame?

    var path: String { Prefs.enginePath(id) ?? default_path }
    /// Availability of `check_file` under the active path, or an explicit override (CLI `--engine-path` before Prefs).
    func available(at pathOverride: String? = nil) -> Bool {
        let root = pathOverride ?? path
        return FileManager.default.fileExists(atPath: (root as NSString).appendingPathComponent(check_file ?? ""))
    }
    var available: Bool { available(at: nil) }
    var usesJSONProgress: Bool { (progress_mode ?? "").lowercased() == "json" }
    var keysInput: String { (inputs?["keys"] ?? "required").lowercased() }
    /// Python with the engine's dependencies (cryptography) for read-only inspection.
    /// `pathOverride` is a temporary CLI `--engine-path` checkout (Prefs not written yet).
    func inspectPython(at pathOverride: String? = nil) -> String? {
        let root = pathOverride ?? path
        for rel in inspect_python ?? [] {
            let p = (root as NSString).appendingPathComponent(rel)
            if FileManager.default.isExecutableFile(atPath: p), PythonEnv.healthy(p, imports: "cryptography") { return p }
        }
        // the checkout's .venv is missing or broken (e.g. linked to a removed python3.14): the wizard's own venv
        return PythonEnv.inspector()
    }
    var inspectPython: String? { inspectPython(at: nil) }
}

enum Compat: Equatable {
    case supported(EngineManifest, TitleProfile)
    case manual(EngineManifest, TitleProfile)
    case verifiedExperimental(EngineManifest, TitleProfile)
    case experimental(EngineManifest)
    case none

    var label: String {
        switch self {
        case .supported: return L.t("Supported profile", "Поддерживаемый профиль")
        case .manual: return L.t("Supported upstream (manual build, not in this builder yet)", "Поддерживается в апстриме (ручная сборка, в сборщике пока нет)")
        case .verifiedExperimental: return L.t("Experimental any-game — verified", "Экспериментально (any-game) — проверено")
        case .experimental: return L.t("Experimental any-game — not verified, may not boot", "Экспериментально (any-game) — не проверено, может не запуститься")
        case .none: return L.t("No engine for this title", "Нет движка для этой игры")
        }
    }
    var engine: EngineManifest? {
        switch self {
        case .supported(let e, _), .manual(let e, _), .verifiedExperimental(let e, _), .experimental(let e): return e
        case .none: return nil
        }
    }
    var buildable: Bool { if case .manual = self { return false }; if case .none = self { return false }; return true }
    var extraArgs: [String] {
        switch self {
        case .supported(_, let p): return p.extra_args ?? []
        case .verifiedExperimental(let e, _), .experimental(let e): return e.any_game?.extra_args ?? []
        default: return []
        }
    }
    var notes: String? {
        switch self {
        case .supported(_, let p), .manual(_, let p), .verifiedExperimental(_, let p): return p.notes
        default: return nil
        }
    }
}

final class EngineRegistry {
    static let shared = EngineRegistry()
    private(set) var engines: [EngineManifest] = []
    init() { reload() }
    func reload() {
        var out: [EngineManifest] = []
        for dir in [Paths.resources.appendingPathComponent("engines"), Paths.sub("engines")] {
            let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            for f in files.sorted(by: { $0.path < $1.path }) where f.pathExtension == "json" {
                do {
                    let m = try JSONDecoder().decode(EngineManifest.self, from: Data(contentsOf: f))
                    out.removeAll { $0.id == m.id }; out.append(m)
                } catch { FileHandle.standardError.write("engine manifest \(f.lastPathComponent): \(error)\n".data(using: .utf8)!) }
            }
        }
        engines = out
    }
    func engine(id: String) -> EngineManifest? { engines.first { $0.id == id } }

    /// Prefer an explicit engine id, then the profile's `engine_manifest`, else first available match.
    /// Explicit / profile preference that is unknown or unavailable is an error (no silent substitute).
    /// macnativegames remains the implicit fallback; nxnative is never auto-picked for Mario without an explicit choice.
    /// `enginePathOverride` is checked for the preferred / selected engine before Prefs are updated (CLI `--engine-path`).
    func compat(applicationID: String, preferredEngine: String? = nil, enginePathOverride: String? = nil) -> Compat {
        let id = applicationID.uppercased()
        let preferred = preferredEngine
            ?? ProfileStore.shared.profile(id)?.engine_manifest
        if let pref = preferred, !pref.isEmpty {
            guard let e = engine(id: pref) else { return .none }
            guard e.available(at: enginePathOverride) else { return .none }
            return match(e, applicationID: id) ?? .none
        }
        // Prefer macnativegames over nxnative when both match and no explicit preference (stable default until M5).
        // R51: honour `enginePathOverride` for every candidate (not only when preferredEngine is set).
        let ordered = engines.sorted { a, b in
            if a.id == "macnativegames" { return true }
            if b.id == "macnativegames" { return false }
            return a.id < b.id
        }
        for e in ordered where e.available(at: enginePathOverride) {
            // Do not silently select nxnative for Mario when macnativegames is missing.
            if e.id == "nxnative", id == "010067300059A000" { continue }
            if let p = e.titles.first(where: { $0.title_id.uppercased() == id }) {
                return p.status == "supported_manual" ? .manual(e, p) : .supported(e, p)
            }
        }
        for e in ordered where e.available(at: enginePathOverride) {
            if e.id == "nxnative", id == "010067300059A000" { continue }
            if let a = e.any_game {
                if let v = a.verified?.first(where: { $0.title_id.uppercased() == id }) { return .verifiedExperimental(e, v) }
                _ = a; return .experimental(e)
            }
        }
        return .none
    }

    private func match(_ e: EngineManifest, applicationID id: String) -> Compat? {
        if let p = e.titles.first(where: { $0.title_id.uppercased() == id }) {
            return p.status == "supported_manual" ? .manual(e, p) : .supported(e, p)
        }
        if let a = e.any_game {
            if let v = a.verified?.first(where: { $0.title_id.uppercased() == id }) { return .verifiedExperimental(e, v) }
            return .experimental(e)
        }
        return nil
    }
    /// Prefer any available engine with a working inspect Python; nxnative works via bundled `nsp_probe`.
    /// When `pathOverride` is set (CLI `--engine-path`), probe that checkout without writing Prefs.
    func inspectorEngine(pathOverride: String? = nil) -> EngineManifest? {
        let ordered = engines.sorted { a, b in
            if a.id == "macnativegames" { return true }
            if b.id == "macnativegames" { return false }
            return a.id < b.id
        }
        return ordered.first {
            $0.available(at: pathOverride) && $0.inspectPython(at: pathOverride) != nil
        }
    }
    var inspectorEngine: EngineManifest? { inspectorEngine(pathOverride: nil) }
}
