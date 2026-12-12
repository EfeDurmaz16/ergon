# Generate App Intents from Swift reads

The [Shelf sample](shelf.md) starts with ordinary Swift methods. Its command-line target emits a Swift file for a separate app target. The generator reads the registered schemas without invoking the tools.

```swift
let catalog = try CapabilityCatalog(toolsets: Shelf.toolsets())
let source = try catalog.appIntentSource(exposing: ["searchBooks"])
```

Review the output and include it in your app target alongside a trusted [ErgonIntentHost](../Sources/ErgonShelf/Shelf.swift). Build the app to publish the intent metadata. Regenerate the source whenever you change the public action contract.

## Host contract

The app provides this method on `ErgonIntentHost`.

```swift
@MainActor
static func invoke(_ name: String, arguments: ToolArguments) async throws -> String
```

Recheck the name, read effect and user authorization on every call. Invoke the action through an allowlisted Ergon engine. Return strings directly and other scalar results as JSON. Only expose results the caller may see. Reads can write plaintext receipts, including the arguments.

## Supported shape

- The generator accepts an explicit nonempty list of typed reads. A missing name, duplicate type, unavailable tool, write or unsupported schema fails the whole request.
- Required inputs and the single output can be `String`, `Int`, `Double` or `Bool`. Optional fields, ranges, enums, arrays and nested objects require hand-written intents. Numeric inputs must be finite and integers must fall within ±9,007,199,254,740,991.
- Names start with an ASCII letter and contain at most 128 ASCII letters, digits or underscores. Descriptions never enter generated source. `searchBooks` becomes `ErgonSearchBooksIntent` and `query` becomes `inputQuery`. Adding an earlier field leaves existing property names intact. Treat renaming an action or field as a breaking change to saved shortcuts.
