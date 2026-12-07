import Foundation
import SwiftUI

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
    let usedTimestampFallback: Bool

    var hasUpdates: Bool {
        !profileCommits.isEmpty || !hostCommits.isEmpty || !shaderCommits.isEmpty
    }

    var recommendation: Recommendation {
        if !profileCommits.isEmpty { return .profileUpdated }
        if !shaderCommits.isEmpty { return .shadersChanged }
        if !hostCommits.isEmpty { return .hostOnly }
        return .upToDate
    }

    var compactBadge: String? {
        guard hasUpdates else { return nil }
        var tags: [String] = []
        if !profileCommits.isEmpty { tags.append(L.t("Profile", "Профиль")) }
        if !hostCommits.isEmpty { tags.append(L.t("Host", "Хост")) }
        if !shaderCommits.isEmpty { tags.append(L.t("Shaders", "Шейдеры")) }
        return tags.joined(separator: " · ")
    }

    var recommendationTitle: String {
        switch recommendation {
        case .upToDate:
            return L.t("Engine is up to date", "Движок актуален")
        case .profileUpdated:
            return L.t("Game profile updated", "Обновлён профиль этой игры")
        case .shadersChanged:
            return L.t("Shader compiler updated", "Обновлена шейдерная цепочка")
        case .hostOnly:
            return L.t("Shared host updated", "Обновлён общий хост движка")
        }
    }

    var recommendationDetail: String {
        switch recommendation {
        case .upToDate:
            return L.t(
                "No relevant host, profile, or shader changes since this app was built. Rebuilding is not needed.",
                "После сборки этой игры значимых правок хоста, профиля или шейдеров нет. Пересборка не требуется."
            )
        case .profileUpdated:
            return L.t(
                "Upstream includes changes specifically for this game's profile. Rebuilding is recommended.",
                "В движке появились правки именно для профиля этой игры — пересборка даст прямые улучшения."
            )
        case .shadersChanged:
            return L.t(
                "Shader translation or packing changed. Rebuilding helps if you see visual glitches or stutters.",
                "Изменилась трансляция или упаковка шейдеров. Имеет смысл пересобрать, если есть графические баги или статтеры."
            )
        case .hostOnly:
            return L.t(
                "Shared runtime fixes (NVN/Metal, audio, controllers, threads). Shaders stay valid — a fast host rebuild is enough.",
                "Есть правки общего хоста (NVN/Metal, звук, контроллеры, потоки). Кэш шейдеров остаётся валидным — пересборка будет быстрой."
            )
        }
    }

    var recommendationColor: Color {
        switch recommendation {
        case .upToDate: return .green
        case .profileUpdated: return .blue
        case .shadersChanged: return .purple
        case .hostOnly: return .orange
        }
    }

    var recommendationIcon: String {
        switch recommendation {
        case .upToDate: return "checkmark.seal.fill"
        case .profileUpdated: return "sparkles"
        case .shadersChanged: return "wand.and.stars"
        case .hostOnly: return "arrow.triangle.2.circlepath.circle.fill"
        }
    }
}

enum EngineUpdateChecker {
    private static let recordSep = "\u{1E}"
    private static let fieldSep = "\u{1F}"

    static func locateGitRepo() -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let configured = Prefs.enginePath("nxnative"), !configured.isEmpty {
            let expanded = (configured as NSString).expandingTildeInPath
            let u = URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
            candidates.append(u)
            if u.lastPathComponent == "derived-nxnative" {
                candidates.append(u.deletingLastPathComponent().appendingPathComponent("upstream-nxnative", isDirectory: true))
            }
        }
        if let manifest = EngineRegistry.shared.engines.first(where: { $0.id == "nxnative" }) {
            let u = URL(fileURLWithPath: manifest.path, isDirectory: true).standardizedFileURL
            candidates.append(u)
            if u.lastPathComponent == "derived-nxnative" {
                candidates.append(u.deletingLastPathComponent().appendingPathComponent("upstream-nxnative", isDirectory: true))
            }
        }
        var seen = Set<String>()
        for dir in candidates {
            let p = dir.path
            guard seen.insert(p).inserted else { continue }
            if fm.fileExists(atPath: dir.appendingPathComponent(".git").path) {
                return dir
            }
        }
        return nil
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

    static func classify(
        commits: [(sha: String, date: String, subject: String, files: [String])],
        titleID: String,
        gameTitle: String
    ) -> (profile: [EngineCommitSummary], host: [EngineCommitSummary], shaders: [EngineCommitSummary]) {
        let tidLower = titleID.lowercased()
        let titleTokens = gameTitle
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 4 && !["edition", "collection", "the", "ultimate", "super"].contains($0) }

        var profile: [EngineCommitSummary] = []
        var host: [EngineCommitSummary] = []
        var shaders: [EngineCommitSummary] = []

        for c in commits {
            let summary = EngineCommitSummary(sha: c.sha, date: c.date, subject: c.subject)
            let subjLower = c.subject.lowercased()
            let filesLower = c.files.map { $0.lowercased() }

            let touchesThisTitle = (!tidLower.isEmpty && (
                filesLower.contains(where: { $0.contains(tidLower) }) ||
                subjLower.contains(tidLower)
            )) || (
                !titleTokens.isEmpty &&
                filesLower.contains(where: { $0.hasPrefix("games/") || $0.contains("profiles/") }) &&
                titleTokens.allSatisfy { tok in
                    subjLower.contains(tok) || filesLower.contains(where: { $0.contains(tok) })
                }
            )
            if touchesThisTitle {
                profile.append(summary)
                continue
            }

            let touchesShaders = filesLower.contains(where: { f in
                f.hasPrefix("chain/") ||
                f.hasPrefix("dm/gfx/gl/") ||
                f.hasPrefix("dm/gfx/vk/") ||
                f.contains("shader_split") ||
                f.contains("shader_recomp") ||
                f.contains("glsl") ||
                f.contains("nvn/gpuarchiver")
            })
            if touchesShaders {
                shaders.append(summary)
                continue
            }

            let touchesHost = filesLower.contains(where: { f in
                f.hasPrefix("dm/host/") ||
                f.hasPrefix("dm/gfx/nvn/") ||
                f.hasPrefix("dm/mac/") ||
                f.hasPrefix("dm/audio/") ||
                f.hasPrefix("dm/rewriter/")
            })
            if touchesHost {
                host.append(summary)
            }
        }
        return (profile, host, shaders)
    }

    static func inspect(entry: LibraryEntry, repoOverride: URL? = nil) -> EngineUpdateReport? {
        guard entry.engine == "nxnative",
              let titleID = entry.titleID, !titleID.isEmpty,
              !entry.missing,
              let repo = repoOverride ?? locateGitRepo() else { return nil }

        let latest = runGit(repo: repo, args: ["rev-parse", "--short", "HEAD"])?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !latest.isEmpty else { return nil }

        let infoURL = entry.url.appendingPathComponent("Contents/Info.plist")
        let plist = (try? Data(contentsOf: infoURL))
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
        let rawCommit = (plist?["DMUpstreamCommit"] as? String) ?? (plist?["DMCommit"] as? String)
        let cleanCommit = rawCommit?.split(separator: "+").first.map(String.init)

        var resolvedCommit: String? = nil
        if let c = cleanCommit, c.count >= 7, c.allSatisfy(\.isHexDigit) {
            if let verified = runGit(repo: repo, args: ["rev-parse", "--verify", "\(c)^{commit}"])?.trimmingCharacters(in: .whitespacesAndNewlines),
               !verified.isEmpty {
                resolvedCommit = String(verified.prefix(7))
            }
        }

        let dmhostURL = entry.url.appendingPathComponent("Contents/MacOS/dmhost")
        let builtDate = (try? dmhostURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let stampURL = repo.deletingLastPathComponent().appendingPathComponent("derived-nxnative/.nt-host-stamp")
        let stampDate = (try? stampURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let ntHostUpdated = (builtDate != nil && stampDate != nil && stampDate! > builtDate!.addingTimeInterval(60))

        var gitArgs = ["log", "--max-count=120", "--name-only", "--date=short", "--pretty=format:\(recordSep)%h\(fieldSep)%ad\(fieldSep)%s"]
        var usedFallback = false
        if let base = resolvedCommit {
            gitArgs.append("\(base)..HEAD")
        } else if let dt = builtDate {
            usedFallback = true
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime]
            // Add 60s grace so the exact build commit isn't double-counted.
            gitArgs.append("--since=\(iso.string(from: dt.addingTimeInterval(60)))")
            gitArgs.append("HEAD")
        } else {
            return nil
        }

        let rawLog = runGit(repo: repo, args: gitArgs) ?? ""
        let parsed = parseGitLog(rawLog)
        var buckets = classify(commits: parsed, titleID: titleID, gameTitle: entry.title)
        if ntHostUpdated {
            let stampEntry = EngineCommitSummary(
                sha: "nt-host",
                date: ISO8601DateFormatter().string(from: stampDate ?? Date()).prefix(10).description,
                subject: L.t("Updated Native Tactics host patches (derived-nxnative)", "Обновлены патчи хоста Native Tactics (derived-nxnative)")
            )
            buckets.host.insert(stampEntry, at: 0)
        }
        return EngineUpdateReport(
            gameTitle: entry.title,
            titleID: titleID,
            builtCommit: resolvedCommit,
            builtDate: builtDate,
            latestCommit: latest,
            totalCommits: parsed.count + (ntHostUpdated ? 1 : 0),
            profileCommits: buckets.profile,
            hostCommits: buckets.host,
            shaderCommits: buckets.shaders,
            usedTimestampFallback: usedFallback
        )
    }

    private static func runGit(repo: URL, args: [String]) -> String? {
        var out: [String] = []
        let rc = Sh.run(["/usr/bin/git", "-C", repo.path] + args, onLine: { out.append($0) })
        return rc == 0 ? out.joined(separator: "\n") : nil
    }
}

struct EngineUpdateSheet: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject private var fastUpdater = FastHostUpdater.shared
    let entry: LibraryEntry
    let report: EngineUpdateReport?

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
                        Text(L.t("Engine repository not configured", "Репозиторий движка не найден"))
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
                Text(L.t("Connect a local nxnative git checkout in Settings → Engines to inspect engine updates per game.",
                         "Укажите локальный git-репозиторий nxnative в Настройках → Движки, чтобы проверять обновления движка для каждой игры."))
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

            HStack {
                if report != nil {
                    Button {
                        fastUpdater.update(entry: entry) {
                            store.reload(syncCloud: false)
                        }
                    } label: {
                        Label(
                            L.t("Fast Host Update (~15s)", "Быстрое обновление хоста (~15 сек)"),
                            systemImage: "bolt.fill"
                        )
                    }
                    .disabled(fastUpdater.isRunning)
                    .help(L.t(
                        "Rebuilds only dmhost, launcher, and settings while keeping your existing shader bank (no multi-GB backup).",
                        "Пересобирает только dmhost, лаунчер и настройки, сохраняя текущий банк шейдеров (без многогигабайтных бэкапов)."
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
