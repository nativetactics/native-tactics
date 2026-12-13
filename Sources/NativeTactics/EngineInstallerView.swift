import SwiftUI

/// One-click engine setup/update card shown in Settings → Engines (and Setup when engine is missing).
struct EngineInstallCard: View {
    @ObservedObject private var installer = EngineInstaller.shared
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

                    case .needsEngineUpdate, .ready:
                        Button {
                            installer.installOrUpdate {
                                if let p = Prefs.enginePath("nxnative") { onEngineChanged?(p) }
                            }
                        } label: {
                            Label(L.t("Update Engine", "Обновить движок"), systemImage: "arrow.triangle.2.circlepath")
                        }
                    }

                    Button {
                        if let found = installer.autoDetect() {
                            onEngineChanged?(found)
                        }
                    } label: {
                        Label(L.t("Auto-detect", "Автопоиск"), systemImage: "magnifyingglass")
                    }
                }
            }

            if let err = installer.errorMessage, !err.isEmpty {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(.vertical, 4)
        .onAppear {
            installer.refreshState()
        }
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
