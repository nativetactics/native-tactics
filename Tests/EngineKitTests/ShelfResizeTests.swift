import Foundation
import XCTest
@testable import NativeTactics

final class ShelfResizeTests: XCTestCase {
    @MainActor private func grid() -> (LibraryStore,[LibraryEntry]) {
        let store = LibraryStore()
        let rows = "ABCDEFGHIJK".enumerated().map { n, letter in
            LibraryEntry(path: "/TestUnusedShelf/" + String(letter), title: String(letter),
                         bundleID: "test.shelf." + String(n), titleID: String(format: "010000000000%04d", n))
        }
        store.entries = rows
        store.gridWidth = 790
        XCTAssertEqual(store.visibleEntries().map(\.path), rows.map(\.path))
        XCTAssertEqual(ShelfGridNav.columnsCount(forWidth: store.gridWidth), 4)
        return (store,rows)
    }

    @MainActor func testLinesAndWalls() throws {
        let (s,rows) = grid()
        let paths = "Hddu Hdu Hdlu Hdru Hddluu Hddruu Hduuu DddKuu HddKud HddKlur Edurd Jruul"
        var output = ""
        for word in paths.split(separator: " ") {
            s.selection = nil
            for event in word {
                switch event {
                case "d": s.moveSelection(.down)
                case "u": s.moveSelection(.up)
                case "l": s.moveSelection(.left)
                case "r": s.moveSelection(.right)
                default: s.selection = try XCTUnwrap(rows.first { $0.title == String(event) }).path
                }
            }
            output += String(try XCTUnwrap(s.selection).suffix(1))
        }
        // An explicit horizontal input releases the old column, including at the wall.
        XCTAssertEqual(output, "HHFGBCDCKGJB")
    }

    @MainActor func testResizedFilter() throws {
        for width in [CGFloat(405),605,790,990] {
            for next in [CGFloat(405),605,790,990] {
                for action in 0..<8 {
                    let (s,r) = grid()
                    var recorded = [String]()
                    s.gridWidth = width
                    s.selection = r[0].path
                    @MainActor func search(_ q:String) {
                        s.shelfSearch = q
                        s.reconcileSelection()
                    }
                    var result = r[0].path as String?
                    switch action {
                    case 0:
                        s.gridWidth = next
                        search("A")
                    case 1:
                        s.entries[1].title = s.entries[0].title
                        s.selection = r[1].path
                        search("A")
                        s.gridWidth = next
                        s.selection = r[0].path
                    case 2:
                        s.gridWidth = next
                        search("B")
                        result = nil
                    case 3:
                        search("not-in-catalog")
                        s.gridWidth = next
                        search("")
                    case 4:
                        search("C")
                        s.gridWidth = next
                        s.entries.removeAll { $0.path == r[0].path }
                        search("")
                        result = nil
                    case 5:
                        s.selection = nil
                        s.gridWidth = next
                        search("F")
                        s.routeSelection { recorded.append($0.path) }
                        result = r[5].path
                    case 6:
                        search("B")
                        s.selection = r[1].path
                        s.gridWidth = next
                        search("")
                        s.reconcileSelection()
                        result = r[1].path
                    default:
                        s.selection = nil
                        s.gridWidth = next
                        s.entries = Array(r.reversed())
                        search("B")
                        result = nil
                    }
                    XCTAssertEqual(s.selection, result, "selected \(width) \(next) \(action)")
                    XCTAssertTrue(recorded.isEmpty)
                    if let result {
                        s.routeSelection { recorded.append($0.path) }
                        XCTAssertEqual(recorded,[result])
                    }
                }
            }
        }
    }

    @MainActor func testDeferredClear() {
        let (s,rows) = grid()
        var recorded = [String]()
        s.selection = rows[7].path
        s.shelfSearch = "B"
        s.reconcileSelection()
        XCTAssertNil(s.selection)
        s.gridWidth = 405
        s.shelfSearch = ""
        // Simulate input before the next view update.
        s.routeSelection { recorded.append($0.path) }
        s.reconcileSelection()
        XCTAssertEqual(s.selection, rows[7].path)
        XCTAssertEqual(recorded, [rows[7].path])
    }

    @MainActor func testDuplicateDuringRefresh() {
        let (s,rows) = grid()
        var recorded = [String]()
        s.selection = rows[5].path
        var clone = rows[5]
        clone.titleID = "0100123412340000"
        s.entries.append(clone)
        s.gridWidth = 405
        s.routeSelection { recorded.append($0.path) }
        XCTAssertTrue(recorded.isEmpty)
        s.selection = rows[5].path
        s.routeSelection { recorded.append($0.path) }
        XCTAssertTrue(recorded.isEmpty)
        XCTAssertNil(s.checkedCard(rows[5]))
        XCTAssertNil(ShelfSnapshot.resolve(.init(rows[5]), in: s.entries))
    }

    @MainActor func testConflictingPathOutsideFilter() {
        let (s,rows) = grid()
        var recorded = [String]()
        for hidden in [false,true] {
            var other = rows[5]
            other.hidden = hidden
            other.title = "elsewhere"
            other.titleID = "0100123412340000"
            s.entries = rows + [other]
            s.shelfSearch = "F"
            XCTAssertEqual(s.visibleEntries().count, 1)
            s.selection = nil
            s.routeSelection { recorded.append($0.path) }
            s.routeSelection { recorded.append($0.path) }
            XCTAssertNil(s.selection)
            s.selection = rows[5].path
            s.routeSelection { recorded.append($0.path) }
            XCTAssertTrue(recorded.isEmpty)
            XCTAssertNotNil(s.message)
            s.shelfSearch = ""
        }
    }

    @MainActor func testDetachedTargetCannotClaimSelection() {
        let (s,rows) = grid()
        for edit in 0..<4 {
            s.entries = rows
            s.selection = rows[3].path
            switch edit {
            case 0: s.entries[3].engine = "test.nonexistent"
            case 1: s.entries[3].bundleID = "test.other"
            case 2: s.entries[3].titleID = "0100123412340000"
            default: s.entries[3].hidden = true
            }
            XCTAssertNil(s.checkedCard(rows[3]))
        }
        s.entries = rows
        s.entries[3].favorite = true
        XCTAssertEqual(s.checkedCard(rows[3])?.path, rows[3].path)
    }
}
