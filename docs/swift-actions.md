# Register Swift functions

A Swift app can expose a function without App Intents or macros. Give Ergon the external name, a description and the field names in parameter order. The compiler infers the types. Only register a read if it can run without confirmation.

```swift
import Ergon
import Foundation

@MainActor
func countExample(receiptsURL: URL) async throws -> String {
    let count = DynamicTool.read("wordCount", description: "Count words.", argument: "text") { (text: String) in
        text.split(whereSeparator: \.isWhitespace).count
    }
    let group = Toolset(name: "editor", description: "Editor", dynamicTools: [count])
    let engine = try Ergon.localWorkflow(toolsets: [group], allowing: ["wordCount"], receiptsURL: receiptsURL)
    return try await engine.invokeTool(named: "wordCount", argumentsJSON: #"{"text":"one two"}"#)
}
```

The result is `"2"`. Inspect `CapabilityCatalog(toolsets: [group])["wordCount"]` to see an object input with one required string and an integer output. Existing untyped tools omit `outputSchema`. Direct calls still return text. Swift strings pass through, other results use JSON.

## Supported types

- Supply zero, one or two required fields. Omit `argument` for zero, use `arguments: ("title", "copies")` for two. Distinct field names are required.
- Inputs and outputs support `String`, `Bool`, `Int` and finite `Double`. For integer inputs use the exact JSON range from −9,007,199,254,740,991 to 9,007,199,254,740,991. Pass large identifiers as strings.
- Arrays of supported results are valid outputs. Custom `ActionOutput` conformances must provide a schema matching their encoded JSON. A custom `ActionInput` must also implement a pure decoder that enforces its schema.
- A typed handler runs only after argument decoding. Validate business rules and check current access inside the handler. Tool arguments and results may appear in plaintext receipts.

## Require approval

```swift
func addCopies(_ save: @escaping @Sendable (String, Int) async throws -> Int) -> DynamicTool {
    .approvalRequired(
        "addCopies", description: "Add copies of a book.", arguments: ("title", "copies"),
        preview: { title, copies in ActionPreview(title: "Add copies", detail: "\(title) × \(copies)") },
        run: save)
}
```

Use a pure preview. The gate freezes the decoded values before previewing and calls the handler only after approval. Recheck access at execution time. Throw only if there was no effect. Return a JSON-encodable result, including only finite numbers. If encoding fails after a write succeeds, the receipt retains a successful completion message so a retry cannot repeat the effect. A read with an encoding failure throws.

See [approvals](integration.md), [local workflows](local.md) and [MCP](mcp.md) for execution options.
