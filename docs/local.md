# Local workflows

Use `Ergon.localWorkflow` when the app knows which capabilities a task should use across several domains. The host supplies one to five unique names. This is a budget for this helper, not a Foundation Models limit. The default `Router` keeps its existing behavior.

This example runs inside the repository's [playground target](playground.md), which imports the internal sample data module. In your own app, replace the workspace with your registered toolsets. Use an independent receipt log.

```swift
import Ergon
import ErgonPlaygroundKit
import Foundation

@MainActor
func saveMeeting(receiptsURL: URL) async throws {
    let workspace = PlaygroundWorkspace()
    let engine = try Ergon.localWorkflow(
        toolsets: workspace.toolsets,
        allowing: ["getNextMeeting", "saveNote"],
        instructions: "Copy the full meeting result into the note unchanged.",
        receiptsURL: receiptsURL)

    for try await event in engine.run("Find my next meeting and save it in a note.") {
        if case .reply(let text) = event { print(text) }
    }

    guard await workspace.note == PlaygroundWorkspace.meeting,
          let action = engine.undoable.last else {
        throw ErgonError.generation("The expected note is missing.")
    }
    let receipt = try await engine.undo(action.id)
    guard case .success = receipt.outcome, await workspace.note == nil else {
        throw ErgonError.generation("The note was not removed.")
    }
}
```

The factory validates the full catalog before opening the log. It passes only the chosen tools and their domains' instructions into a single engine. `run(_:)` uses the local model without a remote fallback. An allowed tool can still send data over the network. Check permissions and select trusted tools in host code.

The model decides the order of calls. Enforce prerequisites in each tool, check actual state, and handle partial completion. A request is not a transaction. Reads and reversible writes can execute immediately. Other writes wait in `pendingApprovals` for the host to call `approve` or `deny`. Approval does not automatically resume a dependent step. Check the returned receipt's outcome after approval or undo.
