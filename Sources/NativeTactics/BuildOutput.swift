import Darwin
import Foundation

/// A snapshot for one requested build. Holding the descriptors prevents inode
/// reuse. This does not certify the contents of the app or replace signing checks.
final class BuildOutput {
    typealias ID = BuildHints.DirectoryID
    private static let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
    static var changed: BuildError {
        .message(L.t("The build settings, app or folder changed. Check the destination and start again.",
                     "Параметры сборки, игра или папка изменились. Проверьте путь и запустите сборку снова."))
    }

    private final class Pin {
        let fd: Int32
        let id: ID

        init(_ file: Int32) throws {
            guard file >= 0 else { throw BuildOutput.changed }
            do { id = try ID(file, ".") }
            catch { close(file); throw error }
            fd = file
        }

        deinit { close(fd) }
    }

    let path: String
    private let mount: BuildMount?
    private let anchor: Pin
    private let anchorPath: String
    private let tail: [String]
    private let existing: Pin?
    private var name: String { (path as NSString).lastPathComponent }
    var replacesApp: Bool { existing != nil }

    private static func resolve(_ path: String) throws -> String {
        guard let raw = realpath(path, nil) else { throw changed }
        defer { free(raw) }
        guard let result = String(validatingUTF8: raw) else { throw changed }
        return result
    }

    private static func absent(_ parent: Int32, _ name: String) -> Bool {
        var info = stat()
        return fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) != 0 && errno == ENOENT
    }

    init(_ path: String, createOnly: Bool = false) throws {
        guard !path.isEmpty, !path.utf8.contains(0), !path.hasSuffix("/") else { throw Self.changed }
        self.path = path
        let leaf = (path as NSString).lastPathComponent
        guard !leaf.isEmpty, leaf != ".", leaf != ".." else { throw Self.changed }
        let location = URL(fileURLWithPath: path, isDirectory: false).deletingLastPathComponent()
        mount = try BuildMount.capture(location)
        var cursor = location.path, missing = [String]()
        while Self.absent(AT_FDCWD, cursor) {
            let item = (cursor as NSString).lastPathComponent
            guard !item.isEmpty, item != ".", item != "..", item != "/" else { throw Self.changed }
            missing.append(item)
            cursor = (cursor as NSString).deletingLastPathComponent
        }
        let canonical = try Self.resolve(cursor)
        let root = try Pin(open(canonical, Self.flags))
        anchor = root
        anchorPath = cursor
        tail = Array(missing.reversed())
        if tail.isEmpty && !Self.absent(root.fd, leaf) {
            guard !createOnly else { throw Self.changed }
            existing = try Pin(openat(root.fd, leaf, Self.flags))
        } else {
            existing = nil
        }
        try check(path)
    }

    /// Re-resolve the user's original path too (a symlink may have changed).
    private func checkAnchor() throws {
        try mount?.recheck()
        guard try ID(AT_FDCWD, Self.resolve(anchorPath)) == anchor.id,
              try ID(anchor.fd, ".") == anchor.id else { throw Self.changed }
    }

    func check(_ requested: String) throws {
        guard requested.utf8.elementsEqual(path.utf8) else { throw Self.changed }
        try checkAnchor()
        if let first = tail.first {
            guard Self.absent(anchor.fd, first), Self.absent(AT_FDCWD, path) else { throw Self.changed }
        } else if let existing {
            guard try ID(anchor.fd, name) == existing.id,
                  try ID(AT_FDCWD, path) == existing.id else { throw Self.changed }
        } else {
            guard Self.absent(anchor.fd, name), Self.absent(AT_FDCWD, path) else { throw Self.changed }
        }
    }

    /// Create only missing components below the selected directory, never
    /// traversing a newly planted link. Refuse a concurrent creator.
    func prepareDirectory() throws -> BuildOutput {
        try check(path)
        guard !tail.isEmpty else { return self }
        var current = anchor
        for item in tail {
            guard mkdirat(current.fd, item, 0o755) == 0 else {
                if errno == EEXIST { throw Self.changed }
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            current = try Pin(openat(current.fd, item, Self.flags))
        }
        try checkAnchor()
        let prepared = try BuildOutput(path, createOnly: true)
        guard prepared.tail.isEmpty, prepared.anchor.id == current.id else { throw Self.changed }
        return prepared
    }

    func requireTarget(_ requested: String, parent: Int32, prior: ID?) throws {
        try check(requested)
        guard tail.isEmpty, try ID(parent, ".") == anchor.id, prior == existing?.id else { throw Self.changed }
    }
}

/// Keep precisely the proposal shown by the wizard, including its inputs.
/// Never log any of these values.
final class BuildApproval {
    let request: BuildRequest
    let output: BuildOutput
    private let checkout: String?
    private var pending = true

    init(_ request: BuildRequest) throws {
        self.request = request
        checkout = request.compat.engine?.path
        output = try BuildOutput(request.outApp, createOnly: request.installed != nil)
    }

    func confirm(_ form: BuildRequest?) throws -> BuildRequest {
        guard pending else { throw BuildOutput.changed }
        pending = false
        let r = request
        guard let f = form, f.base == r.base, f.update == r.update, f.dlc == r.dlc,
              f.titleID == r.titleID, f.updateVersion == r.updateVersion,
              f.appName == r.appName, f.outDir == r.outDir, f.compat == r.compat,
              f.enginePath == r.enginePath, f.checkoutOverride == r.checkoutOverride,
              f.compat.engine?.path == checkout, f.requiredSource == r.requiredSource,
              f.workDirRoot == r.workDirRoot, f.work == r.work, f.dataDir == r.dataDir,
              f.bundleID == r.bundleID, f.engineOut == r.engineOut, f.macSign == r.macSign,
              f.keys == r.keys, f.titleKeys == r.titleKeys, f.firmware == r.firmware,
              f.originalInputs.sorted() == r.originalInputs.sorted(), f.installed === r.installed
        else { throw BuildOutput.changed }
        try output.check(f.outApp)
        var frozen = r
        if frozen.checkoutOverride == nil, frozen.enginePath == nil {
            frozen.checkoutOverride = checkout
        }
        return frozen
    }
}
