import XCTest
@testable import NativeTactics

final class MetalSelectionTests: XCTestCase {
    let dev = "/Test Xcode.app/Contents/Developer"
    var attempts: [String] = []
    var normal = false
    var compiler = "/usr/bin/true"
    var linker = "/usr/bin/false"
    var platform: String?
    var linkOK = true

    func select(_ env: [String:String] = [:]) -> MetalToolchain.Selection? {
        MetalToolchain.probe(dev, environment: env) { args, vars in
            XCTAssertEqual(vars["DEVELOPER_DIR"], self.dev)
            XCTAssertEqual(Array(args.prefix(3)), ["/usr/bin/xcrun", "-sdk", "macosx"])
            let name = vars["TOOLCHAINS"] ?? "default"
            switch Array(args.dropFirst(3)) {
            case ["--find", "metal"]: return self.compiler
            case ["--find", "metallib"]: return name == "Metal" ? self.linker : "/usr/bin/false"
            case ["--show-sdk-platform-path"]: return self.platform ?? self.dev + "/Platforms/MacOSX.platform"
            case ["metal", "--version"]:
                self.attempts.append(name)
                return self.normal || name == "Metal" ? "Apple metal version test\nTarget: test" : nil
            case ["metallib", "--version"]: return self.linkOK ? "AIR-LLD test" : nil
            default: XCTFail("Unexpected xcrun arguments"); return nil
            }
        }
    }

    func testDefaultAndExplicitSelection() {
        normal = true
        XCTAssertEqual(select()?.version, "Apple metal version test")
        XCTAssertEqual(select(["TOOLCHAINS":"Custom"])?.toolchains, "Custom")
        normal = false
        XCTAssertNil(select(["TOOLCHAINS":"Custom"]))
        XCTAssertNil(select(["TOOLCHAINS":""]))
        XCTAssertNil(select(["MACNATIVE_NO_METAL":"1"]))
        XCTAssertEqual(attempts, ["default", "Custom", "Custom", ""])
    }

    func testDisabledBuildPreservesUserSelection() {
        var env = ["TOOLCHAINS":"Custom", "MACNATIVE_NO_METAL":"1"]
        let original = env
        MetalToolchain.configureBuild(&env, nxNative: true)
        XCTAssertEqual(env, original)
    }

    func testExecutableSymlink() throws {
        let link = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "/usr/bin/true")
        defer { try? FileManager.default.removeItem(at: link) }
        compiler = link.path
        XCTAssertEqual(select()?.toolchains, "Metal")
    }

    func testRejectMismatchAndUnusableTools() {
        platform = "/other/Platforms/MacOSX.platform"
        XCTAssertNil(select())
        platform = nil
        linker = "/usr/bin/env"
        XCTAssertNil(select())
        linker = "/usr/bin/false"
        compiler = "/bin/sh"
        XCTAssertNil(select())
        compiler = "/etc/hosts"
        XCTAssertNil(select())
        compiler = "/usr/bin/true"
        linkOK = false
        XCTAssertNil(select())
    }

    func testFallbackReachesBuildAndShaderProbe() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let mac = root.appendingPathComponent("dm/mac")
        try FileManager.default.createDirectory(at: mac, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "MACOS_MIN := 14.0".write(to: mac.appendingPathComponent("min_os.mk"), atomically: true, encoding: .utf8)
        let choice = MetalToolchain.detect(dirs: [root.path]) { _ in self.select() }
        XCTAssertEqual(attempts, ["default", "Metal"])
        var env = ["TMPDIR":root.path]
        MetalToolchain.configureBuild(&env, nxNative: true) { _ in choice }
        XCTAssertEqual(env, ["TMPDIR":root.path, "DEVELOPER_DIR":root.path, "TOOLCHAINS":"Metal"])
        let result = MetalBuildProbe.run(root: root.path, environment: env, cancelled: { false },
            execute: { _, _, vars, _ in
                XCTAssertEqual(vars["TMPDIR"], root.path)
                XCTAssertEqual(vars["TOOLCHAINS"], "Metal")
                XCTAssertEqual(vars["DEVELOPER_DIR"], root.path)
                return "15.0"
            }, load: { _, _ in })
        guard case .loaded = result else { return XCTFail("Shader probe failed") }
        var legacy = ["DEVELOPER_DIR":"original"]
        MetalToolchain.configureBuild(&legacy, nxNative: false) { _ in choice }
        XCTAssertEqual(legacy["DEVELOPER_DIR"], "original")
        XCTAssertEqual(legacy["MACNATIVE_METAL_DEVELOPER_DIR"], root.path)
        XCTAssertEqual(legacy["TOOLCHAINS"], "Metal")
    }
}
