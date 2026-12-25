import CryptoKit
import Darwin
import Foundation

/// The host requests an APFS snapshot only for a managed, full Mac build.
/// The engine decides whether a snapshot is compatible and safe to use.
enum ShaderSnapshotPolicy {
    // Experimental. Never enable by toggling the existing shader cache preference.
    static let prepOptIn = "NATIVETACTICS_PREP_REUSE"
    static let prepValue = "NT_PREP_REUSE"
    static let prepSpace = "NT_PREP_REUSE_MIN_FREE_BYTES"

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

    static let xlatePreferenceKey = "reuseXlateBuildCache"
    static let xlateOptIn = "NATIVETACTICS_SHARED_XLATE"
    static let xlateUserLimit = "NATIVETACTICS_XLATE_CACHE_BYTES"
    static let xlatePerGameUserLimit = "NATIVETACTICS_XLATE_PER_GAME_BYTES"
    static let xlateMinFreeUserLimit = "NATIVETACTICS_XLATE_MIN_FREE_BYTES"
    static let xlateRoot = "NT_XLATE_CACHE_DIR"
    static let xlateTitle = "NT_XLATE_CACHE_TITLE"
    static let xlateLimit = "NT_XLATE_CACHE_MAX_BYTES"
    static let xlatePerGameLimit = "NT_XLATE_CACHE_PER_GAME_BYTES"
    static let xlateMinFreeLimit = "NT_XLATE_CACHE_MIN_FREE_BYTES"
    static let rawXlateCache = "DMSH_XLATE_CACHE"
    static let rawXlateMaxMB = "DMSH_XLATE_CACHE_MAX_MB"
    static let rawXlateMinFreeMB = "DMSH_XLATE_CACHE_MIN_FREE_MB"

    static let defaultXlateTotalBytes: UInt64 = 4 * 1024 * 1024 * 1024
    static let defaultXlatePerGameBytes: UInt64 = 1536 * 1024 * 1024
    static let defaultXlateMinFreeBytes: UInt64 = 16 * 1024 * 1024 * 1024
    static let minXlateBytes: UInt64 = 1 * 1024 * 1024
    static let maxXlateTotalBytes: UInt64 = 8 * 1024 * 1024 * 1024
    static let maxXlateMinFreeBytes: UInt64 = 256 * 1024 * 1024 * 1024

    /// Strip both public and internal switches from probes, partial builds and
    /// command overrides. Never inherit arbitrary DMSH_XLATE_CACHE* paths.
    static func unscoped(_ source: [String: String]) -> [String: String] {
        var env = source
        for key in [prepOptIn, prepValue, prepSpace, optIn, userLimit, title, limit, "_NT_SHADER_CAS_SEED_V1",
                    pipelineOptIn, pipelineUserLimit, pipelineRoot, pipelineTitle, pipelineLimit,
                    xlateOptIn, xlateUserLimit, xlatePerGameUserLimit, xlateMinFreeUserLimit,
                    xlateRoot, xlateTitle, xlateLimit, xlatePerGameLimit, xlateMinFreeLimit,
                    rawXlateCache, rawXlateMaxMB, rawXlateMinFreeMB] {
            env.removeValue(forKey: key)
        }
        return env
    }

    // Respect explicit process switches (including a per-store opt-out).
    // Xlate cache stays OFF by default unless explicitly opted in.
    static func options(_ environment: [String: String], enabled: Bool, xlateEnabled: Bool = false) -> [String: String] {
        var settings = environment
        if enabled {
            for name in [optIn, pipelineOptIn] where settings[name] == nil { settings[name] = "1" }
        }
        if xlateEnabled, settings[xlateOptIn] == nil {
            settings[xlateOptIn] = "1"
        }
        return settings
    }

    /// Separate xlate cache roots per mode so local, portable, and custom modes never mix.
    /// Custom and offline-custom modes stay disabled.
    static func xlateCacheRoot(mode: DataRootMode, workDirRoot: String,
                               defaultWorkDirRoot: URL = Paths.defaultWorkDirRoot) -> URL? {
        let normalized = URL(fileURLWithPath: workDirRoot).standardizedFileURL.path
        guard normalized == defaultWorkDirRoot.standardizedFileURL.path else { return nil }
        switch mode {
        case .standard, .envOverride:
            return defaultWorkDirRoot.appendingPathComponent("nxnative/xlate-cache-v1", isDirectory: true)
        case .portable(let dataDir):
            let digest = SHA256.hash(data: Data(dataDir.standardizedFileURL.path.utf8))
            let tag = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
            return defaultWorkDirRoot.appendingPathComponent("nxnative/xlate-cache-v1-portable-\(tag)", isDirectory: true)
        case .custom, .customOffline:
            return nil
        }
    }

    /// Check the selected feature on the local, managed tree without following links.
    private static func supportsLocalCache(at engineRoot: String?, preparation: Bool) -> Bool {
        guard let path = engineRoot, path.hasPrefix("/"), !path.contains("\0"),
              !path.split(separator: "/").contains("..") else { return false }
        let rootFD = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard rootFD >= 0 else { return false }
        defer { close(rootFD) }
        var rootStat = stat()
        var fs = statfs()
        guard fstat(rootFD, &rootStat) == 0, fstatfs(rootFD, &fs) == 0,
              (fs.f_flags & UInt32(MNT_LOCAL)) != 0 else { return false }
        func hasRegularFile(_ components: [String]) -> Bool {
            guard !components.isEmpty else { return false }
            var cur = rootFD
            var opened: [Int32] = []
            defer { for fd in opened.reversed() { close(fd) } }
            for dir in components.dropLast() {
                let next = openat(cur, dir, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard next >= 0 else { return false }
                opened.append(next)
                var st = stat()
                guard fstat(next, &st) == 0, st.st_dev == rootStat.st_dev else { return false }
                cur = next
            }
            let fileFD = openat(cur, components.last!, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            guard fileFD >= 0 else { return false }
            defer { close(fileFD) }
            var st = stat()
            return fstat(fileFD, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG
                && st.st_size > 0 && st.st_dev == rootStat.st_dev
        }
        if preparation {
            return hasRegularFile(["scripts", "nt-prep-reuse-v2"])
                && hasRegularFile(["scripts", "build_ipa_from_nsp.py"])
        }
        return hasRegularFile(["dm", "gfx", "tools", "dmsh_xlate_cache.py"])
            && hasRegularFile(["dm", "tools", "nt_xlate_quota.py"])
    }

    /// Use the original request. The staged request always has a work path.
    static func buildEnvironment(_ source: [String: String], original r: BuildRequest,
                                 managed: Bool, options: [String: String],
                                 engineRoot: String? = nil,
                                 dataRootMode: DataRootMode = Paths.mode,
                                 defaultWorkDirRoot: URL = Paths.defaultWorkDirRoot) -> [String: String] {
        var env = unscoped(source)
        let prep = options[prepOptIn]
        let allowPrep = prep == "1" || prep == "auto"
        guard allowPrep || options[optIn] == "1" || options[pipelineOptIn] == "1" || options[xlateOptIn] == "1",
              managed, r.work == nil, r.enginePath == nil,
              r.checkoutOverride == nil, r.compat.buildable, r.compat.extraArgs.isEmpty,
              URL(fileURLWithPath: r.workDirRoot).standardizedFileURL.path == defaultWorkDirRoot.standardizedFileURL.path,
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
        if allowPrep, supportsLocalCache(at: engineRoot, preparation: true) {
            switch dataRootMode {
            case .standard, .envOverride: env[prepValue] = prep
            case .portable, .custom, .customOffline: break
            }
        }
        if enabled(optIn, userLimit, limit) { env[title] = r.titleID.uppercased() }
        if enabled(pipelineOptIn, pipelineUserLimit, pipelineLimit) {
            env[pipelineRoot] = defaultWorkDirRoot.appendingPathComponent("nxnative/pipeline-cache").path
            env[pipelineTitle] = r.titleID.uppercased()
        }
        if options[xlateOptIn] == "1",
           let root = xlateCacheRoot(mode: dataRootMode, workDirRoot: r.workDirRoot, defaultWorkDirRoot: defaultWorkDirRoot),
           supportsLocalCache(at: engineRoot, preparation: false) {
            func parseBytes(_ key: String, defaultValue: UInt64, min: UInt64, max: UInt64) -> UInt64? {
                guard let text = options[key] else { return defaultValue }
                guard let bytes = UInt64(text), bytes >= min, bytes <= max, String(bytes) == text else { return nil }
                return bytes
            }
            if let total = parseBytes(xlateUserLimit, defaultValue: defaultXlateTotalBytes,
                                      min: minXlateBytes, max: maxXlateTotalBytes),
               let perGame = parseBytes(xlatePerGameUserLimit, defaultValue: min(defaultXlatePerGameBytes, total),
                                        min: minXlateBytes, max: total),
               let minFree = parseBytes(xlateMinFreeUserLimit, defaultValue: defaultXlateMinFreeBytes,
                                        min: minXlateBytes, max: maxXlateMinFreeBytes) {
                env[xlateRoot] = root.path
                env[xlateTitle] = r.titleID.uppercased()
                env[xlateLimit] = String(total)
                env[xlatePerGameLimit] = String(perGame)
                env[xlateMinFreeLimit] = String(minFree)
            }
        }
        return env
    }
}
