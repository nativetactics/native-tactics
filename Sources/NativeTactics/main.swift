import SwiftUI
import AppKit

struct NativeTacticsApp: App {
    @StateObject var model = WizardModel()
    @ObservedObject private var locale = LocaleState.shared
    init() { NSApplication.shared.setActivationPolicy(.regular); CloudSync.automatic() }
    var body: some Scene {
        WindowGroup("Native Tactics") {
            ZStack {
                ContentView(m: model)
                    .environmentObject(locale)
                    .id(locale.revision)
                LaunchIntroOverlay()
            }
            .onAppear { NSApp.activate(ignoringOtherApps: true) }
        }
        .defaultSize(width: 960, height: 640)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button(L.t("About Native Tactics", "О программе Native Tactics")) {
                    AboutInfo.showPanel()
                }
            }
            CommandGroup(after: .help) {
                Button(L.t("Support Development…", "Поддержать разработку…")) {
                    NSWorkspace.shared.open(URL(string: "https://boosty.to/nativetactics")!)
                }
            }
        }
        Settings { SettingsView(wizard: model).environmentObject(locale).id(locale.revision) }
    }
}

let args = Array(CommandLine.arguments.dropFirst())
let isRemote = args.contains(where: { $0.hasPrefix("--remote-") })
let isSelfTest = args.contains("--self-test")
let isSecureMigrate = args.contains("--secure-migrate")
let isCLI = args.contains("--cli") || args.contains("--list-engines") || args.contains("--detect-keys") || isRemote
let isSnapshots = args.contains("--snapshots")
#if NT_TEST_CLI
// Never fall back to the installed library if a test directory was moved.
guard args.contains("--cli"), !isRemote, !isSnapshots else { exit(64) }
if Paths.envSupport == nil {
    let tool = Bundle.main.bundleURL.standardizedFileURL
    let folder = tool.deletingLastPathComponent()
    let expected = folder.appendingPathComponent(Paths.portableFolderName, isDirectory: true)
    var directory: ObjCBool = false
    guard tool.lastPathComponent == "BuildTool.noindex",
          folder.pathComponents.contains(where: { $0.hasSuffix(".noindex") }),
          FileManager.default.fileExists(atPath: expected.path, isDirectory: &directory), directory.boolValue,
          expected.resolvingSymlinksInPath().path == expected.path,
          Paths.resolveMode(customPath: nil) == .portable(expected) else {
        fputs("Missing or invalid temporary CLI library.\n", stderr)
        exit(65)
    }
}
#endif
// CLI / secure-migrate / snapshots: synchronous SecureStore.launch.
// GUI: schedule migration on Setup.queue BEFORE WizardModel.revalidate (same serial queue).
if !isRemote && !isSelfTest && !isSecureMigrate && !(isCLI && InstalledRebuild.isRequested(args))
    && args != ["--cli", "--install-build-modules"] {
    if isCLI || isSnapshots {
        SecureStore.launch()
    } else {
        Setup.queue.async { SecureStore.launch() }
    }
}
if isCLI {
    exit(CLI.run(args))
} else if let i = args.firstIndex(of: "--snapshots"), i + 1 < args.count {
    exit(Snapshots.run(dir: args[i + 1], args: args))
} else {
    DispatchQueue.global(qos: .utility).async { CloudAppStore.cleanupStaleStagingDirs() }
    NativeTacticsApp.main()
}
