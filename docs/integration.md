# Register your first action

Add this package to a Swift app targeting macOS 26 or iOS 26.1 and link the Ergon library. From a local Swift package alongside this checkout, use `.package(path: "../ergon")` and add `.product(name: "Ergon", package: "ergon")` to the host target's dependencies. Adjust the path and package identity to match your checkout.

## Start with a read

The following Swift executable uses only the public SDK. The host owns the project data. A model sees the tool description and argument schema. Only the handler decides what data to return.

```swift
import Ergon
import Foundation

let lookup = DynamicTool(
    name: "lookupProject",
    description: "Look up one sample project by its ID.",
    arguments: [
        SchemaProperty(name: "id", description: "Project ID", schema: .string(oneOf: []))
    ],
    effect: .read,
    run: { arguments in
        guard arguments.string("id") == "demo" else {
            throw ErgonError.generation("Unknown project.")
        }
        return "Release checklist"
    })
let projects = Toolset(name: "projects", description: "Project lookup", dynamicTools: [lookup])
let catalog = try CapabilityCatalog(toolsets: [projects])
print(try JSONEncoder().encode(catalog.capabilities).count)

let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
defer { try? FileManager.default.removeItem(at: directory) }
let engine = try Ergon.localWorkflow(
    toolsets: [projects], allowing: ["lookupProject"],
    receiptsURL: directory.appending(path: "reads.jsonl"))
let answer = try await engine.invokeTool(named: "lookupProject", argumentsJSON: #"{"id":"demo"}"#)
print(answer) // Release checklist
```

Use `engine.backendTools` to inspect the names, descriptions and argument schemas available to a backend. `invokeTool` calls a registered tool through Ergon's gates. This example checks the integration without asking a model to choose the call.

## Choose an entry point

| Host need | API or example |
| --- | --- |
| Register existing Swift functions | [Typed actions](swift-actions.md) |
| Reuse a self-contained App Intent | [AppIntentAdapter](intent-adapter.md) |
| Generate an App Intent from a read | [Code generation](intent-generation.md) |
| Show what the host registered, including effects and access requirements | [CapabilityCatalog](catalog.md) |
| Let the local model chain a few selected tools | [Ergon.localWorkflow](local.md) |
| Route a large menu to one tool group by default | [Router](../Sources/Ergon/Router.swift) |
| Offer selected reads and host-approved writes to a local process | [MCPServer](mcp.md) |
| Import reviewed HTTPS operations | [ServiceDescriptor](openapi.md) |
| List actions and count words in Shortcuts | [App Intents](app-intents.md) |
| Share editor operations between Codex and Apple Intelligence | [CotEditor host](../Examples/CotEditor/README.md) |
| Show model-generated answers and editable follow-ups | [ErgonScreenView](ui.md) |

## Add a write deliberately

- Check scope, access and arguments inside the handler. A catalog entry does not authorize execution. Use only trusted registrations and never pass secrets to the model.
- A read runs immediately. For an operation that needs approval, choose `.irreversible`, provide a preview, and surface `pendingApprovals`. Use `approve` or `deny` on the same engine. Inspect the receipt before reporting success.
- A reversible action runs immediately. Supply an inverse that can restore the exact prior state. See the [sample workspace](../Sources/ErgonPlaygroundKit/PlaygroundWorkspace.swift) and [tests](../Tests/ErgonPlaygroundTests/PlaygroundTests.swift) for dependency checks and undo.
- Keep a separate receipt file per active engine. Receipts may contain plaintext results. Choose storage, retention and deletion rules before handling real data.
