import XCTest
@testable import NativeTactics

final class ShelfActivationTests: XCTestCase {
    struct Reference {
        var visible = "ABC"
        var choice = "C"
        var temporary = ""
        var opened = [String]()

        mutating func step(_ event: Character) {
            switch event {
            case "e":
                if !choice.isEmpty {
                    opened.append(choice)
                } else if let first = visible.first {
                    choice = String(first)
                    temporary = ""
                }
            case "x":
                choice = ""
                temporary = ""
            case "r":
                visible = "ABC"
                if !temporary.isEmpty { choice = temporary }
                temporary = ""
            default:
                visible = event == "s" ? "AB" : (event == "u" ? "C" : "")
                if !choice.isEmpty && !visible.contains(choice) {
                    temporary = choice
                    choice = ""
                }
            }
        }
    }

    @MainActor private func catalog() -> (LibraryStore, [LibraryEntry]) {
        let store = LibraryStore()
        let rows = ["A Hat", "B Hat", "C Leaf"].enumerated().map { index, name in
            LibraryEntry(path: "/TestUnusedShelf/" + String(name.prefix(1)), title: name,
                         bundleID: "test.shelf." + String(index), titleID: "010000000000000" + String(index))
        }
        store.entries = rows
        return (store, rows)
    }

    @MainActor private func check(_ input: String, _ store: LibraryStore, _ items: [LibraryEntry]) throws -> String {
        store.shelfSearch = ""
        store.selection = items[2].path
        var recorded = [String]()
        var ref = Reference()
        for event in input {
            ref.step(event)
            switch event {
            case "e": store.routeSelection { recorded.append($0.path) }
            case "x": store.selection = nil
            default:
                store.shelfSearch = try XCTUnwrap(["s": "Hat", "n": "nothing", "u": "Leaf", "r": ""][String(event)])
                store.reconcileSelection()
            }
            let actual = String(store.selection?.suffix(1) ?? "")
            let launched = recorded.map { String($0.suffix(1)) }
            guard actual == ref.choice, launched == ref.opened else {
                XCTFail("Probe failed \(input) at \(event), got \(actual) \(launched), expected \(ref.choice) \(ref.opened)")
                throw NSError(domain: "Probe", code: 1)
            }
        }
        return (ref.choice.isEmpty ? "-" : ref.choice) + "/" + String(ref.opened.count)
    }

    @MainActor func testTwelveStartCounts() throws {
        let (store, rows) = catalog()
        let words = "ser snersr sur suer sner neseer rxer snure sneur ssrsr sxruer sersneer".split(separator: " ")
        let expected = ["A/0","C/0","C/0","C/0","C/0","A/1","A/0","C/1","C/0","C/0","C/0","A/0"]
        for (word, answer) in zip(words, expected) {
            XCTAssertEqual(try check(String(word), store, rows), answer)
        }
    }

    @MainActor func testAllSequencesOfFiveActions() throws {
        let (store, rows) = catalog()
        let events = Array("snurex")
        var count = 0
        for a in events { for b in events { for c in events { for d in events { for e in events {
            _ = try check(String([a,b,c,d,e]), store, rows)
            count += 1
        } } } } }
        XCTAssertEqual(count, 7_776)
    }
}
