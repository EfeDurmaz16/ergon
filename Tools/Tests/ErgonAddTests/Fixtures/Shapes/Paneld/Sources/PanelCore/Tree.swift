import Foundation

struct Pane: Codable, Sendable {
    let id: Int
    let app: String
    let workspace: String
}

/// The panes the running app manages and what has focus.
@MainActor final class Tree {
    static let shared = Tree()

    private(set) var panes: [Pane] = []
    private(set) var focusedWorkspace = "1"
    private(set) var focusedPane: Int?

    func load(panes count: Int) {
        panes = (1...max(count, 1)).map { Pane(id: 100 + $0, app: "App \($0)", workspace: $0.isMultiple(of: 2) ? "2" : "1") }
    }

    func focus(workspace: String) -> Bool {
        guard panes.contains(where: { $0.workspace == workspace }) else { return false }
        focusedWorkspace = workspace
        return true
    }

    func focus(pane id: Int) -> Bool {
        guard let pane = panes.first(where: { $0.id == id }) else { return false }
        focusedPane = id
        focusedWorkspace = pane.workspace
        return true
    }
}
