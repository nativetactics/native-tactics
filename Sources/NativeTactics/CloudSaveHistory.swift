import Foundation
import Darwin

/// Only used under the sync lock. A title has one local tree but may have several
/// independent remote histories. The restore marker is local to this tree.
struct CloudSaveHistory {
    struct Changes {
        let local: Bool
        let remote: Bool
        var restoring = false
    }

    private let baselineURL: URL
    private let markerURL: URL
    private let baseline: CloudManifest
    private let legacy: Bool
    private var recoveryID: UUID?

    init(title: String, nxNative: Bool, context: CloudSync.SyncContext) throws {
        guard CloudGate.title(title) else { throw CloudError.invalid }
        let dir = Paths.support.appendingPathComponent("cloud-state")
        let name = nxNative ? "nx-\(title)" : title
        legacy = !nxNative
        baselineURL = dir.appendingPathComponent("\(context.scopeKey)-\(name).base.json")
        markerURL = dir.appendingPathComponent("\(name).restore")
        // Older unscoped baselines only belong to the canonical legacy iCloud folder.
        var data = try? Data(contentsOf: baselineURL)
        if data == nil && legacy && context.isCanonicalDefaultICloud {
            data = try? Data(contentsOf: dir.appendingPathComponent("\(title).base.json"))
        }
        baseline = data.flatMap { try? JSONDecoder().decode(CloudManifest.self, from: $0) } ?? CloudManifest()
        var info = stat()
        if lstat(markerURL.path, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFREG, info.st_size == 36,
                  let id = UUID(uuidString: String(decoding: try CloudGate.read(markerURL), as: UTF8.self))
            else { throw CloudError.changed }
            recoveryID = id
        } else if errno != ENOENT { throw CloudError.changed }
    }

    private func hasProgress(_ m: CloudManifest) -> Bool {
        // Preserve zero-length sidecars, but a truncated tree with no payload
        // must never supersede an earlier non-empty commit.
        legacy ? m.files.keys.contains { $0.hasSuffix(".SAVE") } : m.files.values.contains { $0.size > 0 }
    }

    func changes(local: CloudManifest, remote: CloudManifest, direction: String) throws -> Changes {
        if hasProgress(baseline) && !hasProgress(local) && !hasProgress(remote) { throw CloudError.changed }
        var localEmpty = legacy ? local.files.isEmpty : !hasProgress(local)
        var remoteEmpty = legacy ? remote.files.isEmpty : !hasProgress(remote)
        // Legacy may recreate account.uid before the first save. Only treat this
        // stub as empty when the other snapshot belongs to that same account.
        if legacy && !localEmpty && !remoteEmpty {
            let uid = "profile/account.uid"
            let left = local.files.count == 1 && local.files[uid] != nil
            let right = remote.files.count == 1 && remote.files[uid] != nil
            if left != right {
                guard local.files[uid]?.sha256 == remote.files[uid]?.sha256 else { throw CloudError.changed }
                localEmpty = left
                remoteEmpty = right
            }
        }
        // Neither engine records tombstones. An empty tree can be a destination
        // only. The caller still enforces direction and rechecks the live target.
        if localEmpty || remoteEmpty {
            return Changes(local: !localEmpty, remote: !remoteEmpty, restoring: localEmpty && !remoteEmpty)
        }
        // A previous pull may have restored another provider's snapshot. Even
        // after a restart we must preserve divergent versions, not silently
        // push the restored copy over a different, still unchanged remote.
        let restoredElsewhere = baseline.localRecoveryID != recoveryID
        if restoredElsewhere && direction != "auto" && !local.same(remote) {
            throw CloudError.recoveryConflict
        }
        return Changes(local: restoredElsewhere || !local.same(baseline),
                       remote: restoredElsewhere || !remote.same(baseline))
    }

    /// Called only under the launch lock, before an offline game can create its first save.
    static func protectOfflineStart(title: String, nxNative: Bool) throws {
        guard CloudGate.title(title) else { throw CloudError.invalid }
        let name = nxNative ? "nx-\(title)" : title
        let url = Paths.support.appendingPathComponent("cloud-state/\(name).restore")
        try SecureStore.atomic(Data(UUID().uuidString.utf8), to: url)
    }

    mutating func beginRestore() throws {
        // Persist before the local swap. An interrupted write can cause an extra
        // conflict, never an untracked replacement on the next provider.
        let id = UUID()
        try SecureStore.atomic(Data(id.uuidString.utf8), to: markerURL)
        recoveryID = id
    }

    func confirm(local: CloudManifest, remote: CloudManifest) throws {
        guard local.same(remote) else { return }
        if hasProgress(baseline) && !hasProgress(local) { throw CloudError.changed }
        var record = local
        record.localRecoveryID = recoveryID
        try SecureStore.atomic(JSONEncoder().encode(record), to: baselineURL)
    }
}
