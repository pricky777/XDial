import SwiftUI
import XCTest
@testable import XDial

@MainActor
final class IdentifiedItemBindingTests: XCTestCase {
    private struct Item: Identifiable, Equatable {
        let id: String
        var name: String
    }

    private final class Store {
        var items: [Item]
        init(_ items: [Item]) { self.items = items }
    }

    private func nameBinding(for id: String, in store: Store, writes: @escaping (Int) -> Void = { _ in }) -> Binding<String> {
        let index = store.items.firstIndex { $0.id == id }!
        return identifiedItemBinding(
            id: id,
            in: { store.items },
            rendered: store.items[index].name,
            read: { $0.name }
        ) { current, value in
            writes(current)
            store.items[current].name = value
        }
    }

    // Deleting the edited item used to leave SwiftUI reading items[index] past the end.
    func testDeletedItemKeepsRenderedValueAndDropsWrites() {
        let store = Store([Item(id: "a", name: "A"), Item(id: "b", name: "B")])
        var writeCount = 0
        let binding = nameBinding(for: "b", in: store) { _ in writeCount += 1 }

        store.items.removeAll { $0.id == "b" }

        XCTAssertEqual(binding.wrappedValue, "B")
        binding.wrappedValue = "changed"
        XCTAssertEqual(writeCount, 0)
        XCTAssertEqual(store.items, [Item(id: "a", name: "A")])
    }

    func testEmptiedListKeepsRenderedValue() {
        let store = Store([Item(id: "a", name: "A")])
        let binding = nameBinding(for: "a", in: store)

        store.items.removeAll()

        XCTAssertEqual(binding.wrappedValue, "A")
        binding.wrappedValue = "changed"
        XCTAssertTrue(store.items.isEmpty)
    }

    // A rebuilt list must not make the binding read or edit a different item.
    func testReorderedItemIsReadAndWrittenByID() {
        let store = Store([Item(id: "a", name: "A"), Item(id: "b", name: "B")])
        let binding = nameBinding(for: "b", in: store)

        store.items.reverse()
        XCTAssertEqual(binding.wrappedValue, "B")

        binding.wrappedValue = "B2"
        XCTAssertEqual(store.items, [Item(id: "b", name: "B2"), Item(id: "a", name: "A")])
    }

    func testLiveValueReplacesRenderedValue() {
        let store = Store([Item(id: "a", name: "A")])
        let binding = nameBinding(for: "a", in: store)

        store.items[0].name = "A2"

        XCTAssertEqual(binding.wrappedValue, "A2")
    }
}
