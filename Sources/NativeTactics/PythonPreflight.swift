import Foundation

extension PythonEnv {
    enum NxNativeReadiness: Sendable {
        case missingPython(String)
        case missingNSZ(String)
        case ready
    }

    static func buildEnvironment(overrides: [String: String]?, forNxNative: Bool = true) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        for (key, value) in overrides ?? [:] { env[key] = value }
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:" + (env["PATH"] ?? "")
        if forNxNative, let bin = BuildPython.selectedBin(in: BuildPython.directory) {
            env["PATH"] = bin + ":" + (env["PATH"] ?? "")
        }
        return ShaderSnapshotPolicy.unscoped(env)
    }

    /// Check the selected checkout without a title-specific working directory or package files.
    static func nxNativeReadiness(configured: String, enginePath: String, env: [String: String]) -> NxNativeReadiness {
        do {
            _ = try requireNxNative(configured: configured, enginePath: enginePath, work: nil, env: env, needsNSZ: false)
        } catch { return .missingPython(String(describing: error)) }
        do {
            _ = try requireNxNative(configured: configured, enginePath: enginePath, work: nil, env: env, needsNSZ: true)
        } catch { return .missingNSZ(String(describing: error)) }
        return .ready
    }
    // Keep in sync with scripts/build_ipa_from_nsp.py check_prereqs / check_capstone.
    // Import each extension in this interpreter: find_spec alone misses broken native libraries.
    private static let buildProbe = """
    import importlib, sys
    if sys.path and sys.path[0] == "":
        sys.path[0] = sys.argv[1]
    def available(name):
        try:
            importlib.import_module(name)
            return True
        except Exception:
            return False
    missing = []
    if sys.version_info < (3, 12):
        missing.append("Python 3.12+")
    for name in ("lz4.block", "fontTools", "zbic"):
        if not available(name):
            missing.append(name)
    try:
        import capstone
        if capstone.cs_version()[0] != 5:
            missing.append("capstone 5.x")
    except Exception:
        missing.append("capstone 5.x")
    if not available("compression.zstd") and not available("backports.zstd"):
        missing.append("compression.zstd / backports.zstd")
    if missing:
        print("NT_PY_MISSING=" + "|".join(missing))
        sys.exit(1)
    print("NT_PY_OK")
    """

    /// nil means the interpreter did not run the probe. An empty list means the build can use it.
    static func buildRequirements(python: String, engine: URL, env: [String: String], needsNSZ: Bool) -> [String]? {
        let marker = "NT_PY_MISSING="
        var missing: [String] = []
        var verified = false
        let status = Sh.run([python, "-B", "-c", buildProbe, engine.appendingPathComponent("scripts").path],
                            env: env, cwd: engine.path) { line in
            if line == "NT_PY_OK" { verified = true }
            guard line.hasPrefix(marker) else { return }
            missing = line.dropFirst(marker.count).split(separator: "|").map(String.init)
        }
        guard status == 0 && verified || !missing.isEmpty else { return nil }
        if needsNSZ && Sh.run([python, "-B", "-c", "import nsz"], env: env, cwd: engine.path) != 0 {
            // The engine also accepts standalone nsz 5.x with --keys when no module is installed.
            if !standaloneNSZ(python: python, engine: engine, env: env) { missing.append("nsz") }
        }
        return missing
    }

    private static func standaloneNSZ(python: String, engine: URL, env: [String: String]) -> Bool {
        let probe = """
        import importlib.util, shutil, subprocess, sys
        if importlib.util.find_spec("nsz") is not None:
            sys.exit(1)
        for name in ("nsz", "nsz-cli-macos-arm64"):
            path = shutil.which(name)
            if not path:
                continue
            try:
                result = subprocess.run([path, "--help"], capture_output=True, timeout=10)
                if result.returncode == 0 and b"--keys" in result.stdout:
                    print("NT_NSZ_OK")
                    sys.exit(0)
            except (OSError, subprocess.SubprocessError):
                pass
        sys.exit(1)
        """
        var found = false
        let status = Sh.run([python, "-B", "-c", probe], env: env, cwd: engine.path) {
            if $0 == "NT_NSZ_OK" { found = true }
        }
        return status == 0 && found
    }

    /// FastHostUpdater runs build_launcher from the staged checkout with Apple's Python.
    /// Test that import graph without requiring packages only used by full extraction.
    static func hostUpdateIssue(in root: URL, env: [String: String]) -> String? {
        let probe = """
        import os, sys
        sys.path.insert(0, sys.argv[1])
        try:
            import pack_app
            if not os.path.samefile(pack_app.__file__, os.path.join(sys.argv[1], "pack_app.py")) or not callable(pack_app.build_launcher):
                sys.exit(1)
        except ImportError as error:
            print("NT_PY_IMPORT=" + (error.name or "pack_app"))
            sys.exit(1)
        """
        var module = "pack_app.build_launcher"
        let marker = "NT_PY_IMPORT="
        let status = Sh.run(["/usr/bin/python3", "-B", "-c", probe, root.appendingPathComponent("dm/mac").path],
                            env: env) { line in
            guard line.hasPrefix(marker) else { return }
            let name = String(line.dropFirst(marker.count))
            if name.range(of: #"\A[A-Za-z_][A-Za-z0-9_.]{0,127}\z"#, options: .regularExpression) != nil { module = name }
        }
        guard status != 0 else { return nil }
        return L.build("Host update stopped. Check \(module) with /usr/bin/python3 in the selected engine.",
                       "Обновление хоста остановлено. Проверьте \(module) в выбранном движке через /usr/bin/python3.")
    }
}
