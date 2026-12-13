import Foundation
import Metal

/// Test the selected deployment target on the build Mac before the game shader split.
/// A failed local load is a warning: the user may be building for another Mac.
enum MetalBuildProbe {
    enum Outcome: Equatable {
        case skipped, cancelled, loaded(String), warning(String)
    }

    private struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
        init(_ text: String) { message = text }
    }

    private static let scene = """
    #include <metal_stdlib>
    using namespace metal;
    vertex float4 triangle(uint id [[vertex_id]]) {
        constexpr float2 corners[] = { {-1,-1}, {3,-1}, {-1,3} };
        return float4(corners[id], 0, 1);
    }
    fragment float4 scene(constant float& opacity [[buffer(0)]]) {
        return float4(0.25f, 0.5f, 0.75f, opacity);
    }
    """

    static func run(root: String, environment: [String:String], cancelled: @escaping () -> Bool,
                    execute: ([String], URL, [String:String], () -> Bool) throws -> String = xcrun,
                    load: (URL, String) throws -> Void = loadLibrary) -> Outcome {
        if cancelled() { return .cancelled }
        guard environment["MACNATIVE_NO_METAL"] != "1",
              let developer = environment["DEVELOPER_DIR"], !developer.isEmpty else { return .skipped }
        let file = URL(fileURLWithPath: root).appendingPathComponent("dm/mac/min_os.mk")
        guard let source = try? String(contentsOf: file, encoding: .utf8) else {
            return .warning(L.t("Cannot determine the macOS target. Check that dm/mac/min_os.mk exists and is readable as UTF-8.",
                                "Не удалось определить целевую версию macOS. Убедитесь, что файл dm/mac/min_os.mk существует и доступен для чтения в кодировке UTF-8."))
        }
        // Builder already reports malformed MACOS_MIN via EngineTarget.warning.
        guard let target = EngineTarget.minimum(in: source) else { return .skipped }
        let version = "\(target.majorVersion).\(target.minorVersion)" + (target.patchVersion > 0 ? ".\(target.patchVersion)" : "")
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("nt-metal-" + UUID().uuidString, isDirectory: true)
        var stage = "SDK"
        var sdk = "?"
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: dir) }
            // Only toolchain selection is needed here, never the game or extraction environment.
            var env = ["DEVELOPER_DIR": developer, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "TMPDIR": dir.path + "/"]
            env["TOOLCHAINS"] = environment["TOOLCHAINS"]
            func call(_ args: [String]) throws -> String {
                if cancelled() { throw CancellationError() }
                return try execute(["-sdk", "macosx"] + args, dir, env, cancelled)
            }
            let raw = try call(["--show-sdk-version"]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard raw.range(of: #"^[0-9]+(\.[0-9]+){0,2}$"#, options: .regularExpression) != nil,
                  let actual = EngineTarget.minimum(in: "MACOS_MIN := " + raw) else {
                throw Failure(L.t("Cannot determine the selected SDK.", "Не удалось определить выбранный SDK."))
            }
            sdk = raw
            guard (actual.majorVersion, actual.minorVersion) >= (target.majorVersion, target.minorVersion) else {
                throw Failure(L.t("Select a newer Xcode.", "Выберите более новый Xcode."))
            }
            stage = "metal"
            try scene.write(to: dir.appendingPathComponent("scene.metal"), atomically: true, encoding: .utf8)
            // Match dm/gfx/tools/dmsh_chain.py mac_metal().
            _ = try call(["metal", "-c", "-O1", "-mmacosx-version-min=" + version,
                          "-fpreserve-invariance", "-fwrapv", "-fmetal-math-mode=relaxed",
                          "scene.metal", "-o", "scene.air"])
            stage = "metallib"
            _ = try call(["metallib", "scene.air", "-o", "scene.metallib"])
            if cancelled() { return .cancelled }
            stage = "MTLDevice"
            try load(dir.appendingPathComponent("scene.metallib"), version)
            if cancelled() { return .cancelled }
            return .loaded(L.t("Metal test pipeline loaded on this Mac (target macOS \(version), SDK \(sdk)).",
                               "Пробный конвейер Metal загружен на этом Mac (цель macOS \(version), SDK \(sdk))."))
        } catch {
            if cancelled() || error is CancellationError { return .cancelled }
            let detail = String(error.localizedDescription.prefix(320))
            return .warning(L.t("Metal check failed at \(stage) (target macOS \(version), SDK \(sdk)). \(detail) The build will continue. Check Xcode and the destination Mac before compiling game shaders.",
                                "Сбой проверки Metal на этапе \(stage) (цель macOS \(version), SDK \(sdk)). \(detail) Сборка продолжится. Проверьте Xcode и версию macOS на целевом Mac."))
        }
    }

    static func loadLibrary(_ url: URL, target: String) throws {
        // A newer OS may accept a library compiled for a higher minimum.
        // Match every embedded AIR target before reporting compatibility.
        let bytes = try Data(contentsOf: url)
        let text = String(decoding: bytes, as: UTF8.self)
        let re = try NSRegularExpression(pattern: #"air64(?:_v[0-9]+)?-apple-macosx([0-9]+(?:\.[0-9]+){1,2})"#)
        let tags = re.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard let expected = EngineTarget.minimum(in: "MACOS_MIN := " + target),
              !tags.isEmpty, tags.allSatisfy({ tag in
                  guard let r = Range(tag.range(at: 1), in: text),
                        let actual = EngineTarget.minimum(in: "MACOS_MIN := " + text[r]) else { return false }
                  return !EngineTarget.unsupported(actual, expected) && !EngineTarget.unsupported(expected, actual)
              }) else {
            throw Failure(L.t("Cannot confirm macOS \(target) in the compiled library.",
                              "В собранной библиотеке не подтверждена цель macOS \(target)."))
        }
        guard let gpu = MTLCreateSystemDefaultDevice() else {
            throw Failure(L.t("Metal device unavailable.", "Устройство Metal недоступно."))
        }
        let lib = try gpu.makeLibrary(URL: url)
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = lib.makeFunction(name: "triangle")
        desc.fragmentFunction = lib.makeFunction(name: "scene")
        guard desc.vertexFunction != nil, desc.fragmentFunction != nil else {
            throw Failure(L.t("Missing test shaders.", "В библиотеке отсутствуют тестовые шейдеры."))
        }
        desc.colorAttachments[0].pixelFormat = .rgba8Unorm
        _ = try gpu.makeRenderPipelineState(descriptor: desc)
    }

    static func xcrun(_ args: [String], _ dir: URL, _ env: [String:String],
                      _ cancelled: () -> Bool) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        p.arguments = args
        p.environment = env
        p.currentDirectoryURL = dir
        p.standardInput = FileHandle.nullDevice
        // Files cannot block the compiler if it emits more than a pipe buffer.
        let out = dir.appendingPathComponent(UUID().uuidString)
        try Data().write(to: out)
        let handle = try FileHandle(forUpdating: out)
        defer { try? handle.close() }
        p.standardOutput = handle
        p.standardError = args.contains("--show-sdk-version") ? FileHandle.nullDevice : handle
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        try p.run()
        let deadline = DispatchTime.now() + 30
        while done.wait(timeout: .now() + .milliseconds(100)) != .success {
            if cancelled() || DispatchTime.now() >= deadline {
                if p.isRunning { p.terminate() }
                if done.wait(timeout: .now() + 1) != .success && p.isRunning {
                    p.interrupt()
                }
                throw Failure(L.t("Compiler timed out.", "Превышено время ожидания компилятора."))
            }
        }
        try handle.seek(toOffset: 0)
        let output = String(decoding: try handle.read(upToCount: 1024) ?? Data(), as: UTF8.self)
        guard p.terminationStatus == 0 else {
            let diagnostic = output.split(separator: "\n").first.map(String.init) ?? ""
            throw Failure("xcrun (\(p.terminationStatus)) \(diagnostic)")
        }
        return output
    }
}
