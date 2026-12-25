import SwiftUI
import AppKit
import UniformTypeIdentifiers

func pick(files: Bool = true, dirs: Bool = false, multiple: Bool = false, types: [String] = []) -> [String] {
    let p = NSOpenPanel()
    p.canChooseFiles = files; p.canChooseDirectories = dirs; p.allowsMultipleSelection = multiple
    if !types.isEmpty { p.allowedContentTypes = types.compactMap { UTType(filenameExtension: $0, conformingTo: .data) } }
    return p.runModal() == .OK ? p.urls.map(\.path) : []
}

struct StepTitle: View {
    let step: WizardModel.Step
    var text: String {
        switch step {
        case .notice: return L.t("Notice", "Уведомление")
        case .keys: return L.t("1. Keys", "1. Ключи")
        case .firmware: return L.t("2. Firmware", "2. Прошивка")
        case .metal: return L.t("3. Metal shaders", "3. Шейдеры Metal")
        case .game: return L.t("Game", "Игра")
        case .build: return L.t("Build", "Сборка")
        }
    }
    var body: some View { Text(text) }
}

struct ContentView: View {
    @ObservedObject var m: WizardModel
    @ObservedObject private var updater = AppUpdater.shared
    var body: some View {
        Group {
            if m.setupDone {
                LibraryView(m: m)
            } else if m.setupSnapshot.loading && m.accepted {
                VStack(spacing: 12) {
                    ProgressView()
                    Text(L.t("Loading library…", "Загрузка библиотеки…")).foregroundStyle(.secondary)
                }
                .frame(minWidth: 560, minHeight: 380)
            } else {
                SetupView(m: m).overlay(alignment: .topTrailing) { Button(L.t("Join", "Присоединиться")) { RemoteWindow.show() }.padding(18) }
            }
        }
        .onAppear { updater.checkOnLaunchIfNeeded() }
        .sheet(isPresented: $updater.showWhatsNew) {
            WhatsNewSheet(updater: updater)
        }
        .sheet(isPresented: $updater.showRemoteNotes) {
            RemoteUpdateSheet(updater: updater)
        }
    }
}

/// Status chip: «Ключи: OK · Прошивка 22.5.0»; click opens Settings → Keys & Firmware.
struct StatusChip: View {
    @ObservedObject var m: WizardModel
    var body: some View {
        let snap = m.setupSnapshot
        let ok = !snap.loading && snap.keysProblem == nil && snap.firmwareProblem == nil
        Button { m.openSettings(tab: .setup) } label: {
            Label(m.status, systemImage: snap.loading ? "hourglass" : (ok ? "checkmark.seal.fill" : "exclamationmark.triangle.fill"))
                .font(.callout).padding(.horizontal, 10).padding(.vertical, 4)
                .background(Capsule().fill((snap.loading ? Color.secondary : (ok ? Color.green : Color.orange)).opacity(0.15)))
                .foregroundStyle(snap.loading ? Color.secondary : (ok ? Color.green : Color.orange))
        }.buttonStyle(.plain).help(L.t("Keys and firmware settings", "Настройки ключей и прошивки"))
    }
}

/// Later launches open the shelf; the existing build form is one click away.
struct LibraryView: View {
    @State private var showDiskUsage = false
    @ObservedObject var m: WizardModel
    var body: some View {
        Group {
            if m.showingBuild {
                HSplitView {
                    GameView(m: m).padding(20).frame(minWidth: 380, maxHeight: .infinity, alignment: .topLeading)
                    ScrollViewReader { panel in
                        ScrollView {
                            BuildView(m: m).padding(20).frame(maxWidth: .infinity, alignment: .topLeading)
                        }
                        .onChange(of: m.showBuildLog) { _, open in
                            if open { panel.scrollTo("build-log", anchor: .bottom) }
                        }
                        .onChange(of: m.building) { _, active in
                            if !active && m.showBuildLog { panel.scrollTo("build-log", anchor: .bottom) }
                        }
                    }.frame(minWidth: 380, maxHeight: .infinity, alignment: .topLeading)
                }
            } else {
                LibraryShelf(store: m.library) { m.showingBuild = true }
                    .background { DiskUsageShortcut { showDiskUsage = true }.frame(width: 0, height: 0) }
            }
        }
        .navigationTitle(m.showingBuild ? L.t("Build new game", "Собрать новую игру") : "Native Tactics")
        .toolbar {
            ToolbarItem(placement: .navigation) {
                if m.showingBuild {
                    Button { m.showingBuild = false; m.library.reload() } label: {
                        Label(L.t("Library", "Библиотека"), systemImage: "chevron.left")
                    }
                }
            }
            ToolbarItemGroup(placement: .automatic) {
                if !m.showingBuild {
                    Menu {
                        Button { LibraryShelf.openAddAppPanel(store: m.library) } label: {
                            Label(L.t("Add app…", "Добавить приложение…"), systemImage: "plus")
                        }
                        ShelfFolderMenu(store: m.library)
                        Button { showDiskUsage = true } label: {
                            Label(L.t("Disk usage…", "Место на диске…"), systemImage: "internaldrive")
                        }
                        .keyboardShortcut("d", modifiers: [.command, .shift])
                        if !m.library.availableCloudProviders.isEmpty {
                            let allProvs = m.library.availableCloudProviders
                            let allPending = m.library.pendingUploadCandidates(for: allProvs).count
                            Divider()
                            Menu {
                                if allProvs.count >= 2 {
                                    Button {
                                        m.library.prepareBatchUpload(allProviders: true)
                                    } label: {
                                        Label(L.t("To all clouds (\(allPending))…", "Во все облака (\(allPending))…"), systemImage: "icloud.and.arrow.up.fill")
                                    }
                                    .disabled(allPending == 0)
                                    Divider()
                                }
                                ForEach(allProvs, id: \.self) { p in
                                    let cnt = m.library.pendingUploadCandidates(for: [p]).count
                                    Button {
                                        m.library.prepareBatchUpload(provider: p, allProviders: false)
                                    } label: {
                                        Label(L.t("To \(p.displayName) (\(cnt))…", "В \(p.displayName) (\(cnt))…"), systemImage: "icloud.and.arrow.up")
                                    }
                                    .disabled(cnt == 0)
                                }
                                if !m.library.cloudUploadQueue.isEmpty {
                                    Divider()
                                    Button(role: .destructive) {
                                        m.library.cancelUploadQueue()
                                    } label: {
                                        Label(L.t("Cancel upload queue", "Отменить очередь выгрузки"), systemImage: "xmark.circle")
                                    }
                                }
                            } label: {
                                Label(L.t("Upload all to cloud", "Выгрузить все в облако"), systemImage: "icloud.and.arrow.up")
                            }
                            .disabled(m.library.cloudAppBusyTitleID != nil && !m.library.cloudAppBusyIsUpload)
                        }
                        if m.library.entries.contains(where: \.hidden) {
                            Divider()
                            Toggle(L.t("Show hidden", "Показать скрытые"), isOn: Binding(get: { m.library.showHidden }, set: { m.library.showHidden = $0 }))
                        }
                    } label: {
                        Label(L.t("Library actions", "Действия библиотеки"), systemImage: "ellipsis.circle")
                    }
                    .help(L.t("Add app, rescan, or show hidden games", "Добавить приложение, найти игры или показать скрытые"))

                    Button { m.library.refreshLocalShelf() } label: {
                        Label(L.t("Rescan", "Найти игры"), systemImage: "arrow.clockwise")
                    }
                    .keyboardShortcut("r", modifiers: .command)
                    .help(L.t("Rescan local games (⌘R)", "Найти игры на этом Mac (⌘R)"))

                    Button { RemoteWindow.show() } label: {
                        Label(L.t("Join", "Присоединиться"), systemImage: "network")
                    }
                    .help(L.t("Join a game over local network", "Присоединиться к игре по локальной сети"))
                }

                StatusChip(m: m)

                Button { m.openSettings(tab: .general) } label: {
                    Image(systemName: "gearshape")
                }
                .help(L.t("Settings", "Настройки"))
            }
            ToolbarItem(placement: .primaryAction) {
                if !m.showingBuild {
                    Button { m.showingBuild = true } label: {
                        Label(L.t("Build new game", "Собрать новую игру"), systemImage: "hammer")
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .frame(minWidth: 560, minHeight: 380)
        .sheet(isPresented: $showDiskUsage) {
            VStack(alignment: .leading, spacing: 16) {
                Text(L.t("Disk usage", "Место на диске")).font(.headline)
                ManagedStorageView(root: m.workDirRoot, library: m.library.entries, autoScan: true)
                HStack {
                    Spacer()
                    Button(L.t("Close", "Закрыть")) { showDiskUsage = false }
                        .keyboardShortcut(.cancelAction)
                }
            }.frame(width: 440).padding(20)
        }
        .onAppear { m.library.scanIfNeeded() }
        .sheet(isPresented: $m.showSettings) {
            SettingsView(wizard: m, isSheet: true)
                .frame(width: 660, height: 540)
        }
    }
}

// A closed toolbar menu does not register its shortcuts with the window.
private struct DiskUsageShortcut: NSViewRepresentable {
    let open: () -> Void
    final class KeyView: NSView {
        var open: (() -> Void)?
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard event.modifierFlags.intersection([.command, .shift, .option, .control]) == [.command, .shift],
                  event.charactersIgnoringModifiers?.lowercased() == "d", let open else { return false }
            open()
            return true
        }
    }
    func makeNSView(context: Context) -> KeyView { KeyView() }
    func updateNSView(_ view: KeyView, context: Context) { view.open = open }
}

/// Settings pane: replace / re-validate keys and firmware, or reset (removes only the stored copies).
struct SetupSettingsView: View {
    @ObservedObject var m: WizardModel
    var showDoneBar: Bool = true
    @StateObject var cloud = CloudModel()
    @AppStorage(RcloneCloudBackend.remoteKey) private var rcloneRemote = ""
    @AppStorage(RcloneCloudBackend.chunkSizeKey) private var rcloneChunkSize = "auto"
    @State private var rcloneInstalled = RcloneCloudBackend.findBinary() != nil
    @State private var rcloneInstalling = false
    @State private var rcloneStatus = ""
    @State private var rcloneRemotes: [String: String] = [:]
    var body: some View {
        let snap = m.setupSnapshot
        let s = snap.state
        VStack(alignment: .leading, spacing: 12) {
            Text(L.t("Keys and firmware", "Ключи и прошивка")).font(.title2.bold())
            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Label(keysLine(snap), systemImage: snap.keysProblem == nil && !snap.loading ? "key.fill" : "exclamationmark.triangle.fill")
                        Spacer()
                        Button(L.t("Replace…", "Заменить…")) { if let p = pick(types: ["keys"]).first { m.setKeys(p) } }
                    }
                    Text(keysDetail(s))
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                    if let e = m.keysError { Text(e).foregroundStyle(.red).font(.caption) }
                }.padding(4)
            }
            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Label(firmwareLine(snap), systemImage: snap.firmwareProblem == nil && !snap.loading ? "cpu" : "exclamationmark.triangle.fill")
                        Spacer()
                        Button(L.t("Replace…", "Заменить…")) { if let p = pick(files: false, dirs: true).first { m.setFirmware(p) } }
                    }
                    if let e = m.firmwareError { Text(e).foregroundStyle(.red).font(.caption) }
                }.padding(4)
            }
            Text(L.t("Stored privately in ~/Library/Application Support/\(Paths.support.lastPathComponent) (AES-GCM, Keychain). Your original files are only read.",
                     "Хранятся в ~/Library/Application Support/\(Paths.support.lastPathComponent) (AES-GCM, Связка ключей). Ваши исходные файлы только читаются.")).font(.caption).foregroundStyle(.secondary)
            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    if let info = m.vaultInfo {
                        let sizeText = ByteCountFormatter.string(fromByteCount: Int64(info.sizeBytes), countStyle: .file)
                        Text(L.t("Vault ready (\(sizeText), \(info.providerName), \(info.createdAt))",
                                 "Сейф готов (\(sizeText), \(info.providerName), \(info.createdAt))"))
                            .font(.caption).fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(L.t("No vault file yet.", "Файла сейфа пока нет.")).font(.caption).foregroundStyle(.secondary)
                    }
                    if let msg = m.vaultMessage { Text(msg).font(.caption).foregroundStyle(.green).fixedSize(horizontal: false, vertical: true) }
                    if let err = m.vaultError { Text(err).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Button(L.t("Save to vault…", "Сохранить в сейф…")) {
                                m.vaultPassphrase = ""; m.vaultError = nil; m.showVaultExport = true
                            }.disabled(m.vaultBusy || snap.loading || snap.keysProblem != nil)
                            Button(L.t("Restore from vault…", "Восстановить из сейфа…")) {
                                m.vaultPassphrase = ""; m.vaultError = nil; m.showVaultRestore = true
                            }.disabled(m.vaultBusy || m.vaultInfo == nil)
                            if m.vaultBusy { ProgressView().controlSize(.small) }
                        }
                        HStack(spacing: 8) {
                            if let info = m.vaultInfo {
                                Button(L.t("Show in Finder", "Показать в Finder")) {
                                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: info.path)])
                                }.disabled(m.vaultBusy)
                            }
                            Button(L.t("Delete vault", "Удалить сейф"), role: .destructive) {
                                m.confirmVaultDelete = true
                            }.disabled(m.vaultBusy || m.vaultInfo == nil)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            } label: {
                let vaultHelpText = L.t(
                    "Optional encrypted copy of your keys and firmware for your other Macs. Encrypted on this device with your master passphrase; without the passphrase recovery is impossible. Off by default — Cloud sync never uploads keys or firmware.",
                    "Опциональная зашифрованная копия ключей и прошивки для ваших других Mac. Шифруется на устройстве вашей мастер-фразой; без фразы восстановить невозможно. Выключено по умолчанию — облачная синхронизация ключи и прошивку не загружает."
                )
                HStack(spacing: 5) {
                    Text(L.t("Cloud vault (E2E)", "Облачный сейф (E2E)"))
                    Button { m.showVaultHelp.toggle() } label: {
                        Image(systemName: "info.circle").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(vaultHelpText)
                    .popover(isPresented: $m.showVaultHelp, arrowEdge: .trailing) {
                        Text(vaultHelpText)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(width: 320, alignment: .leading)
                            .padding(12)
                    }
                }
            }
            .onAppear { m.refreshVaultInfo() }
            .onChange(of: cloud.status.provider) { _, _ in m.refreshVaultInfo() }
            .onChange(of: cloud.status.googleDriveAccount) { _, _ in m.refreshVaultInfo() }
            .sheet(isPresented: $m.showVaultExport) { VaultPassphraseSheet(m: m, mode: .export) }
            .sheet(isPresented: $m.showVaultRestore) { VaultPassphraseSheet(m: m, mode: .restore) }
            .confirmationDialog(L.t("Delete the cloud vault file?", "Удалить файл облачного сейфа?"), isPresented: $m.confirmVaultDelete) {
                Button(L.t("Delete vault", "Удалить сейф"), role: .destructive) { m.deleteVault() }
            } message: {
                Text(L.t("Only the encrypted vault file in iCloud/Google Drive is removed. Local keys stay.",
                         "Удаляется только зашифрованный файл сейфа в iCloud/Google Drive. Локальные ключи остаются."))
            }
            .confirmationDialog(L.t("Overwrite the existing cloud vault?", "Перезаписать существующий облачный сейф?"),
                                isPresented: $m.confirmVaultExportOverwrite) {
                Button(L.t("Overwrite", "Перезаписать"), role: .destructive) { m.confirmExportOverwrite() }
                Button(L.t("Cancel", "Отмена"), role: .cancel) { m.confirmVaultExportOverwrite = false }
            } message: {
                Text(L.t("A vault file is already present. Saving will replace it.",
                         "Файл сейфа уже есть. Сохранение заменит его."))
            }
            .confirmationDialog(L.t("Replace the local keys and firmware?", "Заменить локальные ключи и прошивку?"),
                                isPresented: $m.confirmVaultRestoreOverwrite) {
                Button(L.t("Replace local set", "Заменить локальный комплект"), role: .destructive) { m.confirmRestoreOverwrite() }
                Button(L.t("Cancel", "Отмена"), role: .cancel) { m.confirmVaultRestoreOverwrite = false }
            } message: {
                Text(L.t("This Mac already has keys or firmware. Restoring from the vault will replace them.",
                         "На этом Mac уже есть ключи или прошивка. Восстановление из сейфа заменит их."))
            }
            GroupBox(L.t("Cloud sync", "Облачная синхронизация")) {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Toggle("iCloud Drive", isOn: Binding(
                            get: { CloudSync.isProviderEnabled(.icloud, in: cloud.status) },
                            set: { cloud.setProviderEnabled(.icloud, $0); m.refreshVaultInfo() }
                        ))
                        .disabled(cloud.busy || (!cloud.icloudAvailable && !CloudSync.isProviderEnabled(.icloud, in: cloud.status)))
                        if let root = cloud.icloudRootURL {
                            Button(L.t("Folder", "Папка")) { NSWorkspace.shared.open(root) }
                                .disabled(cloud.busy)
                        }
                    }
                    if !cloud.icloudAvailable {
                        Text(L.t("iCloud Drive is not available on this Mac.", "iCloud Drive недоступен на этом Mac.")).font(.caption).foregroundStyle(.secondary)
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Toggle(L.t("Google Drive", "Google Диск"), isOn: Binding(
                            get: { CloudSync.isProviderEnabled(.googleDrive, in: cloud.status) },
                            set: { cloud.setProviderEnabled(.googleDrive, $0); m.refreshVaultInfo() }
                        ))
                        .disabled(cloud.busy || (!cloud.googleAvailable && !CloudSync.isProviderEnabled(.googleDrive, in: cloud.status)))
                        if let acc = cloud.googleAccounts.first(where: { $0.folderName == cloud.status.googleDriveAccount }) ?? cloud.googleAccounts.first {
                            Text(acc.displayLabel).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        if let root = cloud.googleRootURL {
                            Button(L.t("Folder", "Папка")) { NSWorkspace.shared.open(root) }
                                .disabled(cloud.busy)
                        }
                    }
                    if cloud.googleAccounts.isEmpty {
                        Text(L.t("Google Drive for Desktop not found in ~/Library/CloudStorage.", "Google Диск для Mac не найден в ~/Library/CloudStorage.")).font(.caption).foregroundStyle(.secondary)
                    }
                    Divider().padding(.vertical, 2)
                    let connectedBackend = RcloneCloudBackend.configuredBackendType(for: rcloneRemote, in: rcloneRemotes)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text(L.t("Fast transfer via rclone (optional)", "Быстрая передача через rclone (опционально)")).font(.callout.bold())
                            Spacer()
                            if let backend = connectedBackend {
                                Label(L.t("Connected (\(backend))", "Подключён (\(backend))"), systemImage: "checkmark.circle.fill")
                                    .font(.caption).foregroundStyle(.green)
                            } else if rcloneInstalled {
                                Label(L.t("Installed", "Установлен"), systemImage: "checkmark.circle.fill")
                                    .font(.caption).foregroundStyle(.secondary)
                            } else if rcloneInstalling {
                                HStack(spacing: 6) {
                                    ProgressView().controlSize(.small)
                                    Text(L.t("Installing…", "Установка…")).font(.caption).foregroundStyle(.secondary)
                                }
                            } else {
                                Button(L.t("Install rclone", "Установить rclone")) {
                                    installRcloneViaBrew()
                                }
                                .controlSize(.small)
                            }
                        }
                        HStack(spacing: 8) {
                            TextField("gdrive:Native Tactics/Apps", text: $rcloneRemote)
                                .textFieldStyle(.roundedBorder)
                                .font(.caption.monospaced())
                            if rcloneInstalled {
                                if connectedBackend != nil {
                                    Menu(L.t("Change…", "Изменить…")) {
                                        Button(L.t("Reconnect Google Drive…", "Переподключить Google Диск…")) {
                                            openRcloneConfigInTerminal(provider: .googleDrive)
                                        }
                                        Button(L.t("Connect iCloud Drive…", "Подключить iCloud Drive…")) {
                                            openRcloneConfigInTerminal(provider: .icloud)
                                        }
                                        Divider()
                                        Button(L.t("Other cloud (rclone config)…", "Другое облако (rclone config)…")) {
                                            openRcloneInteractiveConfigInTerminal()
                                        }
                                    }
                                    .controlSize(.small)
                                    .fixedSize()
                                } else {
                                    Button(L.t("Connect Google Drive", "Подключить Google Диск")) {
                                        openRcloneConfigInTerminal(provider: .googleDrive)
                                    }
                                    .controlSize(.small)
                                    Button(L.t("iCloud…", "iCloud…")) {
                                        openRcloneConfigInTerminal(provider: .icloud)
                                    }
                                    .controlSize(.small)
                                    .help(L.t("Experimental in rclone (requires Apple ID + 2FA; native macOS iCloud Drive is usually simpler).",
                                              "Экспериментально в rclone (требует Apple ID + 2FA; штатный iCloud Drive macOS обычно проще)."))
                                }
                            }
                        }
                        HStack(spacing: 8) {
                            Text(L.t("Chunk size:", "Размер чанка:"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Picker("", selection: $rcloneChunkSize) {
                                Text(L.t("Auto (recommended)", "Авто (рекомендуется)")).tag("auto")
                                Text("8 MB").tag("8M")
                                Text("16 MB").tag("16M")
                                Text(L.t("32 MB (recommended)", "32 МБ (рекомендуется)")).tag("32M")
                                Text("64 MB").tag("64M")
                                Text("128 MB").tag("128M")
                            }
                            .labelsHidden()
                            .controlSize(.small)
                            .frame(maxWidth: 210)
                            Spacer()
                        }
                        if !rcloneStatus.isEmpty {
                            Text(rcloneStatus).font(.caption2).foregroundStyle(.secondary)
                        }
                        if !rcloneRemote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && RcloneCloudBackend.validateRemote(rcloneRemote) == nil {
                            Text(L.t("Invalid rclone remote format (expected remote:path).", "Неверный формат rclone remote (ожидается remote:путь)."))
                                .font(.caption2).foregroundStyle(.red)
                        } else {
                            Text(L.t("Bypasses macOS FileProvider for fast resumable uploads and downloads. Auto mode tunes chunk size, streams, and rate limits per cloud provider (Google Drive: 32 MB, 4 streams).",
                                     "Обходит macOS FileProvider для быстрой выгрузки и загрузки с докачкой. Авторежим сам подбирает чанк, потоки и лимиты под ваше облако (Google Диск: 32 МБ, 4 потока)."))
                                .font(.caption2).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Text(L.t("Saves, library and achievements only. Keys and firmware are never uploaded.", "Только сохранения, библиотека и достижения. Ключи и прошивка никогда не загружаются.")).font(.caption).foregroundStyle(.secondary)
                    if let p = cloud.preview { Text(p).font(.caption).foregroundStyle(.blue) }
                    if let err = cloud.lastError { Text(err).font(.caption).foregroundStyle(.red) }
                    Text((cloud.status.lastSync.map { L.t("Last sync: ", "Последняя синхронизация: ") + $0 + " · " } ?? "") + cloud.status.result + L.t(" · Conflicts: ", " · Конфликты: ") + String(cloud.status.conflicts)).font(.caption)
                    HStack {
                        Button(L.t("Sync now", "Синхронизировать сейчас")) { cloud.sync() }
                            .disabled(CloudSync.effectiveEnabledProviders(cloud.status).isEmpty || cloud.running || cloud.busy)
                        if !cloud.conflictsList.isEmpty {
                            Button(L.t("Choose version (\(cloud.conflictsList.count))…",
                                       "Выбрать версию (\(cloud.conflictsList.count))…")) {
                                cloud.showConflictsSheet = true
                            }
                            .disabled(cloud.running || cloud.busy)
                        }
                        if cloud.busy { ProgressView().controlSize(.small) }
                    }
                }.padding(4)
            }
            .sheet(isPresented: $cloud.showConflictsSheet) { CloudConflictsSheet(cloud: cloud) }
            MetalNoticeView(m: m, compact: true)
            if let r = m.recheckResult { Text(r).font(.callout) }
            HStack {
                Button(L.t("Re-validate", "Проверить заново")) { m.recheck() }
                Button(L.t("Reset…", "Сбросить…"), role: .destructive) { m.confirmReset = true }
                Spacer()
                if m.busy { ProgressView().controlSize(.small) }
                if showDoneBar {
                    Button(L.t("Done", "Готово")) { m.showSettings = false; m.revalidate() }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .onAppear { refreshRcloneRemotes() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshRcloneRemotes()
        }
        .confirmationDialog(L.t("Remove the stored keys and firmware copies?", "Удалить сохранённые копии ключей и прошивки?"), isPresented: $m.confirmReset) {
            Button(L.t("Reset", "Сбросить"), role: .destructive) { m.showSettings = false; m.resetSetup() }
        } message: { Text(L.t("Only the copies in Application Support are removed; your original files stay where they are.", "Удаляются только копии в Application Support; ваши исходные файлы остаются на месте.")) }
    }
    private func installRcloneViaBrew() {
        let brewPaths = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]
        guard let brew = brewPaths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            rcloneStatus = L.t("Homebrew not found. Install Homebrew first, then run: brew install rclone",
                               "Homebrew не найден. Сначала установите Homebrew, затем выполните: brew install rclone")
            return
        }
        rcloneInstalling = true
        rcloneStatus = L.t("Installing rclone via Homebrew…", "Установка rclone через Homebrew…")
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: brew)
            p.arguments = ["install", "rclone"]
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            do {
                try p.run()
                _ = pipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                let ok = p.terminationStatus == 0 && RcloneCloudBackend.findBinary() != nil
                DispatchQueue.main.async {
                    rcloneInstalling = false
                    rcloneInstalled = ok
                    if ok { refreshRcloneRemotes() }
                    rcloneStatus = ok
                        ? L.t("rclone installed. Click Connect Google Drive to sign in.",
                              "rclone установлен. Нажмите «Подключить Google Диск», чтобы войти.")
                        : L.t("brew install rclone failed (code \(p.terminationStatus)).",
                              "Не удалось установить rclone (код \(p.terminationStatus)).")
                }
            } catch {
                DispatchQueue.main.async {
                    rcloneInstalling = false
                    rcloneStatus = error.localizedDescription
                }
            }
        }
    }

    private func openRcloneConfigInTerminal(provider: CloudProvider) {
        guard let bin = RcloneCloudBackend.findBinary() else { return }
        let cmd: String
        let defaultRemote: String
        switch provider {
        case .googleDrive:
            cmd = "'\(bin)' config create gdrive drive scope=drive"
            defaultRemote = "gdrive:Native Tactics/Apps"
        case .icloud:
            cmd = "'\(bin)' config create icloud iclouddrive"
            defaultRemote = "icloud:Native Tactics/Apps"
        }
        let script = "tell application \"Terminal\" to do script \"\(cmd)\""
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", script]
        try? p.run()
        if rcloneRemote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || provider == .icloud {
            rcloneRemote = defaultRemote
        }
    }

    private func openRcloneInteractiveConfigInTerminal() {
        guard let bin = RcloneCloudBackend.findBinary() else { return }
        let cmd = "'\(bin)' config"
        let script = "tell application \"Terminal\" to do script \"\(cmd)\""
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", script]
        try? p.run()
    }

    private func refreshRcloneRemotes() {
        guard let bin = RcloneCloudBackend.findBinary() else {
            rcloneInstalled = false
            rcloneRemotes = [:]
            return
        }
        rcloneInstalled = true
        DispatchQueue.global(qos: .utility).async {
            let map = RcloneCloudBackend.listConfiguredRemotes(binaryPath: bin)
            DispatchQueue.main.async {
                rcloneRemotes = map
            }
        }
    }

    func keysLine(_ snap: SetupSnapshot) -> String {
        if snap.loading { return L.t("Checking…", "Проверка…") }
        if let p = snap.keysProblem { return p }
        let s = snap.state
        let n = s.keysCount ?? 0, g = s.masterKeyMax ?? "?"
        return L.t("prod.keys: \(n) keys, master keys 00…\(g)", "prod.keys: \(n) ключей, мастер-ключи 00…\(g)")
    }
    func keysDetail(_ s: SetupState) -> String {
        let t: String = s.titleKeys ? L.t("stored", "сохранён") : L.t("none", "нет")
        return "title.keys: " + t + " · AES-GCM"
    }
    func firmwareLine(_ snap: SetupSnapshot) -> String {
        if snap.loading { return L.t("Checking…", "Проверка…") }
        if let p = snap.firmwareProblem { return p }
        let s = snap.state
        let v = s.firmwareVersion ?? "?", n = s.firmwareFiles.count, size = mb(s)
        return L.t("Firmware \(v) — \(n) files (version + fonts), \(size) MB", "Прошивка \(v) — \(n) файлов (версия + шрифты), \(size) МБ")
    }
    func mb(_ s: SetupState) -> String { String(format: "%.1f", Double(s.firmwareFiles.values.reduce(0, +)) / 1_048_576) }
}

/// First run (or stored copies became invalid): Notice → Keys → Firmware.
struct SetupView: View {
    @ObservedObject var m: WizardModel
    let steps: [WizardModel.Step] = [.notice, .keys, .firmware, .metal]
    var body: some View {
        NavigationSplitView {
            List(steps, id: \.self, selection: Binding(get: { m.step }, set: { if let s = $0, m.accepted || s == .notice { m.step = s } })) { s in
                HStack { StepTitle(step: s); Spacer(); if done(s) { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) } }
            }
            .navigationSplitViewColumnWidth(170)
        } detail: {
            VStack(alignment: .leading, spacing: 0) {
                if let msg = m.setupMessage {
                    Label(msg, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).padding(.horizontal, 20).padding(.top, 14)
                }
                Group {
                    switch m.step {
                    case .notice: NoticeView(m: m)
                    case .keys: KeysView(m: m)
                    case .metal: ScrollView { MetalNoticeView(m: m, compact: false).frame(maxWidth: .infinity, alignment: .leading) }
                    default: FirmwareView(m: m)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(20)
                Divider()
                HStack {
                    if m.busy { ProgressView().controlSize(.small); Text(L.t("Reading…", "Чтение…")).foregroundStyle(.secondary) }
                    Spacer()
                    if m.accepted {
                        Button(L.t("Open Library (set up later)", "Открыть библиотеку (настроить позже)")) {
                            m.skipSetupForNow()
                        }
                        .help(L.t("Go straight to the Library to connect Cloud sync, restore keys from Vault, or manage games. You can set up keys and firmware anytime in Settings.",
                                   "Перейти в библиотеку, чтобы подключить облако, восстановить ключи из сейфа или управлять играми. Ключи и прошивку можно настроить позже в Настройках."))
                    }
                    Button(L.t("Back", "Назад")) { if let s = WizardModel.Step(rawValue: m.step.rawValue - 1) { m.step = s } }.disabled(m.step == .notice || m.building)
                    if m.step == .metal {
                        Button(L.t("Finish", "Готово")) { m.finishSetup() }.keyboardShortcut(.defaultAction)
                            .disabled(!(m.keys?.ok == true && m.firmware?.version != nil) || m.metalInstalling || m.metalNeedsAttention)
                    } else {
                        Button(L.t("Next", "Далее")) {
                            // notice accepted and keys/firmware already stored: straight to the library
                            let snap = m.setupSnapshot
                            if m.step == .notice && !snap.loading && snap.keysProblem == nil && snap.firmwareProblem == nil { m.revalidate() }
                            else if let s = WizardModel.Step(rawValue: m.step.rawValue + 1) { m.step = s }
                        }
                            .keyboardShortcut(.defaultAction).disabled(!canNext)
                    }
                }.padding(12)
            }
        }
        .navigationTitle("Native Tactics")
        .frame(minWidth: 820, minHeight: 560)
    }
    func done(_ s: WizardModel.Step) -> Bool {
        switch s {
        case .notice: return m.accepted
        case .keys: return m.keys?.ok == true
        case .firmware: return m.firmware?.version != nil
        case .metal: return m.metal?.ok == true || m.metalSkipApplies
        case .game: return m.base != nil && m.gameProblems.isEmpty
        case .build: return m.result == 0
        }
    }
    var canNext: Bool {
        switch m.step {
        case .notice: return m.accepted
        case .keys: return m.keys?.ok == true
        case .firmware: return m.keys?.ok == true && m.firmware?.version != nil
        case .metal: return false
        case .game: return m.request != nil
        case .build: return false
        }
    }
}

/// Metal toolchain status and the notice when it is missing (setup step, settings, before a build).
/// Apple's licence does not allow shipping Xcode's Metal compiler, so the user installs it (or continues without).
struct MetalNoticeView: View {
    @ObservedObject var m: WizardModel
    var compact: Bool
    var body: some View {
        let t = m.metal
        VStack(alignment: .leading, spacing: compact ? 6 : 12) {
            if !compact {
                Text(L.t("Metal shader compiler", "Компилятор шейдеров Metal")).font(.title.bold())
                Text(L.t("With Xcode's Metal Toolchain, Native Tactics compiles the game's shaders into the app while building, so the first start (and a moved app) needs no shader compiling. It is part of Xcode and cannot be included in Native Tactics (Apple's licence). Built games never need Xcode or the toolchain.",
                         "С Metal Toolchain из Xcode Native Tactics компилирует шейдеры игры прямо в приложение при сборке — первому запуску (и перемещённому приложению) не нужно их компилировать. Toolchain входит в Xcode и не может поставляться вместе с Native Tactics (лицензия Apple). Собранным играм Xcode и toolchain не нужны."))
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    if let t {
                        HStack {
                            Label(t.label + (t.developerDir.map { " — \($0)" } ?? ""), systemImage: t.ok ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(t.ok ? Color.green : Color.orange).font(.headline)
                            Spacer()
                            if !t.ok && m.metalSkipApplies { Text(L.t("continuing without it", "продолжаем без него")).font(.caption).foregroundStyle(.secondary) }
                        }
                        Text(t.detail(for: m.metalEngineID)).font(.callout).fixedSize(horizontal: false, vertical: true)
                        if !t.ok && !t.hasXcode {
                            Text(L.t("1. Install Xcode from the Mac App Store.  2. Open it once and accept its licence (it installs its components).  3. Come back and press “Install Metal Toolchain” (about 0.9 GB on disk).",
                                     "1. Установите Xcode из Mac App Store.  2. Откройте его один раз и примите лицензию (он установит свои компоненты).  3. Вернитесь и нажмите «Установить Metal Toolchain» (около 0,9 ГБ на диске)."))
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        } else if !t.ok, let x = t.xcodeDir {
                            Text(L.t("Xcode \(t.xcodeVersion ?? "") found (\(x)); the Metal Toolchain component is downloaded by Apple's xcodebuild (about 0.9 GB on disk). Xcode's licence must be accepted first (open Xcode once).",
                                     "Найден Xcode \(t.xcodeVersion ?? "") (\(x)); компонент Metal Toolchain скачивает xcodebuild от Apple (около 0,9 ГБ на диске). Сначала нужно принять лицензию Xcode (откройте Xcode один раз)."))
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        if m.metalInstalling || m.metalProgress != nil {
                            if let p = m.metalProgress { ProgressView(value: p) } else { ProgressView().progressViewStyle(.linear) }
                            if m.metalInstalling && m.metalProgress == nil && m.metalWatch.showNotice {
                                Text(L.t("Xcode has not reported download progress for a minute. You can wait or check Metal Toolchain in Xcode → Settings → Components.",
                                         "За минуту Xcode не сообщил о ходе загрузки. Можно подождать или проверить Metal Toolchain в Xcode → Настройки → Компоненты."))
                                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                            if let l = m.metalLog.last { Text(l).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                        }
                        if let r = m.metalResult, r != 0 {
                            Text(L.t("Installation failed (code \(r)). Open Xcode once to accept its licence, then try again.", "Установка не удалась (код \(r)). Откройте Xcode один раз и примите лицензию, затем повторите."))
                                .foregroundStyle(.red).font(.caption)
                        }
                        if !t.ok {
                            HStack {
                                if t.hasXcode {
                                    Button(L.t("Install Metal Toolchain", "Установить Metal Toolchain")) { m.installMetal() }.disabled(m.metalInstalling)
                                } else {
                                    Button(L.t("Get Xcode in the App Store", "Xcode в App Store")) { NSWorkspace.shared.open(MetalToolchain.appStore) }
                                }
                                if !m.metalSkipped && m.canSkipMetal {
                                    Button(L.t("Continue without it", "Продолжить без него")) { m.skipMetal() }.disabled(m.metalInstalling)
                                }
                                Spacer()
                                Button(L.t("Check again", "Проверить снова")) { m.recheckMetal() }.disabled(m.metalInstalling)
                            }
                        }
                    } else {
                        HStack { ProgressView().controlSize(.small); Text(L.t("Looking for Xcode…", "Поиск Xcode…")) }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
            }
        }
    }
}

struct NoticeView: View {
    @ObservedObject var m: WizardModel
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Native Tactics").font(.largeTitle.bold())
            Text(L.t("Build native macOS apps from your own games using recompilation engines.",
                     "Собирайте нативные приложения macOS из своих игр с помощью движков рекомпиляции.")).font(.title3)
            GroupBox(L.t("Legal notice", "Правовое уведомление")) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L.t("• No keys, firmware or games are included in this app or its engines.", "• В приложении и движках нет ключей, прошивки и игр."))
                    Text(L.t("• You supply your own dumps: prod.keys, firmware and game files dumped from your own console and cartridges / purchases.",
                             "• Вы используете только собственные дампы: prod.keys, прошивку и файлы игр со своей консоли и своих картриджей / покупок."))
                    Text(L.t("• The built apps are for your personal use only; do not share them — they contain game data.",
                             "• Собранные приложения — только для личного использования; не распространяйте их: внутри данные игры."))
                    Text(L.t("• Keys stay on this Mac (a private copy in ~/Library/Application Support/\(Paths.support.lastPathComponent)) and are never written into built apps.",
                             "• Ключи остаются на этом Mac (личная копия в ~/Library/Application Support/\(Paths.support.lastPathComponent)) и никогда не записываются в собранные приложения."))
                    Text(L.t("• This is an independent project, unaffiliated with console manufacturers.",
                             "• Это независимый проект, не связанный с производителями консолей."))
                }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
            }
            Toggle(L.t("I understand and will only use my own legally obtained dumps", "Понимаю и использую только свои законно полученные дампы"),
                   isOn: Binding(get: { m.accepted }, set: { m.accepted = $0; Prefs.d.set($0, forKey: "legalAccepted") }))
            Spacer()
        }
    }
}

struct PathRow: View {
    let title: String; let path: String; let action: () -> Void
    var body: some View {
        HStack {
            Text(title).frame(width: 150, alignment: .leading)
            Text(path.isEmpty ? L.t("not selected", "не выбрано") : path).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(path.isEmpty ? .secondary : .primary).frame(maxWidth: .infinity, alignment: .leading)
            Button(L.t("Choose…", "Выбрать…"), action: action)
        }
    }
}

struct WorkFolderRow: View {
    @ObservedObject var m: WizardModel
    @AppStorage(ShaderSnapshotPolicy.preferenceKey, store: Prefs.d) private var reuseMetal = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            PathRow(title: L.build("Working folder", "Рабочая папка"), path: m.workDirRoot) {
                if let path = pick(files: false, dirs: true).first { select(path) }
            }
            if m.workDirRoot != Paths.defaultWorkDirRoot.path {
                Button(L.build("Use Default", "По умолчанию")) { select(nil) }.controlSize(.small)
            } else if EngineKitStore.Context.current.managed {
                Toggle(L.build("Reuse Metal shaders and pipelines across builds",
                               "Повторно использовать шейдеры и конвейеры Metal"), isOn: $reuseMetal)
                    .controlSize(.small)
                if reuseMetal {
                    Text(L.build("Full nxnative builds only. Up to 16 GiB for shaders and 8 GiB for pipelines. Turning this off keeps existing files.",
                                 "Только для полных сборок nxnative. До 16 ГиБ на шейдеры и 8 ГиБ на конвейеры. При выключении файлы сохраняются."))
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !m.building {
                ManagedStorageView(root: m.workDirRoot, library: m.library.entries).id(m.workDirRoot)
            }
        }
        .disabled(m.building)
    }

    private func select(_ path: String?) {
        do { try m.setWorkDirRoot(path) }
        catch {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = String(describing: error)
            alert.runModal()
        }
    }
}

struct VaultPassphraseSheet: View {
    enum Mode { case export, restore }
    @ObservedObject var m: WizardModel
    let mode: Mode
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(mode == .export
                 ? L.t("Save to cloud vault", "Сохранить в облачный сейф")
                 : L.t("Restore from cloud vault", "Восстановить из облачного сейфа")).font(.headline)
            Text(mode == .export
                 ? L.t("Enter the master passphrase (min. \(SetupVault.minNewPassphraseLength) characters). It never leaves this Mac unencrypted. The vault uses PBKDF2-HMAC-SHA256 (600,000 iterations) + AES-256-GCM.",
                       "Введите мастер-фразу (мин. \(SetupVault.minNewPassphraseLength) символов). Она не покидает этот Mac в открытом виде. Сейф шифруется PBKDF2-HMAC-SHA256 (600 000 итераций) + AES-256-GCM.")
                 : L.t("Enter the master passphrase. It never leaves this Mac unencrypted.",
                       "Введите мастер-фразу. Она не покидает этот Mac в открытом виде.")).font(.caption).foregroundStyle(.secondary)
            SecureField(L.t("Master passphrase", "Мастер-фраза"), text: $m.vaultPassphrase)
                .textFieldStyle(.roundedBorder)
            if let err = m.vaultError { Text(err).foregroundStyle(.red).font(.caption) }
            HStack {
                Button(L.t("Cancel", "Отмена")) {
                    m.vaultPassphrase = ""; m.vaultError = nil
                    if mode == .export { m.showVaultExport = false } else { m.showVaultRestore = false }
                }
                Spacer()
                Button(mode == .export ? L.t("Save", "Сохранить") : L.t("Restore", "Восстановить")) {
                    let p = m.vaultPassphrase
                    if mode == .export { m.exportVault(passphrase: p) } else { m.restoreVault(passphrase: p) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(m.vaultBusy || m.vaultPassphrase.count < (mode == .export ? SetupVault.minNewPassphraseLength : SetupVault.minLegacyPassphraseLength))
                if m.vaultBusy { ProgressView().controlSize(.small) }
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

struct CloudConflictsSheet: View {
    @ObservedObject var cloud: CloudModel
    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L.t("Choose save version", "Выбор версии сохранения")).font(.headline)
            Text(L.t("Conflict copies were kept when both this Mac and the cloud had different saves. Pick which version to keep.",
                     "Конфликтные копии появились, когда на этом Mac и в облаке были разные сохранения. Выберите, какую версию оставить."))
                .font(.caption).foregroundStyle(.secondary)
            if cloud.conflictsList.isEmpty {
                Text(L.t("No conflicts.", "Конфликтов нет.")).foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(cloud.conflictsList) { conflict in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(conflict.titleID).font(.callout.monospaced())
                                Text(conflict.providerName + " · " + conflict.label).font(.caption).foregroundStyle(.secondary)
                                Text(L.t("Local: ", "Локальная: ") + Self.format(conflict.localDate)
                                      + L.t(" · Conflict copy: ", " · Конфликтная копия: ") + Self.format(conflict.conflictDate))
                                    .font(.caption)
                                HStack {
                                    Button(L.t("Keep local", "Оставить локальную")) {
                                        cloud.resolveConflict(conflict, keepLocal: true)
                                    }
                                    .disabled(cloud.busy || cloud.running)
                                    Button(L.t("Restore this copy", "Восстановить эту копию")) {
                                        cloud.resolveConflict(conflict, keepLocal: false)
                                    }
                                    .disabled(cloud.busy || cloud.running)
                                }
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.secondary.opacity(0.08))
                            .cornerRadius(6)
                        }
                    }
                }
                .frame(maxHeight: 360)
            }
            if let err = cloud.lastError { Text(err).foregroundStyle(.red).font(.caption) }
            HStack {
                Spacer()
                if cloud.busy { ProgressView().controlSize(.small) }
                Button(L.t("Done", "Готово")) { cloud.showConflictsSheet = false }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520)
    }
    private static func format(_ date: Date?) -> String {
        guard let date else { return L.t("unknown", "неизвестно") }
        return dateFormatter.string(from: date)
    }
}

struct KeysView: View {
    @ObservedObject var m: WizardModel
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L.t("Keys", "Ключи")).font(.title.bold())
            Text(L.t("prod.keys from your own console (Lockpick_RCM). title.keys is optional. You choose them once: a private copy is kept for every later build.",
                     "prod.keys с вашей консоли (Lockpick_RCM). title.keys — по желанию. Указываются один раз: личная копия хранится для всех следующих сборок.")).foregroundStyle(.secondary)
            PathRow(title: "prod.keys", path: m.keysPath) { if let p = pick(types: ["keys"]).first ?? nil { m.setKeys(p) } }
            PathRow(title: L.t("title.keys (optional)", "title.keys (необяз.)"), path: m.titleKeysPath) { if let p = pick(types: ["keys"]).first { m.setTitleKeys(p) } }
            if let k = m.keys {
                Label(k.summary, systemImage: k.ok ? "checkmark.seal.fill" : "xmark.octagon.fill").foregroundStyle(k.ok ? .green : .red)
            }
            if m.vaultInfo != nil {
                Button(L.t("Restore from cloud vault…", "Восстановить из облачного сейфа…")) {
                    m.vaultPassphrase = ""; m.vaultError = nil; m.showVaultRestore = true
                }
                .disabled(m.vaultBusy)
                .help(L.t("Decrypt keys and firmware from your E2E cloud vault with the master passphrase.",
                          "Расшифровать ключи и прошивку из E2E облачного сейфа мастер-фразой."))
            }
            GroupBox(L.t("Found on this Mac (Ryujinx / Ryubing / yuzu…)", "Найдено на этом Mac (Ryujinx / Ryubing / yuzu…)")) {
                VStack(alignment: .leading) {
                    if m.detectedKeys.isEmpty { Text(L.t("No emulator keys found", "Ключей эмуляторов не найдено")).foregroundStyle(.secondary) }
                    ForEach(m.detectedKeys, id: \.self) { p in
                        HStack { Text(p).lineLimit(1).truncationMode(.middle); Spacer(); Button(L.t("Use", "Использовать")) { m.setKeys(p) } }
                    }
                    Button(L.t("Search again", "Искать снова")) { m.detectedKeys = Keys.autodetect() }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
            }
            Spacer()
        }
        .onAppear { m.refreshVaultInfo() }
        .sheet(isPresented: $m.showVaultRestore) { VaultPassphraseSheet(m: m, mode: .restore) }
        .confirmationDialog(L.t("Replace the local keys and firmware?", "Заменить локальные ключи и прошивку?"),
                            isPresented: $m.confirmVaultRestoreOverwrite) {
            Button(L.t("Replace local set", "Заменить локальный комплект"), role: .destructive) { m.confirmRestoreOverwrite() }
            Button(L.t("Cancel", "Отмена"), role: .cancel) { m.confirmVaultRestoreOverwrite = false }
        } message: {
            Text(L.t("This Mac already has keys or firmware. Restoring from the vault will replace them.",
                     "На этом Mac уже есть ключи или прошивка. Восстановление из сейфа заменит их."))
        }
    }
}

struct FirmwareView: View {
    @ObservedObject var m: WizardModel
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L.t("Firmware", "Прошивка")).font(.title.bold())
            Text(L.t("A folder of firmware NCAs from your console, chosen once. Only the files builds need (version + system fonts, about 18 MB) are copied, so moving or deleting the folder later is fine.",
                     "Папка с NCA прошивки вашей консоли, указывается один раз. Копируются только нужные сборке файлы (версия и системные шрифты, около 18 МБ), поэтому папку потом можно переместить или удалить.")).foregroundStyle(.secondary)
            PathRow(title: L.t("Firmware folder", "Папка прошивки"), path: m.firmwarePath) { if let p = pick(files: false, dirs: true).first { m.setFirmware(p) } }
            if let f = m.firmware {
                if let v = f.version { Label(L.t("Firmware \(v) stored — \(f.fontNCAs) font packages", "Прошивка \(v) сохранена — пакетов шрифтов: \(f.fontNCAs)"), systemImage: "checkmark.seal.fill").foregroundStyle(.green) }
                else { Label(f.error ?? L.t("version not found", "версия не найдена"), systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            }
            if let e = m.firmwareError { Label(e, systemImage: "xmark.octagon.fill").foregroundStyle(.red) }
            if m.keys?.ok != true { Text(L.t("Choose the keys first.", "Сначала укажите ключи.")).foregroundStyle(.secondary) }
            Spacer()
        }
    }
}

struct GameCard: View {
    let g: GameInfo
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if let i = g.icon, let img = NSImage(contentsOfFile: i) { Image(nsImage: img).resizable().frame(width: 96, height: 96).clipShape(RoundedRectangle(cornerRadius: 12)) }
            else { RoundedRectangle(cornerRadius: 12).fill(.quaternary).frame(width: 96, height: 96).overlay(Image(systemName: "gamecontroller").font(.largeTitle)) }
            VStack(alignment: .leading, spacing: 4) {
                Text(g.displayName).font(.title2.bold())
                if let e = g.error { Text(e).foregroundStyle(.red) }
                else {
                    if let warning = g.inputWarning { Text(warning).foregroundStyle(.orange) }
                    Text("\(g.publisher)  ·  \(g.roleLabel)").foregroundStyle(.secondary)
                    Text("Title ID: \(g.titleID)").font(.body.monospaced())
                    Text(L.t("Version", "Версия") + ": \(g.displayVersion.isEmpty ? "—" : g.displayVersion)\(g.versionNumber.map { " (v\($0))" } ?? "")")
                    if let pr = ProfileStore.shared.profile(g.applicationID) {
                        Text(L.t("Profile", "Профиль") + ": \(pr.engine) · \(pr.statusLabel)\(pr.pacing?.fps_target.map { " · \($0) fps" } ?? "")").font(.callout).foregroundStyle(.green)
                    }
                    Text("\(g.container.uppercased())  ·  \((g.path as NSString).lastPathComponent)").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
        }
    }
}

struct GameView: View {
    @ObservedObject var m: WizardModel
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(L.t("Game", "Игра")).font(.title.bold())
                HStack {
                    Text(L.t("Game folder (recommended)", "Папка с игрой (рекомендуется)")).frame(width: 150, alignment: .leading)
                    Text(L.t("NSP/XCI + update + DLC auto-detected", "NSP/XCI + обновление + DLC подхватываются сами")).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    Button(L.t("Choose folder…", "Выбрать папку…")) { if let p = pick(files: false, dirs: true).first { m.setGameFolder(p) } }
                }
                HStack {
                    let visibleEngines = EngineRegistry.shared.engines.filter { $0.id != "macnativegames" }
                    Text(L.t("Engine", "Движок")).frame(width: 160, alignment: .leading)
                    if visibleEngines.count <= 1, let nx = visibleEngines.first {
                        HStack(spacing: 6) {
                            Text(nx.name)
                            Text(nx.available ? L.t("ready", "готов") : L.t("not configured", "не настроен"))
                                .font(.caption).foregroundStyle(nx.available ? .green : .orange)
                        }
                    } else {
                        Picker("", selection: Binding(get: { m.preferredEngine ?? "nxnative" }, set: { m.preferredEngine = $0; m.refreshCompat() })) {
                            ForEach(visibleEngines) { e in
                                Text("\(e.name)\(e.available ? "" : " — missing")").tag(e.id)
                            }
                        }.labelsHidden()
                    }
                }
                PathRow(title: L.t("Base game (NSP/XCI/NUP/dump)", "Базовая игра (NSP/XCI/NUP/dump)"), path: m.base?.path ?? "") {
                    if let p = pick(types: NxNativeInput.packageExts.union(["nup"]).sorted()).first { m.setBase(p) }
                }
                .help(L.build("Switch 2 NUP files build without keys.", "Файлы NUP для Switch 2 собираются без ключей."))
                if m.keysOptionalForBase {
                    HStack {
                        Text(L.t("Title ID (16 hex)", "Title ID (16 hex)")).frame(width: 150, alignment: .leading)
                        TextField("0100…", text: $m.titleIDOverride)
                            .onChange(of: m.titleIDOverride) { _, _ in m.applyTitleIDOverride() }
                    }
                }
                PathRow(title: L.t("Update NSP (optional)", "Обновление NSP (необяз.)"), path: m.update?.path ?? "") { if let p = pick(types: ["nsp", "nsz", "xcz"]).first { m.setUpdate(p) } }
                HStack {
                    Text(m.preferredEngine == "nxnative"
                         ? L.build("DLC NSP/NSZ (optional)", "DLC NSP/NSZ (необяз.)")
                         : L.t("DLC NSPs (optional)", "DLC NSP (необяз.)"))
                        .frame(width: 150, alignment: .leading)
                    Text(m.dlc.isEmpty ? L.t("none", "нет") : L.t("\(m.dlc.count) selected", "выбрано: \(m.dlc.count)")).frame(maxWidth: .infinity, alignment: .leading)
                    Button(L.t("Add…", "Добавить…")) { m.addDLC(pick(multiple: true, types: ["nsp", "nsz"])) }
                    if m.keysOptionalForBase, m.cachedInputKind == .nup, !m.cachedNupHasEmbeddedDLC {
                        Button(L.t("DLC folder…", "Папка DLC…")) {
                            if let p = pick(files: false, dirs: true).first { m.setAocDir(p) }
                        }
                    }
                    Button(L.t("Clear", "Очистить")) { m.invalidateInspections(); m.dlc = []; m.rebuildCachedRequest() }.disabled(m.dlc.isEmpty)
                }
                if let b = m.base {
                    Divider()
                    GameCard(g: b)
                    if b.error == nil {
                        Label(m.compat.label, systemImage: icon).foregroundStyle(color).font(.headline)
                        if let e = m.compat.engine { Text(L.t("Engine", "Движок") + ": \(e.name)").foregroundStyle(.secondary) }
                        if let n = m.compat.notes { Text(n).foregroundStyle(.secondary) }
                    }
                }
                if let u = m.update { Text(L.t("Update", "Обновление") + ": \(u.titleID)  \(u.displayVersion)\(u.versionNumber.map { " (v\($0))" } ?? "")\(u.error.map { " — \($0)" } ?? "")") }
                ForEach(m.dlc, id: \.path) { d in Text("DLC: \(d.titleID)  \((d.path as NSString).lastPathComponent)").font(.callout).lineLimit(1).truncationMode(.middle) }
                ForEach(m.base == nil ? [] : m.gameProblems, id: \.self) { p in Label(p, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }

                DisclosureGroup(L.t("Controls (in the game)", "Управление (в игре)"), isExpanded: $m.showGameControlsHelp) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L.t("Mouse click = touchscreen (language menu, on-screen buttons).", "Клик мыши = сенсорный экран (меню языка, экранные кнопки).")).font(.callout)
                        Text(L.t("Keys are physical positions (any country/layout; never characters): Enter/J=A, K/Space=B, I=X, U=Y, WASD=stick, F/T/H/G=D-pad, Esc/Tab=Minus. Click = touchscreen at cursor. Key 7 = mouse-look.", "Клавиши — физические позиции (любая страна/раскладка; не буквы): Enter/J=A, K/Пробел=B, I=X, U=Y, WASD=стик, F/T/H/G=крест, Esc/Tab=Minus. Клик = тачскрин в точке курсора. Клавиша 7 = обзор мышью.")).font(.callout)
                        Text(L.t("Any Mac gamepad works; face buttons follow on-screen prompts.", "Любой геймпад Mac; кнопки соответствуют подсказкам на экране.")).font(.callout)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
                }
            }
        }
    }
    var icon: String { switch m.compat { case .supported: return "checkmark.seal.fill"; case .profileAvailable: return "info.circle"; case .verifiedExperimental: return "flask.fill"; case .experimental: return "exclamationmark.triangle.fill"; default: return "xmark.octagon.fill" } }
    var color: Color { switch m.compat { case .supported: return .green; case .verifiedExperimental: return .blue; case .profileAvailable, .experimental: return .orange; default: return .red } }
}

private struct CopyLogButton: View {
    let m: WizardModel
    @State private var feedback = LogCopyFeedback()

    private var title: String {
        switch feedback.status {
        case .idle: return L.t("Copy log", "Копировать журнал")
        case .copying: return L.t("Copying log…", "Копирование журнала…")
        case .copied: return L.t("Log copied", "Журнал скопирован")
        case .failed: return L.t("Copy failed. Retry", "Журнал не скопирован. Повторить")
        }
    }

    var body: some View {
        Button(title) { feedback.begin() }
            .task(id: feedback.request) { @MainActor [id = feedback.request] in
                guard let id, !Task.isCancelled else { return }
                let text = await m.logTextForCopy()
                guard !Task.isCancelled, feedback.request == id else { return }
                feedback.finish(id, text: text) { value in
                    let board = NSPasteboard.general
                    board.clearContents()
                    return board.setString(value, forType: .string)
                }
                do { try await LogCopyFeedback.waitForDisplay() } catch { return }
                feedback.dismiss(id)
            }
            .onDisappear { feedback = LogCopyFeedback() }
    }
}

struct BuildView: View {
    @ObservedObject var m: WizardModel

    private var logFileActions: some View {
        Group {
            Button(L.t("Save log…", "Сохранить журнал…")) { m.saveLog() }
            Button(L.t("Show log in Finder", "Журнал в Finder")) { m.revealLog() }.disabled(m.logURL == nil)
        }
    }

    var body: some View {
        let canBuild = m.request != nil && !m.building && !m.inspectPending && m.pendingInspectionsForTest == 0
        VStack(alignment: .leading, spacing: 12) {
            Text(L.t("Build", "Сборка")).font(.title.bold())
            PathRow(title: L.t("Output folder", "Папка для приложения"), path: m.outDir) {
                if let p = pick(files: false, dirs: true).first { m.outDir = p; m.rebuildCachedRequest() }
            }
            WorkFolderRow(m: m)
            HStack {
                Text(L.t("App name", "Имя приложения")).frame(width: 150, alignment: .leading)
                TextField("", text: $m.appName).onChange(of: m.appName) { _, _ in m.rebuildCachedRequest() }
            }
            if let r = m.request { Text("→ \(r.outApp)").font(.callout.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
            HStack(spacing: 10) {
                Button(m.building ? L.t("Building…", "Сборка…") : L.t("Build", "Собрать")) { m.requestBuild() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canBuild)
                if m.building { Button(L.t("Cancel", "Отмена")) { m.cancel() } }
                if m.result == 0 {
                    Button(L.t("Launch", "Запустить")) { m.launch() }.buttonStyle(.borderedProminent)
                    Button(L.t("Show in Finder", "Показать в Finder")) { m.reveal() }
                }
            }
            if !canBuild, let reason = m.buildBlockReason {
                HStack(spacing: 8) {
                    Label(reason, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
                    if !m.cachedKeysOptional && (m.setupSnapshot.keysProblem != nil || m.setupSnapshot.firmwareProblem != nil) {
                        Button(L.t("Open Settings…", "Открыть настройки…")) { m.openSettings(tab: .setup) }
                            .controlSize(.small)
                    }
                }
            }
            if !ProcessInfo.processInfo.isOperatingSystemAtLeast(
                OperatingSystemVersion(majorVersion: 26, minorVersion: 6, patchVersion: 0)) {
                Label(L.t("This Mac runs macOS \(ProcessInfo.processInfo.operatingSystemVersion.majorVersion). The launcher works here, but building and playing game apps needs macOS 26 or later (Metal 4). The nxnative engine also needs macOS 26.6+ and Xcode 27.2.",
                          "На этом Mac macOS \(ProcessInfo.processInfo.operatingSystemVersion.majorVersion). Лаунчер здесь работает, но для сборки и запуска игр нужна macOS 26 или новее (Metal 4). Движку nxnative также нужны macOS 26.6+ и Xcode 27.2."),
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if m.building || m.progress > 0 {
                ProgressView(value: m.progress).progressViewStyle(.linear)
            }
            if m.progressDetails.stopped || (m.building && (!m.progressDetails.stage.isEmpty || m.progressDetails.cacheChange != nil)) {
                BuildProgressDetails(progress: m.progressDetails)
            }
            if let r = m.result, r != 0 {
                Label(L.t("Build failed (exit \(r)). See the build log below.", "Сборка не удалась (код \(r)). Подробности — в журнале ниже."), systemImage: "xmark.octagon.fill").foregroundStyle(.red)
                if let h = m.buildHint {
                    Text(h).font(.callout).foregroundStyle(.red).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
            if m.result == 0 {
                Label(L.t("Ready — your native app is built", "Готово — нативное приложение собрано"), systemImage: "checkmark.seal.fill")
                    .font(.headline).foregroundStyle(.green)
                if let warning = m.versionWarning {
                    Label(warning.text, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(.orange).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
            if !m.log.isEmpty || m.logURL != nil {
                HStack {
                    CopyLogButton(m: m)
                    ViewThatFits(in: .horizontal) {
                        HStack { logFileActions }
                        Menu { logFileActions } label: { Image(systemName: "ellipsis.circle") }
                            .fixedSize()
                            .accessibilityLabel(L.t("Build log", "Подробный журнал"))
                    }
                }.controlSize(.small)
                DisclosureGroup(L.t("Build log", "Подробный журнал"), isExpanded: $m.showBuildLog) {
                    ScrollViewReader { sv in
                        ScrollView {
                            Text(m.log.joined(separator: "\n"))
                                .font(.system(size: 11, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(6)
                                .id("logbody")
                        }
                        .frame(height: 160)
                        .defaultScrollAnchor(.bottom)
                        .background(Color(nsColor: .textBackgroundColor)).border(.quaternary)
                        .onChange(of: m.logRevision) { _, _ in if !m.log.isEmpty { sv.scrollTo("logbody", anchor: .bottom) } }
                    }
                }
                .id("build-log")
            }
            if m.metal?.ok == false { MetalNoticeView(m: m, compact: true) }
        }
        .confirmationDialog(
            L.t("Replace existing app?", "Заменить существующее приложение?"),
            isPresented: Binding(
                get: { m.confirmOverwriteAppPath != nil },
                set: { if !$0 { m.confirmOverwriteAppPath = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(L.t("Replace App", "Заменить приложение"), role: .destructive) {
                m.confirmOverwriteAppPath = nil
                m.build()
            }
            Button(L.t("Choose Another Folder…", "Выбрать другую папку…")) {
                m.confirmOverwriteAppPath = nil
                if let p = pick(files: false, dirs: true).first { m.outDir = p; m.rebuildCachedRequest() }
            }
            Button(L.t("Cancel", "Отмена"), role: .cancel) { m.confirmOverwriteAppPath = nil }
        } message: {
            Text(L.t("An app already exists at \(m.confirmOverwriteAppPath ?? ""). Building will replace it (saves are kept).",
                     "По пути \(m.confirmOverwriteAppPath ?? "") уже есть приложение. Сборка заменит его (сохранения не затронутся)."))
        }
    }
}

final class SettingsModel: ObservableObject {
    @Published var paths: [String: String] = Dictionary(uniqueKeysWithValues: EngineRegistry.shared.engines.map { ($0.id, $0.path) })
    @Published var lang = Prefs.d.string(forKey: "language") ?? "system"
    @Published var diagBusy = false
    @Published var diagStatus = ""
    @Published var dataRootMode: DataRootMode = Paths.mode

    func refreshDataRoot() {
        dataRootMode = Paths.mode
        if case .custom(let url) = dataRootMode {
            try? Paths.writePortableMarker(in: url)
        }
    }
}

struct SettingsView: View {
    @StateObject var s = SettingsModel()
    var wizard: WizardModel?
    var isSheet: Bool = false
    @EnvironmentObject var locale: LocaleState
    @ObservedObject private var updater = AppUpdater.shared
    @AppStorage(LaunchIntroPrefs.showKey) private var showLaunchIntro = true
    var paths: [String: String] { get { s.paths } nonmutating set { s.paths = newValue } }
    @State private var localTab: WizardModel.SettingsTab = .general
    private var activeTab: WizardModel.SettingsTab { wizard?.settingsTab ?? localTab }
    private func selectTab(_ tab: WizardModel.SettingsTab) {
        if let wizard { wizard.settingsTab = tab } else { localTab = tab }
    }

    private func sidebarRow(_ title: String, icon: String, tab: WizardModel.SettingsTab) -> some View {
        let selected = activeTab == tab
        return Button {
            selectTab(tab)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .frame(width: 18)
                    .foregroundStyle(selected ? .white : .secondary)
                Text(title)
                    .lineLimit(1)
                    .foregroundStyle(selected ? .white : .primary)
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 7).fill(selected ? Color.accentColor : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L.t("Settings", "Настройки"))
                        .font(.headline)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 4)
                    sidebarRow(L.t("General", "Общие"), icon: "gearshape", tab: .general)
                    if wizard != nil {
                        sidebarRow(L.t("Keys & Cloud", "Ключи и облако"), icon: "key.fill", tab: .setup)
                    }
                    sidebarRow(L.t("Engines", "Движки"), icon: "hammer", tab: .engines)
                    Spacer()
                }
                .padding(10)
                .frame(width: 176)
                .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))

                Divider()

                Group {
                    switch activeTab {
                    case .general, .diagnostics:
                        generalTab
                    case .setup, .cloud:
                        if let wizard {
                            ScrollView { SetupSettingsView(m: wizard, showDoneBar: false) }
                        } else {
                            generalTab
                        }
                    case .engines:
                        ScrollView { enginesTab.padding(16) }
                    }
                }
                .frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }

            if isSheet, let wizard {
                Divider()
                HStack {
                    Spacer()
                    Button(L.t("Done", "Готово")) { wizard.showSettings = false; wizard.revalidate() }
                        .keyboardShortcut(.defaultAction)
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
            }
        }
        .frame(minWidth: 520, idealWidth: 740, maxWidth: 880, minHeight: 380, idealHeight: 560, maxHeight: 740)
    }

    private var generalTab: some View {
        Form {
            Section(L.t("Language", "Язык")) {
                Picker("", selection: $s.lang) { Text(L.t("System", "Системный")).tag("system"); Text("Русский").tag("ru"); Text("English").tag("en") }
                    .onChange(of: s.lang) { _, v in locale.setLanguage(v) }
            }
            Section(L.t("Startup", "Запуск")) {
                Toggle(L.t("Show intro animation on launch", "Показывать заставку при запуске"), isOn: $showLaunchIntro)
            }
            if let wizard {
                Section(L.t("Build", "Сборка")) { WorkFolderRow(m: wizard) }
            }
            storageSection
            Section(L.t("Updates", "Обновления")) {
                HStack(spacing: 10) {
                    Text(L.t("Current version: \(AppUpdater.versionDisplay)", "Текущая версия: \(AppUpdater.versionDisplay)"))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(L.t("What's New…", "Что нового…")) {
                        updater.showWhatsNew = true
                    }
                    Button(L.t("Check for Updates", "Проверить обновления")) {
                        updater.checkForUpdates(manual: true)
                    }
                    .disabled(!updater.canCheckForUpdates)
                    if updater.checking { ProgressView().controlSize(.small) }
                }
                if let status = updater.statusText {
                    HStack(spacing: 8) {
                        Text(status).font(.caption).foregroundStyle(updater.availableUpdate != nil ? .blue : .secondary)
                        if updater.availableUpdate != nil {
                            Button(L.t("Details…", "Подробнее…")) { updater.showRemoteNotes = true }
                                .font(.caption)
                            Button(L.t("Download", "Скачать")) { updater.openDownload() }
                                .font(.caption)
                        }
                    }
                }
            }
            Section(L.t("Diagnostics", "Диагностика")) {
                HStack {
                    Button(L.t("Collect Diagnostic Report…", "Собрать диагностический отчёт…")) {
                        s.diagBusy = true
                        s.diagStatus = L.t("Collecting report…", "Собираем отчёт…")
                        DispatchQueue.global(qos: .userInitiated).async {
                            do {
                                let res = try DiagnosticReport.collect()
                                DispatchQueue.main.async {
                                    s.diagBusy = false
                                    s.diagStatus = L.t("Saved: \(res.zipURL.lastPathComponent) (\(res.crashLogCount) crash logs)",
                                                       "Сохранён: \(res.zipURL.lastPathComponent) (краш-логов: \(res.crashLogCount))")
                                    NSWorkspace.shared.activateFileViewerSelecting([res.zipURL])
                                }
                            } catch {
                                DispatchQueue.main.async {
                                    s.diagBusy = false
                                    s.diagStatus = error.localizedDescription
                                }
                            }
                        }
                    }.disabled(s.diagBusy)
                    if s.diagBusy { ProgressView().controlSize(.small) }
                }
                Text(L.t("Creates a local ZIP with build receipt, hardware info, and scrubbed crash logs. Nothing is uploaded.",
                         "Создаёт локальный ZIP с чеком сборки, данными о Mac и очищенными краш-логами. В сеть ничего не отправляется."))
                    .font(.caption).foregroundStyle(.secondary)
                if !s.diagStatus.isEmpty {
                    Text(s.diagStatus).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var storageSection: some View {
        Section(L.t("Library & Portable Mode", "Библиотека и портативный режим")) {
            HStack(spacing: 8) {
                Text(storageModeLabel)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(storageModeColor.opacity(0.16), in: Capsule())
                    .foregroundStyle(storageModeColor)
                Text(storageDisplayPath)
                    .font(.caption.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                Spacer()
            }
            HStack(spacing: 8) {
                if case .portable = s.dataRootMode {
                    // Auto-detected next to Native Tactics.app on an external drive.
                } else if case .envOverride = s.dataRootMode {
                    // Controlled by NT_DATA_DIR / NATIVETACTICS_SUPPORT environment variable.
                } else {
                    Button(L.t("Choose Folder…", "Выбрать папку…")) {
                        if let chosen = pick(files: false, dirs: true).first {
                            applyCustomDataDir(chosen)
                        }
                    }
                    if Prefs.customDataDir != nil {
                        Button(L.t("Use Default", "По умолчанию")) {
                            applyCustomDataDir(nil)
                        }
                    }
                }
                Button(L.t("Open in Finder", "Открыть в Finder")) {
                    let u = Paths.support
                    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
                    NSWorkspace.shared.activateFileViewerSelecting([u])
                }
            }
            Text(L.t("Keep games, saves, cheats and library metadata on an external SSD to use across multiple Macs without symlinks. Tip: placing Native Tactics.app next to a NativeTacticsData folder (or a NativeTactics.portable file) enables Portable Mode automatically.",
                     "Храните игры, сохранения, читы и библиотеку на внешнем SSD, чтобы запускать их на нескольких Mac без симлинков. Совет: если положить Native Tactics.app рядом с папкой NativeTacticsData (или файлом NativeTactics.portable), портативный режим включится автоматически."))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onAppear { s.refreshDataRoot() }
    }

    private var storageModeLabel: String {
        switch s.dataRootMode {
        case .portable: return L.t("Portable Mode", "Портативный режим")
        case .custom: return L.t("Custom / External SSD", "Своя папка / SSD")
        case .customOffline(_, let vol, _): return L.t("Offline: \(vol)", "Отключён: \(vol)")
        case .envOverride: return L.t("Environment Override", "Переменная среды")
        case .standard: return L.t("Default", "По умолчанию")
        }
    }

    private var storageModeColor: Color {
        switch s.dataRootMode {
        case .portable, .custom: return .green
        case .customOffline: return .orange
        case .envOverride: return .blue
        case .standard: return .secondary
        }
    }

    private var storageDisplayPath: String {
        switch s.dataRootMode {
        case .customOffline(let configured, _, _): return configured
        default: return s.dataRootMode.activeURL.path
        }
    }

    private func applyCustomDataDir(_ path: String?) {
        let previousDefaultGames = Paths.support.appendingPathComponent("Games", isDirectory: true).path
        let previousOutput = Prefs.outputDir
        let previousWizard = wizard?.outDir
        Prefs.customDataDir = path
        if let path, !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try? Paths.writePortableMarker(in: URL(fileURLWithPath: path, isDirectory: true))
        }
        s.refreshDataRoot()
        let newGames = Paths.defaultGamesDir.path
        if Paths.shouldRetargetGamesDir(previousOutput, previousDefault: previousDefaultGames) {
            Prefs.outputDir = newGames
        }
        if let wizard, Paths.shouldRetargetGamesDir(previousWizard, previousDefault: previousDefaultGames) {
            wizard.outDir = newGames
        }
        NotificationCenter.default.post(name: .stmLibraryChanged, object: nil)
    }

    private var enginesTab: some View {
        Form {
            Section(L.t("Quick Setup", "Быстрая установка")) {
                EngineInstallCard { newPath in
                    paths["nxnative"] = newPath
                    wizard?.refreshCompat()
                }
                .disabled(wizard?.building == true || FastHostUpdater.shared.isRunning)
            }
            Section(L.t("Engine", "Движок")) {
                ForEach(EngineRegistry.shared.engines.filter { $0.id != "macnativegames" }) { e in
                    VStack(alignment: .leading) {
                        Text(e.name).bold()
                        HStack {
                            TextField(L.t("Checkout path", "Путь к движку"), text: Binding(get: { paths[e.id] ?? "" }, set: { newValue in
                                paths[e.id] = newValue
                                Prefs.setEnginePath(e.id, newValue)
                                if e.id == "nxnative" {
                                    EngineInstaller.shared.checkPython(at: newValue.isEmpty ? nil : newValue, afterTyping: true)
                                }
                                NotificationCenter.default.post(name: .stmEnginePathsChanged, object: nil)
                                wizard?.refreshCompat()
                            }))
                            Button(L.t("Choose…", "Выбрать…")) {
                                if let p = pick(files: false, dirs: true).first {
                                    paths[e.id] = p
                                    Prefs.setEnginePath(e.id, p)
                                    if e.id == "nxnative" { EngineInstaller.shared.checkPython(at: p) }
                                    NotificationCenter.default.post(name: .stmEnginePathsChanged, object: nil)
                                    wizard?.refreshCompat()
                                }
                            }
                        }
                        Text(e.available ? L.t("found", "найден") : L.t("not found", "не найден")).foregroundStyle(e.available ? .green : .red).font(.caption)
                    }
                }
                Text(L.t("More engines: put a manifest JSON into ~/Library/Application Support/\(Paths.support.lastPathComponent)/engines/", "Новые движки: положите JSON-манифест в ~/Library/Application Support/\(Paths.support.lastPathComponent)/engines/")).font(.caption)
            }
        }
        .formStyle(.grouped)
    }
}

private struct ShelfFolderMenu: View {
    @ObservedObject var store: LibraryStore
    var body: some View {
        Menu {
            Button(L.t("Choose a local folder…", "Выбрать локальную папку…")) {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true
                panel.canChooseFiles = false
                panel.allowsMultipleSelection = false
                panel.resolvesAliases = false
                if panel.runModal() == .OK { store.changeWatch(panel.url) }
            }
            if !store.watchedFolders.isEmpty {
                Divider()
                ForEach(store.watchedFolders, id: \.self) { path in
                    Button { store.changeWatch(nil, remove: path) } label: {
                        Label(L.t("Stop watching", "Прекратить наблюдение") + " · " + path, systemImage: "minus.circle")
                    }
                }
            }
        } label: {
            Label(L.t("Watch game folders", "Следить за папками игр"), systemImage: "folder.badge.gearshape")
        }
    }
}
