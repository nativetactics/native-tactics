import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct LibraryShelf: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject private var updater = AppUpdater.shared
    @State private var detailsEntry: LibraryEntry?
    var build: () -> Void
    private var visible: [LibraryEntry] {
        store.visibleEntries()
    }
    var body: some View {
        let counts = store.platformCounts()
        let localCount = visible.filter { store.cardCache[$0.path]?.isCloudOnly != true }.count
        let cloudOnlyCount = visible.count - localCount
        let searching = !store.shelfSearch.isEmpty
        let hasHiddenOnly = !searching && counts.all == 0 && !store.entries.isEmpty && !store.showHidden && store.entries.contains(where: \.hidden)
        let isFilteredEmpty = visible.isEmpty && (searching || (counts.all > 0 && store.platformFilter != .all))
        VStack(alignment: .leading, spacing: 14) {
            if let offline = store.offlineCustomRoot {
                HStack(spacing: 10) {
                    Image(systemName: "externaldrive.badge.xmark").foregroundStyle(.orange)
                    Text(L.t("External library drive «\(offline.volumeName)» is disconnected. Connect it to access your portable games and saves.",
                             "Внешний диск с библиотекой «\(offline.volumeName)» отключён. Подключите его для доступа к играм и сохранениям."))
                        .font(.callout)
                    Spacer()
                    Button(L.t("Use Local Library", "Перейти на локальную")) {
                        store.switchToLocalLibrary()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.14)))
            }
            if let upd = updater.availableUpdate {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.down.app.fill").foregroundStyle(.blue)
                    Text(L.t("Native Tactics v\(upd.version) is available", "Доступна Native Tactics v\(upd.version)"))
                        .font(.callout.weight(.medium))
                    Spacer()
                    Button(L.t("What's New", "Что нового")) { updater.showRemoteNotes = true }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    Button(L.t("Download", "Скачать")) { updater.openDownload() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    Button { updater.dismissUpdate() } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(L.t("Dismiss until next version", "Скрыть до следующей версии"))
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.10)))
            }
            if store.cloudAppBusyTitleID != nil {
                CloudTransferBannerView(
                    transfer: store.cloudTransfer,
                    showStop: store.cloudAppBusyIsUpload || !store.cloudUploadQueue.isEmpty,
                    stopTitle: store.cloudUploadQueue.isEmpty
                        ? L.t("Stop", "Остановить")
                        : L.t("Stop & clear queue", "Остановить"),
                    onStop: { store.cancelUploadQueue() }
                )
            } else if let cloud = store.cloudMessage {
                HStack(spacing: 8) {
                    Image(systemName: "icloud.slash").foregroundStyle(.orange)
                    Text(cloud).font(.callout).textSelection(.enabled)
                    Spacer()
                    Button { store.cloudMessage = nil } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.plain)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.12)))
            } else if let message = store.message {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle").foregroundStyle(.secondary)
                    Text(message).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    Spacer()
                    Button { store.message = nil } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.plain)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.08)))
            }

            if store.scanning && visible.isEmpty {
                VStack(spacing: 12) {
                    ProgressView()
                    Text(L.t("Scanning for games…", "Ищем игры…")).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if hasHiddenOnly {
                ContentUnavailableView {
                    Label(L.t("All games are hidden", "Все игры скрыты"), systemImage: "eye.slash")
                } description: {
                    Text(L.t("Show hidden games to see them on the shelf again.", "Включите показ скрытых игр, чтобы вернуть их на полку."))
                } actions: {
                    Button(L.t("Show hidden", "Показать скрытые")) { store.showHidden = true }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if visible.isEmpty && !isFilteredEmpty {
                ContentUnavailableView {
                    Label(L.t("Your games belong here", "Здесь будут ваши игры"), systemImage: "square.grid.2x2")
                } description: {
                    Text(L.t("Build your own game, add an existing app, or rescan to find apps you have already built.",
                             "Соберите свою игру, добавьте готовое приложение или найдите уже собранные игры."))
                } actions: {
                    Button(L.t("Build new game", "Собрать новую игру"), action: build)
                        .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 10) {
                    ViewThatFits(in: .horizontal) {
                        Picker("", selection: $store.platformFilter) {
                            Text("\(LibraryPlatformFilter.all.label) (\(counts.all))").tag(LibraryPlatformFilter.all)
                            Text("\(LibraryPlatformFilter.switch1.label) (\(counts.switch1))").tag(LibraryPlatformFilter.switch1)
                            Text("\(LibraryPlatformFilter.switch2.label) (\(counts.switch2))").tag(LibraryPlatformFilter.switch2)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                        Picker("", selection: $store.platformFilter) {
                            Text("\(LibraryPlatformFilter.all.label) (\(counts.all))").tag(LibraryPlatformFilter.all)
                            Text("\(LibraryPlatformFilter.switch1.label) (\(counts.switch1))").tag(LibraryPlatformFilter.switch1)
                            Text("\(LibraryPlatformFilter.switch2.label) (\(counts.switch2))").tag(LibraryPlatformFilter.switch2)
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(countSubtitle(local: localCount, cloudOnly: cloudOnlyCount))
                        Text(ShelfSnapshot.caption(filter: store.platformFilter, order: store.sortOrder,
                                                   visible: visible.count, total: counts.all))
                            .font(.caption)
                    }
                    .lineLimit(1).foregroundStyle(.secondary)
                    .fixedSize()
                    Spacer(minLength: 0)
                    TextField(L.t("Search games", "Поиск игр"), text: $store.shelfSearch)
                        .textFieldStyle(.roundedBorder)
                        .frame(minWidth: 100, idealWidth: 164, maxWidth: 220)
                    Menu {
                        ForEach(LibrarySortOrder.allCases) { order in
                            Button {
                                store.sortOrder = order
                            } label: {
                                if store.sortOrder == order {
                                    Label(order.label, systemImage: "checkmark")
                                } else {
                                    Text(order.label)
                                }
                            }
                        }
                    } label: {
                        Label(store.sortOrder.label, systemImage: "arrow.up.arrow.down").labelStyle(.iconOnly)
                            .font(.callout)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help(L.t("Sort games on the shelf", "Сортировка игр на полке"))
                }
                if isFilteredEmpty && searching {
                    ContentUnavailableView {
                        Label(L.t("No matching games", "Нет подходящих игр"), systemImage: "magnifyingglass")
                    } actions: {
                        Button(L.t("Clear search", "Очистить поиск")) { store.shelfSearch = "" }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if isFilteredEmpty {
                    ContentUnavailableView {
                        Label(
                            L.t("No \(store.platformFilter.label) games", "Нет игр \(store.platformFilter.label)"),
                            systemImage: "gamecontroller"
                        )
                    } description: {
                        Text(L.t("Switch to All Games or build a game for this platform.",
                                 "Переключитесь на «Все игры» или соберите игру для этой платформы."))
                    } actions: {
                        Button(L.t("Show All Games", "Показать все игры")) { store.platformFilter = .all }
                            .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 176, maximum: 204), spacing: 18)], alignment: .leading, spacing: 18) {
                            ForEach(visible) { entry in
                                card(entry).id(entry.path)
                            }
                        }
                        .background(
                            GeometryReader { geo in
                                Color.clear
                                    .onAppear { store.gridWidth = geo.size.width }
                                    .onChange(of: geo.size.width) { _, w in store.gridWidth = w }
                            }
                        )
                        .padding(4)
                    }
                    .onChange(of: ShelfSnapshot.ScrollTarget(selected: store.selection, paths: visible.map(\.path),
                                                              columns: ShelfGridNav.columnsCount(forWidth: store.gridWidth))) { _, target in
                        if let sel = target?.path {
                            proxy.scrollTo(sel, anchor: .center)
                        }
                    }
                }
                }
            }
        }
        .padding(20)
        .onAppear {
            let s = store
            s.shelfInput.onMove = { [weak s] dir in s?.moveSelection(dir) }
            s.shelfInput.onActivate = { [weak s] in s?.activateSelection() }
            s.shelfInput.start()
            s.watchSelectedFolders()
        }
        .onChange(of: store.shelfSearch) { _, _ in store.reconcileSelection() }
        .onChange(of: store.platformFilter) { _, _ in store.reconcileSelection() }
        .onChange(of: store.showHidden) { _, _ in store.reconcileSelection() }
        .onDisappear {
            store.shelfInput.stop()
            store.stopWatchingFolders()
        }
        .sheet(item: $detailsEntry) { entry in
            GameDetailsSheet(entry: entry)
        }
        .sheet(isPresented: Binding(get: { store.achievementsTitle != nil }, set: { if !$0 { store.achievementsTitle = nil } })) {
            if let title = store.achievementsTitle { AchievementList(title: title).id(title) }
        }
        .sheet(isPresented: Binding(get: { store.engineUpdateEntry != nil }, set: { if !$0 { store.engineUpdateEntry = nil } })) {
            if let entry = store.engineUpdateEntry {
                EngineUpdateSheet(store: store, entry: entry, report: store.cardCache[entry.path]?.engineUpdate, openBuilder: build)
                    .id(entry.path)
            }
        }
        .sheet(isPresented: Binding(get: { store.cheatsEntry != nil }, set: { if !$0 { store.cheatsEntry = nil } })) {
            if let entry = store.cheatsEntry {
                CheatsSheet(entry: entry).id(entry.path)
            }
        }
        .confirmationDialog(L.t("Add this game to the Dock?", "Добавить игру в Dock?"), isPresented: $store.confirmDock, titleVisibility: .visible) {
            Button(L.t("Add to Dock", "Добавить в Dock")) {
                if let entry = store.dockEntry { shortcut(.dock, entry) }
            }
            Button(L.t("Cancel", "Отмена"), role: .cancel) {}
        } message: {
            Text(L.t("A shortcut to \(store.dockEntry?.title ?? "") will be added. The Dock will restart.",
                     "Будет добавлен ярлык «\(store.dockEntry?.title ?? "")». Dock перезапустится."))
        }
        .confirmationDialog(
            L.t("Upload game to cloud?", "Выгрузить игру в облако?"),
            isPresented: Binding(
                get: { store.confirmUploadEntry != nil },
                set: { if !$0 { store.confirmUploadEntry = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(L.t("Upload", "Выгрузить")) {
                if let entry = store.confirmUploadEntry { store.uploadToCloud(entry) }
            }
            Button(L.t("Cancel", "Отмена"), role: .cancel) { store.confirmUploadEntry = nil }
        } message: {
            Text(L.t("\(store.confirmUploadSizeText) will be copied to \(store.confirmUploadProviderName) (Native Tactics/Apps).\n\nA built app contains copyrighted game files. Cloud providers may scan uploads, and storing them can put your cloud account at risk. Save sync does not need this.",
                     "\(store.confirmUploadSizeText) будет скопировано в \(store.confirmUploadProviderName) (Native Tactics/Apps).\n\nСобранное приложение содержит файлы игры, защищённые авторским правом. Облачные сервисы могут проверять загрузки, и хранение таких файлов может поставить под угрозу ваш облачный аккаунт. Для синхронизации сейвов это не нужно.") + store.confirmUploadNote)
        }
        .confirmationDialog(
            L.t("Remove «\(store.confirmDeleteCloudAppEntry?.title ?? "")» from \(store.confirmDeleteCloudAppProviderName)?",
                "Удалить «\(store.confirmDeleteCloudAppEntry?.title ?? "")» из \(store.confirmDeleteCloudAppProviderName)?"),
            isPresented: Binding(
                get: { store.confirmDeleteCloudAppEntry != nil },
                set: { if !$0 { store.confirmDeleteCloudAppEntry = nil; store.confirmDeleteCloudAppProvider = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(L.t("Remove from \(store.confirmDeleteCloudAppProviderName)", "Удалить из \(store.confirmDeleteCloudAppProviderName)"), role: .destructive) {
                if let entry = store.confirmDeleteCloudAppEntry {
                    store.deleteFromCloud(entry, provider: store.confirmDeleteCloudAppProvider)
                }
            }
            Button(L.t("Cancel", "Отмена"), role: .cancel) {
                store.confirmDeleteCloudAppEntry = nil
                store.confirmDeleteCloudAppProvider = nil
            }
        } message: {
            Text(L.t("Deletes only the .zip archive in \(store.confirmDeleteCloudAppProviderName) (Native Tactics/Apps). Local installs and other clouds are kept.",
                     "Удалит только .zip-архив в \(store.confirmDeleteCloudAppProviderName) (Native Tactics/Apps). Локальные установки и другие облака сохраняются."))
        }
        .confirmationDialog(
            L.t("Upload \(store.confirmBatchUploads.count) games to \(store.confirmBatchProviderName)?",
                "Выгрузить \(store.confirmBatchUploads.count) игр в \(store.confirmBatchProviderName)?"),
            isPresented: Binding(
                get: { !store.confirmBatchUploads.isEmpty },
                set: { if !$0 { store.confirmBatchUploads = [] } }
            ),
            titleVisibility: .visible
        ) {
            Button(L.t("Upload all", "Выгрузить все")) {
                store.startConfirmedBatchUpload()
            }
            Button(L.t("Cancel", "Отмена"), role: .cancel) {}
        } message: {
            let destinations = store.confirmBatchUploads.map { job in
                job.entry.title + " → " + (job.batchTargets ?? []).map { $0.provider.displayName }.joined(separator: " + ")
            }
            let names = destinations.first ?? ""
            let extra = destinations.dropFirst().map { "\n" + $0 }.joined()
            Text(L.t("Games will be archived and uploaded one by one: \(names)\(extra). You can keep playing while they upload.\n\nBuilt apps contain copyrighted game files. Cloud providers may scan uploads, and storing them can put your cloud account at risk. Save sync does not need this.",
                     "Игры будут архивироваться и выгружаться по очереди: \(names)\(extra). Во время выгрузки можно играть.\n\nСобранные приложения содержат файлы игр, защищённые авторским правом. Облачные сервисы могут проверять загрузки, и хранение таких файлов может поставить под угрозу ваш облачный аккаунт. Для синхронизации сейвов это не нужно."))
        }
        .confirmationDialog(
            L.t("Uninstall from this Mac?", "Удалить игру с этого Mac?"),
            isPresented: Binding(
                get: { store.confirmTrashLocalEntry != nil },
                set: { if !$0 { store.confirmTrashLocalEntry = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(L.t("Move to Trash", "Переместить в Корзину"), role: .destructive) {
                if let entry = store.confirmTrashLocalEntry { store.trashLocalApp(entry) }
            }
            Button(L.t("Cancel", "Отмена"), role: .cancel) { store.confirmTrashLocalEntry = nil }
        } message: {
            if store.confirmTrashLocalHasCloudBackup {
                Text(L.t("«\(store.confirmTrashLocalEntry?.title ?? "")» (\(store.confirmTrashLocalSizeText)) will be moved to Trash. Your saves and cloud copies are kept.",
                         "«\(store.confirmTrashLocalEntry?.title ?? "")» (\(store.confirmTrashLocalSizeText)) будет перемещена в Корзину. Ваши сохранения и облачные копии останутся на месте."))
            } else {
                Text(L.t("«\(store.confirmTrashLocalEntry?.title ?? "")» (\(store.confirmTrashLocalSizeText)) will be moved to Trash. Warning: no verified cloud archive was found for this game yet. Your saves are kept.",
                         "«\(store.confirmTrashLocalEntry?.title ?? "")» (\(store.confirmTrashLocalSizeText)) будет перемещена в Корзину. Внимание: проверенный архив этой игры в облаке пока не найден. Сохранения останутся на месте."))
            }
        }
    }
    private func card(_ entry: LibraryEntry) -> some View {
        let cache = store.cardCache[entry.path]
        // Prefer cached missing; default false while the card cache is still building (no main-thread disk I/O).
        let missing = cache?.missing ?? false
        let icon = store.icons[entry.path]
        let cloudApps = cache?.cloudApps ?? []
        let uploadedProviders = Set(cloudApps.map(\.provider))
        let isBusy = store.isShelfTransferActive(entry)
        let isDownloading = isBusy && !store.cloudAppBusyIsUpload
        let isUploading = isBusy && store.cloudAppBusyIsUpload
        let isHovered = store.hoveredPath == entry.path
        let isSelected = store.selection == entry.path
        let isCloudOnly = cache?.isCloudOnly == true
        let isExternalOffline = cache?.isExternalOffline == true
        let canPlay = !isDownloading && store.canUseLocalShelfApp(entry)
        let hasCloudArchive = isCloudOnly && cache?.cloudApp != nil
        let canDownload = hasCloudArchive && store.cloudAppBusyTitleID == nil
        let canCheckCloud = isCloudOnly && !hasCloudArchive
        let showOverlay = (isHovered || isSelected) && (canPlay || hasCloudArchive || isCloudOnly)
        let detailsTooltip: String = {
            var parts: [String] = []
            if let pt = LibraryEntry.formatPlayTime(entry.playTimeSeconds) {
                parts.append(L.t("Session time", "Время сеансов") + " · " + pt)
            }
            if let d = entry.lastPlayed {
                parts.append(L.t("Last played: ", "Последний запуск: ") + d.formatted(date: .abbreviated, time: .shortened))
            }
            if let vol = cache?.externalVolumeName {
                parts.append(L.t("Drive: \(vol)", "Диск: \(vol)"))
            }
            if let perf = cache?.perfSummary { parts.append(perf.compactLine) }
            if !cloudApps.isEmpty {
                let names = cloudApps.map(\.providerName).joined(separator: ", ")
                let size = ByteCountFormatter.string(fromByteCount: cloudApps[0].sizeBytes, countStyle: .file)
                parts.append(L.t("Cloud: \(names) (\(size))", "Облако: \(names) (\(size))"))
            }
            if let badge = cache?.engineUpdate?.compactBadge {
                parts.append(L.t("Engine updates: \(badge)", "Обновления движка: \(badge)"))
            }
            return parts.joined(separator: "\n")
        }()
        return VStack(spacing: 10) {
            // Primary action directly on the game icon (Apple HIG media grid pattern: hover reveals Play / Download).
            Button {
                guard let entry = ShelfSnapshot.resolve(ShelfSnapshot.Target(entry), in: store.visibleEntries()) else { return }
                store.selection = entry.path
                store.activateShelfEntry(entry)
            } label: {
                ZStack {
                    if let icon {
                        Image(nsImage: icon)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFit()
                            .frame(width: 120, height: 120)
                            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                    } else {
                        RoundedRectangle(cornerRadius: 26, style: .continuous)
                            .fill(Color.secondary.opacity(0.14))
                            .frame(width: 120, height: 120)
                            .overlay(Image(systemName: "gamecontroller.fill").font(.system(size: 38)).foregroundStyle(.secondary))
                    }

                    if isDownloading {
                        CloudTransferCardOverlay(transfer: store.cloudTransfer, compactBadge: false)
                            .frame(width: 120, height: 120)
                    } else if isUploading && !showOverlay {
                        CloudTransferCardOverlay(transfer: store.cloudTransfer, compactBadge: false)
                            .frame(width: 120, height: 120)
                    } else if showOverlay {
                        RoundedRectangle(cornerRadius: 26, style: .continuous)
                            .fill(Color.black.opacity(0.52))
                            .frame(width: 120, height: 120)
                        Image(systemName: canPlay ? "play.fill" : (hasCloudArchive ? "icloud.and.arrow.down" : "arrow.clockwise"))
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(.white)
                            .opacity(canPlay || canDownload || !hasCloudArchive ? 1.0 : 0.45)
                            .frame(width: 50, height: 50)
                            .background(Color.black.opacity(0.62), in: Circle())
                            .shadow(color: .black.opacity(0.35), radius: 8, y: 2)
                        if isUploading {
                            CloudTransferCardOverlay(transfer: store.cloudTransfer, compactBadge: true)
                                .frame(width: 120, height: 120)
                        }
                    } else if isExternalOffline {
                        VStack {
                            Spacer()
                            HStack {
                                Spacer()
                                Image(systemName: "externaldrive.badge.questionmark")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .padding(6)
                                    .background(Color.orange, in: Circle())
                                    .padding(6)
                            }
                        }
                        .frame(width: 120, height: 120)
                    } else if isCloudOnly && !isBusy {
                        VStack {
                            Spacer()
                            HStack {
                                Spacer()
                                Image(systemName: canDownload ? "icloud.and.arrow.down.fill" : "icloud.fill")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .padding(6)
                                    .background(Color.accentColor, in: Circle())
                                    .padding(6)
                            }
                        }
                        .frame(width: 120, height: 120)
                    }
                    if entry.isFavorite {
                        VStack {
                            HStack {
                                Spacer()
                                Image(systemName: "star.fill")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(.yellow)
                                    .padding(5)
                                    .background(.ultraThinMaterial, in: Circle())
                                    .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                                    .padding(6)
                            }
                            Spacer()
                        }
                        .frame(width: 120, height: 120)
                    }
                }
                .shadow(color: .black.opacity(isHovered ? 0.35 : 0.18), radius: isHovered ? 10 : 5, y: isHovered ? 4 : 2)
                .scaleEffect(isHovered && !isBusy ? 1.03 : 1.0)
                .animation(.easeOut(duration: 0.14), value: isHovered)
            }
            .buttonStyle(.plain)
            .id(ShelfSnapshot.Target(entry))
            .disabled(!canPlay && !canDownload && !canCheckCloud)
            .accessibilityLabel(canPlay ? L.t("Play \(entry.title)", "Играть в «\(entry.title)»")
                                : (canDownload ? L.t("Download \(entry.title) from cloud", "Загрузить «\(entry.title)» из облака")
                                   : canCheckCloud ? L.t("Check cloud for \(entry.title)", "Проверить облако для «\(entry.title)»") : entry.title))
            .help(canPlay ? L.t("Play \(entry.title)", "Играть в «\(entry.title)»")
                  : (canDownload ? L.t("Download from cloud", "Загрузить из облака")
                     : canCheckCloud ? L.t("Check cloud", "Проверить облако") : entry.title))

            VStack(spacing: 3) {
                Text(entry.title)
                    .font(.subheadline.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .frame(height: 34, alignment: .top)
                    .help(detailsTooltip)

                Group {
                    if isBusy {
                        CloudTransferCardStatusText(transfer: store.cloudTransfer)
                    } else if store.isQueuedForUpload(entry.titleID) {
                        Text(L.t("Queued for upload…", "В очереди выгрузки…")).font(.caption2).foregroundStyle(.blue).lineLimit(1)
                    } else if isCloudOnly {
                        if let info = cache?.cloudApp {
                            let size = ByteCountFormatter.string(fromByteCount: info.sizeBytes, countStyle: .file)
                            Text("\(info.providerName) · \(size)")
                                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        } else {
                            Text(L.t("Archive not found", "Архив не найден"))
                                .font(.caption2).foregroundStyle(.orange).lineLimit(1)
                        }
                    } else if store.movingAppPath == entry.path {
                        Text(L.t("Moving…", "Перенос…"))
                            .font(.caption2).foregroundStyle(.blue).lineLimit(1)
                    } else if isExternalOffline {
                        let vol = cache?.externalVolumeName ?? L.t("drive", "диск")
                        Text(L.t("Connect \(vol)", "Подключите \(vol)"))
                            .font(.caption2).foregroundStyle(.orange).lineLimit(1)
                    } else if missing {
                        Text(L.t("Not found", "Не найдено"))
                            .font(.caption2).foregroundStyle(.orange).lineLimit(1)
                    } else if entry.hidden {
                        Text(L.t("Hidden", "Скрыто"))
                            .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    } else if let newer = cache?.newerCloudProviders, !newer.isEmpty {
                        let label = (newer.count == 1 && cloudApps.count > 1)
                            ? L.t("Newer in \(newer[0].displayName)", "Новее в \(newer[0].displayName)")
                            : L.t("Cloud update available", "Есть обновление в облаке")
                        Text(label)
                            .font(.caption2).foregroundStyle(.blue).lineLimit(1)
                    } else if let outdated = cache?.outdatedCloudProviders, !outdated.isEmpty {
                        let label = (outdated.count == 1 && cloudApps.count > 1)
                            ? L.t("\(outdated[0].displayName) outdated", "\(outdated[0].displayName) устарел")
                            : L.t("Cloud archive outdated", "Облако устарело")
                        Text(label)
                            .font(.caption2).foregroundStyle(.orange).lineLimit(1)
                    } else if let diff = cache?.differentCloudProviders, !diff.isEmpty {
                        let label = (diff.count == 1 && cloudApps.count > 1)
                            ? L.t("Differs from \(diff[0].displayName)", "Отличается от \(diff[0].displayName)")
                            : L.t("Differs from cloud", "Отличается от облака")
                        Text(label)
                            .font(.caption2).foregroundStyle(.orange).lineLimit(1)
                    } else if let pt = LibraryEntry.formatPlayTime(entry.playTimeSeconds) {
                        Text(pt)
                            .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    } else {
                        Color.clear
                    }
                }
                .frame(height: 14)
            }

            HStack(spacing: 10) {
                if let title = entry.titleID, cache?.hasAchievements == true {
                    Button { store.achievementsTitle = title } label: {
                        Label("\(cache?.unlocked ?? 0)/\(cache?.total ?? 0)", systemImage: "trophy.fill")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(L.t("Achievements", "Достижения"))
                }
                Spacer(minLength: 0)
                if isCloudOnly {
                    Menu {
                        if canDownload {
                            Button(L.t("Download from cloud", "Загрузить из облака")) { store.downloadFromCloud(entry) }
                        } else {
                            Button(L.t("Check cloud", "Проверить облако")) { store.checkCloudArchive(for: entry) }
                        }
                        Button(L.t("Locate .app…", "Указать .app…")) { store.locateApp(for: entry) }
                        Button(L.t("Build…", "Собрать…"), action: build)
                        Divider()
                        Button(L.t("Remove from list", "Убрать из списка"), role: .destructive) { store.remove(entry) }
                    } label: {
                        Image(systemName: "ellipsis.circle").foregroundStyle(.secondary)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                } else {
                    if entry.titleID != nil && !missing {
                        let statuses = cache?.cloudStatusByProvider ?? [:]
                        let hasNewer = cache?.hasNewerInCloud == true
                        let hasOutdated = cache?.hasOutdatedCloud == true
                        let hasDiff = cache?.hasDifferentCloud == true
                        let hasUnverified = cache?.hasUnverifiedCloud == true
                        let iconName = hasNewer ? "icloud.and.arrow.down.fill"
                            : ((hasOutdated || hasDiff) ? "exclamationmark.icloud.fill"
                               : (hasUnverified ? "questionmark.circle"
                                  : (!uploadedProviders.isEmpty ? "checkmark.icloud.fill" : "icloud")))
                        let iconColor: Color = hasNewer ? .blue
                            : ((hasOutdated || hasDiff) ? .orange
                               : (hasUnverified ? .secondary
                                  : (!uploadedProviders.isEmpty ? .green : .secondary)))
                        let iconHelp = hasNewer ? L.t("A newer build is in the cloud", "В облаке есть более новая сборка")
                            : (hasOutdated ? L.t("Cloud archive is older than this Mac", "Архив в облаке старше сборки на этом Mac")
                               : (hasDiff ? L.t("Local build differs from cloud archive", "Локальная сборка отличается от архива в облаке")
                                  : (hasUnverified ? L.t("Cloud archive could not be verified against local build", "Не удалось сверить состав сборки с облачным архивом")
                                     : (!uploadedProviders.isEmpty ? L.t("Cloud archive matches build receipt", "Облачный архив совпадает по квитанции сборки")
                                        : L.t("Cloud archive", "Облачный архив")))))
                        Menu {
                            cloudMenuContent(entry: entry, cloudApps: cloudApps, statuses: statuses)
                        } label: {
                            Image(systemName: iconName)
                                .foregroundStyle(iconColor)
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .disabled((store.cloudAppBusyTitleID != nil && !store.cloudAppBusyIsUpload) || store.cloudAppBusyTitleID == entry.titleID || store.isQueuedForUpload(entry.titleID))
                        .help(iconHelp)
                    }
                    Menu {
                        Button {
                            store.toggleFavorite(entry)
                        } label: {
                            Label(entry.isFavorite
                                  ? L.t("Remove from Favorites", "Убрать из избранного")
                                  : L.t("Add to Favorites", "Добавить в избранное"),
                                  systemImage: entry.isFavorite ? "star.slash" : "star")
                        }
                        coverItems(entry)
                        if store.canUseLocalShelfApp(entry) {
                            Button {
                                guard ShelfSnapshot.validTarget(entry, in: store.visibleEntries()),
                                      store.confirmLocalShelfApp(entry) else { return }
                                NSWorkspace.shared.activateFileViewerSelecting([entry.url])
                            } label: {
                                Label(L.t("Show in Finder", "Показать в Finder"), systemImage: "folder")
                            }
                            Button {
                                store.moveAppToExternalVolume(entry)
                            } label: {
                                Label(L.t("Move to External Drive…", "Перенести на внешний диск…"), systemImage: "externaldrive")
                            }
                            .disabled(store.movingAppPath != nil)
                        }
                        if cache?.saveDirectory != nil {
                            Menu {
                                Button {
                                    store.importSaves(for: entry)
                                } label: {
                                    Label(L.t("Import Save…", "Импортировать сохранение…"), systemImage: "square.and.arrow.down")
                                }
                                Button {
                                    store.exportSaves(for: entry)
                                } label: {
                                    Label(L.t("Export Save…", "Экспортировать сохранение…"), systemImage: "square.and.arrow.up")
                                }
                                Divider()
                                Button {
                                    store.openSavesFolder(for: entry)
                                } label: {
                                    Label(L.t("Open Saves Folder", "Открыть папку сохранений"), systemImage: "folder")
                                }
                            } label: {
                                Label(L.t("Saves", "Сохранения"), systemImage: "tray.full")
                            }
                        }
                        if !missing && entry.engine == "nxnative" {
                            modsMenu(entry, modState: cache?.romfsOverlayState ?? .empty)
                        }
                        if let log = cache?.logFile {
                            Button {
                                reveal(log, missingMessage: L.t("Log file will appear after the first game launch.",
                                                                "Журнал появится после первого запуска игры."))
                            } label: {
                                Label(L.t("Log…", "Журнал…"), systemImage: "doc.text")
                            }
                        }
                        if !missing {
                            Button {
                                store.reportProblem(for: entry)
                            } label: {
                                Label(L.t("Report a Problem…", "Сообщить о проблеме…"), systemImage: "ladybug")
                            }
                        }
                        if !missing && entry.engine == "nxnative" {
                            Button {
                                store.cheatsEntry = entry
                            } label: {
                                Label(L.t("Cheats…", "Читы…"), systemImage: "wand.and.stars")
                            }
                            Button {
                                store.engineUpdateEntry = entry
                            } label: {
                                if let badge = cache?.engineUpdate?.compactBadge {
                                    Label(L.t("Engine Updates (\(badge))…", "Обновления движка (\(badge))…"),
                                          systemImage: "arrow.triangle.2.circlepath")
                                } else {
                                    Label(L.t("Engine Updates…", "Обновления движка…"),
                                          systemImage: "arrow.triangle.2.circlepath")
                                }
                            }
                        }
                        if !missing {
                            Divider()
                            Menu {
                                shortcutItems(entry)
                            } label: {
                                Label(L.t("Shortcuts", "Ярлыки"), systemImage: "arrowshape.turn.up.right")
                            }
                        }
                        Divider()
                        if !missing {
                            Button(role: .destructive) {
                                store.prepareTrashLocal(entry)
                            } label: {
                                Label(L.t("Uninstall from this Mac…", "Удалить с этого Mac…"), systemImage: "trash")
                            }
                        }
                        if entry.hidden {
                            Button {
                                store.add(entry.path)
                            } label: {
                                Label(L.t("Re-add", "Вернуть"), systemImage: "arrow.uturn.backward")
                            }.disabled(missing)
                        } else {
                            Button {
                                store.remove(entry)
                            } label: {
                                Label(L.t("Remove from list", "Убрать из списка"), systemImage: "eye.slash")
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle").foregroundStyle(.secondary)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help(L.t("More actions", "Ещё"))
                }
            }
            .padding(.horizontal, 2)
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.08) : Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(isSelected ? Color.accentColor : (isHovered ? Color.primary.opacity(0.22) : Color.secondary.opacity(0.12)), lineWidth: isSelected ? 2 : 1)
        )
        .opacity(isCloudOnly ? 0.90 : (missing ? 0.55 : 1))
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onHover { hovering in
            if hovering { store.hoveredPath = entry.path }
            else if store.hoveredPath == entry.path { store.hoveredPath = nil }
        }
        .onTapGesture {
            if ShelfSnapshot.validTarget(entry, in: store.visibleEntries()) { store.selection = entry.path }
        }
        .contextMenu {
            Button(L.t("Game details…", "Сведения об игре…")) { detailsEntry = entry }
            coverItems(entry)
            Divider()
            if let title = entry.titleID, cache?.hasAchievements == true {
                Button(L.t("Achievements", "Достижения")) { store.achievementsTitle = title }
            }
            if cache?.isCloudOnly == true {
                if cache?.cloudApp != nil {
                    Button(L.t("Download from cloud", "Загрузить из облака")) { store.downloadFromCloud(entry) }
                        .disabled(store.cloudAppBusyTitleID != nil)
                }
                Button(L.t("Locate .app…", "Указать .app…")) { store.locateApp(for: entry) }
            } else if entry.titleID != nil && !missing {
                let apps = cache?.cloudApps ?? []
                let statuses = cache?.cloudStatusByProvider ?? [:]
                Menu(L.t("Cloud", "Облако")) {
                    cloudMenuContent(entry: entry, cloudApps: apps, statuses: statuses)
                }.disabled((store.cloudAppBusyTitleID != nil && !store.cloudAppBusyIsUpload) || store.cloudAppBusyTitleID == entry.titleID || store.isQueuedForUpload(entry.titleID))
                Divider()
                Button(L.t("Uninstall from this Mac…", "Удалить с этого Mac…"), role: .destructive) {
                    store.prepareTrashLocal(entry)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(entry.title)
    }
    private func shortDate(_ date: Date?) -> String? {
        guard let date else { return nil }
        let df = DateFormatter()
        df.locale = Locale(identifier: L.russian ? "ru_RU" : "en_US")
        df.setLocalizedDateFormatFromTemplate("d MMM")
        return df.string(from: date)
    }
    @ViewBuilder private func cloudMenuContent(entry: LibraryEntry, cloudApps: [CloudAppInfo], statuses: [CloudProvider: CloudAppSyncStatus]) -> some View {
        let providers = store.availableCloudProviders.isEmpty ? [CloudProvider.icloud] : store.availableCloudProviders
        if providers.count >= 2 {
            let anyUploaded = !cloudApps.isEmpty
            Button {
                store.prepareUploadAll(entry)
            } label: {
                Label(anyUploaded
                      ? L.t("Update in all clouds…", "Обновить во всех облаках…")
                      : L.t("Upload to all clouds…", "Выгрузить во все облака…"),
                      systemImage: "icloud.and.arrow.up.fill")
            }
            Divider()
        }
        ForEach(providers, id: \.self) { p in
            if let info = cloudApps.first(where: { $0.provider == p }) {
                let status = statuses[p] ?? .unverified(reason: "status_missing", cloudDate: CloudAppStore.parseISO8601(info.hostModifiedAt) ?? CloudAppStore.parseISO8601(info.uploadedAt))
                let dateSuffix = shortDate(status.cloudDate).map { " (\($0))" } ?? ""
                let menuTitle: String = {
                    switch status {
                    case .upToDate:
                        return "\(p.displayName) · " + L.t("receipt matches", "состав совпадает") + dateSuffix
                    case .localNewer:
                        return "\(p.displayName) · " + L.t("outdated", "устарело") + dateSuffix
                    case .cloudNewer:
                        return "\(p.displayName) · " + L.t("newer", "новее") + dateSuffix
                    case .different:
                        return "\(p.displayName) · " + L.t("different build", "другая сборка") + dateSuffix
                    case .unverified:
                        return "\(p.displayName) · " + L.t("unverified", "не сверено") + dateSuffix
                    }
                }()
                let menuIcon: String = {
                    switch status {
                    case .upToDate: return "checkmark.circle.fill"
                    case .localNewer: return "exclamationmark.circle.fill"
                    case .cloudNewer: return "arrow.down.circle.fill"
                    case .different: return "arrow.left.arrow.right.circle.fill"
                    case .unverified: return "questionmark.circle"
                    }
                }()
                Menu {
                    if status.isNewerInCloud || status.isDifferent {
                        Button {
                            store.downloadFromCloud(entry, provider: p, replaceExisting: true)
                        } label: {
                            Label(status.isNewerInCloud
                                  ? L.t("Download update…", "Скачать обновление…")
                                  : L.t("Replace with cloud archive…", "Заменить архивом из облака…"),
                                  systemImage: "icloud.and.arrow.down")
                        }
                    }
                    Button {
                        store.prepareUpload(entry, provider: p)
                    } label: {
                        Label(status.isOutdatedCloud
                              ? L.t("Update in cloud…", "Обновить в облаке…")
                              : L.t("Update archive…", "Обновить архив…"),
                              systemImage: "arrow.triangle.2.circlepath")
                    }
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: info.archivePath)])
                    } label: {
                        Label(L.t("Show in Finder", "Показать в Finder"), systemImage: "folder")
                    }
                    Divider()
                    Button(role: .destructive) {
                        store.requestDeleteFromCloud(entry, provider: p)
                    } label: {
                        Label(L.t("Remove from \(p.displayName)…", "Удалить из \(p.displayName)…"), systemImage: "trash")
                    }
                } label: {
                    Label(menuTitle, systemImage: menuIcon)
                }
            } else {
                Button {
                    store.prepareUpload(entry, provider: p)
                } label: {
                    Label(L.t("Upload to \(p.displayName)…", "Выгрузить в \(p.displayName)…"), systemImage: "icloud.and.arrow.up")
                }
            }
        }
    }
    @ViewBuilder private func modsMenu(_ entry: LibraryEntry, modState: RomfsOverlayState) -> some View {
        Menu {
            Button {
                RomfsOverlayManager.openFolder(for: entry.url)
            } label: {
                Label(L.t("Open Mods Folder (romfs-overlay)", "Открыть папку модов (romfs-overlay)"),
                      systemImage: "folder")
            }
            if modState.hasFiles {
                Divider()
                Button {
                    let appURL = entry.url
                    DispatchQueue.global(qos: .userInitiated).async {
                        let res = RomfsOverlayManager.toggle(for: appURL)
                        DispatchQueue.main.async {
                            if res.ok {
                                store.reload(syncCloud: false)
                            } else {
                                store.message = L.t(
                                    "Failed to toggle romfs-overlay mods or re-sign app.",
                                    "Не удалось переключить моды romfs-overlay или переподписать приложение."
                                )
                            }
                        }
                    }
                } label: {
                    switch modState {
                    case .enabled:
                        Label(L.t("Disable Mods", "Отключить моды"), systemImage: "pause.circle")
                    case .disabled:
                        Label(L.t("Enable Mods", "Включить моды"), systemImage: "play.circle")
                    case .empty:
                        EmptyView()
                    }
                }
            }
        } label: {
            switch modState {
            case .enabled(let n):
                Label(L.t("Mods (\(n) active)", "Моды (\(n) активн.)"), systemImage: "puzzlepiece.extension.fill")
            case .disabled(let n):
                Label(L.t("Mods (\(n) disabled)", "Моды (\(n) выкл.)"), systemImage: "puzzlepiece.extension")
            case .empty:
                Label(L.t("Mods (romfs-overlay)", "Моды (romfs-overlay)"), systemImage: "puzzlepiece.extension")
            }
        }
    }
    @ViewBuilder private func coverItems(_ entry: LibraryEntry) -> some View {
        Button {
            let panel = NSOpenPanel()
            panel.title = L.t("Choose a local cover", "Выберите локальную обложку")
            panel.message = L.t("Only on this Mac. The center square will be used.",
                                "Только на этом Mac. Будет использован квадрат в центре изображения.")
            panel.allowedContentTypes = [.png, .jpeg, .heic]
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = false
            panel.begin { result in
                guard result == .OK, let url = panel.url else { return }
                store.setShelfCover(entry, from: url)
            }
        } label: {
            Label(L.t("Change cover…", "Изменить обложку…"), systemImage: "photo")
        }
        if store.cardCache[entry.path]?.hasCustomCover == true {
            Button { store.setShelfCover(entry, from: nil) } label: {
                Label(L.t("Restore original cover", "Вернуть исходную обложку"), systemImage: "arrow.uturn.backward")
            }
        }
    }

    @ViewBuilder private func shortcutItems(_ entry: LibraryEntry) -> some View {
        Button(L.t("Add to Dock…", "Добавить в Dock…")) { store.dockEntry = entry; store.confirmDock = true }
        Button(L.t("Alias on Desktop", "Псевдоним на Рабочем столе")) { shortcut(.desktop, entry) }
        Button(L.t("Alias in Applications", "Псевдоним в Программах")) { shortcut(.applications, entry) }
    }
    private func shortcut(_ target: Shortcuts.Target, _ entry: LibraryEntry) {
        do {
            let result = try Shortcuts.create(target, app: entry.path)
            store.message = L.t("Shortcut ready: ", "Ярлык готов: ") + result.path
        } catch { store.message = error.localizedDescription }
    }
    private func reveal(_ url: URL, missingMessage: String) {
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            store.message = missingMessage
        }
    }
    private func countSubtitle(local: Int, cloudOnly: Int) -> String {
        if local > 0 && cloudOnly > 0 {
            return L.t("\(local) on this Mac · \(cloudOnly) in cloud", "На этом Mac: \(local) · В облаке: \(cloudOnly)")
        } else if cloudOnly > 0 {
            return L.t("\(cloudOnly) in cloud", "В облаке: \(cloudOnly)")
        }
        return L.t("\(local) games on this Mac", "Игр на этом Mac: \(local)")
    }
    static func openAddAppPanel(store: LibraryStore) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]; panel.canChooseDirectories = false
        panel.canChooseFiles = true; panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        if panel.runModal() == .OK, let url = panel.url { store.add(url.path) }
    }
}

/// iOS App Store-style circular progress overlay rendered over the game cover during cloud upload/download.
/// Shows an indeterminate spinner when progress is unknown instead of a fake percentage.
struct AppStoreProgressOverlay: View {
    let progress: Double?
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(Color.black.opacity(0.48))
            if let p = progress {
                let clamped = min(1.0, max(0.0, p))
                Circle()
                    .stroke(Color.white.opacity(0.28), lineWidth: 4)
                    .frame(width: 56, height: 56)
                Circle()
                    .trim(from: 0, to: clamped)
                    .stroke(Color.white, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 56, height: 56)
                    .animation(.linear(duration: 0.2), value: clamped)
                Text("\(Int((clamped * 100).rounded()))%")
                    .font(.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white)
            } else {
                ProgressView()
                    .controlSize(.regular)
                    .tint(.white)
            }
        }
    }
}

/// Isolated observer views for `CloudTransferProgress` so progress ticks during packing/uploading
/// only redraw the active progress elements and never rebuild other cards or dismiss open Menus.
private struct CloudTransferBannerView: View {
    @ObservedObject var transfer: CloudTransferProgress
    let showStop: Bool
    let stopTitle: String
    let onStop: () -> Void

    var body: some View {
        if let status = transfer.statusText {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(status).font(.callout).lineLimit(1)
                Spacer()
                if showStop {
                    Button(stopTitle, action: onStop)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.10)))
        }
    }
}

private struct CloudTransferCardOverlay: View {
    @ObservedObject var transfer: CloudTransferProgress
    let compactBadge: Bool

    var body: some View {
        if compactBadge {
            if let p = transfer.progress {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Text("\(Int((min(1, max(0, p)) * 100).rounded()))%")
                            .font(.system(size: 10, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Capsule().fill(Color.blue.opacity(0.9)))
                            .padding(7)
                    }
                }
            }
        } else {
            AppStoreProgressOverlay(progress: transfer.progress)
        }
    }
}

private struct CloudTransferCardStatusText: View {
    @ObservedObject var transfer: CloudTransferProgress

    var body: some View {
        Text(transfer.statusText ?? "")
            .font(.caption2)
            .foregroundStyle(.blue)
            .lineLimit(1)
    }
}
