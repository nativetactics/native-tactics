import CryptoKit
import Darwin
import Foundation

/// Shared only by one, sequential library refresh. Cache facts about commits, never
/// a game decision. A new card must still observe a dirty tree, a changed Git HEAD,
/// a different patch stamp or shader chain, and a switch to a different engine kit.
final class EngineUpdateBatchSession {
    typealias ParsedCommit = (sha: String, date: String, subject: String, files: [String])

    private struct Identity: Equatable {
        let directory: UInt64
        let device: Int32
        let config: SHA256.Digest
        let stamp: SHA256.Digest?
        let shallow: SHA256.Digest?
        let packedRefs: SHA256.Digest?

        init?(root: URL, repo: URL) {
            let git = repo.appendingPathComponent(".git")
            var info = stat()
            // Linked worktrees, grafts and loose replace refs use the
            // normal capture path. Their ancestry can change without a new HEAD.
            guard lstat(git.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { return nil }
            for item in ["commondir", "info/grafts", "refs/replace"] {
                var st = stat()
                guard lstat(git.appendingPathComponent(item).path, &st) == -1, errno == ENOENT else { return nil }
            }
            guard let config = Self.digest(git.appendingPathComponent("config")) else { return nil }
            self.config = config
            directory = info.st_ino
            device = info.st_dev
            // A signed kit normally uses a shallow clone. Deepening it changes
            // the set of available ancestors even when the branch tip is unchanged.
            guard let stamp = Self.optionalDigest(root.appendingPathComponent(".nt-host-stamp")),
                  let shallow = Self.optionalDigest(git.appendingPathComponent("shallow")),
                  let packed = Self.optionalDigest(git.appendingPathComponent("packed-refs")) else { return nil }
            self.stamp = stamp
            self.shallow = shallow
            self.packedRefs = packed
        }

        private static func optionalDigest(_ url: URL) -> SHA256.Digest?? {
            var st = stat()
            if lstat(url.path, &st) == -1, errno == ENOENT { return .some(nil) }
            guard let hash = digest(url) else { return nil }
            return .some(hash)
        }

        private static func digest(_ url: URL) -> SHA256.Digest? {
            var st = stat()
            guard lstat(url.path, &st) == 0, st.st_mode & S_IFMT == S_IFREG,
                  (0...2 * 1024 * 1024).contains(st.st_size),
                  let data = try? Data(contentsOf: url), data.count == st.st_size else { return nil }
            return SHA256.hash(data: data)
        }
    }

    private struct CachedRoot {
        let identity: Identity
        let source: EngineBuildSource
    }

    private struct RefKey: Hashable {
        let repo: String
        let ref: String
    }

    private struct PairKey: Hashable {
        let repo: String
        let base: String
        let target: String
    }

    struct Metrics: Equatable {
        var gitCommands = 0
        var freshnessChecks = 0
        var captureCacheHits = 0
        var resolveCacheHits = 0
        var ancestorCacheHits = 0
        var diffCacheHits = 0
        var logCacheHits = 0
        var sameRevShortCircuits = 0
        var uniqueRevisionPairs: Set<String> = []
    }

    private(set) var selectiveCache = SelectiveProfileUpdate.CheckCache()
    private(set) var metrics = Metrics()

    private var current: CachedRoot?
    private var resolvedRefs: [RefKey: String] = [:]
    private var ancestors: [PairKey: Bool] = [:]
    private var diffs: [PairKey: [String]] = [:]
    private var logs: [PairKey: [ParsedCommit]] = [:]

    private func invalidate() {
        current = nil
        selectiveCache = SelectiveProfileUpdate.CheckCache()
        resolvedRefs.removeAll(keepingCapacity: true)
        ancestors.removeAll(keepingCapacity: true)
        diffs.removeAll(keepingCapacity: true)
        logs.removeAll(keepingCapacity: true)
    }

    /// The index mtime alone misses edits outside Git and dirty submodules.
    /// Ask Git for the actual branch tip and tracked status in one operation.
    private func cleanHead(in repo: URL) -> String? {
        metrics.gitCommands += 1
        guard let status = EngineBuildSource.git(repo, ["status", "--porcelain=v2", "--branch",
                "--no-ahead-behind", "--untracked-files=no", "--ignore-submodules=none"]) else { return nil }
        let lines = status.split(separator: "\n")
        let prefix = "# branch.oid "
        guard let first = lines.first, first.hasPrefix(prefix),
              lines.allSatisfy({ $0.hasPrefix("# ") }) else { return nil }
        return String(first.dropFirst(prefix.count))
    }

    func captureAndChain(at buildRoot: URL) -> (source: EngineBuildSource, expectedChain: String?)? {
        let root = buildRoot.resolvingSymlinksInPath().standardizedFileURL
        metrics.freshnessChecks += 1
        if let hit = current, hit.source.root.path == root.path,
           Identity(root: root, repo: hit.source.repo) == hit.identity,
           cleanHead(in: hit.source.repo) == hit.source.revision,
           Identity(root: root, repo: hit.source.repo) == hit.identity {
            metrics.captureCacheHits += 1
            return (hit.source, FastHostUpdater.expectedShaderChain(in: root))
        }

        invalidate()
        let repo = FileManager.default.fileExists(atPath: root.appendingPathComponent(".nt-host-stamp").path)
            ? root.deletingLastPathComponent().appendingPathComponent("upstream-nxnative", isDirectory: true)
            : root
        let before = Identity(root: root, repo: repo)
        metrics.gitCommands += 4 // upper bound when capture stops early
        guard let source = EngineBuildSource.capture(at: root) else { return nil }
        if let identity = before, source.repo.path == repo.path {
            guard Identity(root: root, repo: repo) == identity else { return nil }
            current = CachedRoot(identity: identity, source: source)
        }
        let repoPath = source.repo.resolvingSymlinksInPath().path
        resolvedRefs[RefKey(repo: repoPath, ref: source.revision)] = source.revision
        return (source, FastHostUpdater.expectedShaderChain(in: root))
    }

    /// Resolves a commit ref in `repo`. Never caches `nil`.
    func resolve(_ ref: String, in repo: URL) -> String? {
        let repoPath = repo.resolvingSymlinksInPath().path
        let key = RefKey(repo: repoPath, ref: ref)
        if current?.source.revision.count == ref.utf8.count, let hit = resolvedRefs[key] {
            metrics.resolveCacheHits += 1
            return hit
        }
        metrics.gitCommands += 1
        guard let sha = EngineBuildSource.resolve(ref, in: repo) else { return nil }
        resolvedRefs[RefKey(repo: repoPath, ref: sha)] = sha
        return sha
    }

    /// Checks `git merge-base --is-ancestor old new`. Short-circuits `old == new` (both resolved).
    /// Distinguishes exit 0 (true), exit 1 (false, cached), and exit > 1 (transient error, NOT cached).
    func isAncestor(_ old: String, of new: String, in repo: URL) -> Bool {
        if old == new {
            metrics.sameRevShortCircuits += 1
            return true
        }
        let repoPath = repo.resolvingSymlinksInPath().path
        let key = PairKey(repo: repoPath, base: old, target: new)
        if let hit = ancestors[key] {
            metrics.ancestorCacheHits += 1
            return hit
        }
        metrics.gitCommands += 1
        let status = runGitStatus(repo, ["merge-base", "--is-ancestor", old, new])
        if status == 0 {
            ancestors[key] = true
            return true
        }
        if status == 1 {
            ancestors[key] = false
            return false
        }
        // Exit > 1 or spawn error: conservative false, NOT cached so next call can recover.
        return false
    }

    /// Returns raw changed file paths between `base` and `latest`. Short-circuits `base == latest`.
    /// Never caches `nil` (transient git error). Per-game filtering stays outside the session.
    func diffPaths(from base: String, to latest: String, in repo: URL) -> [String]? {
        let repoPath = repo.resolvingSymlinksInPath().path
        metrics.uniqueRevisionPairs.insert("\(repoPath):\(base)..\(latest)")
        if base == latest {
            metrics.sameRevShortCircuits += 1
            return []
        }
        let key = PairKey(repo: repoPath, base: base, target: latest)
        if let hit = diffs[key] {
            metrics.diffCacheHits += 1
            return hit
        }
        metrics.gitCommands += 1
        guard let raw = EngineBuildSource.git(repo, ["diff", "--no-renames", "--name-only", "-z", base, latest, "--"]) else {
            return nil
        }
        let paths = raw.split(separator: "\0").map(String.init)
        diffs[key] = paths
        return paths
    }

    /// Returns raw parsed git log commits for `base..latest`. Short-circuits `base == latest`.
    /// Never caches `nil` (transient git error). Per-game classification stays outside the session.
    func parsedLog(
        from base: String,
        to latest: String,
        in repo: URL,
        historyArgs: [String],
        parse: (String) -> [ParsedCommit]
    ) -> [ParsedCommit]? {
        let repoPath = repo.resolvingSymlinksInPath().path
        metrics.uniqueRevisionPairs.insert("\(repoPath):\(base)..\(latest)")
        if base == latest {
            metrics.sameRevShortCircuits += 1
            return []
        }
        let key = PairKey(repo: repoPath, base: base, target: latest)
        if let hit = logs[key] {
            metrics.logCacheHits += 1
            return hit
        }
        metrics.gitCommands += 1
        guard let raw = EngineBuildSource.git(repo, historyArgs + ["\(base)..\(latest)", "--"]) else {
            return nil
        }
        let parsed = parse(raw)
        logs[key] = parsed
        return parsed
    }

    private func runGitStatus(_ repo: URL, _ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", repo.path] + args
        var env = ProcessInfo.processInfo.environment
        env["GIT_OPTIONAL_LOCKS"] = "0"
        p.environment = env
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            p.waitUntilExit()
            return p.terminationReason == .exit ? p.terminationStatus : -1
        } catch {
            return -1
        }
    }
}
