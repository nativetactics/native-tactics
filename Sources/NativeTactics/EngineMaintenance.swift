import Darwin
import Foundation

extension EngineKitStore {
    /// Distinct capability from a read lease. Use the same on-disk lock
    /// as select/install/rollBack and check the file identity on reuse.
    final class Writer: @unchecked Sendable {
        private let fd:Int32
        private let path:URL
        private let lockName=".engine-update.lock"

        fileprivate init(_ root:URL) throws {
            try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
            path=root.standardizedFileURL
            let d=open(path.appendingPathComponent(lockName).path,
                       O_CREAT | O_NOFOLLOW | O_RDWR | O_NONBLOCK | O_CLOEXEC,0o600)
            guard d>=0 else { throw Failure.state }
            guard flock(d,LOCK_EX | LOCK_NB)==0 else { close(d);throw Failure.busy }
            fd=d
            guard try matches(path) else { throw Failure.changed }
        }

        fileprivate func matches(_ root:URL) throws -> Bool {
            var lhs=stat(),rhs=stat()
            return root.path.utf8.elementsEqual(path.path.utf8)
                && fstat(fd,&lhs)==0 && lstat(path.appendingPathComponent(lockName).path,&rhs)==0
                && lhs.st_mode & S_IFMT == S_IFREG && lhs.st_uid==getuid() && lhs.st_nlink==1
                && lhs.st_mode & 0o077 == 0 && lhs.st_dev==rhs.st_dev && lhs.st_ino==rhs.st_ino
        }
        deinit { close(fd) }
    }

    /// Applying patches and fetching sources can both replace files used
    /// by readers. Only the active bundled tree may ever be edited here.
    func maintenanceLease(for checkout:URL, using held:Writer?=nil) throws -> Writer? {
        guard Self.owns(checkout,base:base) else {
            guard held == nil, !Self.owns(checkout.resolvingSymlinksInPath(),base:base.resolvingSymlinksInPath())
            else { throw Failure.changed }
            return nil
        }
        let alias=checkout.standardizedFileURL.deletingLastPathComponent()
        guard alias.path.utf8.elementsEqual(base.standardizedFileURL.path.utf8),
              checkout.resolvingSymlinksInPath().path.utf8.elementsEqual(
                  base.resolvingSymlinksInPath().appendingPathComponent(checkout.lastPathComponent).path.utf8)
        else { throw Failure.changed }
        let lease:Writer
        if let held {
            guard try held.matches(alias) else { throw Failure.busy }
            lease=held
        } else { lease=try Writer(base) }
        guard try selection().active==EngineKit.bundled else { throw Failure.changed }
        let parent=base.resolvingSymlinksInPath()
        for sibling in ["upstream-nxnative","derived-nxnative"] {
            let url=parent.appendingPathComponent(sibling,isDirectory:true)
            var st=stat()
            if lstat(url.path,&st)==0 {
                guard st.st_mode & S_IFMT == S_IFDIR else { throw Failure.changed }
            } else if errno != ENOENT { throw Failure.changed }
        }
        return lease
    }

    /// Pin the destination as well as the checkout before leaving the UI.
    /// A later change of library cannot turn this write into an unlocked
    /// external repair, even if both libraries carry the same selection.
    struct Maintenance: Sendable {
        let store: EngineKitStore
        let context: Context
        let selection: Selection
        let upstream: URL
        let derived: URL
        private let destination: EngineKitStore

        init(store: EngineKitStore, context: Context, upstream: URL,
             allowExternalRepair: Bool = false) throws {
            let input = upstream.standardizedFileURL
            let parent = input.deletingLastPathComponent()
            let output = parent.appendingPathComponent("derived-nxnative", isDirectory: true)
            let state = try store.selection()
            guard context.base.path.utf8.elementsEqual(store.base.path.utf8),
                  state.active == EngineKit.bundled,
                  input.lastPathComponent == "upstream-nxnative",
                  EngineKitStore.kitID(for: parent, base: store.base) == nil
            else { throw Failure.changed }
            if parent.path.utf8.elementsEqual(store.base.standardizedFileURL.path.utf8) {
                destination = store
            } else {
                // An explicitly chosen external checkout can have a sibling
                // overlay. Hold the lock at that destination too. No writes
                // through a redirected parent or into a signed kit.
                let resolved = parent.resolvingSymlinksInPath()
                let home = store.base.resolvingSymlinksInPath()
                var src = stat(), dir = stat(), own = stat()
                guard allowExternalRepair,
                      !EngineKitStore.owns(input, base: store.base),
                      !EngineKitStore.owns(output, base: store.base),
                      resolved.path.utf8.elementsEqual(parent.path.utf8),
                      !resolved.path.hasPrefix(home.path + "/"),
                      !(parent.deletingLastPathComponent().lastPathComponent.lowercased() == "kits"
                        && EngineKit.isHex(parent.lastPathComponent.lowercased(), 64)),
                      lstat(input.path, &src) == 0, src.st_mode & S_IFMT == S_IFDIR,
                      lstat(parent.path, &dir) == 0, dir.st_mode & S_IFMT == S_IFDIR,
                      stat(home.path, &own) != 0 || own.st_dev != dir.st_dev || own.st_ino != dir.st_ino
                else { throw Failure.changed }
                destination = EngineKitStore(base: parent, trust: store.trust, bundledLayer: store.bundledLayer)
            }
            self.store = store
            self.context = context
            selection = state
            self.upstream = input
            derived = output
        }

        private func matches(_ current: Context) -> Bool {
            context == current && context.base.path.utf8.elementsEqual(current.base.path.utf8)
                && (context.configured ?? "").utf8.elementsEqual((current.configured ?? "").utf8)
                && (try? store.selection()) == selection
        }

        func acquire(in current: Context) throws -> Writer {
            guard matches(current), let writer = try destination.maintenanceLease(for: upstream),
                  valid(writer, in: current) else { throw Failure.changed }
            return writer
        }

        func valid(_ writer: Writer, in current: Context) -> Bool {
            guard matches(current),
                  let lease = try? destination.maintenanceLease(for: derived, using: writer)
            else { return false }
            return lease === writer
        }
    }
}
