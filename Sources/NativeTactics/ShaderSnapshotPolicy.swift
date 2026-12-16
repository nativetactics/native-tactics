import Foundation

/// The host requests an APFS snapshot only for a managed, full Mac build.
/// The engine decides whether a snapshot is compatible and safe to use.
enum ShaderSnapshotPolicy {
    static let preferenceKey = "reuseMetalBuildCache"
    static let optIn = "NATIVETACTICS_SHARED_SHADERS"
    static let userLimit = "NATIVETACTICS_SHADER_CACHE_BYTES"
    static let title = "NT_SHADER_CAS_V1"
    static let limit = "NT_SHADER_CAS_MAX_BYTES"

    static let pipelineOptIn = "NATIVETACTICS_SHARED_PIPELINES"
    static let pipelineUserLimit = "NATIVETACTICS_PSO_CACHE_BYTES"
    static let pipelineRoot = "NT_PSO_CACHE_DIR"
    static let pipelineTitle = "NT_PSO_CACHE_TITLE"
    static let pipelineLimit = "NT_PSO_CACHE_MAX_BYTES"

    /// Strip both public and internal switches from probes, partial builds and
    /// command overrides. Never replace a caller's explicit DMSH cache.
    static func unscoped(_ source: [String: String]) -> [String: String] {
        var env = source
        for key in [optIn, userLimit, title, limit, "_NT_SHADER_CAS_SEED_V1",
                    pipelineOptIn, pipelineUserLimit, pipelineRoot, pipelineTitle, pipelineLimit] { env.removeValue(forKey: key) }
        return env
    }

    // Respect explicit process switches (including a per-store opt-out).
    static func options(_ environment: [String: String], enabled: Bool) -> [String: String] {
        var settings = environment
        if enabled {
            for name in [optIn, pipelineOptIn] where settings[name] == nil { settings[name] = "1" }
        }
        return settings
    }

    /// Use the original request. The staged request always has a work path.
    static func buildEnvironment(_ source: [String: String], original r: BuildRequest,
                                 managed: Bool, options: [String: String]) -> [String: String] {
        var env = unscoped(source)
        guard options[optIn] == "1" || options[pipelineOptIn] == "1", managed, r.work == nil, r.enginePath == nil,
              r.checkoutOverride == nil, r.compat.buildable, r.compat.extraArgs.isEmpty,
              URL(fileURLWithPath: r.workDirRoot).standardizedFileURL.path == Paths.defaultWorkDirRoot.standardizedFileURL.path,
              !["DMSH_CAS", "DMSH_CAS_SHARED", "DMSH_PREFILL"].contains(where: { env[$0] != nil || options[$0] != nil }),
              r.titleID.utf8.count == 16, r.titleID != "0000000000000000",
              r.titleID.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
              let engine = r.compat.engine, engine.id == "nxnative",
              engine.command == ["{python}", "{engine}/scripts/build_ipa_from_nsp.py", "{base}", "--platform", "mac-app", "--progress", "json"],
              let data = try? Data(contentsOf: Paths.resources.appendingPathComponent("engines/nxnative.json")),
              let stock = try? JSONDecoder().decode(EngineManifest.self, from: data), engine == stock
        else { return env }
        func enabled(_ flag: String, _ option: String, _ target: String) -> Bool {
            guard options[flag] == "1" else { return false }
            if let text = options[option] {
                guard let bytes = UInt64(text), bytes > 0, bytes <= 16 * 1024 * 1024 * 1024,
                      String(bytes) == text else { return false }
                env[target] = text
            }
            return true
        }
        if enabled(optIn, userLimit, limit) { env[title] = r.titleID.uppercased() }
        if enabled(pipelineOptIn, pipelineUserLimit, pipelineLimit) {
            env[pipelineRoot] = Paths.defaultWorkDirRoot.appendingPathComponent("nxnative/pipeline-cache").path
            env[pipelineTitle] = r.titleID.uppercased()
        }
        return env
    }
}
