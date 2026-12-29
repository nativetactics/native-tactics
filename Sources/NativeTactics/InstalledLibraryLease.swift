import Darwin
import Foundation

/// Cooperating consumers pin the directory itself. A separate lock per support
/// folder would not coordinate two clients with different data directories.
/// A writer takes both generations, so the lock follows an atomic rename.
final class InstalledLibraryLease {
    typealias E = InstalledExchange
    typealias X = InstalledExtraction
    let identity: E.Identity
    let origin: URL
    private let fd: Int32

    init(reading url: URL, expected: E.Identity? = nil) throws {
        let handle = try X.directory(url)
        do {
            guard flock(handle, LOCK_SH | LOCK_NB) == 0 else { throw E.invalid }
            identity = try E.Identity.directory(handle)
            guard expected == nil || expected == identity else { throw E.invalid }
        } catch { close(handle); throw error }
        origin = url
        fd = handle
        try check()
    }

    private init(writing url: URL, expected: E.Identity) throws {
        let handle = try X.directory(url)
        do {
            guard flock(handle, LOCK_EX | LOCK_NB) == 0,
                  try E.Identity.directory(handle) == expected else { throw E.invalid }
        } catch { close(handle); throw error }
        origin = url
        identity = expected
        fd = handle
        // The serialized writer must be able to resume its own pending job.
        // The authenticated marker is checked separately, before any swap.
        try check(at: url)
    }

    deinit { close(fd) }

    func check() throws {
        try check(at: origin)
        try InstalledExchangeBarrier.requireAvailable(origin)
        try check(at: origin)
    }

    private func check(at url: URL) throws {
        guard try E.Identity.directory(fd) == identity else { throw E.invalid }
        let current = try X.directory(url)
        defer { close(current) }
        guard try E.Identity.directory(current) == identity else { throw E.invalid }
    }

    // Keep only the identity while compiling. A shared descriptor held by this
    // process across the final LOCK_EX would make our own publication fail.
    static func hostIdentity(at app: URL) throws -> E.Identity {
        let path = try InstalledPlayLease.canonical(app.path)
        let reader = try InstalledLibraryLease(reading: path)
        try InstalledExchangeSeal.requirePublicParent(path.deletingLastPathComponent())
        try reader.check()
        return reader.identity
    }

    static func swapHost(at app: URL, expected: E.Identity?, canReplace: () -> Bool,
                         prepareAndVerify: (URL) throws -> Void) throws {
        let visible = try InstalledPlayLease.canonical(app.path)
        let parent = visible.deletingLastPathComponent()
        let name = visible.lastPathComponent
        let a = open(parent.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard a >= 0 else { throw CloudError.changed }
        defer { close(a) }
        let old = try E.Identity.child(name, of: a)
        guard expected == nil || old == expected else { throw CloudError.changed }
        try InstalledExchangeSeal.requirePublicParent(parent)
        let leaf = ".nt-fast-update-\(UUID().uuidString)"
        let stage = parent.appendingPathComponent(leaf, isDirectory: true)
        guard mkdirat(a, leaf, 0o700) == 0 else { throw CloudError.changed }
        let b = try X.directory(stage)
        defer { close(b) }
        let owner = try E.Identity.directory(b)
        defer {
            // No recursive removal of a pathname provided by a replacement.
            if (try? E.Identity.child(leaf, of: a)) == owner { _ = unlinkat(a, leaf, AT_REMOVEDIR) }
        }
        let candidate = stage.appendingPathComponent(name, isDirectory: true)
        func anchored() throws {
            guard try E.Identity.child(leaf, of: a) == owner,
                  try X.Stamp.descriptor(b).mode & 0o7777 == 0o700,
                  try E.Identity.child(name, of: a) == old else { throw CloudError.changed }
            try InstalledExchangeSeal.requirePublicParent(parent)
            try InstalledExchangeSeal.requirePublicParent(stage)
        }
        do {
            let source = try InstalledLibraryLease(reading: visible, expected: old)
            defer { withExtendedLifetime(source) {} }
            try anchored()
            guard clonefileat(a, name, b, name, UInt32(CLONE_NOFOLLOW | CLONE_NOOWNERCOPY)) == 0 else {
                let failure = errno
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(failure), userInfo: [NSLocalizedDescriptionKey: L.t(
                    "Could not stage a copy-on-write app update (error \(failure)). Use a full rebuild on this volume.",
                    "Не удалось подготовить копию приложения для обновления (код \(failure)). На этом томе используйте обычную сборку.")])
            }
        }
        let fresh = try E.Identity.child(name, of: b)
        guard fresh.volume == old.volume, !fresh.aliases(old) else { throw CloudError.changed }
        let next = try InstalledLibraryLease(writing: candidate, expected: fresh)
        var discard = next
        defer {
            // Keep both generations pinned while cleaning the displaced object.
            // If identity changed, leave the unknown private contents untouched.
            defer { withExtendedLifetime((next, discard)) {} }
            if (try? discard.check(at: candidate)) != nil,
               (try? E.Identity.child(leaf, of: a)) == owner,
               (try? E.Identity.child(name, of: b)) == discard.identity,
               removefileat(discard.fd, ".", nil, UInt32(REMOVEFILE_RECURSIVE | REMOVEFILE_KEEP_PARENT)) == 0,
               (try? E.Identity.child(name, of: b)) == discard.identity {
                _ = unlinkat(b, name, AT_REMOVEDIR)
            }
        }
        try next.check()
        try prepareAndVerify(candidate)
        try CloudSync.withSyncLock(blocking: false) {
            let current = try InstalledLibraryLease(writing: visible, expected: old)
            defer { withExtendedLifetime(current) {} }
            func recheck() throws {
                try anchored()
                guard try E.Identity.child(name, of: b) == fresh else { throw CloudError.changed }
                try current.check()
                try next.check()
            }
            try recheck()
            guard canReplace() else { throw CloudError.changed }
            try recheck()
            guard renameatx_np(b, name, a, name, UInt32(RENAME_SWAP)) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            discard = current
        }
    }

    // A terminal journal alone does not establish that the visible app passed.
    // This witness cannot be constructed by a caller in the barrier or UI.
    struct VerifiedRelease {
        let journal: E.Journal
        let log: InstalledExchangeLog
        fileprivate init(_ value: E.Journal, _ origin: InstalledExchangeLog) {
            journal = value
            log = origin
        }
    }

    /// Keep a crashed transaction closed to readers, even after both flocks have
    /// been released. Only terminal, independently verified states can reopen.
    static func finish(_ visible: URL, log: InstalledExchangeLog,
                       observe: () throws -> E.Observed,
                       accepted: (E.Item) throws -> Bool) throws {
        let j = try log.current()
        guard j.phase == .complete || j.phase == .restored else { throw E.invalid }
        let expected = j.phase == .complete ? j.job.next : j.job.old
        let wanted: E.Action = j.phase == .complete ? .finished : .checkRestored
        let locked = try InstalledLibraryLease(writing: visible, expected: expected.object)
        defer { withExtendedLifetime(locked) {} }
        let marker = try InstalledExchangeBarrier(visible, log: log)
        guard E.next(j, try observe(), expected: log.job) == wanted,
              try accepted(expected), try log.current() == j,
              E.next(j, try observe(), expected: log.job) == wanted else { throw E.invalid }
        try locked.check(at: visible)
        try marker.finish(VerifiedRelease(j, log))
        try locked.check(at: visible)
    }

    /// The caller must independently verify contents, previous archive, running
    /// programs and acceptance. A thrown error may mean the names already moved.
    /// No cleanup or second swap is allowed until a fresh observation on restart.
    enum Edge: CaseIterable { case acquired, inspected, swapped, synced, recorded }

    static func exchange(_ visible: URL, _ staging: URL,
                         log: InstalledExchangeLog,
                         observe: () throws -> E.Observed,
                         idle: () throws -> Bool,
                         edge: (Edge) throws -> Void = { _ in }) throws -> E.Journal {
        let job = log.job
        let j = try log.current()
        guard j.phase == .prepared || j.phase == .reverting,
              visible.pathExtension == "app", !visible.lastPathComponent.hasPrefix("."),
              visible.lastPathComponent != ".app",
              visible.lastPathComponent.utf8.elementsEqual(staging.lastPathComponent.utf8),
              E.component(visible.lastPathComponent) else { throw E.invalid }
        let left = visible.deletingLastPathComponent()
        let right = staging.deletingLastPathComponent()
        // The journal seals the staging parent itself. A separate sibling
        // would leave the private .app reachable through explicit selection.
        guard right.path.utf8.elementsEqual(log.root.deletingLastPathComponent().path.utf8)
        else { throw E.invalid }
        try InstalledExchangeSeal.requirePublicParent(left)
        try BuildFilePlan.requireSeparate(output: visible.path, inputs: [right.path, log.root.path])
        try BuildFilePlan.requireSeparate(output: staging.path, inputs: [left.path + "/" + visible.lastPathComponent, log.root.path])
        let a = try X.directory(left)
        defer { close(a) }
        let b = try X.directory(right)
        defer { close(b) }
        let l = try E.Identity.directory(a)
        let r = try E.Identity.directory(b)
        let name = visible.lastPathComponent
        guard !l.aliases(r), l.volume == r.volume, l.volume == job.old.object.volume,
              try X.Stamp.descriptor(b).mode & 0o7777 == 0o700 else { throw E.invalid }
        let from = j.phase == .prepared ? job.old : job.next
        let to = j.phase == .prepared ? job.next : job.old
        let present = try E.Identity.child(name, of: a)
        guard present == from.object || present == to.object else { throw E.invalid }
        let done = present == to.object
        let saved = E.Journal(job: job, phase: j.phase == .prepared ? .exchanged : .restored, proof: nil)
        if let intention = try log.interrupted() {
            guard done, intention == saved else { throw E.invalid }
        }
        let other = done ? from.object : to.object
        let first = try InstalledLibraryLease(writing: visible, expected: present)
        let second = try InstalledLibraryLease(writing: staging, expected: other)
        defer { withExtendedLifetime((first, second)) {} }
        func anchored(swapped: Bool) throws {
            let newA = try X.directory(left)
            defer { close(newA) }
            let newB = try X.directory(right)
            defer { close(newB) }
            guard try E.Identity.directory(newA) == l, try E.Identity.directory(newB) == r,
                  try X.Stamp.descriptor(b).mode & 0o7777 == 0o700,
                  try E.Identity.child(name, of: a) == (swapped ? other : present),
                  try E.Identity.child(name, of: b) == (swapped ? present : other) else { throw E.invalid }
            try first.check(at: swapped ? staging : visible)
            try second.check(at: swapped ? visible : staging)
        }

        try edge(.acquired)
        try anchored(swapped: false)
        let direct: E.Action = j.phase == .prepared ? .exchange : .reverse
        let record: E.Action = j.phase == .prepared ? .recordExchange : .recordRestored
        guard try idle(), E.next(j, try observe(), expected: job) == (done ? record : direct) else {
            throw E.invalid
        }
        try edge(.inspected)
        guard try idle(), try log.current() == j else { throw E.invalid }
        try anchored(swapped: false)
        // After the final idle probe and any injected interruption the directory
        // can still have the same identity but hold a different set of files.
        guard E.next(j,try observe(),expected:job) == (done ? record : direct),
              try log.current()==j else { throw E.invalid }
        try anchored(swapped: false)
        let marker = try InstalledExchangeBarrier(visible, log: log)
        try marker.enter(orResume: j, beforeFirstSwap: j.phase == .prepared && !done)
        try anchored(swapped: false)
        guard try idle(), E.next(j,try observe(),expected:job) == (done ? record : direct),
              try log.current() == j else { throw E.invalid }
        try anchored(swapped: false)
        try marker.held()
        if !done {
            guard renameatx_np(a, name, b, name, UInt32(RENAME_SWAP)) == 0 else { throw E.invalid }
            try edge(.swapped)
        }
        try anchored(swapped: !done)
        guard fsync(a) == 0, fsync(b) == 0 else { throw E.invalid }
        try edge(.synced)
        try marker.held()
        guard try idle(), E.next(j, try observe(), expected: job) == record else { throw E.invalid }
        try anchored(swapped: !done)
        try log.append(saved, expecting: j)
        try edge(.recorded)
        try marker.held()
        try anchored(swapped: !done)
        guard try log.current() == saved else { throw E.invalid }
        return saved
    }
}
