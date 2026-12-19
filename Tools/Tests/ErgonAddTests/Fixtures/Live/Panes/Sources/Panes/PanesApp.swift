import SwiftUI

/// A SwiftUI app with the real app lifecycle: every window of the group has a board and a log of
/// its own, published to the menu as focused values.
struct PanesApp: App {
    var body: some Scene {
        WindowGroup("Board") { BoardView() }
            .commands { CardCommands() }
    }
}

struct BoardView: View {
    @State private var board = Board()
    @StateObject private var log = ActivityLog()

    var body: some View {
        List(board.cards, id: \.self) { Text($0) }
            .frame(minWidth: 240, minHeight: 200)
            .focusedSceneValue(\.board, board)
            .focusedSceneObject(log)
    }
}

/// A menu command that follows the focused window, as SwiftUI apps write them.
struct CardCommands: Commands {
    @FocusedValue(\.board) private var board

    var body: some Commands {
        let _ = FocusProbe.saw(board)
        CommandMenu("Cards") {
            Button("Add Sample Card") { board?.addCard(title: "Sample") }
                .disabled(board == nil)
        }
    }
}

/// What SwiftUI last gave the menu as the focused board, for the self-test.
@MainActor
enum FocusProbe {
    static var evaluations = 0
    static weak var focused: Board?

    static func saw(_ board: Board?) {
        evaluations += 1
        focused = board
    }
}
