import SwiftUI

/// What one board window shows. Every window makes its own, as `@State` in its root view.
@Observable
final class Board {
    var cards = ["Plan", "Build"]

    /// The titles of the cards on the front board.
    var cardTitles: [String] { cards }

    /// Add a card to the front board.
    func addCard(title: String) {
        cards.append(title)
    }
}

/// What happened in one window, kept the older way: an `ObservableObject` in a `@StateObject`.
final class ActivityLog: ObservableObject {
    @Published var entries = ["opened"]

    /// How many entries the front window's log has.
    var entryCount: Int { entries.count }

    /// Add an entry to the front window's log.
    func addEntry(text: String) {
        entries.append(text)
    }
}

extension FocusedValues {
    /// The board of the focused window, the way an app tells its menu commands which one is meant.
    @Entry var board: Board?
}
