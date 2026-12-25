import Foundation
import SwiftUI
import AppKit
#if NT_SPARKLE
import Combine
import Sparkle
#endif

/// Checks GitHub releases for Native Tactics updates (public API, no tokens) and shows "What's New" once per version.
final class AppUpdater: ObservableObject {
    static let shared = AppUpdater()
    static let releasesAPI = URL(string: "https://api.github.com/repos/nativetactics/native-tactics/releases/latest")!
    static let releasesPage = URL(string: "https://github.com/nativetactics/native-tactics/releases/latest")!
    static let brewUpgradeCommand = "brew upgrade --cask native-tactics"

    struct ReleaseInfo: Equatable {
        var version: String
        var htmlURL: URL
        var dmgURL: URL?
        var notes: String
    }

    struct ChangeItem: Identifiable {
        let id = UUID()
        let icon: String
        let color: Color
        let titleEN: String
        let titleRU: String
        let detailEN: String
        let detailRU: String
    }

    @Published var availableUpdate: ReleaseInfo? = nil
    @Published var checking: Bool = false
    @Published var statusText: String? = nil
    @Published var showWhatsNew: Bool = false
    @Published var showRemoteNotes: Bool = false

    private var launchedCheckDone = false

    #if NT_SPARKLE
    @Published private(set) var canUseSparkle = false
    private var sparkle: SPUStandardUpdaterController?
    private var sparkleObservation: AnyCancellable?

    private func startSparkle() {
        guard sparkle == nil,
              Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil else { return }
        let controller = SPUStandardUpdaterController(
            startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        sparkle = controller
        sparkleObservation = controller.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.canUseSparkle = $0 }
    }
    #endif

    var canCheckForUpdates: Bool {
        #if NT_SPARKLE
        if sparkle != nil { return canUseSparkle }
        #endif
        return !checking
    }

    private init() {}

    static var currentVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.4.38"
    }

    static var currentBuild: String? {
        guard let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String, !b.isEmpty, b != currentVersion else { return nil }
        return b
    }

    static var versionDisplay: String {
        if let b = currentBuild { return "v\(currentVersion) (\(b))" }
        return "v\(currentVersion)"
    }

    static var changelog: [ChangeItem] {
        [
            ChangeItem(
                icon: "cpu",
                color: .blue,
                titleEN: "Updated nxnative engine and faster rebuilds",
                titleRU: "Обновлённый движок nxnative и быстрые пересборки",
                detailEN: "Bundled nxnative 39a9369e0 (268 patches) with async compute queue, Metal 4 whole-pipeline archiving, 64 KiB texture alignment, intermediate shader translation cache with shared SSD quota, and prepared-tree reuse.",
                detailRU: "Встроен движок nxnative 39a9369e0 (268 патчей): вторая очередь Metal 4 для async compute, цельная архивация PSO, выравнивание сжимаемых текстур 64 KiB, промежуточный кэш трансляции шейдеров с общим лимитом SSD и повторное использование распакованных файлов."
            ),
            ChangeItem(
                icon: "externaldrive.badge.checkmark",
                color: .green,
                titleEN: "Storage planning and cloud reliability",
                titleRU: "Контроль места на диске и надёжность облака",
                detailEN: "Pre-build free-space checks, clearer managed-storage breakdown, safer rclone cloud transfers without terminal stalls, and verified save archive handling.",
                detailRU: "Проверка свободного места перед сборкой, наглядная сводка по кэшам и хранилищу, безопасная передача через rclone без зависаний на EOF и усиленная проверка архивов сохранений."
            ),
            ChangeItem(
                icon: "wrench.and.screwdriver",
                color: .orange,
                titleEN: "Stability and crash diagnostics",
                titleRU: "Стабильность и диагностика сбоев",
                detailEN: "Fixed Switch Pro stick recovery, save-sync lock release before restart, heap-alias and BC texture visibility, and added faulting-address GPU pool annotations to crash reports.",
                detailRU: "Исправлено восстановление стика Switch Pro, снятие блокировок сохранений перед перезапуском, видимость BC-текстур и алиасов пулов, а в отчёты о сбоях добавлена привязка адреса сбоя к пулам GPU."
            )
        ]
    }

    /// Compare dotted version strings such as `"0.4.1"` and `"v0.4.0"`.
    static func isNewer(_ candidate: String, than current: String) -> Bool {
        func parts(_ s: String) -> [Int] {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            let stripped = trimmed.hasPrefix("v") || trimmed.hasPrefix("V") ? String(trimmed.dropFirst()) : trimmed
            let core = stripped.split(separator: "-", maxSplits: 1).first.map(String.init) ?? stripped
            return core.split(separator: ".").map { Int($0) ?? 0 }
        }
        let a = parts(candidate)
        let b = parts(current)
        let n = max(a.count, b.count)
        for i in 0..<n {
            let av = i < a.count ? a[i] : 0
            let bv = i < b.count ? b[i] : 0
            if av != bv { return av > bv }
        }
        return false
    }

    /// Parse a GitHub `releases/latest` JSON payload.
    static func parseRelease(data: Data) -> ReleaseInfo? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawTag = obj["tag_name"] as? String else { return nil }
        let version = (rawTag.hasPrefix("v") || rawTag.hasPrefix("V")) ? String(rawTag.dropFirst()) : rawTag
        guard !version.isEmpty else { return nil }
        let htmlURL = (obj["html_url"] as? String).flatMap(URL.init(string:)) ?? releasesPage
        let notes = (obj["body"] as? String) ?? ""
        var dmgURL: URL? = nil
        if let assets = obj["assets"] as? [[String: Any]] {
            for asset in assets {
                if let name = asset["name"] as? String, name.lowercased().hasSuffix(".dmg"),
                   let dl = asset["browser_download_url"] as? String, let u = URL(string: dl) {
                    dmgURL = u
                    break
                }
            }
        }
        return ReleaseInfo(version: version, htmlURL: htmlURL, dmgURL: dmgURL, notes: notes)
    }

    /// Pure decision helper so tests can verify "What's New" trigger behavior.
    static func shouldNotify(_ version: String, manual: Bool, preferences: UserDefaults = Prefs.d) -> Bool {
        manual || preferences.string(forKey: "dismissedUpdateVersion") != version
    }

    static func shouldShowWhatsNew(lastSeen: String?, current: String) -> Bool {
        guard !current.isEmpty else { return false }
        return lastSeen != current
    }

    func checkOnLaunchIfNeeded() {
        guard !launchedCheckDone else { return }
        launchedCheckDone = true
        let cur = Self.currentVersion
        if Self.shouldShowWhatsNew(lastSeen: Prefs.d.string(forKey: "lastSeenAppVersion"), current: cur) {
            Prefs.d.set(cur, forKey: "lastSeenAppVersion")
            showWhatsNew = true
        }
        #if NT_SPARKLE
        startSparkle()
        if sparkle != nil { return }
        #endif
        if let cached = loadCachedRelease(),
           Self.isNewer(cached.version, than: cur),
           Self.shouldNotify(cached.version, manual: false) {
            availableUpdate = cached
        }
        let lastCheck = Prefs.d.double(forKey: "lastUpdateCheckAt")
        let now = Date().timeIntervalSince1970
        if now - lastCheck >= 6 * 3600 {
            checkForUpdates(manual: false)
        }
    }

    private func cacheRelease(_ rel: ReleaseInfo?) {
        guard let rel else {
            Prefs.d.removeObject(forKey: "cachedUpdateRelease")
            return
        }
        var dict: [String: String] = [
            "version": rel.version,
            "htmlURL": rel.htmlURL.absoluteString,
            "notes": rel.notes
        ]
        if let dmg = rel.dmgURL { dict["dmgURL"] = dmg.absoluteString }
        Prefs.d.set(dict, forKey: "cachedUpdateRelease")
    }

    private func loadCachedRelease() -> ReleaseInfo? {
        guard let dict = Prefs.d.dictionary(forKey: "cachedUpdateRelease") as? [String: String],
              let version = dict["version"],
              let htmlStr = dict["htmlURL"], let htmlURL = URL(string: htmlStr) else { return nil }
        let dmgURL = dict["dmgURL"].flatMap { URL(string: $0) }
        return ReleaseInfo(version: version, htmlURL: htmlURL, dmgURL: dmgURL, notes: dict["notes"] ?? "")
    }

    func checkForUpdates(manual: Bool) {
        #if NT_SPARKLE
        startSparkle()
        if let sparkle {
            if manual && sparkle.updater.canCheckForUpdates {
                sparkle.checkForUpdates(nil)
            }
            return
        }
        #endif
        guard !checking else { return }
        checking = true
        if manual {
            statusText = L.t("Checking for updates…", "Проверяем обновления…")
        }
        var req = URLRequest(url: Self.releasesAPI, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("NativeTactics/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")

        URLSession.shared.dataTask(with: req) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self else { return }
                self.checking = false
                if let error {
                    if manual {
                        self.statusText = L.t("Could not check updates: \(FriendlyError.describe(error))",
                                              "Не удалось проверить обновления: \(FriendlyError.describe(error))")
                    }
                    return
                }
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                      let data, let rel = Self.parseRelease(data: data) else {
                    if manual {
                        self.statusText = L.t("Could not read release info from GitHub.",
                                              "Не удалось получить данные о релизе с GitHub.")
                    }
                    return
                }
                Prefs.d.set(Date().timeIntervalSince1970, forKey: "lastUpdateCheckAt")
                if Self.isNewer(rel.version, than: Self.currentVersion) {
                    self.cacheRelease(rel)
                    if Self.shouldNotify(rel.version, manual: manual) {
                        self.availableUpdate = rel
                    }
                    self.statusText = L.t("New version available: v\(rel.version)",
                                          "Доступна новая версия: v\(rel.version)")
                } else {
                    self.cacheRelease(nil)
                    self.availableUpdate = nil
                    if manual {
                        self.statusText = L.t("You're up to date (v\(Self.currentVersion)).",
                                              "Установлена актуальная версия (v\(Self.currentVersion)).")
                    }
                }
            }
        }.resume()
    }

    func dismissUpdate() {
        if let v = availableUpdate?.version {
            Prefs.d.set(v, forKey: "dismissedUpdateVersion")
        }
        availableUpdate = nil
    }

    func openDownload() {
        let target = availableUpdate?.dmgURL ?? availableUpdate?.htmlURL ?? Self.releasesPage
        NSWorkspace.shared.open(target)
    }

    func openReleasePage() {
        let target = availableUpdate?.htmlURL ?? Self.releasesPage
        NSWorkspace.shared.open(target)
    }

    func copyBrewUpgrade() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Self.brewUpgradeCommand, forType: .string)
        statusText = L.t("Copied: \(Self.brewUpgradeCommand)", "Скопировано: \(Self.brewUpgradeCommand)")
    }
}

struct WhatsNewSheet: View {
    @ObservedObject var updater: AppUpdater
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 3) {
                    Text(L.t("What's New in Native Tactics", "Что нового в Native Tactics"))
                        .font(.title2.weight(.bold))
                    Text(L.t("Version \(AppUpdater.currentVersion)", "Версия \(AppUpdater.currentVersion)"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            Divider()
            VStack(alignment: .leading, spacing: 14) {
                ForEach(AppUpdater.changelog) { item in
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: item.icon)
                            .font(.title3)
                            .foregroundStyle(item.color)
                            .frame(width: 28, height: 28)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(L.t(item.titleEN, item.titleRU))
                                .font(.headline)
                            Text(L.t(item.detailEN, item.detailRU))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            Spacer(minLength: 8)
            HStack {
                Button(L.t("Release Notes on GitHub", "Релиз на GitHub")) {
                    NSWorkspace.shared.open(AppUpdater.releasesPage)
                }
                .buttonStyle(.link)
                Spacer()
                Button(L.t("Continue", "Продолжить")) {
                    updater.showWhatsNew = false
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 480)
    }
}

struct RemoteUpdateSheet: View {
    @ObservedObject var updater: AppUpdater
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "arrow.down.app.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L.t("Native Tactics \(updater.availableUpdate?.version ?? "") is available",
                             "Доступна Native Tactics \(updater.availableUpdate?.version ?? "")"))
                        .font(.title3.weight(.bold))
                    Text(L.t("Current version: \(AppUpdater.currentVersion)",
                             "Текущая версия: \(AppUpdater.currentVersion)"))
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
            }
            Divider()
            ScrollView {
                Text(updater.availableUpdate?.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                     ? (updater.availableUpdate?.notes ?? "")
                     : L.t("Open the release page on GitHub to see the full changelog.",
                           "Откройте страницу релиза на GitHub, чтобы посмотреть полный список изменений."))
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(minHeight: 140, maxHeight: 240)
            HStack(spacing: 10) {
                Button(L.t("Copy brew upgrade", "Копировать brew upgrade")) {
                    updater.copyBrewUpgrade()
                }
                Spacer()
                Button(L.t("Later", "Позже")) {
                    updater.showRemoteNotes = false
                }
                Button(L.t("Download DMG", "Скачать DMG")) {
                    updater.openDownload()
                    updater.showRemoteNotes = false
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(22)
        .frame(width: 500)
    }
}

enum AboutInfo {
    struct LinkItem {
        let titleEN: String
        let titleRU: String
        let url: URL
    }

    static let websiteURL = URL(string: "https://nativetactics.github.io/native-tactics/")!
    static let githubURL = URL(string: "https://github.com/nativetactics/native-tactics")!
    static let releasesURL = URL(string: "https://github.com/nativetactics/native-tactics/releases")!
    static let issuesURL = URL(string: "https://github.com/nativetactics/native-tactics/issues")!
    static let discussionsURL = URL(string: "https://github.com/nativetactics/native-tactics/discussions")!

    static let links: [LinkItem] = [
        LinkItem(titleEN: "Website", titleRU: "Сайт", url: websiteURL),
        LinkItem(titleEN: "GitHub", titleRU: "GitHub", url: githubURL),
        LinkItem(titleEN: "Releases", titleRU: "Релизы", url: releasesURL),
        LinkItem(titleEN: "Report an Issue", titleRU: "Сообщить о проблеме", url: issuesURL),
        LinkItem(titleEN: "Discussions", titleRU: "Обсуждения", url: discussionsURL)
    ]

    static func creditsAttributedString() -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineSpacing = 3

        let bodyFont = NSFont.systemFont(ofSize: 11.5)
        let smallFont = NSFont.systemFont(ofSize: 10.5)
        let bodyAttrs: [NSAttributedString.Key: Any] = [
            .font: bodyFont,
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: style
        ]
        let secondaryAttrs: [NSAttributedString.Key: Any] = [
            .font: smallFont,
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: style
        ]

        let result = NSMutableAttributedString()
        let desc = L.t(
            "Native macOS launcher and builder for Apple Silicon (Metal 4).\nTurns your own game dumps into standalone Mac apps.\n\n",
            "Нативный лаунчер и сборщик игр для Apple Silicon (Metal 4).\nПревращает ваши копии игр в отдельные приложения macOS.\n\n"
        )
        result.append(NSAttributedString(string: desc, attributes: bodyAttrs))

        let rows: [[LinkItem]] = [
            Array(links.prefix(3)),
            Array(links.dropFirst(3))
        ]
        for (rowIdx, row) in rows.enumerated() {
            for (i, item) in row.enumerated() {
                if i > 0 {
                    result.append(NSAttributedString(string: "  ·  ", attributes: secondaryAttrs))
                }
                let title = L.t(item.titleEN, item.titleRU)
                let linkAttrs: [NSAttributedString.Key: Any] = [
                    .font: bodyFont,
                    .link: item.url,
                    .paragraphStyle: style
                ]
                result.append(NSAttributedString(string: title, attributes: linkAttrs))
            }
            result.append(NSAttributedString(string: rowIdx == 0 ? "\n" : "\n\n", attributes: bodyAttrs))
        }

        let notice = L.t(
            "Built with open-source projects: nxnative, MacNativeGames, Kenney.",
            "Использует открытые проекты: nxnative, MacNativeGames, Kenney."
        )
        result.append(NSAttributedString(string: notice, attributes: secondaryAttrs))
        return result
    }

    static func showPanel() {
        NSApp.activate(ignoringOtherApps: true)
        let options: [NSApplication.AboutPanelOptionKey: Any] = [
            .credits: creditsAttributedString(),
            .init(rawValue: "Copyright"): "© 2026 Native Tactics · MIT License"
        ]
        NSApp.orderFrontStandardAboutPanel(options: options)
    }
}
