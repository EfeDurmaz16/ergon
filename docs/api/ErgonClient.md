# ErgonClient API

A Swift client for AI apps and agents that call Mac apps through the catalog.

This page is written by `scripts/render-api-docs.sh` from the doc comments in `Sources/ErgonClient`. Edit those, not this file.

## Effect

```swift
enum Effect
```

- `case read`
- `case write`

## ErgonApp

```swift
struct ErgonApp
```

One app this client may use, from `ergon_apps`.

- `init(id: String, name: String, tools: Int, running: Bool, writes: [String], writesWhenClosed: WritesWhenClosed, installed: Bool = true)`
- `var installed: Bool`  
  False when the app was moved or deleted since it registered. Its calls fail with `appMissing` until the user opens it again from its new place.
- `var name: String`
- `var running: Bool`  
  The app is open now.
- `var tools: Int`  
  How many tools the user allowed.
- `var writes: [String]`  
  The allowed writes, by catalog name.
- `var writesWhenClosed: WritesWhenClosed`

## ErgonCatalogClient

```swift
actor ErgonCatalogClient
```

A connection to `ergon catalog mcp`: every Mac app the user allowed for this client, through
one MCP server over stdio. The contract it follows is docs/clients.md.

- `func apps() async throws -> [ErgonApp]`  
  The apps this client may use, from `ergon_apps`. Starts no app.
- `func call(_ tool: String, arguments: [String : JSONValue] = [:], idempotencyKey: String? = nil) async throws -> ErgonResult`  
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

- `case allowlistUnreadable`
- `case appMissing`
- `case appNotRunning`
- `case appPaused`
- `case approvalTimeout`
- `case appUnreachable`
- `case clientClosed`
- `case commandChanged`
- `case contextChanged`
- `case denied`
- `case duplicate`
- `case effectChanged`
- `init(_ raw: String)`
- `case inputRejected`
- `case launchFailed`
- `case launchTimeout`
- `case strongAuthFailed`
- `case toolFailed`
- `case unknown(String)`
- `case unknownResource`
- `case unknownTool`
- `case unresolved`
- `case unverified`
- `case writePending`

## ErgonResource

```swift
struct ErgonResource
```

One resource, as `resources/list` lists it through the catalog, such as an app's about page.

- `init(uri: String, name: String, title: String? = nil, description: String? = nil, mimeType: String? = nil)`
- `var mimeType: String?`
- `var name: String`
- `var title: String?`
- `var uri: String`  
  `ergon://<app-id>/<path>`. Pass this to `readResource`.

## ErgonResourceContents

```swift
struct ErgonResourceContents
```

One part of a resource that was read.

- `var mimeType: String?`
- `var text: String?`  
  The text, for a text resource such as an about page.
- `var uri: String`

## ErgonResult

```swift
struct ErgonResult
```

A successful call.

- `var structuredContent: JSONValue?`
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
- `var effect: Effect`
- `var inputSchema: JSONValue`
- `var name: String`  
  The catalog name, `<app-id>__<tool>`. Pass this to `call`.
- `var needsApp: Bool`  
  `_meta["dev.ergon/needsApp"]`: only the running app answers this tool. While the app is closed a call fails with `appNotRunning`, also for a read.
- `var outputSchema: JSONValue?`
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
- `var arrayValue: [JSONValue]? { get }`
- `case bool(Bool)`
- `var boolValue: Bool? { get }`
- `init(arrayLiteral elements: JSONValue...)`
- `init(booleanLiteral value: Bool)`
- `init(dictionaryLiteral elements: (String, JSONValue)...)`
- `init(floatLiteral value: Double)`
- `init(integerLiteral value: Int64)`
- `init(nilLiteral: ())`
- `init(stringLiteral value: String)`
- `case integer(Int64)`
- `var intValue: Int? { get }`
- `case null`
- `case number(Double)`
- `case object([String : JSONValue])`
- `var objectValue: [String : JSONValue]? { get }`
- `case string(String)`
- `var stringValue: String? { get }`
- `subscript(key: String) -> JSONValue? { get }`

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
- `var windowSeconds: Int?`

## WritesWhenClosed

```swift
enum WritesWhenClosed
```

What a write does while the app is closed.

- `case fail`  
  The user must open the app first; the write fails with `appNotRunning`.
- `init(_ raw: String)`
- `case none`  
  No write is allowed.
- `case open`  
  The catalog opens the app, then the app asks the user.
- `case run`  
  The app's own server handles the write without a window.
- `case unknown(String)`
