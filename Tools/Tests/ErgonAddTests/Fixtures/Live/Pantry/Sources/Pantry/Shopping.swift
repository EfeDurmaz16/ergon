import ErgonMCP
import SwiftData
import SwiftUI

/// What a shopping list window shows: the stored items and which of them are selected.
/// This is the common shape of a Mac app that is not document based: one store, a list, a selection.
@Observable
final class Shopping {
    let context: ModelContext
    var selection: Set<PersistentIdentifier> = []

    init(context: ModelContext) {
        self.context = context
    }

    var items: [Item] {
        (try? context.fetch(FetchDescriptor<Item>(sortBy: [SortDescriptor(\.name)]))) ?? []
    }

    var selectedItems: [Item] { items.filter { selection.contains($0.persistentModelID) } }

    /// The names of the items selected in the front shopping list.
    var selectedItemNames: [String] { selectedItems.map(\.name) }

    /// Delete the items selected in the front shopping list.
    func deleteSelectedItems() {
        for item in selectedItems { context.delete(item) }
        selection = []
    }
}

// The selection lives in the model, so the model says what a write is pinned to: which rows, and
// the stored values a write would touch.
extension Shopping: ErgonContextProviding {
    func contextToken() -> ErgonContextToken? {
        .selection(in: self, selected: selectedItems.map(\.name), content: items.map { [$0.name, String($0.bought)] })
    }
}

// `Item.markBought()` is a member of a stored record. No window "shows an Item", so the app says
// which one a call means: the one selected row of the front list. Ergon pins the write to that
// record, so another row selected while the prompt is up means nothing is written.
extension ErgonActions: ErgonReceiverItem {
    @MainActor static func receiverItem() -> Item? {
        guard let shopping = ErgonLiveObject.current(Shopping.self), shopping.selectedItems.count == 1 else { return nil }
        return shopping.selectedItems.first
    }
}

struct ShoppingView: View {
    @Bindable var shopping: Shopping
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        List(shopping.items, selection: $shopping.selection) { item in
            Text((item.bought ? "bought: " : "") + item.name).tag(item.persistentModelID)
        }
        .frame(minWidth: 240, minHeight: 200)
        .ergonLive(shopping)
        // Stored changes go on the window's undo stack, as they do for the user's own edits.
        .onAppear { shopping.context.undoManager = undoManager }
    }
}
