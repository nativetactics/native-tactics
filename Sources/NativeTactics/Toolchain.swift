import Foundation

/// Environment check: Apple's offline Metal compiler (Xcode + its optional "Metal Toolchain" component). Neither can be
/// shipped with Switch to Mac (Apple's licence), so the user installs them. With them, builds compile the game's shaders
/// into the app (first start and a moved app need no compile); without them the build still works and the game compiles
/// its shaders on this Mac at first start. Built game apps never need Xcode or the toolchain.
/// The system's xcode-select is never changed: the found Xcode is passed to the build as MACNATIVE_METAL_DEVELOPER_DIR,
/// which the engine uses as DEVELOPER_DIR for the Metal steps only.
struct MetalToolchain: Equatable {
    var developerDir: String?   // Xcode (or toolchain) whose `metal` runs
    var xcodeDir: String?       // an Xcode found (with or without the toolchain)
    var xcodeVersion: String?
    var compiler: String?
    var ok: Bool { developerDir != nil }
    var hasXcode: Bool { xcodeDir != nil }
    static let appStore = URL(string: "macappstore://apps.apple.com/app/id497799835")!

    var label: String {
        if ok { return "Metal: " + (xcodeVersion.map { "Xcode \($0)" } ?? "OK") }
        return hasXcode ? L.t("Metal: toolchain not installed", "Metal: нет Metal Toolchain") : L.t("Metal: no Xcode", "Metal: нет Xcode")
    }
    var detail: String {
        if ok { return L.t("Shaders are compiled into the app at build time (\(compiler ?? "")).", "Шейдеры компилируются в приложение при сборке (\(compiler ?? ""))." ) }
        return L.t("The game still builds and runs, but its first start is slower: the shaders are compiled on this Mac (again after moving the app).",
                   "Игра всё равно соберётся и запустится, но первый запуск будет медленнее: шейдеры компилируются на этом Mac (и снова после перемещения приложения).")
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
    static func candidates() -> [String] {
        let env = ProcessInfo.processInfo.environment, fm = FileManager.default
        var dirs: [String] = []
        if let d = env["MACNATIVE_METAL_DEVELOPER_DIR"] ?? env["DEVELOPER_DIR"] { dirs.append(d) }
        if let s = run(["/usr/bin/xcode-select", "-p"], dev: nil)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty { dirs.append(s) }
        for root in ["/Applications", fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path] {
            for n in ((try? fm.contentsOfDirectory(atPath: root)) ?? []).sorted().reversed() where n.hasPrefix("Xcode") && n.hasSuffix(".app") {
                dirs.append("\(root)/\(n)/Contents/Developer")
            }
        }
        if let s = run(["/usr/bin/mdfind", "kMDItemCFBundleIdentifier == 'com.apple.dt.Xcode'"], dev: nil) {
            dirs += s.split(separator: "\n").map { "\($0)/Contents/Developer" }
        }
        var seen = Set<String>(); return dirs.filter { seen.insert($0).inserted }
    }

    /// `probe(dir)` returns the compiler's version line when `DEVELOPER_DIR=dir xcrun metal --version` works.
    static func detect(dirs: [String], probe: (String) -> String?) -> MetalToolchain {
        let fm = FileManager.default
        var t = MetalToolchain()
        for d in dirs where fm.fileExists(atPath: d) {
            let app = URL(fileURLWithPath: d).deletingLastPathComponent().deletingLastPathComponent()
            let isXcode = app.pathExtension == "app"
            let xv = isXcode ? NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String : nil
            if isXcode && t.xcodeDir == nil { t.xcodeDir = d; t.xcodeVersion = xv }
            if let v = probe(d) {
                t.developerDir = d; t.compiler = v
                if isXcode { t.xcodeDir = d; t.xcodeVersion = xv }
                return t
            }
        }
        return t
    }
    static func probe(_ d: String) -> String? {
        guard let metal = run(["/usr/bin/xcrun", "--find", "metal"], dev: d)?.trimmingCharacters(in: .whitespacesAndNewlines), !metal.isEmpty else { return nil }
        return run([metal, "--version"], dev: d)?.split(separator: "\n").first.map(String.init)
    }
    static func detect(refresh: Bool = false) -> MetalToolchain {
        if let c = cached, !refresh { return c }
        let t = ProcessInfo.processInfo.environment["MACNATIVE_NO_METAL"] == "1" ? MetalToolchain() : detect(dirs: candidates(), probe: probe)
        cached = t
        return t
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

    static func run(_ a: [String], dev: String?) -> String? {
        let p = Process(); p.executableURL = URL(fileURLWithPath: a[0]); p.arguments = Array(a.dropFirst())
        var e = ProcessInfo.processInfo.environment; if let dev { e["DEVELOPER_DIR"] = dev }; p.environment = e
        let o = Pipe(); p.standardOutput = o; p.standardError = Pipe()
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
