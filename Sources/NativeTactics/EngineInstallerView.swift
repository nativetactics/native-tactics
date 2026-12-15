import SwiftUI

/// One-click engine setup/update card shown in Settings → Engines (and Setup when engine is missing).
struct EngineInstallCard: View {
    @ObservedObject private var installer = EngineInstaller.shared
    @State private var confirmRollback = false
    var onEngineChanged: ((String) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                statusIcon
                VStack(alignment: .leading, spacing: 2) {
                    Text(statusTitle)
                        .font(.headline)
                    Text(statusSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            if installer.isWorking {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: installer.progress)
                        .progressViewStyle(.linear)
                    Text(installer.phase)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let last = installer.logLines.last {
                        Text(last)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.tertiary)
                            .lineLimit(2)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    if installer.kitSelection.active == EngineKit.bundled {
                        bundledActions
                    }
                    Button {
                        if let found = installer.autoDetect() {
                            onEngineChanged?(found)
                        }
                    } label: {
                        Label(L.t("Auto-detect", "Автопоиск"), systemImage: "magnifyingglass")
                    }
                }
                engineChannel
            }

            if !installer.isWorking,
               installer.state != .notInstalled || installer.checkingPython || installer.pythonReadiness != nil {
                pythonStatus
            }

            if let err = installer.errorMessage, !err.isEmpty {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(.vertical, 4)
        .onAppear { installer.refreshState() }
        .onReceive(NotificationCenter.default.publisher(for: .stmEnginePathsChanged)) { _ in
            if !installer.isWorking { installer.refreshState() }
        }
    }

    @ViewBuilder
    private var bundledActions: some View {
        switch installer.state {
        case .notInstalled:
            Button {
                installer.installOrUpdate {
                    if let p = Prefs.enginePath("nxnative") { onEngineChanged?(p) }
                }
            } label: {
                Label(L.t("Install Engine", "Установить движок"), systemImage: "arrow.down.circle.fill")
            }
            .buttonStyle(.borderedProminent)

        case .needsRepatch:
            Button {
                installer.repatchOnly {
                    if let p = Prefs.enginePath("nxnative") { onEngineChanged?(p) }
                }
            } label: {
                Label(L.t("Update Patches (~2s)", "Обновить патчи (~2 сек)"), systemImage: "wand.and.stars")
            }
            .buttonStyle(.borderedProminent)

            Button {
                installer.installOrUpdate {
                    if let p = Prefs.enginePath("nxnative") { onEngineChanged?(p) }
                }
            } label: {
                Label(L.t("Reinstall Engine", "Переустановить движок"), systemImage: "arrow.clockwise")
            }

        case .needsEngineUpdate:
            Button {
                installer.installOrUpdate {
                    if let p = Prefs.enginePath("nxnative") { onEngineChanged?(p) }
                }
            } label: {
                Label(L.t("Update Engine", "Обновить движок"), systemImage: "arrow.triangle.2.circlepath")
            }
        case .ready:
            EmptyView()
        }
    }

    private var engineChannel: some View {
        VStack(alignment: .leading, spacing: 7) {
            Divider()
            if let kit = installer.activeKit {
                Text(L.t("Active engine kit \(String(kit.sequence)) · shaders \(kit.chain)",
                         "Активный комплект \(String(kit.sequence)) · шейдеры \(kit.chain)"))
            } else {
                Text(L.t("Signed engine updates", "Подписанные обновления движка"))
            }
            if let issue = installer.kitIssue {
                Text(issue).font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Button {
                    installer.checkEngineChannel()
                } label: {
                    Label(L.t("Check for Engine Updates", "Проверить обновления движка"), systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(installer.kitIssue != nil)
                if installer.kitSelection.previous != nil {
                    Button(L.t("Roll Back Engine…", "Откатить движок…")) { confirmRollback = true }
                        .confirmationDialog(L.t("Restore the previous engine? Installed games will stay as they are.",
                                                "Вернуть предыдущий движок? Установленные игры останутся без изменений."),
                                            isPresented: $confirmRollback, titleVisibility: .visible) {
                            Button(L.t("Restore Previous Engine", "Вернуть прежний движок")) {
                                installer.switchEngineKit(rollback: true, onChanged: onEngineChanged)
                            }
                        }
                }
            }
            if let kit = installer.kitOffer?.kit, installer.kitIssue == nil {
                let size = ByteCountFormatter.string(fromByteCount: Int64(kit.archiveBytes), countStyle: .file)
                Text("nxnative \(kit.upstream.prefix(9)) · nt-host × \(kit.patchCount) · \(kit.chain)")
                    .font(.caption.monospaced())
                Text(verbatim: kit.notes).textSelection(.enabled).font(.caption)
                Text(L.t("Downloads only the engine kit. Update affected games separately in the library.",
                         "Скачается только комплект движка. Затронутые игры можно обновить отдельно в библиотеке."))
                    .font(.caption).foregroundStyle(.secondary)
                Button(L.t("Install Kit \(String(kit.sequence)) (\(size))", "Установить комплект \(String(kit.sequence)) (\(size))")) {
                    installer.switchEngineKit(rollback: false, onChanged: onEngineChanged)
                }.buttonStyle(.borderedProminent)
            }
            if let notice = installer.kitNotice {
                Text(notice).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var pythonStatus: some View {
        VStack(alignment: .leading, spacing: 4) {
            if installer.checkingPython {
                Text(L.t("Checking build Python…", "Проверяем Python для сборки…"))
            } else {
                switch installer.pythonReadiness {
                case .some(.ready):
                    Text(L.t("Build Python is ready", "Python для сборки готов"))
                    Text(L.t("NSZ/XCZ support is ready", "Поддержка NSZ/XCZ готова"))
                case .some(.missingNSZ(let detail)):
                    Text(L.t("Build Python is ready", "Python для сборки готов"))
                    Text(L.t("NSZ/XCZ support is missing", "Поддержка NSZ/XCZ отсутствует"))
                    Text(detail)
                case .some(.missingPython(let detail)):
                    Text(L.t("Build Python is unavailable", "Python для сборки недоступен"))
                    Text(detail)
                    Text(L.t("NSZ/XCZ support requires a working build Python", "Для NSZ/XCZ нужен рабочий Python для сборки"))
                case .none:
                    Text(L.t("Build Python and NSZ/XCZ support have not been checked", "Python для сборки и поддержка NSZ/XCZ ещё не проверены"))
                }
                Button(L.t("Check build Python", "Проверить Python для сборки")) {
                    installer.checkPython()
                }
                switch installer.pythonReadiness {
                case .some(.missingPython), .some(.missingNSZ):
                    Text(L.t("Downloads Python packages from PyPI into a separate Native Tactics environment. Requires Python 3.12 or later.",
                             "Скачивает пакеты с PyPI в отдельное окружение Native Tactics. Нужен Python 3.12 или новее."))
                        .foregroundStyle(.secondary)
                    Button(L.t("Install build modules", "Установить модули для сборки")) {
                        installer.installBuildModules()
                    }
                default: EmptyView()
                }
            }
        }
        .font(.caption)
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch installer.state {
        case .notInstalled:
            Image(systemName: "arrow.down.app")
                .font(.title2)
                .foregroundStyle(.orange)
        case .needsEngineUpdate, .needsRepatch:
            Image(systemName: "exclamationmark.arrow.triangle.2.circlepath")
                .font(.title2)
                .foregroundStyle(.orange)
        case .ready:
            Image(systemName: "checkmark.seal.fill")
                .font(.title2)
                .foregroundStyle(.green)
        }
    }

    private var statusTitle: String {
        switch installer.state {
        case .notInstalled:
            return L.t("Engine not installed", "Движок не установлен")
        case .needsEngineUpdate:
            return L.t("Engine update required", "Нужно обновить движок")
        case .needsRepatch(let commit, let count):
            return L.t("Native Tactics patches need update (\(commit), \(count) patches)", "Нужно обновить патчи Native Tactics (\(commit), \(count) патчей)")
        case .ready(let commit, let count, _):
            if count > 0 {
                return L.t("Engine ready (\(commit) + \(count) patches)", "Движок готов (\(commit) + \(count) патчей)")
            }
            return L.t("Engine ready (\(commit))", "Движок готов (\(commit))")
        }
    }

    private var statusSubtitle: String {
        let pinShort = String(NtHostBundle.pinnedCommit().prefix(9))
        switch installer.state {
        case .notInstalled:
            return L.t(
                "One-click downloads compatible nxnative (\(pinShort)) and applies Native Tactics patches automatically.",
                "Установка в 1 клик скачает совместимый nxnative (\(pinShort)) и автоматически применит патчи Native Tactics."
            )
        case .needsEngineUpdate(let update):
            return update.reason
        case .needsRepatch:
            return L.t(
                "Bundled patches are newer than your engine copy. Click to re-apply without re-downloading.",
                "Встроенные патчи новее вашей копии движка. Нажмите, чтобы перенакатить их без повторного скачивания."
            )
        case .ready(_, _, let isManaged):
            return isManaged
                ? L.t("Managed automatically in Application Support/NativeTactics/Engine.", "Управляется автоматически в Application Support/NativeTactics/Engine.")
                : L.t("Using custom engine checkout path below.", "Используется пользовательский путь к движку ниже.")
        }
    }
}
