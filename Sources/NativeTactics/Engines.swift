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

    var path: String { resolvedCheckout(saved: Prefs.enginePath(id)) }

    /// A moved checkout can leave stale preferences. Only fall back to a managed
    /// installation in that case. Explicit CLI overrides still use available(at:) directly.
    func resolvedCheckout(saved: String?) -> String {
        if let saved, !saved.isEmpty {
            let selected = (saved as NSString).expandingTildeInPath
            if id == "nxnative" {
                let url = URL(fileURLWithPath: selected, isDirectory: true)
                let resolved = EngineLocator.resolveSelection(url, base: EngineLocator.baseRoot, active: EngineLocator.managedRoot)
                if resolved.path != url.path { return resolved.path }
            }
            if id == "nxnative", !available(at: selected) {
                for dir in [EngineLocator.managedUpstream, EngineLocator.managedDerived] where available(at: dir.path) {
                    return dir.path
                }
            }
            return selected
        }
        if id == "nxnative", let auto = EngineLocator.discoverExisting(checkFile: check_file) {
            return auto
        }
        return default_path.isEmpty ? "" : (default_path as NSString).expandingTildeInPath
    }
    /// Availability of `check_file` under the active path, or an explicit override (CLI `--engine-path` before Prefs).
    func available(at pathOverride: String? = nil) -> Bool {
        let raw = pathOverride ?? path
        let root = raw.isEmpty ? "" : (raw as NSString).expandingTildeInPath
        guard !root.isEmpty else { return false }
        return FileManager.default.fileExists(atPath: (root as NSString).appendingPathComponent(check_file ?? ""))
    }
    var available: Bool { available(at: nil) }

    // These ports were removed from the MacNativeGames launcher. Our generic
    // route requires the legacy --any-game option. Keep explicit profiles and
    // custom engines independent, and respect the checkout selected by the CLI.
    func missingLegacyRoute(for title: String, at override: String?) -> Bool {
        guard id == "macnativegames", check_file == "build_app.py",
              command.contains("{engine}/build_app.py"),
              any_game?.extra_args.contains("--any-game") == true,
              ["01002DA013484000", "010048900CF64000"].contains(title.uppercased()),
              !titles.contains(where: { $0.title_id.uppercased() == title.uppercased() }) else { return false }
        let root = ((override ?? path) as NSString).expandingTildeInPath
        let script = URL(fileURLWithPath: root, isDirectory: true).appendingPathComponent("build_app.py")
        guard (try? script.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              let contents = try? String(contentsOf: script, encoding: .utf8) else { return true }
        return !contents.split(separator: "\n").contains { line in
            !line.drop(while: { $0.isWhitespace }).starts(with: "#") &&
                (line.contains("'--any-game'") || line.contains("\"--any-game\""))
        }
    }
    var usesJSONProgress: Bool { (progress_mode ?? "").lowercased() == "json" }

    /// Prefer the prepared nt-host sibling only while its stamp matches the configured upstream checkout.
    func preferredBuildPath(from configuredPath: String) -> String {
        let upstream = URL(fileURLWithPath: configuredPath, isDirectory: true).standardizedFileURL
        guard id == "nxnative", upstream.lastPathComponent == "upstream-nxnative",
              let check_file,
              FileManager.default.fileExists(atPath: upstream.appendingPathComponent(".git").path) else { return configuredPath }
        let derived = upstream.deletingLastPathComponent().appendingPathComponent("derived-nxnative", isDirectory: true)
        let script = derived.appendingPathComponent(check_file)
        let stamp = derived.appendingPathComponent(".nt-host-stamp")
        guard (try? script.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              (try? stamp.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              let contents = try? String(contentsOf: stamp, encoding: .utf8) else { return configuredPath }
        let lines = contents.split(whereSeparator: \.isNewline)
        guard lines.count >= 3,
              lines[0].range(of: #"^upstream=[0-9a-f]{40}([0-9a-f]{24})?$"#, options: .regularExpression) != nil,
              lines[1].range(of: #"^layer=nt-host(-[a-z0-9]+)*$"#, options: .regularExpression) != nil,
              lines.dropFirst(2).contains(where: { $0.hasPrefix("patch ") }),
              lines.dropFirst(2).allSatisfy({
                  $0.range(of: #"^(patch|header|payload) \S+ sha256=[0-9a-f]{64}$"#, options: .regularExpression) != nil
              }) else { return configuredPath }
        var head = ""
        guard Sh.run(["/usr/bin/git", "-C", upstream.path, "rev-parse", "--verify", "HEAD"], onLine: { head = $0 }) == 0,
              lines[0] == "upstream=\(head)" else { return configuredPath }
        return derived.path
    }

    enum BuildPathDecision {
        case ready(String)
        case stale(String)
    }

    /// Resolve once per decision. Never carry the result across a lease change or repair.
    func checkedBuildPath(from configuredPath: String) -> BuildPathDecision {
        guard id == "nxnative" else { return .ready(configuredPath) }
        let upstream = URL(fileURLWithPath: configuredPath, isDirectory: true).standardizedFileURL
        let requiresLayer: Bool
        if EngineKitStore.owns(upstream, base: EngineLocator.baseRoot) {
            guard let active = try? EngineKitStore.application.activeRoot() else {
                return .stale(EngineKit.Failure.state.localizedDescription)
            }
            requiresLayer = EngineKitStore.kitID(for: active, base: EngineLocator.baseRoot) != nil
        } else {
            requiresLayer = false
        }
        guard upstream.lastPathComponent == "upstream-nxnative" else { return .ready(configuredPath) }
        let derived = upstream.deletingLastPathComponent().appendingPathComponent("derived-nxnative", isDirectory: true)
        guard FileManager.default.fileExists(atPath: upstream.appendingPathComponent(".git").path),
              FileManager.default.fileExists(atPath: derived.path) else {
            return requiresLayer ? .stale(EngineKit.Failure.layer.localizedDescription) : .ready(configuredPath)
        }
        let path = preferredBuildPath(from: configuredPath)
        if path == derived.path { return .ready(path) }
        if requiresLayer { return .stale(EngineKit.Failure.layer.localizedDescription) }
        return .stale(L.t(
            "The prepared derived-nxnative tree is out of date with upstream-nxnative. Re-run nt-host/apply_nt_host.py before building so Native Tactics patches are not lost.",
            "Подготовленная папка derived-nxnative устарела относительно upstream-nxnative. Перезапустите nt-host/apply_nt_host.py перед сборкой, чтобы не потерять патчи Native Tactics."
        ))
    }

    func staleDerivedReason(from configuredPath: String) -> String? {
        if case let .stale(reason) = checkedBuildPath(from: configuredPath) { return reason }
        return nil
    }

    /// Python with the engine's dependencies (cryptography) for read-only inspection.
    /// `pathOverride` is a temporary CLI `--engine-path` checkout (Prefs not written yet).
    func inspectPython(at pathOverride: String? = nil) -> String? {
        let root = URL(fileURLWithPath: pathOverride ?? path, isDirectory: true)
        let candidates = (inspect_python ?? []).map { root.appendingPathComponent($0).standardizedFileURL.path }
        for p in candidates + PythonEnv.inspectionPaths(root) {
            if FileManager.default.isExecutableFile(atPath: p), PythonEnv.healthy(p, imports: "cryptography") { return p }
        }
        // the checkout's .venv is missing or broken (e.g. linked to a removed python3.14): the wizard's own venv
        return PythonEnv.inspector()
    }
    var inspectPython: String? { inspectPython(at: nil) }
}

enum Compat: Equatable {
    case supported(EngineManifest, TitleProfile)
    case profileAvailable(EngineManifest, TitleProfile)
    case manual(EngineManifest, TitleProfile)
    case verifiedExperimental(EngineManifest, TitleProfile)
    case experimental(EngineManifest)
    case missingRoute(EngineManifest)
    case none

    var label: String {
        switch self {
        case .supported: return L.t("Supported profile", "Поддерживаемый профиль")
        case .profileAvailable: return L.build("Profile available · launch unverified", "Профиль доступен · запуск не проверен")
        case .manual: return L.t("Supported upstream (manual build, not in this builder yet)", "Поддерживается в апстриме (ручная сборка, в сборщике пока нет)")
        case .verifiedExperimental: return L.t("Experimental any-game — verified", "Экспериментально (any-game) — проверено")
        case .experimental: return L.t("Experimental any-game — not verified, may not boot", "Экспериментально (any-game) — не проверено, может не запуститься")
        case .missingRoute: return L.t("This MacNativeGames version cannot build this game. Choose another engine.", "Эта версия MacNativeGames не собирает эту игру. Выберите другой движок.")
        case .none: return L.t("No engine for this title", "Нет движка для этой игры")
        }
    }
    var engine: EngineManifest? {
        switch self {
        case .supported(let e, _), .profileAvailable(let e, _), .manual(let e, _), .verifiedExperimental(let e, _), .experimental(let e), .missingRoute(let e): return e
        case .none: return nil
        }
    }
    var buildable: Bool { if case .missingRoute = self { return false }; if case .manual = self { return false }; if case .none = self { return false }; return true }
    var extraArgs: [String] {
        switch self {
        case .supported(_, let p), .profileAvailable(_, let p): return p.extra_args ?? []
        case .verifiedExperimental(let e, _), .experimental(let e): return e.any_game?.extra_args ?? []
        default: return []
        }
    }
    var notes: String? {
        switch self {
        case .supported(_, let p), .profileAvailable(_, let p), .manual(_, let p), .verifiedExperimental(_, let p): return p.notes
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

    /// Prefer an explicit engine id, then the profile's `engine_manifest`, else `nxnative` first.
    /// Explicit / profile preference that is unknown or unavailable is an error (no silent substitute).
    /// `enginePathOverride` is checked for the preferred / selected engine before Prefs are updated (CLI `--engine-path`).
    func compat(applicationID: String, preferredEngine: String? = nil, enginePathOverride: String? = nil) -> Compat {
        let id = applicationID.uppercased()
        let preferred = preferredEngine
            ?? ProfileStore.shared.profile(id)?.engine_manifest
        if let pref = preferred, !pref.isEmpty {
            guard let e = engine(id: pref) else { return .none }
            guard e.available(at: enginePathOverride) else { return .none }
            return match(e, applicationID: id, checkout: enginePathOverride) ?? .none
        }
        // Prefer nxnative as the default build path for Switch 1 and Switch 2 titles.
        let ordered = engines.sorted { a, b in
            if a.id == "nxnative" { return true }
            if b.id == "nxnative" { return false }
            return a.id < b.id
        }
        let available = ordered.filter { $0.available(at: enginePathOverride) }
        var manual: Compat?
        for e in available {
            guard let profile = match(e, applicationID: id, includeAnyGame: false) else { continue }
            if profile.buildable { return profile }
            if manual == nil { manual = profile }
        }
        if let manual { return manual }
        var unavailable: Compat?
        for e in available {
            guard let fallback = match(e, applicationID: id, checkout: enginePathOverride) else { continue }
            if fallback.buildable { return fallback }
            if unavailable == nil { unavailable = fallback }
        }
        return unavailable ?? .none
    }

    private func match(_ e: EngineManifest, applicationID id: String, includeAnyGame: Bool = true, checkout: String? = nil) -> Compat? {
        if let p = e.titles.first(where: { $0.title_id.uppercased() == id }) {
            switch p.status {
            case "profile_available": return .profileAvailable(e, p)
            case "supported_manual": return .manual(e, p)
            default: return .supported(e, p)
            }
        }
        if includeAnyGame, let a = e.any_game {
            if e.missingLegacyRoute(for: id, at: checkout) { return .missingRoute(e) }
            if let v = a.verified?.first(where: { $0.title_id.uppercased() == id }) { return .verifiedExperimental(e, v) }
            return .experimental(e)
        }
        return nil
    }
    /// Prefer any available engine with a working inspect Python; nxnative works via bundled `nsp_probe`.
    /// When `pathOverride` is set (CLI `--engine-path`), probe that checkout without writing Prefs.
    func inspectorEngine(pathOverride: String? = nil) -> EngineManifest? {
        let ordered = engines.sorted { a, b in
            if a.id == "nxnative" { return true }
            if b.id == "nxnative" { return false }
            return a.id < b.id
        }
        return ordered.first {
            $0.available(at: pathOverride) && $0.inspectPython(at: pathOverride) != nil
        }
    }
    var inspectorEngine: EngineManifest? { inspectorEngine(pathOverride: nil) }
}
