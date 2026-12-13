import Foundation
import CryptoKit
import Darwin

/// nxnative save sync (`nxnative-saves/` / `nxnative-conflicts/`) — isolated from legacy `saves/`.
extension CloudSync {
    /// Local base for nxnative title trees (`…/<TID>/save/…`).
    static func nxNativeSavesBase() -> URL {
        let env = ProcessInfo.processInfo.environment
        if let override = env["NATIVETACTICS_NXNATIVE_SAVES_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true).standardizedFileURL
        }
        if Paths.envSupport != nil {
            return Paths.support.appendingPathComponent("nxnative-saves", isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/nxnative", isDirectory: true)
    }

    static func nxNativeTitleRoot(_ id: String) -> URL {
        nxNativeSavesBase().appendingPathComponent(id, isDirectory: true)
    }

    static func verifyNxNative(_ manifest: CloudManifest, _ files: [String: Data]) throws {
        guard manifest.schema == 1, manifest.files.count == files.count else { throw CloudError.invalid }
        try SavePathIndex.validate(files)
        for (name, f) in manifest.files {
            guard CloudGate.nxSaveName(name), let d = files[name], d.count == f.size, hash(d) == f.sha256, f.mtime.isFinite else {
                throw CloudError.invalid
            }
        }
    }

    static func snapshotNxNativeFD(dirFD: Int32, dirURL: URL, isLocal: Bool,
                                  preserveLocalOnlyTo stageFD: Int32? = nil) throws -> (CloudManifest, [String: Data]) {
        var manifest = CloudManifest(device: device, timestamp: now()), files: [String: Data] = [:]
        var paths = SavePathIndex()
        var totalBytes = 0

        func preserve(_ relative: String, fd: Int32, name: String) throws {
            guard isLocal, let stageFD, relative.hasPrefix("save/") else { return }
            let parent = Array(relative.split(separator: "/").dropFirst().dropLast()).map(String.init)
            let dest: Int32
            do { dest = try CloudGate.openDirRelative(rootFD: stageFD, components: parent, create: true) }
            catch { throw CloudError.localOnlyConflict }
            defer { close(dest) }
            // The incoming snapshot is already staged. An occupied destination
            // means the remote change and local-only data cannot coexist.
            guard clonefileat(fd, name, dest, name, UInt32(CLONE_NOFOLLOW | CLONE_NOOWNERCOPY)) == 0 else {
                throw CloudError.localOnlyConflict
            }
        }

        func walk(fd: Int32, url: URL, relPrefix: String) throws {
            for entry in try CloudGate.listDirFD(fd) {
                let childURL = url.appendingPathComponent(entry.name)
                let relative = relPrefix.isEmpty ? entry.name : (relPrefix + "/" + entry.name)
                try CloudGate.checkDownloaded(childURL)
                if entry.type == S_IFDIR {
                    if entry.name.hasSuffix(".work") || (isLocal && ["cache", "logs", "shader-cache", "temp"].contains(entry.name)) {
                        try preserve(relative, fd: fd, name: entry.name)
                        continue
                    }
                    let subFD = openat(fd, entry.name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                    guard subFD >= 0 else { throw CloudError.invalid }
                    defer { close(subFD) }
                    try walk(fd: subFD, url: childURL, relPrefix: relative)
                } else if entry.type == S_IFREG {
                    if entry.name == ".DS_Store" {
                        _ = try CloudGate.isBenignDSStoreFD(dirFD: fd, name: entry.name)
                        continue
                    }
                    if !isLocal && relative == "manifest.json" { continue }
                    guard CloudGate.nxSaveName(relative) else {
                        if !isLocal { throw CloudError.invalid }
                        try preserve(relative, fd: fd, name: entry.name)
                        continue
                    }
                    if !isLocal {
                        CloudGate.materializeIfDataless(dirFD: fd, name: entry.name, url: childURL)
                    }
                    let fileFD = openat(fd, entry.name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
                    guard fileFD >= 0 else { throw (errno == EAGAIN || errno == ETIMEDOUT ? CloudError.placeholder : CloudError.invalid) }
                    defer { close(fileFD) }
                    var st = stat()
                    let data = try CloudGate.readFD(fileFD, statOut: &st)
                    totalBytes += data.count
                    guard totalBytes <= 256 * 1024 * 1024 else { throw CloudError.invalid }
                    let cloudRel = "nxnative-saves/0000000000000000/" + relative
                    guard CloudGate.nxPayload(data, relative: relative), CloudGate.payload(data, relative: cloudRel) else {
                        throw CloudError.invalid
                    }
                    try paths.insert(relative)
                    files[relative] = data
                    let mtime = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1_000_000_000.0
                    manifest.files[relative] = CloudFile(size: data.count, mtime: mtime, sha256: hash(data))
                }
            }
        }
        try walk(fd: dirFD, url: dirURL, relPrefix: "")
        return (manifest, files)
    }

    static func snapshotNxNative(_ dir: URL, preserveLocalOnlyTo stageFD: Int32? = nil) throws -> (CloudManifest, [String: Data]) {
        try CloudGate.noLinks(dir)
        let dirFD = open(dir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        if dirFD < 0 {
            if errno == ENOENT { return (CloudManifest(device: device, timestamp: now()), [:]) }
            throw (errno == ELOOP || errno == ENOTDIR ? CloudError.invalid : CloudError.unavailable)
        }
        defer { close(dirFD) }
        return try snapshotNxNativeFD(dirFD: dirFD, dirURL: dir.standardizedFileURL, isLocal: true, preserveLocalOnlyTo: stageFD)
    }

    static func cloudSnapshotNxNative(_ id: String, ctx: SyncContext) throws -> (CloudManifest, [String: Data]) {
        try ctx.verifyRoot()
        guard let dirFD = try CloudGate.openOptionalDirRelative(rootFD: ctx.rootFD, components: ["nxnative-saves", id]) else {
            return (CloudManifest(device: device, timestamp: now()), [:])
        }
        defer { close(dirFD) }
        let dirURL = ctx.root.appendingPathComponent("nxnative-saves/\(id)")
        let actual = try snapshotNxNativeFD(dirFD: dirFD, dirURL: dirURL, isLocal: false)
        guard let manifestData = try CloudGate.readOptionalParts(rootFD: dirFD, parts: ["manifest.json"], urlBase: dirURL) else {
            throw CloudError.invalid
        }
        let manifest = try JSONDecoder().decode(CloudManifest.self, from: manifestData)
        try verifyNxNative(manifest, actual.1)
        return (manifest, actual.1)
    }

    static func backupNxNative(_ id: String, _ set: (CloudManifest, [String: Data]), tag: String = "") throws {
        guard !set.1.isEmpty else { return }
        let parent = Paths.support.appendingPathComponent("cloud-backups/nx-\(id)")
        let dst = parent.appendingPathComponent("\(Int(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString)\(tag)")
        for (name, data) in set.1 { try SecureStore.atomic(data, to: dst.appendingPathComponent(name)) }
        try SecureStore.atomic(JSONEncoder().encode(set.0), to: dst.appendingPathComponent("manifest.json"))
        let dirs = ((try? fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)) ?? []).sorted { $0.lastPathComponent > $1.lastPathComponent }
        for d in dirs.filter({ !$0.lastPathComponent.hasSuffix("-conflict") }).dropFirst(5) { try? fm.removeItem(at: d) }
    }

    static func localSetNxNative(_ id: String, _ set: (CloudManifest, [String: Data]), expectedLocal: CloudManifest? = nil) throws {
        try verifyNxNative(set.0, set.1)
        let base = nxNativeTitleRoot(id)
        try CloudGate.noLinks(base.deletingLastPathComponent())
        try SecureStore.privateDir(base)
        let baseFD = open(base.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard baseFD >= 0 else { throw CloudError.unavailable }
        defer { close(baseFD) }
        // Use a deliberately ignored sibling as the rollback copy after the
        // atomic exchange. Keep the full retired tree, even across local writes
        // immediately before the swap, rather than only the filtered manifest.
        let recoveryPrefix = ".nt-prev-cloud-save-"
        let recoverySuffix = ".work"
        let stageName = recoveryPrefix + UUID().uuidString + recoverySuffix
        let stage = base.appendingPathComponent(stageName)
        var retainStage = false
        defer { if !retainStage { try? CloudGate.removeTreeRelative(parentFD: baseFD, name: stageName) } }
        // Stage the verified cloud commit first. Local-only files are carried
        // over after it so they never replace a file from the remote snapshot.
        try SecureStore.privateDir(stage)
        let stageFD = try CloudGate.openDirRelative(rootFD: baseFD, components: [stageName])
        defer { close(stageFD) }
        for (name, data) in set.1 {
            guard name.hasPrefix("save/") else { throw CloudError.invalid }
            let u = stage.appendingPathComponent(String(name.dropFirst("save/".count)))
            try CloudGate.noLinks(u.deletingLastPathComponent())
            try SecureStore.atomic(data, to: u)
            if let f = set.0.files[name] {
                try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: f.mtime)], ofItemAtPath: u.path)
            }
        }
        for (name, data) in set.1 {
            let u = stage.appendingPathComponent(String(name.dropFirst("save/".count)))
            guard try CloudGate.read(u) == data else { throw CloudError.invalid }
        }
        try inject()
        let liveLocal = try snapshotNxNativeFD(dirFD: baseFD, dirURL: base, isLocal: true, preserveLocalOnlyTo: stageFD)
        if let expectedLocal, !liveLocal.0.same(expectedLocal) { throw CloudError.changed }
        guard !running else { throw CloudError.running }
        retainStage = try swapLocalProfile(parentFD: baseFD, stageName: stageName, dstName: "save", retainDisplaced: true)
        if retainStage {
            // Retain just the latest complete rollback beside the game save.
            for entry in (try? CloudGate.listDirFD(baseFD)) ?? [] where entry.type == S_IFDIR && entry.name != stageName {
                guard entry.name.hasPrefix(recoveryPrefix), entry.name.hasSuffix(recoverySuffix),
                      UUID(uuidString: String(entry.name.dropFirst(recoveryPrefix.count).dropLast(recoverySuffix.count))) != nil else { continue }
                try? CloudGate.removeTreeRelative(parentFD: baseFD, name: entry.name)
            }
        }
    }

    @discardableResult
    static func cloudSetNxNative(_ id: String, _ set: (CloudManifest, [String: Data]), conflict: String? = nil, expectedRemote: CloudManifest? = nil, ctx: SyncContext) throws -> (CloudManifest, [String: Data])? {
        try ctx.verifyRoot()
        try verifyNxNative(set.0, set.1)
        let parentComponents = conflict != nil ? ["nxnative-conflicts", id] : ["nxnative-saves"]
        let dstName = conflict ?? id
        let relative = (parentComponents + [dstName]).joined(separator: "/")

        let parentFD = try CloudGate.openDirRelative(rootFD: ctx.rootFD, components: parentComponents, create: true)
        defer { close(parentFD) }
        let parentURL = parentComponents.reduce(ctx.root) { $0.appendingPathComponent($1) }

        let stageName = ".stm-stage-\(id)-\(UUID().uuidString)"
        guard mkdirat(parentFD, stageName, 0o700) == 0 else { throw CloudError.invalid }
        let stageFD = openat(parentFD, stageName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard stageFD >= 0 else {
            _ = unlinkat(parentFD, stageName, AT_REMOVEDIR)
            throw CloudError.invalid
        }
        var committed = false
        defer {
            close(stageFD)
            if !committed { try? CloudGate.removeTreeRelative(parentFD: parentFD, name: stageName) }
        }
        _ = fchmod(stageFD, 0o700)
        for (name, data) in set.1 {
            let mtime = set.0.files[name].map { Date(timeIntervalSince1970: $0.mtime) }
            try CloudGate.writeRelative(data, relative: relative + "/" + name, ctx: ctx, stageDirFD: stageFD, stageName: stageName, stageRelative: name, mtime: mtime)
        }
        try CloudGate.writeRelative(JSONEncoder().encode(set.0), relative: relative + "/manifest.json", ctx: ctx, stageDirFD: stageFD, stageName: stageName, stageRelative: "manifest.json")
        let stageURL = parentURL.appendingPathComponent(stageName)
        let staged = try snapshotNxNativeFD(dirFD: stageFD, dirURL: stageURL, isLocal: false)
        try verifyNxNative(set.0, staged.1)
        try inject()
        guard !running else { throw CloudError.running }
        try ctx.verifyRoot()

        if conflict != nil {
            try publishNewConflictDir(parentFD: parentFD, stageName: stageName, dstName: dstName, swapped: &committed)
            return nil
        }

        guard let expectedRemote else { throw CloudError.invalid }
        let liveRemote = try cloudSnapshotNxNative(id, ctx: ctx)
        if !liveRemote.0.same(expectedRemote) {
            throw CloudInternalError.concurrentRemoteChange
        }

        let stageIdentity = try RootIdentity.ofFD(stageFD)
        return try swapCloudSet(
            parentFD: parentFD,
            parentURL: parentURL,
            stageName: stageName,
            dstName: dstName,
            stageIdentity: stageIdentity,
            expectedManifest: set.0,
            expectedRemote: expectedRemote,
            titleID: id,
            ctx: ctx,
            swapped: &committed,
            nxNative: true
        )
    }

    static func syncNxNativeTitle(_ id: String, direction: String, ctx: SyncContext) throws -> Int {
        let baseURL = Paths.support.appendingPathComponent("cloud-state/\(ctx.scopeKey)-nx-\(id).base.json")
        let baseData = try? Data(contentsOf: baseURL)
        let base = baseData.flatMap { try? JSONDecoder().decode(CloudManifest.self, from: $0) } ?? CloudManifest()

        var conflicts = 0
        for attempt in 0..<2 {
            let local = try snapshotNxNative(nxNativeTitleRoot(id))
            let cloud = try cloudSnapshotNxNative(id, ctx: ctx)
            let lc = !local.0.same(base), cc = !cloud.0.same(base)
            do {
                var displaced: (CloudManifest, [String: Data])?
                if lc && cc && !local.0.same(cloud.0) {
                    // Enforce direction strictly before side effects: pull never pushes, push never overwrites local.
                    if direction == "pull" || direction == "push" { return conflicts }
                    // Atomic commit semantics: never union/mix files from two commits; winner is full newer snapshot.
                    let localWins = local.0.newest >= cloud.0.newest
                    let winner = localWins ? local : cloud
                    let loser = localWins ? cloud : local
                    let tag = "\(Int(Date().timeIntervalSince1970 * 1000))-\(device)-\(UUID().uuidString)"
                    try cloudSetNxNative(id, loser, conflict: tag, ctx: ctx)
                    try backupNxNative(id, loser, tag: "-conflict")
                    if localWins {
                        displaced = try cloudSetNxNative(id, winner, expectedRemote: cloud.0, ctx: ctx)
                    } else {
                        try backupNxNative(id, local)
                        try localSetNxNative(id, winner, expectedLocal: local.0)
                    }
                    conflicts += 1
                } else if lc && !local.0.same(cloud.0) {
                    if direction == "pull" { return conflicts }
                    displaced = try cloudSetNxNative(id, local, expectedRemote: cloud.0, ctx: ctx)
                } else if cc && !local.0.same(cloud.0) {
                    if direction == "push" { return conflicts }
                    try backupNxNative(id, local)
                    try localSetNxNative(id, cloud, expectedLocal: local.0)
                }
                if displaced != nil {
                    // Displaced snapshot already preserved under nxnative-conflicts/<id>/displaced-*; do not mix commits.
                    conflicts += 1
                }
                break
            } catch CloudInternalError.concurrentRemoteChange {
                if attempt == 0 { continue }
                throw CloudError.changed
            }
        }
        let final = try snapshotNxNative(nxNativeTitleRoot(id))
        let remote = try cloudSnapshotNxNative(id, ctx: ctx)
        if final.0.same(remote.0) {
            try SecureStore.atomic(JSONEncoder().encode(final.0), to: baseURL)
        }
        return conflicts
    }

    /// Whether a title has a local nxnative save tree worth syncing.
    static func hasLocalNxNativeSaves(_ id: String) -> Bool {
        let save = nxNativeTitleRoot(id).appendingPathComponent("save", isDirectory: true)
        var st = stat()
        guard lstat(save.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return false }
        return true
    }

    static func collectNxNativeIDs(title: String?, ctx: SyncContext) throws -> Set<String> {
        var nxIDs = Set<String>()
        if let title {
            let id = title.uppercased()
            let cloudHas: Bool = {
                guard let fd = try? CloudGate.openOptionalDirRelative(rootFD: ctx.rootFD, components: ["nxnative-saves", id]) else { return false }
                close(fd)
                return true
            }()
            let libNx = ((try? LibraryIndex.load()) ?? []).contains {
                $0.titleID?.uppercased() == id && GameDataPaths.engine(of: $0) == .nxnative
            }
            if hasLocalNxNativeSaves(id) || cloudHas || libNx {
                nxIDs.insert(id)
            }
            return nxIDs
        }
        nxIDs.formUnion(try listValidLocalTitleIDs(in: nxNativeSavesBase(), jsonSuffix: false))
        nxIDs.formUnion(try listValidTitleIDsInDir(rootFD: ctx.rootFD, dirName: "nxnative-saves", jsonSuffix: false))
        if let entries = try? LibraryIndex.load() {
            for e in entries where GameDataPaths.engine(of: e) == .nxnative {
                if let tid = e.titleID, CloudGate.title(tid) { nxIDs.insert(tid.uppercased()) }
            }
        }
        return nxIDs
    }

    /// Dedicated `Apps/` subfolder inside `Native Tactics/` for optional `.app` archives (skipped by CloudGate save scanning),
    /// with backward-compatible fallback to any existing legacy sibling `NativeTacticsApps/`.
    static func appsDirectories() -> [(provider: CloudProvider, dir: URL)] {
        let s = status()
        var active = effectiveEnabledProviders(s)
        if active.isEmpty { active = [.icloud, .googleDrive] }
        var out: [(provider: CloudProvider, dir: URL)] = []
        var seen = Set<String>()
        for p in active {
            var probe = s
            probe.provider = p
            let resolved = resolveAvailability(for: probe)
            guard resolved.available else { continue }
            let primary = resolved.root
                .appendingPathComponent("Apps", isDirectory: true)
                .standardizedFileURL
            if !vaultIntersectsCloudSync(primary) {
                let key = primary.path.lowercased()
                if seen.insert(key).inserted { out.append((p, primary)) }
            }
            let legacy = resolved.root.deletingLastPathComponent()
                .appendingPathComponent("NativeTacticsApps", isDirectory: true)
                .standardizedFileURL
            if fm.fileExists(atPath: legacy.path), !vaultIntersectsCloudSync(legacy) {
                let lkey = legacy.path.lowercased()
                if seen.insert(lkey).inserted { out.append((p, legacy)) }
            }
        }
        return out
    }

    static func primaryAppsDirectory() -> (provider: CloudProvider, dir: URL)? {
        appsDirectories().first
    }
}
