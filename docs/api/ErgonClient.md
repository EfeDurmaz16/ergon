# ErgonClient API

A Swift client for AI apps and agents that call Mac apps through the catalog.

This page is written by `scripts/render-api-docs.sh` from the doc comments in `Sources/ErgonClient`. Edit those, not this file.

## Effect

```swift
enum Effect
```

Whether a tool only reads or also changes something.

- `case read`  
  The tool returns data and changes nothing.
- `case write`  
  The tool changes something, so the app asks the user first.

## ErgonApp

```swift
struct ErgonApp
```

One app this client may use, from `ergon_apps`.

- `init(id: String, name: String, tools: Int, running: Bool, writes: [String], writesWhenClosed: WritesWhenClosed, installed: Bool = true)`  
  An app with these values, for tests and previews. The client makes them from `ergon_apps`.
- `var installed: Bool`  
  False when the app was moved or deleted since it registered. Its calls fail with `appMissing` until the user opens it again from its new place.
- `var name: String`  
  The name the user knows the app by.
- `var running: Bool`  
  The app is open now.
- `var tools: Int`  
  How many tools the user allowed.
- `var writes: [String]`  
  The allowed writes, by catalog name.
- `var writesWhenClosed: WritesWhenClosed`  
  What a write does while the app is closed.

## ErgonCatalogClient

```swift
actor ErgonCatalogClient
```

A connection to `ergon catalog mcp`: every Mac app the user allowed for this client, through
one MCP server over stdio. The contract it follows is docs/clients.md.

- `func apps() async throws -> [ErgonApp]`  
  The apps this client may use, from `ergon_apps`. Starts no app.
- `func call(_ tool: String, arguments: [String : JSONValue] = [:], idempotencyKey: String? = nil, correlationId: String? = nil) async throws -> ErgonResult`  
  Calls a tool by its catalog name. A write waits until the user decides in the app.
- `func close() async`  
  Closes the catalog's input and waits a moment for it to exit.
- `static func connect(command: URL? = nil, environment: [String : String]? = nil, clientName: String, clientVersion: String = "1", timeout: Duration = .seconds(600)) async throws -> ErgonCatalogClient`  
  Starts `<command> catalog mcp` and runs `initialize`.
- `nonisolated let listChanges: AsyncStream<Void>`  
  One element per `notifications/tools/list_changed`: list again with `tools()` or `apps()`. Finishes when the client closes or the catalog exits.
- `func readResource(_ uri: String) async throws -> [ErgonResourceContents]`  
  Reads one resource by its catalog address. - Throws: `ErgonClientError.refused` with `unknownResource`, `appMissing` or `appUnreachable`.
- `func resources() async throws -> [ErgonResource]`  
  The resources of the apps this client may use, such as each app's about page. Starts each allowed app's server, as `tools()` does, and never opens an app.
- `func tools() async throws -> [ErgonTool]`  
  The allowed app tools, without `ergon_apps`.

## ErgonClientError

```swift
enum ErgonClientError
```

Why a call failed.

- `case failed(message: String)`  
  `isError` with no code. The text says why.
- `case protocolError(code: Int, message: String)`  
  A JSON-RPC error with no Ergon code.
- `case refused(ErgonErrorCode, message: String, details: JSONValue?)`  
  A refusal with a code, from the app or from the catalog. `details` is the whole `dev.ergon/error` object, such as `windowSeconds` for a duplicate.
- `case transport(String)`  
  The catalog process could not start, exited, or did not answer in time.

## ErgonErrorCode

```swift
enum ErgonErrorCode
```

The documented codes (docs/mcp.md "What a client can rely on", docs/local-catalog.md
"Error codes"). Any other code is `.unknown`, so a new code never breaks a client.

- `case accessOff`  
  The user turned AI access to this app off in its settings.
- `case allowlistUnreadable`  
  The catalog's allowlist is damaged or has another format, so nothing is served.
- `case appMissing`  
  The registered executable is gone: the app was moved or deleted.
- `case appNotRunning`  
  The app is closed and this call needs it open.
- `case appPaused`  
  This client's grant for the app is paused. The app is not started.
- `case approvalTimeout`  
  Nobody answered the prompt in time.
- `case appUnreachable`  
  The app's server did not answer or exited. For a write, check the app: it may have run.
- `case clientClosed`  
  The client closed its input before the write started.
- `case commandChanged`  
  This client's grant is for another command: the app moved, or another copy registered.
- `case contextChanged`  
  Approved, but the app's state changed meanwhile. Nothing was written.
- `case denied`  
  The user said no, or the client went away while the prompt was open.
- `case duplicate`  
  The same write already ran. `details` has `windowSeconds` when a time window applies.
- `case effectChanged`  
  The tool was allowed as a read and is now a write, or the reverse.
- `init(_ raw: String)`  
  The code for a string as it is sent, such as `app_not_running`.
- `case inputRejected`  
  The arguments do not match the schema, or the app's own check refused them.
- `case launchFailed`  
  The catalog tried to open the app and could not.
- `case launchTimeout`  
  The catalog opened the app and it was not ready in time.
- `case paused`  
  The user paused AI access to the app. Tools stay listed; calls fail until resumed.
- `case rateLimited`  
  Too many calls in a short time. `details` has `retryAfterSeconds`.
- `case strongAuthFailed`  
  Approved in the app, but Touch ID or the password did not succeed.
- `case toolFailed`  
  The tool ran and failed. By contract it changed nothing.
- `case unknown(String)`  
  A code this version does not know, kept as it was sent.
- `case unknownApp`  
  `unknown_app`: `ergon_activate` named an app this client may not use.
- `case unknownResource`  
  A resource address this client cannot reach.
- `case unknownTool`  
  The tool is not registered, or not allowed for this client.
- `case unresolved`  
  An earlier run of the same write never recorded how it ended. Check the app before trying again.
- `case unverified`  
  The outcome could not be recorded or read back. Check the app before trying again.
- `case writePending`  
  Too many other writes are waiting for a decision. Try again after they are decided.

## ErgonResource

```swift
struct ErgonResource
```

One resource, as `resources/list` lists it through the catalog, such as an app's about page.

- `init(uri: String, name: String, title: String? = nil, description: String? = nil, mimeType: String? = nil)`  
  A resource with these values, for tests. The client makes them from the resource list.
- `var mimeType: String?`  
  The media type, such as `text/markdown`.
- `var name: String`  
  A short name for the resource.
- `var title: String?`  
  A title for a person to read, when the app gives one.
- `var uri: String`  
  `ergon://<app-id>/<path>`. Pass this to `readResource`.

## ErgonResourceContents

```swift
struct ErgonResourceContents
```

One part of a resource that was read.

- `var mimeType: String?`  
  The media type of this part.
- `var text: String?`  
  The text, for a text resource such as an about page.
- `var uri: String`  
  The address that was read.

## ErgonResult

```swift
struct ErgonResult
```

A successful call.

- `var structuredContent: JSONValue?`  
  The whole structured result, as the tool sent it.
- `var text: String`  
  The text content, joined with newlines.
- `var value: JSONValue?`  
  `structuredContent["value"]`, where tools put their result.

## ErgonTool

```swift
struct ErgonTool
```

One app tool, as `tools/list` lists it through the catalog.

- `var appID: String`  
  The app the tool belongs to.
- `var effect: Effect`  
  Whether the tool only reads or also changes something.
- `var inputSchema: JSONValue`  
  The JSON Schema of the arguments.
- `var name: String`  
  The catalog name, `<app-id>__<tool>`. Pass this to `call`.
- `var needsApp: Bool`  
  `_meta["dev.ergon/needsApp"]`: only the running app answers this tool. While the app is closed a call fails with `appNotRunning`, also for a read.
- `var outputSchema: JSONValue?`  
  The JSON Schema of the result, when the tool declares one.
- `var toolName: String`  
  The app's own name for the tool.
- `var writeRules: WriteRules?`  
  Set for a write that declares its rules.

## JSONValue

```swift
enum JSONValue
```

A JSON value, for tool arguments, schemas and results.

- `case array([JSONValue])`  
  An array.
- `var arrayValue: [JSONValue]? { get }`  
  The elements, or nil when this is not an array.
- `case bool(Bool)`  
  `true` or `false`.
- `var boolValue: Bool? { get }`  
  The boolean, or nil when this is not a boolean.
- `case integer(Int64)`  
  A number with no fraction that fits in 64 bits.
- `var intValue: Int? { get }`  
  The whole number, or nil when this is not a number or has a fraction.
- `case null`  
  JSON `null`.
- `case number(Double)`  
  Any other number.
- `case object([String : JSONValue])`  
  An object. The order of its keys is not kept.
- `var objectValue: [String : JSONValue]? { get }`  
  The keys and values, or nil when this is not an object.
- `case string(String)`  
  A string.
- `var stringValue: String? { get }`  
  The string, or nil when this is not a string.
- `subscript(key: String) -> JSONValue? { get }`  
  The value for a key of an object. nil for a missing key and for a value that is not an object.

## WriteRules

```swift
struct WriteRules
```

`_meta["dev.ergon/write"]` of a write tool: how the app treats repeats and approval.

- `var approval: String?`  
  `prompt`, or `deviceOwner` when Touch ID or the password follows the prompt.
- `var clientKey: Bool`  
  The write accepts an idempotency key.
- `var duplicates: String?`  
  `window`, `exactlyOnce` or `repeatable`.
- `init(approval: String? = nil, duplicates: String? = nil, windowSeconds: Int? = nil, clientKey: Bool = false)`  
  Rules with these values, for tests. The client reads them from the tool list.
- `var windowSeconds: Int?`  
  For `window`: how long, in seconds, the same write counts as a repeat.

## WritesWhenClosed

```swift
enum WritesWhenClosed
```

What a write does while the app is closed.

- `case fail`  
  The user must open the app first; the write fails with `appNotRunning`.
- `init(_ raw: String)`  
  The value for a string as it is sent.
- `case none`  
  No write is allowed.
- `case open`  
  The catalog opens the app, then the app asks the user.
- `case run`  
  The app's own server handles the write without a window.
- `case unknown(String)`  
  A value this version does not know, kept as it was sent.
