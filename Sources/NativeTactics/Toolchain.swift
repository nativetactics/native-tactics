import Foundation

/// nxnative uses Xcode’s offline compiler for shaders. MacNativeGames can defer compilation to first launch.
/// Builder selects Xcode per process without changing the system’s xcode-select setting.
struct MetalToolchain: Equatable {
    var developerDir: String?   // Xcode (or toolchain) whose `metal` runs
    var xcodeDir: String?       // an Xcode found (with or without the toolchain)
    var xcodeVersion: String?
    var compiler: String?
    var toolchains: String?
    var ok: Bool { developerDir != nil }
    var hasXcode: Bool { xcodeDir != nil }
    static let appStore = URL(string: "macappstore://apps.apple.com/app/id497799835")!

    var label: String {
        if ok { return "Metal: " + (xcodeVersion.map { "Xcode \($0)" } ?? "OK") }
        return hasXcode ? L.t("Metal: toolchain not installed", "Metal: нет Metal Toolchain") : L.t("Metal: no Xcode", "Metal: нет Xcode")
    }
    func detail(for engineID: String?) -> String {
        if ok { return L.t("Shaders are compiled into the app at build time (\(compiler ?? "")).", "Шейдеры компилируются в приложение при сборке (\(compiler ?? ""))." ) }
        let nx = L.t("nxnative requires Xcode’s Metal Toolchain to compile game shaders.",
                     "Для компиляции шейдеров игры в nxnative нужен Metal Toolchain из Xcode.")
        let mac = L.t("MacNativeGames can continue without the toolchain. Compiling shaders may slow the first launch and the first launch after moving the app.",
                      "В MacNativeGames можно продолжить без Metal Toolchain. Компиляция шейдеров может замедлить первый запуск и повториться после переноса приложения.")
        switch engineID {
        case "nxnative": return nx
        case "macnativegames": return mac
        default: return nx + " " + mac
        }
    }

    /// Guard for `cached`: it is a multi-payload Optional of a struct with
    /// reference-counted String fields. An unsynchronized write from
    /// `detect(refresh:)` (background recheck) racing a read in WizardModel.init
    /// can tear the value; destroying that copy SIGSEGVs in `destroy for MetalToolchain`.
    private static let cacheLock = NSLock()
    private static var cachedStorage: MetalToolchain?
    static var cached: MetalToolchain? {
        get { cacheLock.lock(); defer { cacheLock.unlock() }; return cachedStorage }
        set { cacheLock.lock(); defer { cacheLock.unlock() }; cachedStorage = newValue }
    }

    /// Xcode developer folders to try: DEVELOPER_DIR, xcode-select's choice, /Applications and ~/Applications, Spotlight.
    static func candidates(_ env: [String:String]) -> [String] {
        let fm = FileManager.default
        var dirs: [String] = []
        if let d = env["MACNATIVE_METAL_DEVELOPER_DIR"] ?? env["DEVELOPER_DIR"] { dirs.append(d) }
        if let s = run(["/usr/bin/xcode-select", "-p"], environment: env)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty { dirs.append(s) }
        for root in ["/Applications", fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path] {
            for n in ((try? fm.contentsOfDirectory(atPath: root)) ?? []).sorted().reversed() where n.hasPrefix("Xcode") && n.hasSuffix(".app") {
                dirs.append("\(root)/\(n)/Contents/Developer")
            }
        }
        if let s = run(["/usr/bin/mdfind", "kMDItemCFBundleIdentifier == 'com.apple.dt.Xcode'"], environment: env) {
            dirs += s.split(separator: "\n").map { "\($0)/Contents/Developer" }
        }
        var seen = Set<String>(); return dirs.filter { seen.insert($0).inserted }
    }

    struct Selection {
        let version: String
        let toolchains: String?
    }

    static func detect(dirs: [String], probe: (String) -> Selection?) -> MetalToolchain {
        let fm = FileManager.default
        var t = MetalToolchain()
        for dir in dirs where fm.fileExists(atPath: dir) {
            let url = URL(fileURLWithPath: dir)
            let d = url.pathExtension == "app" ? url.appendingPathComponent("Contents/Developer").path : dir
            let app = URL(fileURLWithPath: d).deletingLastPathComponent().deletingLastPathComponent()
            let isXcode = app.pathExtension == "app"
            let xv = isXcode ? NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String : nil
            if isXcode && t.xcodeDir == nil { t.xcodeDir = d; t.xcodeVersion = xv }
            if let choice = probe(d) {
                t.developerDir = d
                t.compiler = choice.version
                t.toolchains = choice.toolchains
                if isXcode { t.xcodeDir = d; t.xcodeVersion = xv }
                return t
            }
        }
        return t
    }

    // xcrun uses TMPDIR for its lookup cache. Keep the build's lookup context
    // even when compiling a test shader in a private working directory.
    static func toolEnvironment(_ d: String, _ environment: [String:String]) -> [String:String] {
        var env = ["DEVELOPER_DIR": d, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        env["TOOLCHAINS"] = environment["TOOLCHAINS"]
        env["TMPDIR"] = environment["TMPDIR"]
        return env
    }

    static func probe(_ d: String, environment: [String:String],
                      execute: ([String], [String:String]) -> String? = run) -> Selection? {
        guard environment["MACNATIVE_NO_METAL"] != "1" else { return nil }
        var env = toolEnvironment(d, environment)
        func call(_ args: String...) -> String? {
            execute(["/usr/bin/xcrun", "-sdk", "macosx"] + args, env)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func tool(_ name: String) -> String? {
            guard let path = call("--find", name), path.hasPrefix("/"),
                  FileManager.default.isExecutableFile(atPath: path),
                  (try? URL(fileURLWithPath: path).resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
            else { return nil }
            return URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        }
        func verify(_ metal: String?, _ linker: String?) -> Selection? {
            guard metal != nil, linker != nil,
                  let version = call("metal", "--version")?.split(separator: "\n").first,
                  let linkVersion = call("metallib", "--version"), !linkVersion.isEmpty else { return nil }
            return Selection(version: String(version), toolchains: env["TOOLCHAINS"])
        }

        let compiler = tool("metal"), linker = tool("metallib")
        if let normal = verify(compiler, linker) { return normal }
        // Metal is a global alias. Only trust it if this Xcode independently
        // selected the same linker, including when its default compiler is a stub.
        guard env["TOOLCHAINS"] == nil, let linker else { return nil }
        env["TOOLCHAINS"] = "Metal"
        let platform = URL(fileURLWithPath: d).appendingPathComponent("Platforms/MacOSX.platform")
        guard let path = call("--show-sdk-platform-path"),
              URL(fileURLWithPath: path).resolvingSymlinksInPath().path == platform.resolvingSymlinksInPath().path,
              tool("metallib") == linker, let metal = tool("metal"),
              (metal as NSString).deletingLastPathComponent == (linker as NSString).deletingLastPathComponent
        else { return nil }
        return verify(metal, linker)
    }

    static func resolve(_ env: [String:String]) -> MetalToolchain {
        guard env["MACNATIVE_NO_METAL"] != "1" else { return MetalToolchain() }
        return detect(dirs: candidates(env)) { probe($0, environment: env) }
    }

    static func detect(refresh: Bool = false) -> MetalToolchain {
        if let c = cached, !refresh { return c }
        let t = resolve(ProcessInfo.processInfo.environment)
        cached = t
        return t
    }

    static func configureBuild(_ env: inout [String:String], nxNative: Bool,
                               select: ([String:String]) -> MetalToolchain = resolve) {
        // Recheck the effective build overrides instead of reusing the wizard's cache.
        let choice = select(env)
        guard let d = choice.developerDir else {
            env["MACNATIVE_NO_METAL"] = "1"
            return
        }
        env[nxNative ? "DEVELOPER_DIR" : "MACNATIVE_METAL_DEVELOPER_DIR"] = d
        if let selected = choice.toolchains { env["TOOLCHAINS"] = selected }
    }

    /// `DEVELOPER_DIR=<xcode> xcodebuild -downloadComponent MetalToolchain`; onLine gets each output line and a 0…1
    /// progress when the line carries a percentage. Returns the exit status (Xcode's licence must be accepted first).
    static func install(xcode: String, process: Process = Process(), onLine: @escaping (String, Double?) -> Void) -> Int32 {
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcodebuild")
        process.arguments = ["-downloadComponent", "MetalToolchain"]
        var e = ProcessInfo.processInfo.environment; e["DEVELOPER_DIR"] = xcode; process.environment = e
        let pipe = Pipe(); process.standardOutput = pipe; process.standardError = pipe
        var buf = Data()
        pipe.fileHandleForReading.readabilityHandler = { h in
            buf += h.availableData
            while let i = buf.firstIndex(where: { $0 == 10 || $0 == 13 }) {
                let line = String(decoding: buf[buf.startIndex..<i], as: UTF8.self).trimmingCharacters(in: .whitespaces)
                buf = Data(buf[(i + 1)...])
                if !line.isEmpty { onLine(line, percent(line)) }
            }
        }
        do { try process.run() } catch { onLine("ERROR: \(error.localizedDescription)", nil); return 127 }
        process.waitUntilExit()
        pipe.fileHandleForReading.readabilityHandler = nil
        return process.terminationStatus
    }
    static func percent(_ line: String) -> Double? {
        guard let r = line.range(of: #"([0-9]+(\.[0-9]+)?)\s*%"#, options: .regularExpression) else { return nil }
        return Double(line[r].filter { $0.isNumber || $0 == "." }).map { min(1, $0 / 100) }
    }

    static func run(_ a: [String], environment: [String:String]) -> String? {
        let p = Process(); p.executableURL = URL(fileURLWithPath: a[0]); p.arguments = Array(a.dropFirst())
        p.environment = environment
        let o = Pipe(); p.standardOutput = o; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let d = o.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        return p.terminationStatus == 0 ? String(data: d, encoding: .utf8) : nil
    }
}

/// xcodebuild can leave the component download indeterminate for several minutes.
/// Delayed events are scoped to one download, even if a later attempt is running.
struct MetalDownloadWatch {
    static let delay: TimeInterval = 60
    private var attempt: UUID?
    private var deadline: TimeInterval?
    private(set) var showNotice = false

    mutating func begin(now: TimeInterval) -> UUID {
        let id = UUID()
        attempt = id
        deadline = now + Self.delay
        showNotice = false
        return id
    }

    mutating func check(_ id: UUID, now: TimeInterval) {
        guard id == attempt, let deadline, now >= deadline else { return }
        showNotice = true
    }

    mutating func progress(_ id: UUID, percent: Double?) -> Bool {
        guard id == attempt else { return false }
        if percent != nil { deadline = nil; showNotice = false }
        return true
    }

    mutating func end(_ id: UUID) {
        guard id == attempt else { return }
        attempt = nil
        deadline = nil
        showNotice = false
    }
}
