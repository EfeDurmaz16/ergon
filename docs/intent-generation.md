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

## What the generator reads from an intent

| In the intent | In the tool |
|---|---|
| `IntentDescription`, else `title` plus the `parameterSummary` sentence | the tool description |
| `@Parameter(title:description:)` | the input's description |
| `default:` | "Default: 1." in the description; an input left out keeps the intent's default |
| an `AppEnum` parameter | a choice of its cases |
| an `AppEntity` parameter | the entity's id; when its query is an `EntityStringQuery`, also text to find it by |
| `inclusiveRange: (1, 5)` | the input's minimum and maximum, unless `--limit` sets its own |
| `optionsProvider: Options()` | the value is checked against what the provider offers at call time |

A list of such entities takes an id or text per item. Text search uses one match. Several matches are refused with their ids, not their names, so the client asks again with an id. A value the options provider does not offer is refused with the list of values it does offer. A provider that is not a plain `Type()` call is not checked.

## Supported shape

- The generator accepts an explicit nonempty list of typed reads. A missing name, duplicate type, unavailable tool, write or unsupported schema fails the whole request.
- Required inputs and the single output can be `String`, `Int`, `Double` or `Bool`. Optional fields, ranges, enums, arrays and nested objects require hand-written intents. Numeric inputs must be finite and integers must fall within ±9,007,199,254,740,991.
- Names start with an ASCII letter and contain at most 128 ASCII letters, digits or underscores. Descriptions never enter generated source. `searchBooks` becomes `ErgonSearchBooksIntent` and `query` becomes `inputQuery`. Adding an earlier field leaves existing property names intact. Treat renaming an action or field as a breaking change to saved shortcuts.
