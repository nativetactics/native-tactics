import Foundation

enum ShelfSnapshot {
    static func elapsed(start: TimeInterval, end: TimeInterval) -> TimeInterval {
        guard start.isFinite, end.isFinite, start >= 0, end >= start else { return 0 }
        return end - start
    }

    struct ScrollTarget: Equatable {
        let path: String
        let index: Int
        let columns: Int

        init?(selected: String?, paths: [String], columns: Int) {
            guard let selected, let index = paths.firstIndex(of: selected) else { return nil }
            self.path = selected
            self.index = index
            self.columns = max(1, columns)
        }
    }

    struct Target: Hashable {
        let path: String
        let title: String?
        let bundle: String?
        let engine: String?
        let localCardID: UUID?
        init(_ entry: LibraryEntry) {
            path = entry.path
            title = entry.titleID
            bundle = entry.bundleID
            engine = entry.engine ?? "macnativegames"
            localCardID = entry.localCardID
        }
    }

    static func unique(_ path: String, in entries: [LibraryEntry]) -> LibraryEntry? {
        var match: LibraryEntry?
        for item in entries where item.path == path {
            guard match == nil else { return nil }
            match = item
        }
        return match
    }

    static func validTarget(_ pressed: LibraryEntry, in visible: [LibraryEntry]) -> Bool {
        resolve(Target(pressed), in: visible) != nil
    }

    static func resolve(_ pressed: Target, in visible: [LibraryEntry]) -> LibraryEntry? {
        guard let row = unique(pressed.path, in: visible),
              Target(row) == pressed else { return nil }
        return row
    }

    static func restored(_ path: String?, from previous: [LibraryEntry], to current: [LibraryEntry]) -> String? {
        guard let path, let pressed = unique(path, in: previous) else { return nil }
        return resolve(Target(pressed), in: current)?.path
    }

    static func caption(filter: LibraryPlatformFilter, order: LibrarySortOrder, visible: Int, total: Int) -> String {
        "\(filter.label) · \(visible)/\(total) · \(order.label)"
    }
}
