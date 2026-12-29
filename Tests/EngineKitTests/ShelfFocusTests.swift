import Foundation
import XCTest
@testable import NativeTactics

final class ShelfFocusTests: XCTestCase {
    // All paths here are virtual. No application or shelf item is opened.
    @MainActor private func grid() throws -> (LibraryStore, [LibraryEntry]) {
        let store = LibraryStore()
        let root = "/LayoutFixture-\(UUID().uuidString)/"
        let titles = ["A", "B", "C", "D", "E"]
        store.gridWidth = 600
        store.entries = titles.enumerated().map { index, name in
            LibraryEntry(path: root + name, title: name, bundleID: "test.layout." + name,
                         titleID: String(format: "010000000000%04d", index))
        }
        let visible = store.visibleEntries()
        try XCTSkipIf(visible.count != 5, "Use a clean fixture domain with the default platform filter")
        store.selection = visible[2].path
        return (store, visible)
    }

    func testControllersDoNotShareRepeatState() {
        var a = ShelfStickSession()
        var b = ShelfStickSession()
        XCTAssertNotEqual(a.id, b.id)
        XCTAssertEqual(a.take(.right, at: 0), .right)
        XCTAssertNil(b.take(nil, at: 0.012))
        XCTAssertNil(a.take(.right, at: 0.040))
        XCTAssertEqual(b.take(.right, at: 0.080), .right)
        XCTAssertNil(a.take(.right, at: 0.219))
        XCTAssertEqual(a.take(.right, at: 0.220), .right)
        XCTAssertEqual(a.take(.left, at: 0.221), .left)
        XCTAssertNil(b.take(.right, at: 0.299))
        XCTAssertNil(a.take(nil, at: 0.300))
        XCTAssertEqual(a.take(.left, at: 0.302), .left)
        XCTAssertEqual(b.take(.right, at: 0.303), .right)
        XCTAssertNil(a.take(.left, at: 0.521))
        let previous = b.id
        b = ShelfStickSession()
        XCTAssertNotEqual(b.id, previous)
        XCTAssertEqual(b.take(.right, at: 0.305), .right)
        XCTAssertNil(a.take(.left, at: 0.521))
    }

    @MainActor func testFilterAndReturnInSameEventOnlyFocus() throws {
        let (store, _) = try grid()
        let prior = store.platformFilter
        defer { store.platformFilter = prior }
        store.entries[0].titleID = "0400000000000001"
        let target = store.entries[0].path
        XCTAssertNotNil(store.selection)
        store.platformFilter = .switch2
        XCTAssertNil(store.selection)
        store.routeSelection { _ in XCTFail("First Return must only select") }
        XCTAssertEqual(store.selection, target)
        var requests = [String]()
        store.routeSelection { requests.append($0.path) }
        XCTAssertEqual(requests, [target])
    }

    @MainActor func testHidingFilterNeverActivatesNeighbour() throws {
        let (store, items) = try grid()
        store.showHidden = true
        store.entries[2].hidden = true
        store.selection = items[2].path
        store.showHidden = false
        XCTAssertNil(store.selection)
        store.routeSelection { _ in XCTFail("A hidden selection cannot activate another row") }
        XCTAssertEqual(store.selection, items.first?.path)
    }

    @MainActor func testReturnFromShortLastRow() throws {
        let (store, items) = try grid()
        store.moveSelection(.down)
        XCTAssertEqual(store.selection, items[4].path)
        store.moveSelection(.down)
        store.moveSelection(.up)
        XCTAssertEqual(store.selection, items[2].path)
    }

    @MainActor func testExplicitChoiceEvenOnSameCardForgetsColumn() throws {
        let (store, items) = try grid()
        store.moveSelection(.down)
        store.selection = items[4].path
        store.moveSelection(.up)
        XCTAssertEqual(store.selection, items[1].path)
    }

    @MainActor func testHorizontalPathAndWallReset() throws {
        let (store, items) = try grid()
        store.moveSelection(.down)
        store.moveSelection(.right)
        store.moveSelection(.up)
        XCTAssertEqual(store.selection, items[1].path)
        store.selection = items[2].path
        store.moveSelection(.right)
        XCTAssertEqual(store.selection, items[3].path)
        store.moveSelection(.left)
        XCTAssertEqual(store.selection, items[2].path)
    }

    @MainActor func testWidthEventsOnlyForgetOnColumnChange() throws {
        let (store, items) = try grid()
        store.moveSelection(.down)
        store.gridWidth = 610
        store.moveSelection(.up)
        XCTAssertEqual(store.selection, items[2].path)
        store.selection = items[2].path
        store.moveSelection(.down)
        store.gridWidth = 410
        store.gridWidth = 600
        store.moveSelection(.up)
        XCTAssertEqual(store.selection, items[1].path)
    }

    @MainActor func testDifferentTitleAtSamePathDoesNotInheritReturn() throws {
        let (store, items) = try grid()
        store.moveSelection(.down)
        let oldIndex = try XCTUnwrap(store.entries.firstIndex { $0.path == items[2].path })
        store.entries[oldIndex].titleID = "0100123456789000"
        store.moveSelection(.up)
        XCTAssertEqual(store.selection, items[1].path)
    }

    @MainActor func testRemovedEndpointDoesNotStartANeighbour() throws {
        let (store, items) = try grid()
        store.moveSelection(.down)
        store.entries.removeAll { $0.path == items[4].path }
        XCTAssertNil(store.selection)
        store.moveSelection(.up)
        XCTAssertEqual(store.selection, store.visibleEntries().first?.path)
    }

    @MainActor func testExtremeLayoutsHaveOneColumn() {
        for width: CGFloat in [0, -1, .infinity, .nan, .greatestFiniteMagnitude] {
            XCTAssertEqual(ShelfGridNav.columnsCount(forWidth: width), 1)
        }
    }

    @MainActor private func search(_ store: LibraryStore, _ text: String) {
        store.shelfSearch = text
        store.reconcileSelection()
    }

    @MainActor func testClearAfterNoMatch() throws {
        let (store, items) = try grid()
        search(store, "xyz")
        XCTAssertTrue(store.visibleEntries().isEmpty)
        XCTAssertNil(store.selection)
        search(store, "")
        XCTAssertEqual(store.selection, items[2].path, "search-lost-original")
    }

    @MainActor func testPartialResultsDoNotTakeFocus() throws {
        let (store, items) = try grid()
        for q in ["A", "A", "AA", "C", "D"] {
            search(store, q)
            XCTAssertNil(store.selection)
        }
        search(store, " \t\n")
        XCTAssertEqual(store.selection, items[2].path)
        XCTAssertNil(store.dockEntry)
    }

    @MainActor func testUserTakesPrecedenceOverSearchMemory() throws {
        let (store, items) = try grid()
        search(store, items[3].title)
        store.selection = items[3].path
        search(store, "")
        XCTAssertEqual(store.selection, items[3].path)
        search(store, "xyz")
        store.selection = nil
        search(store, "")
        XCTAssertNil(store.selection)
    }

    @MainActor func testRemovedGameCannotRevive() throws {
        let (store, items) = try grid()
        search(store, "xyz")
        store.entries.removeAll { $0.path == items[2].path }
        store.entries = items
        search(store, "")
        XCTAssertNil(store.selection)
    }

    @MainActor func testPathReuseAndRenamesCannotCaptureSelection() throws {
        for edit in 0..<4 {
            let (store, items) = try grid()
            search(store, "A")
            var changed = items
            switch edit {
            case 0: changed[2].titleID = "0100999999999000"
            case 1: changed[2].bundleID = "test.another"
            case 2: changed[2].title = "Renamed"
            default: changed[2].path += "-moved"
            }
            store.entries = changed
            store.entries = items
            search(store, "")
            XCTAssertNil(store.selection)
        }
    }

    @MainActor func testAmbiguousRowsStayUnselected() throws {
        let (store, items) = try grid()
        search(store, "xyz")
        store.entries.append(items[2])
        store.entries = items
        search(store, "")
        XCTAssertNil(store.selection)
        store.selection = items[2].path
        store.entries.append(items[2])
        search(store, "xyz")
        store.entries = items
        search(store, "")
        XCTAssertNil(store.selection)
    }

    @MainActor func testHiddenGameStaysCleared() throws {
        let (store, items) = try grid()
        search(store, "xyz")
        var changed = items
        changed[2].hidden = true
        store.entries = changed
        store.entries = items
        search(store, "")
        XCTAssertNil(store.selection)
    }

    @MainActor func testExcludedPlatformTakesPrecedence() throws {
        let (store, _) = try grid()
        let prior = store.platformFilter
        defer { store.platformFilter = prior }
        search(store, "xyz")
        store.platformFilter = .switch2
        store.reconcileSelection()
        store.platformFilter = prior
        search(store, "")
        XCTAssertNil(store.selection)
    }

    @MainActor func testMetadataAndOrderCanChangeSafely() throws {
        let (store, items) = try grid()
        search(store, "xyz")
        var changed = items
        changed[2].favorite = true
        changed[2].playTimeSeconds = 12.5
        store.entries = Array(changed.reversed())
        store.gridWidth = 409
        search(store, "")
        XCTAssertEqual(store.selection, items[2].path)
    }

    @MainActor func testSearchDropsClippedColumn() throws {
        let (store, items) = try grid()
        store.moveSelection(.down)
        search(store, "xyz")
        search(store, "")
        XCTAssertEqual(store.selection, items[4].path)
        store.moveSelection(.up)
        XCTAssertEqual(store.selection, items[1].path)
    }

    @MainActor func testSearchWithoutPriorSelection() throws {
        let (store, _) = try grid()
        store.selection = nil
        for query in ["xyz", "A", ""] {
            search(store, query)
            XCTAssertNil(store.selection)
        }
    }

    @MainActor func testRepeatedSearchAfterAnExplicitMove() throws {
        let (store, items) = try grid()
        search(store, "A")
        store.moveSelection(.right)
        XCTAssertEqual(store.selection, items[0].path)
        search(store, "xyz")
        search(store, "")
        XCTAssertEqual(store.selection, items[0].path)
    }
}
