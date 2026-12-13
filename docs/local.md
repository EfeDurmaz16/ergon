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

## Let the on-device model suggest a subset

Give the selector only the names the current user and workspace may access. This example runs in a main-actor async function with an editor toolset and a fresh receipt URL.

```swift
let request = "Count the words in the selected text."
let selected = try await Ergon.selectLocalTools(
    for: request, toolsets: toolsets, allowing: ["getSelection", "countWords"])
let engine = try Ergon.localWorkflow(
    toolsets: toolsets, allowing: selected, receiptsURL: receiptsURL)
```

Selection returns one to five names in suggested order. It never dispatches tools, opens a receipt log or falls back to a remote model. Review the subset before running the workflow. Recheck authorization in each handler. The model can miss dependencies, select unnecessary actions or call tools in another order during execution.

The selector validates the full catalog and rejects empty, duplicate or unknown names. Each model call sees the request and up to 20 allowed names with the first 160 characters of their descriptions. Larger lists use multiple independent sessions and a final ranking of the surviving candidates. An empty batch can be skipped. An empty final selection, repeated or out-of-batch picks, cancellation or a failed model call stops selection. Keep descriptions concise and trusted. Long requests or names can exceed the local context window.

The optional smoke test selects two tools from 102 allowed actions (100 unrelated sensors) and one tool from a two-action list. No handler should run.

```sh
swift test --filter LocalToolSelectionTests
ERGON_LOCAL_SELECTION=1 swift test --filter realLocalSelection
```
