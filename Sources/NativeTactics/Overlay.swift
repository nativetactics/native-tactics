import Foundation
import Darwin

/// Small subprocess helper: streams merged stdout/stderr line by line, returns the exit status.
enum Sh {
    @discardableResult
    static func run(_ argv: [String], env: [String: String]? = nil, cwd: String? = nil, onLine: ((String) -> Void)? = nil) -> Int32 {
        let p = Process(); p.executableURL = URL(fileURLWithPath: argv[0]); p.arguments = Array(argv.dropFirst())
        if let env { p.environment = env }
        if let cwd { p.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
        do { try p.run() } catch { onLine?("ERROR: \(argv[0]): \(error.localizedDescription)"); return 127 }
        // Capture every line for Git and Python probes. Limit only the drain after the
        // leader exits: a helper can inherit the pipe and leave it open indefinitely.
        let reader = pipe.fileHandleForReading
        var output = pollfd(fd: reader.fileDescriptor, events: Int16(POLLIN), revents: 0)
        var bytes = [UInt8](repeating: 0, count: 64 * 1024)
        var d = Data()
        var deadline: DispatchTime?
        while true {
            if deadline == nil && !p.isRunning { deadline = .now() + .seconds(1) }
            if let deadline, DispatchTime.now() >= deadline { break }
            let ready = poll(&output, 1, 100)
            if ready == 0 { continue }
            if ready < 0 && errno == EINTR { continue }
            guard ready > 0, output.revents & Int16(POLLIN | POLLHUP) != 0 else { break }
            let count = read(output.fd, &bytes, bytes.count)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { break }
            if onLine != nil { d.append(bytes, count: count) }
        }
        try? reader.close()
        p.waitUntilExit()
        for l in String(decoding: d, as: UTF8.self).split(separator: "\n") { onLine?(String(l)) }
        return p.terminationStatus
    }
    static func ok(_ argv: [String]) -> Bool { FileManager.default.isExecutableFile(atPath: argv[0]) && run(argv) == 0 }
}

/// Python for the wizard itself (inspection, RomFS patches). The engine checkout's own .venv may point at a removed
/// interpreter (Homebrew python3.14 → 3.15), so the wizard keeps a managed venv in Application Support and rebuilds it
/// when it no longer starts. Never touches the engine checkout.
enum PythonEnv {
    static let dirs = ["/opt/homebrew/bin", "/usr/local/bin", "/Library/Frameworks/Python.framework/Versions/Current/bin"]
    /// python3.15 / python3.14 (or PATH / engine venv) with compression.zstd (the SDF/RomFS tools read zstd with the standard library).
    static var base: String? {
        if let c = cachedBase?.current { return c }
        var searchDirs = dirs
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for d in pathEnv.split(separator: ":").map(String.init) where !d.isEmpty && !searchDirs.contains(d) {
                searchDirs.append(d)
            }
        }
        for v in ["python3.15", "python3.14", "python3"] { for d in searchDirs {
            let p = (d as NSString).appendingPathComponent(v)
            if Sh.ok([p, "-c", "import compression.zstd"]) { cachedBase = Interpreter(p); return p }
        } }
        return nil
    }
    /// Recheck a cached Python when Homebrew moves it, replaces it at the
    /// same path, or removes execute permission. Preserve the venv entry path.
    struct Interpreter {
        let path: String
        private let device: dev_t
        private let inode: ino_t
        private let changed: timespec
        init?(_ path: String) {
            var st = stat()
            guard stat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG,
                  FileManager.default.isExecutableFile(atPath: path) else { return nil }
            self.path = path
            device = st.st_dev
            inode = st.st_ino
            changed = st.st_ctimespec
        }
        var current: String? {
            guard let actual = Interpreter(path), inode == actual.inode, device == actual.device,
                  changed.tv_sec == actual.changed.tv_sec, changed.tv_nsec == actual.changed.tv_nsec else { return nil }
            return path
        }
    }

    private static var cachedBase: Interpreter?
    private static var cachedInspector: Interpreter?
    static var lastInspectorHint: String?
    static var venv: URL { Paths.localSub("python").appendingPathComponent("venv") }
    static func healthy(_ py: String, imports: String = "cryptography, compression.zstd") -> Bool { Sh.ok([py, "-c", "import \(imports)"]) }

    /// Keep the shared Python installation available across engine switches. A custom
    /// checkout still searches only itself and its immediate parent.
    static func engineVenvRoots(_ engine: URL, managedBase: URL = EngineLocator.baseRoot) -> [URL] {
        let parent = engine.deletingLastPathComponent()
        var directories = [engine, parent]
        if EngineKitStore.owns(engine, base: managedBase),
           EngineKitStore.kitID(for: parent, base: managedBase) != nil {
            directories.append(managedBase)
        }
        return directories.flatMap { [$0.appendingPathComponent(".venv"), $0.appendingPathComponent("venv")] }
    }

    static func inspectionPaths(_ root: URL) -> [String] {
        engineVenvRoots(root).flatMap { env in
            ["bin/python3", "bin/python"].map { env.appendingPathComponent($0).standardizedFileURL.path }
        }
    }

    /// Use the checkout or workspace venv before falling back to PATH. Keep the venv invocation path intact.
    static func nxNative(configured: String, enginePath: String, work: String, env: [String: String], needsNSZ: Bool) -> String? {
        try? requireNxNative(configured: configured, enginePath: enginePath, work: work, env: env, needsNSZ: needsNSZ)
    }

    static func requireNxNative(configured: String, enginePath: String, work: String?,
                                env: [String: String], needsNSZ: Bool) throws -> String {
        let engine = URL(fileURLWithPath: enginePath, isDirectory: true).standardizedFileURL
        let roots = engineVenvRoots(engine).map(\.path)
            + [env["VIRTUAL_ENV"], work.map { URL(fileURLWithPath: $0).appendingPathComponent("venv").path }].compactMap { $0 }
        let venvPaths = roots.filter { $0.hasPrefix("/") }.flatMap { root in
            ["bin/python3", "bin/python"].map { (root as NSString).appendingPathComponent($0) }
        }
        let configuredPaths: [String]
        if configured.hasPrefix("/") {
            configuredPaths = [configured]
        } else if configured.contains("/") {
            configuredPaths = [engine.appendingPathComponent(configured).standardizedFileURL.path]
        } else {
            configuredPaths = (env["PATH"] ?? "").split(separator: ":").map { dir in
                let folder = URL(fileURLWithPath: String(dir), isDirectory: true, relativeTo: engine)
                return folder.appendingPathComponent(configured).standardizedFileURL.path
            }
        }
        let candidates = configured == "python3" ? venvPaths + configuredPaths : configuredPaths + venvPaths
        var tried = Set<String>()
        var closest: (path: String, missing: [String])?
        for python in candidates where tried.insert(python).inserted {
            guard FileManager.default.isExecutableFile(atPath: python) else { continue }
            var probeEnv = env
            // Builder prepends the chosen interpreter's bin for subprocesses too.
            let bin = (python as NSString).deletingLastPathComponent
            probeEnv["PATH"] = bin + (env["PATH"].map { ":" + $0 } ?? "")
            guard let missing = buildRequirements(python: python, engine: engine, env: probeEnv, needsNSZ: needsNSZ) else { continue }
            if missing.isEmpty { return python }
            if closest == nil || missing.count < closest!.missing.count {
                closest = (python, missing)
            }
        }
        if let closest {
            let modules = closest.missing.joined(separator: ", ")
            throw BuildError.message(L.build(
                "Python requirements not met in \(closest.path). Check \(modules) or use Settings → Engines → Check build Python → Install build modules.",
                "Окружение \(closest.path) не готово к сборке. Проверьте \(modules) или выберите Настройки → Движки → Проверить Python для сборки → Установить модули для сборки."))
        }
        throw BuildError.message(L.build("Install Python 3.14 and use Settings → Engines → Check build Python → Install build modules.",
                                         "Установите Python 3.14 и выберите Настройки → Движки → Проверить Python для сборки → Установить модули для сборки."))
    }

    /// Managed venv with cryptography (pinned in tools/requirements-inspect.txt); created or rebuilt on demand.
    /// Also reuses a healthy engine `.venv` before trying to bootstrap a new venv via pip.
    static func inspector(onLine: ((String) -> Void)? = nil) -> String? {
        if let c = cachedInspector?.current { return c }
        let py = venv.appendingPathComponent("bin/python").path
        if healthy(py) { cachedInspector = Interpreter(py); return py }
        for e in EngineRegistry.shared.engines where e.available {
            let root = URL(fileURLWithPath: e.path, isDirectory: true)
            for cand in inspectionPaths(root) {
                if FileManager.default.isExecutableFile(atPath: cand), healthy(cand) {
                    cachedInspector = Interpreter(cand); return cand
                }
            }
        }
        guard let b = base else {
            let msg = "python: no python3.15/3.14 with compression.zstd (brew install python@3.15)"
            lastInspectorHint = msg
            onLine?(msg)
            return nil
        }
        lastInspectorHint = nil
        onLine?("python: (re)creating \(venv.path) from \(b)")
        guard Sh.run([b, "-m", "venv", "--clear", venv.path], onLine: { lastInspectorHint = $0; onLine?($0) }) == 0 else { return nil }
        let req = Paths.resources.appendingPathComponent("tools/requirements-inspect.txt").path
        guard Sh.run([py, "-m", "pip", "install", "--disable-pip-version-check", "-q", "-r", req], onLine: { lastInspectorHint = $0; onLine?($0) }) == 0, healthy(py) else { return nil }
        lastInspectorHint = nil
        cachedInspector = Interpreter(py); return py
    }

    /// MacNativeGames uses --clear when the interpreter disappears. Refuse an
    /// unfamiliar work tree and preserve an identified broken environment.
    /// nxnative selects its own Python, so it must never repair this folder.
    static func prepareWorkVenv(_ work: String, engineID: String?, onLine: ((String) -> Void)? = nil) throws {
        guard engineID == "macnativegames" else { return }
        let fm = FileManager.default
        let root = URL(fileURLWithPath: work, isDirectory: true)
        let v = root.appendingPathComponent("venv", isDirectory: true)
        let tree = root.appendingPathComponent("totk", isDirectory: true)
        let link = tree.appendingPathComponent(".venv")
        let previous = root.appendingPathComponent("venv.previous")
        let refuse = BuildError.message(L.t("Cannot safely repair Python in \(work). Choose another working folder.",
                                           "Невозможно безопасно восстановить Python в \(work). Выберите другую рабочую папку."))
        func kind(_ url: URL) throws -> mode_t? {
            var st = stat()
            if lstat(url.path, &st) == 0 { return st.st_mode & S_IFMT }
            if errno == ENOENT { return nil }
            throw refuse
        }
        // The legacy builder also synchronizes these folders with rsync --delete.
        // Never start in an unrecognized populated tree or through a linked folder.
        var populated = false
        for folder in ["totk", "botw", "pokopia", "dkb", "totk2", "botw2"] {
            let url = root.appendingPathComponent(folder)
            if let t = try kind(url) {
                guard t == S_IFDIR else { throw refuse }
                if try !fm.contentsOfDirectory(atPath: url.path).isEmpty { populated = true }
            }
        }
        let cfg = v.appendingPathComponent("pyvenv.cfg")
        let log = root.appendingPathComponent("logs/venv.log")
        if let t = try kind(v), t != S_IFDIR { throw refuse }
        if let t = try kind(log.deletingLastPathComponent()), t != S_IFDIR { throw refuse }
        let hasLog = try kind(log) == S_IFREG
        let hasConfig = try kind(cfg) == S_IFREG
        let hasLink = try kind(link) != nil
        func created(_ directory: URL, for destination: String) throws -> Bool {
            let file = directory.appendingPathComponent("pyvenv.cfg")
            guard try kind(directory) == S_IFDIR, try kind(file) == S_IFREG,
                  let config = try? String(contentsOf: file, encoding: .utf8) else { return false }
            // Stale logs and links can outlive a replaced environment. Python
            // 3.14 records one creation command including the absolute target.
            let commands = config.split(whereSeparator: \.isNewline).filter { $0.hasPrefix("command = ") }
            guard commands.count == 1, let command = commands.first, command.hasPrefix("command = /") else { return false }
            // Builds predating --clear used the plain venv command and wrote venv.log.
            return command.hasSuffix(" -m venv --clear \(destination)")
                || (hasLog && command.hasSuffix(" -m venv \(destination)"))
        }
        func createdForWork(_ directory: URL) throws -> Bool {
            // Resolve the parent because venv may already have moved to venv.previous.
            let resolved = root.resolvingSymlinksInPath().appendingPathComponent("venv").path
            return try created(directory, for: resolved) || (resolved != v.path && created(directory, for: v.path))
        }
        var relocated = false
        if hasLink {
            guard let target = try? fm.destinationOfSymbolicLink(atPath: link.path) else { throw refuse }
            let prior = URL(fileURLWithPath: target, relativeTo: tree).standardizedFileURL
            if prior.resolvingSymlinksInPath().path != v.resolvingSymlinksInPath().path {
                // A moved work folder retains the absolute link and the command in pyvenv.cfg.
                guard hasLog, target.hasPrefix("/"), prior.lastPathComponent == "venv" else { throw refuse }
                relocated = try created(v, for: target)
                if !relocated {
                    // A retry can see the old absolute link after the move and
                    // before the builder has created or linked the replacement.
                    guard try created(previous, for: target) else { throw refuse }
                }
            }
        } else if populated || hasConfig {
            guard hasLog, try kind(tree.appendingPathComponent("requirements.txt")) == S_IFREG else { throw refuse }
            if !hasConfig {
                // A legacy build can stop after saving venv but before creating its replacement.
                guard try kind(v) == nil, try createdForWork(previous) else { throw refuse }
                if let bin = try kind(previous.appendingPathComponent("bin")), bin != S_IFDIR { throw refuse }
                return
            }
        }
        guard let t = try kind(v) else { return }
        guard t == S_IFDIR, hasConfig else { throw refuse }
        if !relocated, try !createdForWork(v) { throw refuse }
        if let bin = try kind(v.appendingPathComponent("bin")), bin != S_IFDIR { throw refuse }
        let py = v.appendingPathComponent("bin/python")
        if !relocated && Sh.ok([py.path, "-c", "import sys"]) { return }
        // Only a workspace with matching creation and build evidence can be moved.
        // Never replace an earlier recovery copy, even a dangling symlink.
        guard (hasLink || hasLog), try kind(previous) == nil else { throw refuse }
        try fm.moveItem(at: v, to: previous)
        onLine?(L.t("Saved the previous Python environment in \(previous.path).",
                    "Предыдущее окружение Python сохранено в \(previous.path)."))
    }
}

/// Profile app_overlay: title-specific runtime/engine files and RomFS patches on top of the generic engine build.
enum ProfileOverlay {
    static let heavy = ["extracted", "rewritten", "build", "analysis", ".venv", "tooling", "user-data"]

    // Keep in sync with nt-host/apply_nt_host.py. The engine sources and the
    // profile layer are code, never the explicit user-supplied game inputs.
    static let sourceExcludes = ["keys","nsp","nsz","xci","xcz","nca","ncz","tik","nup"].map { ext in
        "--exclude=*." + ext.map { "[\($0)\($0.uppercased())]" }.joined()
    }

    static func sourceCommand(from src: String, to dst: URL, overlay: Bool) -> [String] {
        // -a preserves links as links. Never follow them or delete excluded inputs.
        var args = ["/usr/bin/rsync", "-a", "--exclude=.DS_Store", "--exclude=.git", "--exclude=__pycache__"] + sourceExcludes
        if !overlay {
            args.append("--delete")
            for h in heavy { args.append("--exclude=/games/*/\(h)") }
        }
        return args + [src + "/", dst.path + "/"]
    }

    /// Copy of the engine checkout without game data/build output, with the profile's engine_overlay on top.
    static func derivedEngine(_ e: EngineManifest, checkout: String, profile: GameProfile, profileDir: URL, onLine: @escaping (String) -> Void) throws -> String? {
        guard let rel = profile.app_overlay?.engine_overlay else { return nil }
        let overlay = profileDir.appendingPathComponent(rel)
        guard FileManager.default.fileExists(atPath: overlay.path) else { throw BuildError.message("engine overlay missing: \(overlay.path)") }
        let dst = Paths.sub("engines-src").appendingPathComponent("\(e.id)-\(profile.title_id.uppercased())")
        let args = sourceCommand(from: checkout, to: dst, overlay: false)
        onLine(L.t("derived engine: \(checkout) + \(overlay.path) → \(dst.path)", "производный движок: \(checkout) + \(overlay.path) → \(dst.path)"))
        guard Sh.run(args, onLine: onLine) == 0 else { throw BuildError.message("rsync engine → \(dst.path) failed") }
        guard Sh.run(sourceCommand(from: overlay.path, to: dst, overlay: true), onLine: onLine) == 0 else {
            throw BuildError.message("rsync overlay → \(dst.path) failed")
        }
        var head = ""
        Sh.run(["/usr/bin/git", "-C", checkout, "rev-parse", "HEAD"]) { head = $0 }
        if let want = profile.app_overlay?.engine_base_commit, !head.isEmpty, head != want {
            onLine(L.t("WARNING: engine is at \(head.prefix(12)), the profile overlay was made for \(want.prefix(12))",
                       "ВНИМАНИЕ: движок на \(head.prefix(12)), оверлей профиля сделан для \(want.prefix(12))"))
        }
        let stamp: [String: String] = ["engine": checkout, "engine_head": head, "overlay": overlay.path, "made": ISO8601DateFormatter().string(from: Date())]
        if let d = try? JSONSerialization.data(withJSONObject: stamp, options: [.prettyPrinted, .sortedKeys]) {
            try? d.write(to: dst.appendingPathComponent(".switchtomac-derived.json"))
        }
        return dst.path
    }

    /// After the engine built and signed the staging app: apply RomFS patches and Info.plist keys, re-sign, verify,
    /// and run the app's own --check. Returns an error message, nil on success.
    static func postBuild(app: String, profile: GameProfile, profileDir: URL, onLine: @escaping (String) -> Void) -> String? {
        guard let ov = profile.app_overlay, ov.romfs_patches?.isEmpty == false || ov.info_plist?.isEmpty == false else { return nil }
        let res = (app as NSString).appendingPathComponent("Contents/Resources/totk")
        let fm = FileManager.default
        let resURL = URL(fileURLWithPath: res, isDirectory: true).standardizedFileURL
        let resPrefix = resURL.path.hasSuffix("/") ? resURL.path : resURL.path + "/"
        for p in ov.romfs_patches ?? [] {
            guard let py = PythonEnv.base ?? (Sh.ok(["/usr/bin/python3", "-V"]) ? "/usr/bin/python3" : nil) else { return "no python for romfs_patch.py" }
            let outURL = resURL.appendingPathComponent(p.into).standardizedFileURL
            guard !p.into.hasPrefix("/"), outURL.path.hasPrefix(resPrefix) else {
                return "RomFS patch \(p.patch) target escapes build directory: \(p.into)"
            }
            let out = outURL.path
            let staged = out + ".partial-\(UUID().uuidString)"
            try? fm.removeItem(atPath: staged)
            onLine(L.t("RomFS patch \(p.patch) → \(p.into)", "RomFS-патч \(p.patch) → \(p.into)"))
            let tool = Paths.resources.appendingPathComponent("tools/romfs_patch.py").path
            if Sh.run([py, tool, "apply", "--patch", profileDir.appendingPathComponent(p.patch).path,
                       "--romfs", (res as NSString).appendingPathComponent(p.romfs), "--out", staged], onLine: onLine) != 0 {
                try? fm.removeItem(atPath: staged)
                return L.t("RomFS patch \(p.patch) failed (is this the same game version?)", "RomFS-патч \(p.patch) не применился (та же версия игры?)")
            }
            try? fm.removeItem(atPath: out)
            do {
                try fm.moveItem(atPath: staged, toPath: out)
            } catch {
                try? fm.removeItem(atPath: staged)
                return "RomFS patch \(p.patch) install failed: \(error.localizedDescription)"
            }
        }
        let plistURL = URL(fileURLWithPath: app).appendingPathComponent("Contents/Info.plist")
        if let keys = ov.info_plist, !keys.isEmpty {
            guard let d = try? Data(contentsOf: plistURL),
                  var info = (try? PropertyListSerialization.propertyList(from: d, format: nil)) as? [String: Any] else { return "Info.plist unreadable" }
            for (k, v) in keys { info[k] = v }
            guard let out = try? PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0), (try? out.write(to: plistURL)) != nil else { return "Info.plist write failed" }
            onLine("Info.plist: " + keys.keys.sorted().joined(separator: ", "))
        }
        if Sh.run(["/usr/bin/codesign", "--force", "--sign", "-", app], onLine: onLine) != 0 { return "codesign failed" }
        if Sh.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", app], onLine: onLine) != 0 { return "codesign --verify failed" }
        onLine("codesign: re-signed and verified (deep, strict)")
        let exe = (try? PropertyListSerialization.propertyList(from: Data(contentsOf: plistURL), format: nil) as? [String: Any])?["CFBundleExecutable"] as? String ?? "TOTK"
        let launcher = (app as NSString).appendingPathComponent("Contents/MacOS/\(exe)")
        if Sh.run([launcher, "--check"], onLine: onLine) != 0 { return "\(exe) --check failed after the profile overlay" }
        return nil
    }
}
