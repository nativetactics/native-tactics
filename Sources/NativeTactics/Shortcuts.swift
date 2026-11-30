import Foundation
import AppKit
import Darwin

enum Shortcuts {
    enum Target: String { case desktop, applications, dock }
    static func directory(_ target: Target) -> URL {
        let env = ProcessInfo.processInfo.environment, fm = FileManager.default
        if let override = env[target == .desktop ? "SWITCHTOMAC_SHORTCUT_DESKTOP" : "SWITCHTOMAC_SHORTCUT_APPLICATIONS"] {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        if target == .desktop { return fm.homeDirectoryForCurrentUser.appendingPathComponent("Desktop") }
        let applications = URL(fileURLWithPath: "/Applications", isDirectory: true)
        return fm.isWritableFile(atPath: applications.path) ? applications : fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
    }
    @discardableResult
    static func create(_ target: Target, app path: String) throws -> URL {
        guard let app = LibraryIndex.detect(path) else { throw LibraryError.invalidApp }
        if target == .dock { return try addToDock(app) }
        let dir = directory(target), fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try app.url.bookmarkData(options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil)
        let title = app.title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let name = title == "." || title == ".." || title.isEmpty ? app.url.deletingPathExtension().lastPathComponent : title
        // Publish only a complete bookmark. A hard link claims the final name without replacing
        // another file (including a dangling symlink), and stays on the same filesystem.
        var template = Array(dir.appendingPathComponent(".native-tactics-alias-XXXXXX").path.utf8CString)
        let fd = template.withUnsafeMutableBufferPointer { Darwin.mkstemp($0.baseAddress!) }
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        Darwin.close(fd)
        let temp = URL(fileURLWithPath: String(cString: template))
        defer { try? fm.removeItem(at: temp) }
        try URL.writeBookmarkData(data, to: temp)
        var n = 0
        while true {
            let suffix = n == 0 ? "" : (n == 1 ? " alias" : " alias \(n)")
            let dst = dir.appendingPathComponent(name + suffix)
            if Darwin.link(temp.path, dst.path) != 0 {
                if errno == EEXIST { n += 1; continue }
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            return dst
        }
    }
    private static func dockPath(_ tile: [String: Any]) -> String? {
        guard let data = tile["tile-data"] as? [String: Any], let file = data["file-data"] as? [String: Any],
              let string = file["_CFURLString"] as? String else { return nil }
        if string.hasPrefix("file:"), let url = URL(string: string) { return LibraryIndex.normalized(url.path) }
        return LibraryIndex.normalized(string)
    }
    static func dockTiles(_ value: Any?) throws -> [[String: Any]] {
        guard let value else { return [] }
        guard let array = value as? NSArray else { throw CocoaError(.propertyListReadCorrupt) }
        let tiles = array.compactMap { $0 as? [String: Any] }
        guard tiles.count == array.count else { throw CocoaError(.propertyListReadCorrupt) }
        return tiles
    }
    private static func addToDock(_ app: LibraryEntry) throws -> URL {
        let override = ProcessInfo.processInfo.environment["SWITCHTOMAC_DOCK_PLIST"]
        let url = override.map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences/com.apple.dock.plist")
        var plist: [String: Any] = [:]
        var format = PropertyListSerialization.PropertyListFormat.binary
        let existing: Any?
        if override != nil {
            if FileManager.default.fileExists(atPath: url.path) {
                let data = try Data(contentsOf: url)
                guard let dictionary = try PropertyListSerialization.propertyList(from: data, format: &format) as? [String: Any] else {
                    throw CocoaError(.propertyListReadCorrupt)
                }
                plist = dictionary
            }
            existing = plist["persistent-apps"]
        } else {
            // cfprefsd owns the live value; its on-disk plist may lag recent Dock edits.
            existing = CFPreferencesCopyAppValue("persistent-apps" as CFString, "com.apple.dock" as CFString)
        }
        var tiles = try dockTiles(existing)
        if tiles.contains(where: { dockPath($0) == app.path }) { return url }
        let tile: [String: Any] = ["GUID": UInt32.random(in: 1...UInt32.max), "tile-type": "file-tile",
            "tile-data": ["bundle-identifier": app.bundleID, "file-label": app.title, "file-type": 41,
                          "file-data": ["_CFURLString": app.url.absoluteString, "_CFURLStringType": 15]]]
        tiles.append(tile)
        if override != nil {
            plist["persistent-apps"] = tiles
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: format, options: 0)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } else {
            CFPreferencesSetAppValue("persistent-apps" as CFString, tiles as CFArray, "com.apple.dock" as CFString)
            guard CFPreferencesAppSynchronize("com.apple.dock" as CFString) else { throw CocoaError(.fileWriteUnknown) }
            // launchd starts Dock again after its normal termination.
            for dock in NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock") { _ = dock.terminate() }
        }
        return url
    }
}
