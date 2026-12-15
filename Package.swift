// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "NativeTactics",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "RemoteWire", path: "Sources/RemoteWire", publicHeadersPath: "include", linkerSettings: [.linkedFramework("Security")]),
        .systemLibrary(name: "SaveArchive"),
        .executableTarget(name: "NativeTactics", dependencies: ["RemoteWire", "SaveArchive"], path: "Sources/NativeTactics"),
        .testTarget(name: "EngineKitTests", dependencies: ["NativeTactics"], path: "Tests/EngineKitTests")
    ]
)
