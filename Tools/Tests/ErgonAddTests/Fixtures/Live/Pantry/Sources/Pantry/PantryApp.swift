import SwiftData
import SwiftUI

/// A small app that is not document based: one SwiftData store, a list, a selection.
struct PantryApp: App {
    private let container: ModelContainer
    @State private var shopping: Shopping

    init() {
        // In memory: this is a fixture, and nothing it does should outlive the run.
        let container = try! ModelContainer(for: Item.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        self.container = container
        _shopping = State(initialValue: Shopping(context: container.mainContext))
    }

    var body: some Scene {
        WindowGroup("Shopping") { ShoppingView(shopping: shopping) }
    }
}
