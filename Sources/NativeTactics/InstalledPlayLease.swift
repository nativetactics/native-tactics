import AppKit
import Darwin
import Foundation

/// A read-only pin for an existing library item. The updater additionally
/// requires ownership and a private staging directory. Existing games on
/// shared media need not satisfy those write-time conditions to be playable.
final class InstalledPlayLease {
    typealias Gate=InstalledExchangeBarrier
    private typealias E=InstalledExchange
    let url:URL
    private let fd:Int32

    static func canonical(_ path:String) throws -> URL {
        guard path.hasPrefix("/"), !path.utf8.contains(0), let raw=realpath(path,nil) else { throw E.invalid }
        defer { free(raw) }
        guard let absolute=String(validatingUTF8:raw) else { throw E.invalid }
        let url=URL(fileURLWithPath:absolute,isDirectory:true)
        guard url.pathExtension.lowercased()=="app" else { throw E.invalid }
        return url
    }
    init(reading path:String) throws {
        let target=try Self.canonical(path)
        let handle=open(target.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW_ANY|O_CLOEXEC)
        guard handle>=0 else { throw E.invalid }
        guard flock(handle,LOCK_SH|LOCK_NB)==0 else { close(handle); throw E.invalid }
        fd=handle
        url=target
        try verify(path)
    }

    private func checkLocation() throws {
        var pinned=stat(), current=stat()
        let other=open(url.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW_ANY|O_CLOEXEC)
        guard other>=0 else { throw E.invalid }
        defer { close(other) }
        guard fstat(fd,&pinned)==0,fstat(other,&current)==0,
              current.st_dev==pinned.st_dev,current.st_ino==pinned.st_ino,
              current.st_gen==pinned.st_gen else { throw E.invalid }
    }
    func verify(_ path:String) throws {
        guard try Self.canonical(path).path.utf8.elementsEqual(url.path.utf8) else { throw E.invalid }
        try checkLocation()
        try Gate.requireAvailable(url)
        try InstalledExchangeSeal.requirePublicParent(url.deletingLastPathComponent())
        try checkLocation()
    }
    func matches(_ path:String) -> Bool {
        (try? verify(path)) != nil
    }
    /// Compare the opened directory, not just its name, after an external rename.
    func sameDirectory(as other: InstalledPlayLease) -> Bool {
        var lhs=stat(), rhs=stat()
        return fstat(fd,&lhs)==0 && fstat(other.fd,&rhs)==0 &&
            lhs.st_dev==rhs.st_dev && lhs.st_ino==rhs.st_ino && lhs.st_gen==rhs.st_gen
    }
    deinit { close(fd) }
}

/// Group overlapping instances of the same installed directory into one play
/// interval. An OS notification can precede the reply (even the error reply).
/// Deliver completion only after the open request has released its cloud lock.
final class InstalledLaunchSet<Instance:AnyObject> {
    struct Interval {
        let start=ProcessInfo.processInfo.systemUptime
        var end:TimeInterval?
        var date:Date?
    }
    typealias Completed=(Interval)->Void

    private final class Group {
        let pin:InstalledPlayLease
        var waiting=Set<UUID>()
        var live=[Instance]()
        var interval:Interval?
        var completed:Completed?
        init(_ value:InstalledPlayLease) { pin=value }
    }
    private var groups=[Group]()
    private let same:(Instance, Instance)->Bool
    init(same:@escaping (Instance, Instance)->Bool = { $0 === $1 }) { self.same=same }

    var pendingCount:Int { groups.reduce(0) { $0 + $1.waiting.count } }
    var count:Int { groups.reduce(pendingCount) { $0 + $1.live.count } }
    var instances:[Instance] { groups.flatMap(\.live) }

    func begin(_ handle:InstalledPlayLease, onExit:Completed? = nil) -> UUID {
        let group:Group
        if let existing=groups.first(where: { $0.pin.sameDirectory(as:handle) }) {
            group=existing
        } else {
            group=Group(handle)
            groups.append(group)
        }
        let id=UUID()
        group.waiting.insert(id)
        // Focusing a running application does not create a new play session.
        if group.completed==nil && group.live.isEmpty { group.completed=onExit }
        return id
    }

    private func bind(_ instance: Instance, to group:Group) -> Bool {
        if let existing=groups.first(where:{ g in g.live.contains(where:{ same($0,instance) }) }) {
            return existing===group
        }
        group.live.append(instance)
        group.interval?.end=nil
        group.interval?.date=nil
        if group.completed != nil && group.interval==nil { group.interval=Interval() }
        return true
    }

    @discardableResult
    func attach(_ instance:Instance, path:String, scanning:Bool=false) -> Bool {
        // Avoid resolving every unrelated application's executable directory on
        // each KVO tick. Direct launch events and callbacks always check aliases.
        if scanning {
            let leaf=(path as NSString).lastPathComponent
            guard groups.contains(where:{ $0.pin.url.lastPathComponent.caseInsensitiveCompare(leaf) == .orderedSame })
            else { return false }
        }
        guard let group=groups.first(where:{ $0.pin.matches(path) }) else { return false }
        return bind(instance,to:group)
    }

    /// Caller supplies a resolved instance only after checking its bundle URL.
    @discardableResult
    func resolve(_ id:UUID, instance:Instance?, expecting pin:InstalledPlayLease? = nil) -> Bool {
        guard let group=groups.first(where:{ $0.waiting.contains(id) }) else { return false }
        let valid=pin.map { $0.sameDirectory(as:group.pin) } ?? true
        let matched=valid && (instance.map { bind($0,to:group) } ?? false)
        group.waiting.remove(id)
        flush()
        return matched
    }

    func reap(_ ended:(Instance)->Bool) {
        for group in groups {
            group.live.removeAll(where:ended)
            if group.live.isEmpty, group.interval != nil, group.interval?.end==nil {
                group.interval?.end=ProcessInfo.processInfo.systemUptime
                group.interval?.date=Date()
            }
        }
        flush()
    }
    private func flush() {
        let ready=groups.filter { $0.waiting.isEmpty && $0.live.isEmpty }
        groups.removeAll { $0.waiting.isEmpty && $0.live.isEmpty }
        for g in ready {
            if let interval=g.interval,interval.end != nil { g.completed?(interval) }
        }
    }
}

final class InstalledRunningGames {
    static let shared=InstalledRunningGames()
    // AppKit may give us different wrappers for the same application.
    // Apple's documented equality check is independent of PID recycling.
    private let sessions=InstalledLaunchSet<NSRunningApplication>(same:{ $0.isEqual($1) })
    private var workspaceObservation:NSKeyValueObservation?
    private var observations=[ObjectIdentifier:NSKeyValueObservation]()
    private var notifications=[NSObjectProtocol]()
    // A reply with no bundle URL proves no game identity. Keep a conservative
    // read lock until termination without assigning that process any saves.
    private var uncertain=[(NSRunningApplication,InstalledPlayLease)]()
    private var requests=Set<UUID>()
    private var delayed=[()->Void]()
    var pendingCount:Int { sessions.pendingCount }
    private init() {
        let workspace=NSWorkspace.shared
        // Some background apps emit neither launch nor termination notification.
        workspaceObservation=workspace.observe(\.runningApplications,options:[.new]) { [weak self] _,_ in
            DispatchQueue.main.async { self?.refresh() }
        }
        for name in [NSWorkspace.didLaunchApplicationNotification,NSWorkspace.didTerminateApplicationNotification] {
            notifications.append(workspace.notificationCenter.addObserver(forName:name,object:nil,queue:.main) { [weak self] n in
                let app=n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                // A late termination is not evidence that the new request
                // launched the previous owner of the same bundle path.
                self?.refresh(notified:name==NSWorkspace.didLaunchApplicationNotification ? app:nil)
            })
        }
    }

    func acquiredSyncLock() -> UUID {
        dispatchPrecondition(condition:.onQueue(.main))
        let token=UUID()
        requests.insert(token)
        return token
    }

    @discardableResult
    func releaseSyncLock(_ token:UUID, fd:Int32) -> Bool {
        dispatchPrecondition(condition:.onQueue(.main))
        guard requests.remove(token) != nil else { return false }
        close(fd)
        if requests.isEmpty {
            let ready=delayed
            delayed=[]
            for f in ready { f() }
        }
        return true
    }

    func begin(_ pin:InstalledPlayLease, onExit:InstalledLaunchSet<NSRunningApplication>.Completed? = nil) -> UUID {
        dispatchPrecondition(condition:.onQueue(.main))
        refresh()
        guard let onExit else { return sessions.begin(pin) }
        return sessions.begin(pin) { [weak self] interval in
            guard let self else { return }
            if self.requests.isEmpty { onExit(interval) }
            else { self.delayed.append { onExit(interval) } }
        }
    }

    private func refresh(notified:NSRunningApplication? = nil) {
        uncertain.removeAll { $0.0.isTerminated }
        guard sessions.count>0 || !uncertain.isEmpty else { observations.removeAll(); return }
        if let app=notified,let path=app.bundleURL?.path {
            sessions.attach(app,path:path)
        }
        // Keep a second live instance pinned when the first one exits. No mere
        // absence from this list constitutes a confirmed termination.
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
            if let path=app.bundleURL?.path { sessions.attach(app,path:path,scanning:true) }
        }
        for app in sessions.instances+uncertain.map({$0.0}) {
            let key=ObjectIdentifier(app)
            if observations[key]==nil {
                observations[key]=app.observe(\.isTerminated,options:[.new]) { [weak self] _,_ in
                    DispatchQueue.main.async { self?.refresh() }
                }
            }
        }
        sessions.reap { $0.isTerminated }
        uncertain.removeAll { $0.0.isTerminated }
        let keep=Set((sessions.instances+uncertain.map({$0.0})).map(ObjectIdentifier.init))
        observations=observations.filter { keep.contains($0.key) }
    }

    @discardableResult
    func end(_ id:UUID, pin:InstalledPlayLease, with app:NSRunningApplication?) -> Bool {
        dispatchPrecondition(condition:.onQueue(.main))
        refresh()
        let matched=app.flatMap { item in item.bundleURL.map { pin.matches($0.path) } } ?? false
        if let app, app.bundleURL==nil, !app.isTerminated,
           !uncertain.contains(where:{ $0.0.isEqual(app) && $0.1.sameDirectory(as:pin) }) {
            uncertain.append((app,pin))
        }
        let accepted=sessions.resolve(id,instance:matched ? app:nil,expecting:pin)
        refresh()
        return accepted
    }
}
