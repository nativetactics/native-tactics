import CryptoKit
import Foundation
import SwiftUI

struct EngineBuildSource: Equatable {
    let repo: URL
    let root: URL
    let revision: String
    let patchRecipe: String
    var managedKitID:String? {
        EngineKitStore.kitID(for:repo.deletingLastPathComponent(),base:EngineLocator.baseRoot)
    }

    static func git(_ repo: URL, _ args: [String]) -> String? {
        var lines: [String] = []
        var env = ProcessInfo.processInfo.environment
        env["GIT_OPTIONAL_LOCKS"] = "0"
        let status = Sh.run(["/usr/bin/git", "-C", repo.path] + args, env: env, onLine: { lines.append($0) })
        return status == 0 ? lines.joined(separator: "\n") : nil
    }

    static func resolve(_ ref: String, in repo: URL) -> String? {
        guard ref.range(of: #"^[0-9a-f]{7,64}$"#, options: .regularExpression) != nil,
              let revision = git(repo, ["rev-parse", "--verify", "\(ref)^{commit}"]),
              revision.range(of: #"^[0-9a-f]{40}([0-9a-f]{24})?$"#, options: .regularExpression) != nil else { return nil }
        return revision
    }

    static func capture(at buildRoot: URL) -> Self? {
        let root = buildRoot.resolvingSymlinksInPath().standardizedFileURL
        let stamp = root.appendingPathComponent(".nt-host-stamp")
        let repo: URL
        let recipe: String
        let expectedRevision: String?
        if FileManager.default.fileExists(atPath: stamp.path) {
            guard let text = try? String(contentsOf: stamp, encoding: .utf8) else { return nil }
            let lines = text.split(whereSeparator: \.isNewline).map(String.init)
            guard lines.count >= 3, lines[0].hasPrefix("upstream="),
                  lines[1].range(of: #"^layer=nt-host(-[a-z0-9]+)*$"#, options: .regularExpression) != nil,
                  lines.dropFirst(2).contains(where: { $0.hasPrefix("patch ") }),
                  lines.dropFirst(2).allSatisfy({
                      $0.range(of: #"^(patch|header|payload) \S+ sha256=[0-9a-f]{64}$"#, options: .regularExpression) != nil
                  }) else { return nil }
            expectedRevision = String(lines[0].dropFirst("upstream=".count))
            let recipeBytes = Data(lines.dropFirst().joined(separator: "\n").utf8)
            recipe = SHA256.hash(data: recipeBytes).map { String(format: "%02x", $0) }.joined()
            repo = root.deletingLastPathComponent().appendingPathComponent("upstream-nxnative", isDirectory: true)
        } else {
            expectedRevision = nil
            recipe = "stock"
            repo = root
        }
        guard let top = git(repo, ["rev-parse", "--show-toplevel"]),
              URL(fileURLWithPath: top).resolvingSymlinksInPath().path == repo.path,
              let head = git(repo, ["rev-parse", "--verify", "HEAD"]),
              resolve(head, in: repo) == head,
              expectedRevision == nil || expectedRevision == head,
              git(repo, ["status", "--porcelain=v1", "--untracked-files=no", "--ignore-submodules=none"]) == "" else {
            return nil
        }
        return Self(repo: repo, root: root, revision: head, patchRecipe: recipe)
    }
}

enum EngineBuildProvenance {
    static let guestCommit = "DMGuestEngineCommit"
    static let hostCommit = "DMHostEngineCommit"
    static let patchRecipe = "DMEnginePatchRecipe"
    static let hostProfileDigest = "DMHostProfileSHA256"

    static func generatedProfileDigest(at root: URL, titleID: String) -> String? {
        if RuntimeGameProfile.usesTable(root) {
            return RuntimeGameProfile.generated(root,titleID)?.digest
        }
        return legacyProfileDigest(at:root,titleID:titleID)
    }

    static func legacyProfileDigest(at root: URL, titleID: String) -> String? {
        guard titleID.count == 16, titleID.allSatisfy(\.isHexDigit),
              let data = BuildReceiptStore.runtimeTable(root.appendingPathComponent("dm/host/gen/\(titleID.uppercased())/game_profile.h")),
              data.count <= 256 * 1024, let header = String(data:data,encoding:.utf8),
              let body = header.range(of: "#pragma once"),
              header.utf8.count <= 256 * 1024 else { return nil }
        return SHA256.hash(data: Data(header[body.lowerBound...].utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func profileDigest(in plist: [String: Any]) -> String? {
        guard let digest = plist[hostProfileDigest] as? String,
              digest.range(of: #"^[0-9a-f]{64}$"#, options: .regularExpression) != nil else { return nil }
        return digest
    }

    static func read(from app: URL) throws -> [String: Any] {
        let url = app.appendingPathComponent("Contents/Info.plist")
        guard let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any] else {
            throw CocoaError(.propertyListReadCorrupt)
        }
        return plist
    }

    static func record(_ source: EngineBuildSource, in app: URL, fullBuild: Bool, profileDigest: String? = nil,
                       hostTable: RuntimeGameProfile? = nil) throws {
        let url = app.appendingPathComponent("Contents/Info.plist")
        guard url.resolvingSymlinksInPath().path == url.path else { throw CocoaError(.fileWriteInvalidFileName) }
        var plist = try read(from: app)
        if fullBuild {
            plist[guestCommit] = source.revision
            plist[patchRecipe] = source.patchRecipe
            plist[hostProfileDigest] = profileDigest
            ShaderTableProof.stamp(app, plist: &plist)
        } else if let hostTable {
            try hostTable.stage(in:app,plist:&plist)
        }
        if RuntimeGameProfile.usesTable(source.root) {
            if fullBuild && source.patchRecipe == "stock" {
                try RuntimeGameProfile.attestStock(app:app,root:source.root,expected:profileDigest,plist:&plist)
            }
            guard !RuntimeGameProfile.isLegacy(app:app,plist:plist),
                  RuntimeGameProfile.valid(app:app,plist:plist,expected:plist[hostProfileDigest] as? String) else {
                throw BuildReceiptError.ioFailed("host.runtime_profile")
            }
        } else if hostTable != nil || !RuntimeGameProfile.isLegacy(app:app,plist:plist) {
            throw BuildReceiptError.ioFailed("host.unexpected_profile")
        }
        plist[hostCommit] = source.revision
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: url, options: .atomic)
    }
}

struct EngineCommitSummary: Equatable, Identifiable {
    let sha: String
    let date: String
    let subject: String
    var id: String { sha }
}

struct EngineUpdateReport: Equatable {
    enum Recommendation: Equatable {
        case upToDate
        case hostOnly
        case profileUpdated
        case shadersChanged
        case fullRebuild
    }

    let gameTitle: String
    let titleID: String
    let builtCommit: String?
    let builtDate: Date?
    let latestCommit: String
    let totalCommits: Int
    let profileCommits: [EngineCommitSummary]
    let hostCommits: [EngineCommitSummary]
    let shaderCommits: [EngineCommitSummary]
    var requiresFullRebuild = false
    var fastSource: EngineBuildSource? = nil
    var shaderChainUnavailable = false
    // The short hash is for display only. Keep the complete identity to catch a
    // different checkout or patch recipe between presentation and a button tap.
    var checkedSource: EngineBuildSource? = nil

    // The change category describes what changed. The action also needs proof
    // that the selected engine can update this particular installed app.
    enum UpdateAction { case current, tryFastHost, openBuilder }

    enum CheckedAction: Equatable {
        case current
        case refresh
        case fast(EngineBuildSource)
        case builder
    }

    func revalidate(for entry: LibraryEntry, now fresh: Self?) -> CheckedAction {
        guard let fresh, !entry.missing, entry.engine=="nxnative",
              let id=entry.titleID?.uppercased(), id.count==16, id.allSatisfy(\.isHexDigit),
              id==titleID.uppercased(), id==fresh.titleID.uppercased(),
              let current=fresh.checkedSource else { return .refresh }
        if fresh.updateAction == .current { return .current }
        // Never reinterpret a click on "fast update" as a full rebuild or vice versa.
        guard self==fresh, current==checkedSource else { return .refresh }
        switch fresh.updateAction {
        case .current: return .current
        case .tryFastHost:
            guard fresh.fastSource==current else { return .refresh }
            return .fast(current)
        case .openBuilder: return .builder
        }
    }

    var updateAction: UpdateAction {
        switch recommendation {
        case .upToDate: return .current
        case .hostOnly where fastSource != nil: return .tryFastHost
        default: return .openBuilder
        }
    }

    var hasUpdates: Bool {
        shaderChainUnavailable || requiresFullRebuild || !profileCommits.isEmpty || !hostCommits.isEmpty || !shaderCommits.isEmpty
    }

    var recommendation: Recommendation {
        if shaderChainUnavailable { return .fullRebuild }
        if !profileCommits.isEmpty { return .profileUpdated }
        if !shaderCommits.isEmpty { return .shadersChanged }
        if requiresFullRebuild { return .fullRebuild }
        if !hostCommits.isEmpty { return .hostOnly }
        return .upToDate
    }

    var compactBadge: String? {
        guard hasUpdates else { return nil }
        var tags: [String] = []
        if !profileCommits.isEmpty { tags.append(L.t("Profile", "Профиль")) }
        if !hostCommits.isEmpty { tags.append(L.t("Host", "Хост")) }
        if !shaderCommits.isEmpty { tags.append(L.t("Shaders", "Шейдеры")) }
        return tags.isEmpty ? L.t("Rebuild", "Пересборка") : tags.joined(separator: " · ")
    }

    var recommendationTitle: String {
        switch recommendation {
        case .upToDate:
            return L.t("Engine is up to date", "Движок актуален")
        case .profileUpdated:
            return L.t("Game profile updated", "Обновлён профиль этой игры")
        case .shadersChanged:
            return L.t("Shader processing changed", "Изменилась обработка шейдеров")
        case .hostOnly:
            return L.t("Shared host updated", "Обновлён общий хост движка")
        case .fullRebuild:
            if shaderChainUnavailable {
                return L.t("Cannot verify the shader version", "Не удалось проверить версию шейдеров")
            }
            return L.t("Full rebuild required", "Нужна полная пересборка")
        }
    }

    var recommendationDetail: String {
        if shaderChainUnavailable {
            return L.t(
                "Check the selected engine in Settings → Engines before rebuilding. A fast update is unavailable.",
                "Перед пересборкой проверьте выбранный движок в Настройках → Движки. Быстрое обновление недоступно."
            )
        }
        switch recommendation {
        case .upToDate:
            return L.t(
                "No relevant host, profile, or shader changes since this app was built. Rebuilding is not needed.",
                "После сборки этой игры значимых правок хоста, профиля или шейдеров нет. Пересборка не требуется."
            )
        case .profileUpdated:
            return L.t(
                "This game’s build profile changed. Open the builder to rebuild the game and apply the changes.",
                "Изменился профиль сборки этой игры. Чтобы применить изменения, откройте мастер и пересоберите игру."
            )
        case .shadersChanged:
            return L.t(
                "Shader translation or packaging changed. Open the builder to rebuild the game and apply the changes.",
                "Изменился перевод или упаковка шейдеров. Чтобы применить изменения, откройте мастер и пересоберите игру."
            )
        case .hostOnly:
            guard updateAction == .tryFastHost else {
                return L.t("Open the builder to update this game.", "Для обновления игры откройте мастер.")
            }
            return L.t(
                "You can try a fast update that keeps the shaders. The game profile will be checked again before replacement.",
                "Можно попробовать быстрое обновление с сохранением шейдеров. Перед заменой лаунчер ещё раз проверит профиль игры."
            )
        case .fullRebuild:
            return L.t(
                "The installed game and local engine do not have a verified host-only update path. Rebuild the game to apply changes.",
                "Для установленной игры и локального движка нельзя подтвердить совместимость быстрой замены хоста. Для обновления пересоберите игру."
            )
        }
    }

    var recommendationColor: Color {
        switch recommendation {
        case .upToDate: return .green
        case .profileUpdated: return .blue
        case .shadersChanged: return .purple
        case .hostOnly: return .orange
        case .fullRebuild: return .orange
        }
    }

    var recommendationIcon: String {
        switch recommendation {
        case .upToDate: return "checkmark.seal.fill"
        case .profileUpdated: return "sparkles"
        case .shadersChanged: return "wand.and.stars"
        case .hostOnly: return "arrow.triangle.2.circlepath.circle.fill"
        case .fullRebuild: return "hammer"
        }
    }
}

enum EngineUpdateChecker {
    private static let recordSep = "\u{1E}"
    private static let fieldSep = "\u{1F}"

    static func buildRoot(for engine: EngineManifest) -> URL? {
        let configured = engine.path
        guard !configured.isEmpty, case let .ready(path) = engine.checkedBuildPath(from: configured) else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    static func parseGitLog(_ raw: String) -> [(sha: String, date: String, subject: String, files: [String])] {
        var out: [(String, String, String, [String])] = []
        for chunk in raw.split(separator: "\u{1E}", omittingEmptySubsequences: true) {
            let lines = chunk.split(whereSeparator: \.isNewline).map { String($0).trimmingCharacters(in: .whitespaces) }
            guard let header = lines.first else { continue }
            let fields = header.components(separatedBy: fieldSep)
            guard fields.count >= 3 else { continue }
            let sha = fields[0]
            let date = fields[1]
            let subject = fields[2]
            let files = lines.dropFirst().filter { !$0.isEmpty }
            out.append((sha, date, subject, Array(files)))
        }
        return out
    }

    private enum Change: Hashable { case profile, host, shaders, fullRebuild }

    private static func change(for path: String, titleID: String, multiProgram: Bool, related: Set<String>?) -> Change? {
        let file = path.lowercased()
        let name = file.split(separator: "/").last ?? ""
        if file.hasPrefix("docs/") || name.hasPrefix("readme") || name.hasPrefix("license") { return nil }
        let parts = file.split(separator: "/")
        if file.hasPrefix("dm/games/") || file.hasPrefix("games/") {
            let index = file.hasPrefix("dm/") ? 2 : 1
            guard parts.count > index + 1,
                  parts[index].count == 16 && parts[index].allSatisfy(\.isHexDigit) else { return .profile }
            if multiProgram, let related { return related.contains(parts[index].uppercased()) ? .profile : nil }
            let family = titleID.lowercased().dropLast(3)
            return multiProgram || parts[index].hasPrefix(family) ? .profile : nil
        }
        if file.hasPrefix("dm/host/") || file.hasPrefix("dm/gfx/msl/") ||
           file == "dm/gfx/tools/host_msl.py" || file.hasPrefix("dm/mac/launcher") {
            return .host
        }
        if file.hasPrefix("chain/") || file.hasPrefix("dm/gfx/") {
            return .shaders
        }
        return .fullRebuild
    }

    static func classify(
        commits: [(sha: String, date: String, subject: String, files: [String])],
        titleID: String,
        multiProgram: Bool = false,
        related: Set<String>? = nil
    ) -> (profile: [EngineCommitSummary], host: [EngineCommitSummary], shaders: [EngineCommitSummary]) {
        var profile: [EngineCommitSummary] = []
        var host: [EngineCommitSummary] = []
        var shaders: [EngineCommitSummary] = []

        for c in commits {
            let summary = EngineCommitSummary(sha: c.sha, date: c.date, subject: c.subject)
            let changes = Set(c.files.compactMap { change(for: $0, titleID: titleID, multiProgram: multiProgram, related: related) })
            if changes.contains(.profile) { profile.append(summary) }
            if changes.contains(.shaders) { shaders.append(summary) }
            if changes.contains(.host) { host.append(summary) }
        }
        return (profile, host, shaders)
    }

    static func inspect(entry: LibraryEntry, buildRootOverride: URL? = nil, kitStoreOverride: EngineKitStore? = nil, selectiveCache: SelectiveProfileUpdate.CheckCache? = nil, session: EngineUpdateBatchSession? = nil) -> EngineUpdateReport? {
        guard entry.engine == "nxnative",
              let titleID = entry.titleID, titleID.count == 16, titleID.allSatisfy(\.isHexDigit),
              !entry.missing,
              let root = buildRootOverride ?? EngineRegistry.shared.engine(id: "nxnative").flatMap({ buildRoot(for: $0) }) else { return nil }
        let captured: (source: EngineBuildSource, expectedChain: String?)?
        if let session {
            captured = session.captureAndChain(at: root)
        } else {
            captured = EngineBuildSource.capture(at: root).map { ($0, FastHostUpdater.expectedShaderChain(in: root)) }
        }
        guard let (source, expectedChain) = captured else { return nil }

        let latest = source.revision
        let repo = source.repo
        let app = entry.url.resolvingSymlinksInPath()
        let plist = (try? EngineBuildProvenance.read(from: app)) ?? [:]
        let legacyStock = plist["DMUpstreamCommit"] == nil && source.patchRecipe == "stock"
        let rawGuest = plist[EngineBuildProvenance.guestCommit]
        let rawHost = plist[EngineBuildProvenance.hostCommit]
        func resolveRef(_ ref: String) -> String? {
            if let session { return session.resolve(ref, in: repo) }
            return EngineBuildSource.resolve(ref, in: repo)
        }
        let guest = ((rawGuest ?? (legacyStock ? plist["DMCommit"] : nil)) as? String)
            .flatMap { resolveRef($0) }
        let host: String? = if let rawHostStr = rawHost as? String {
            resolveRef(rawHostStr)
        } else if rawHost == nil {
            guest
        } else {
            nil
        }
        let recipe: String? = if let declared = plist[EngineBuildProvenance.patchRecipe] {
            declared as? String
        } else {
            legacyStock && rawGuest == nil ? "stock" : nil
        }
        let builtDate = (try? app.appendingPathComponent("Contents/MacOS/dmhost")
            .resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let latestShort = String(latest.prefix(9))
        let changedChain = (plist["DMChain"] as? String) != expectedChain
        var report = EngineUpdateReport(gameTitle: entry.title, titleID: titleID,
                                        builtCommit: guest.map { String($0.prefix(9)) }, builtDate: builtDate,
                                        latestCommit: latestShort, totalCommits: 0, profileCommits: [],
                                        hostCommits: [], shaderCommits: [],
                                        requiresFullRebuild: true, shaderChainUnavailable: expectedChain == nil,
                                        checkedSource: source)
        guard expectedChain != nil else { return report }
        let multiProgram = FileManager.default.fileExists(atPath: app.appendingPathComponent("Contents/Resources/dm/programs.tsv").path)
        let related = multiProgram
            ? SelectiveProfileUpdate.relatedProgramTIDs(titleID: titleID.uppercased(), app: app, root: root)
            : nil
        func ancestor(_ old: String, of new: String) -> Bool {
            if let session { return session.isAncestor(old, of: new, in: repo) }
            return EngineBuildSource.git(repo, ["merge-base", "--is-ancestor", old, new]) != nil
        }
        func fileChanges(from base: String) -> Set<Change>? {
            let paths: [String]
            if let session {
                guard let raw = session.diffPaths(from: base, to: latest, in: repo) else { return nil }
                paths = raw
            } else {
                guard let raw = EngineBuildSource.git(repo, ["diff", "--no-renames", "--name-only", "-z", base, latest, "--"]) else { return nil }
                paths = raw.split(separator: "\0").map(String.init)
            }
            return Set(paths.compactMap {
                change(for: $0, titleID: titleID, multiProgram: multiProgram, related: related)
            })
        }
        guard let guest, let host, ancestor(guest, of: host), ancestor(host, of: latest),
              let gameChanges = fileChanges(from: guest),
              let hostChanges = guest == host ? gameChanges : fileChanges(from: host) else { return report }
        let historyArgs = ["log", "--max-count=120", "--name-only", "--date=short", "--pretty=format:\(recordSep)%h\(fieldSep)%ad\(fieldSep)%s"]
        let guestHistory: [(sha: String, date: String, subject: String, files: [String])]
        let hostHistoryRaw: [(sha: String, date: String, subject: String, files: [String])]
        if let session {
            guard let gh = session.parsedLog(from: guest, to: latest, in: repo, historyArgs: historyArgs, parse: parseGitLog),
                  let hh = guest == host ? gh : session.parsedLog(from: host, to: latest, in: repo, historyArgs: historyArgs, parse: parseGitLog) else { return report }
            guestHistory = gh
            hostHistoryRaw = hh
        } else {
            guard let guestLog = EngineBuildSource.git(repo, historyArgs + ["\(guest)..\(latest)", "--"]),
                  let hostLog = guest == host ? guestLog : EngineBuildSource.git(repo, historyArgs + ["\(host)..\(latest)", "--"]) else { return report }
            guestHistory = parseGitLog(guestLog)
            hostHistoryRaw = guest == host ? guestHistory : parseGitLog(hostLog)
        }
        let gameHistory = classify(commits: guestHistory, titleID: titleID, multiProgram: multiProgram, related: related)
        let hostHistory = classify(commits: hostHistoryRaw, titleID: titleID, multiProgram: multiProgram, related: related)
        let net = EngineCommitSummary(sha: latestShort, date: "", subject: L.t(
            "Changes between the installed and local revisions", "Изменения между установленной и локальной ревизиями"))
        func changes(_ kind: Change, in paths: Set<Change>, history: [EngineCommitSummary]) -> [EngineCommitSummary] {
            paths.contains(kind) ? (history.isEmpty ? [net] : history) : []
        }
        var changedProfile = false
        let recipeMismatch: Bool
        let sameCode = !changedChain && guest == host && host == latest
        if recipe == source.patchRecipe {
            recipeMismatch = sameCode && source.patchRecipe != "stock" &&
                !SelectiveProfileUpdate.matchingInventory(app: app, plist: plist, source: source,
                                                          store: kitStoreOverride ?? EngineKitStore.application)
        } else if let recipe, sameCode, gameChanges.isEmpty, hostChanges.isEmpty {
            let impact = SelectiveProfileUpdate.impact(
                titleID: titleID, app: app, root: root, plist: plist,
                source: source, installedRecipe: recipe, store: kitStoreOverride ?? EngineKitStore.application,
                cache: selectiveCache ?? session?.selectiveCache ?? SelectiveProfileUpdate.CheckCache()
            )
            changedProfile = impact == .profile
            recipeMismatch = impact != .unrelated
        } else {
            recipeMismatch = true
        }
        report = EngineUpdateReport(
            gameTitle: entry.title, titleID: titleID, builtCommit: report.builtCommit, builtDate: builtDate,
            latestCommit: latestShort, totalCommits: guestHistory.count,
            profileCommits: changedProfile ? [net] : changes(.profile, in: gameChanges, history: gameHistory.profile),
            hostCommits: changes(.host, in: hostChanges, history: hostHistory.host),
            shaderCommits: changes(.shaders, in: gameChanges, history: gameHistory.shaders),
            requiresFullRebuild: changedChain || recipeMismatch || gameChanges.contains(.fullRebuild) ||
                (hostChanges.contains(.host) && EngineBuildProvenance.profileDigest(in: plist) == nil))
        report.checkedSource=source
        if report.recommendation == .hostOnly {
            if RuntimeGameProfile.valid(app:app,plist:plist,expected:EngineBuildProvenance.profileDigest(in:plist)),
               ShaderTableProof.reusable(app, plist: plist),
               FastHostUpdater.pacingGatesMatch(titleID, in: root, app: app),
               FastHostUpdater.matchingShaderChain(plist["DMChain"] as? String, in: root, app: app) != nil {
                report.fastSource = source
            } else {
                report.requiresFullRebuild = true
            }
        }
        return report
    }
}

struct EngineUpdateSheet: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject private var fastUpdater = FastHostUpdater.shared
    let entry: LibraryEntry
    let report: EngineUpdateReport?
    let openBuilder: () -> Void

    private func checkAndContinue(_ displayed:EngineUpdateReport) {
        fastUpdater.update(entry:entry,displayed:displayed,openBuilder:{
            guard store.engineUpdateEntry?.path==entry.path else { return }
            store.engineUpdateEntry=nil
            openBuilder()
        },onDone:{ store.reload(syncCloud:false) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: report?.recommendationIcon ?? "cpu")
                    .font(.title2)
                    .foregroundStyle(report?.recommendationColor ?? .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title).font(.headline)
                    if let r = report {
                        Text(r.recommendationTitle)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(r.recommendationColor)
                    } else {
                        Text(L.t("Engine source could not be verified", "Не удалось проверить исходники движка"))
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }

            if let r = report {
                Text(r.recommendationDetail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 12) {
                    if let c = r.builtCommit {
                        Label(L.t("Built: \(c)", "Сборка: \(c)"), systemImage: "hammer")
                    } else if let d = r.builtDate {
                        Label(L.t("Built: \(d.formatted(date: .abbreviated, time: .shortened))",
                                  "Сборка: \(d.formatted(date: .abbreviated, time: .shortened))"),
                              systemImage: "hammer")
                    }
                    Label(L.t("Local engine: \(r.latestCommit)", "Локальный движок: \(r.latestCommit)"), systemImage: "chevron.left.forwardslash.chevron.right")
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                if r.hasUpdates {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            if !r.profileCommits.isEmpty {
                                section(title: L.t("Game profile (\(r.profileCommits.count))", "Профиль игры (\(r.profileCommits.count))"),
                                        color: .blue, commits: r.profileCommits)
                            }
                            if !r.hostCommits.isEmpty {
                                section(title: L.t("Shared host (\(r.hostCommits.count))", "Общий хост (\(r.hostCommits.count))"),
                                        color: .orange, commits: r.hostCommits)
                            }
                            if !r.shaderCommits.isEmpty {
                                section(title: L.t("Shaders (\(r.shaderCommits.count))", "Шейдеры (\(r.shaderCommits.count))"),
                                        color: .purple, commits: r.shaderCommits)
                            }
                        }
                        .padding(2)
                    }
                    .frame(minHeight: 140, maxHeight: 280)
                }
            } else {
                Text(L.t("Select a clean local nxnative checkout in Settings → Engines and prepare its patches before checking updates.",
                         "Укажите чистый локальный репозиторий nxnative в Настройках → Движки и подготовьте его патчи перед проверкой обновлений."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            if fastUpdater.isRunning {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: fastUpdater.progress)
                    Text(fastUpdater.phase)
                        .font(.caption.weight(.medium))
                    if !fastUpdater.lastLog.isEmpty {
                        Text(fastUpdater.lastLog)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.08)))
            } else if let err = fastUpdater.errorMessage {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let ok = fastUpdater.successMessage {
                Label(ok, systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
                    .fixedSize(horizontal: false, vertical: true)
            }

            #if NT_TEST_CLI
            // Staging stays on the bench until the independent acceptance,
            // restoration and promotion paths have all passed together.
            if let report, report.updateAction == .openBuilder {
                if fastUpdater.canStopPreparation {
                    Button(L.t("Stop preparation","Остановить подготовку")) { fastUpdater.stopPreparation() }
                } else if !fastUpdater.isRunning {
                    Button {
                        fastUpdater.prepareLocal(entry:entry,displayed:report,store:store)
                    } label: {
                        Label(L.t("Prepare from installed game","Подготовить из установленной игры"),
                              systemImage:"shippingbox")
                    }
                    Text(L.t("For single-game packages with saved inputs. Creates a private test copy and leaves the installed game in place.",
                             "Для одной игры без дополнений с сохранёнными данными сборки. Тестовая копия создаётся отдельно, установленная игра остаётся на месте."))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }
            }
            #endif
            HStack {
                if let report,report.updateAction == .openBuilder {
                    Button(L.t("Open builder", "Открыть мастер")) {
                        checkAndContinue(report)
                    }
                    .disabled(fastUpdater.isRunning)
                } else if let report,report.updateAction == .tryFastHost {
                    Button {
                        checkAndContinue(report)
                    } label: {
                        Label(
                            L.t("Fast Host Update", "Быстрое обновление хоста"),
                            systemImage: "bolt.fill"
                        )
                    }
                    .disabled(fastUpdater.isRunning)
                    .help(L.t(
                        "Rebuilds dmhost and the launcher while keeping your game profile, settings and shader bank.",
                        "Пересобирает dmhost и лаунчер, сохраняя игровой профиль, настройки и банк шейдеров."
                    ))
                }
                Spacer()
                Button(L.t("Close", "Закрыть")) {
                    fastUpdater.errorMessage = nil
                    fastUpdater.successMessage = nil
                    store.engineUpdateEntry = nil
                }
                .disabled(fastUpdater.isRunning)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 520)
        .interactiveDismissDisabled(fastUpdater.preparingLocal)
    }

    private func section(title: String, color: Color, commits: [EngineCommitSummary]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(color)
            ForEach(commits.prefix(12)) { c in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(c.sha).font(.caption.monospaced()).foregroundStyle(.secondary)
                    Text(c.date).font(.caption2).foregroundStyle(.tertiary)
                    Text(c.subject).font(.caption).lineLimit(2)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(color.opacity(0.08)))
    }
}
