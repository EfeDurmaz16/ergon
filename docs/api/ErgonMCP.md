# ErgonMCP API

The MCP server an app runs, the approval prompt, and the local catalog.

This page is written by `scripts/render-api-docs.sh` from the doc comments in `Sources/ErgonMCP`. Edit those, not this file.

## CallLimits

```swift
struct CallLimits
```

How often clients may call an app's tools.

Each kind of call has a burst and a steady rate. A client may make `burst` calls at once;
after that, one more every `60 / perMinute` seconds. Each client has its own allowance.
All clients together have four times one client's, so a client that reconnects to get a
new allowance soon runs into the app's total. A call over the limit fails with the code
`rate_limited` and `retryAfterSeconds`; it does not run and, for a write, nobody is asked.

- `init(reads: Rate?, writes: Rate?)`  
  Limits with these allowances. Pass nil for a kind of call that is not limited.
- `var reads: Rate?`  
  The allowance for reads. nil means not limited.
- `static let standard: CallLimits`  
  60 reads at once and 10 a second after that; 5 writes at once and one every two seconds. Every write still waits for a person, so the write limit is about how often they are asked.
- `static let unlimited: CallLimits`  
  No limit on reads or writes.
- `var writes: Rate?`  
  The allowance for writes. nil means not limited.

## CallLimits.Rate

```swift
struct Rate
```

The allowance for one kind of call.

- `var burst: Int`  
  How many calls a client may make at once before it has to wait.
- `init(burst: Int, perMinute: Int)`  
  A value below 1 counts as 1.
- `var perMinute: Int`  
  How many calls a minute a client may make after the burst is used.

## CatalogEntry

```swift
struct CatalogEntry
```

One installed app's entry in the per-user Ergon catalog: what `ergon catalog` shows the user
and what `ergon catalog mcp` launches once the user allows the app.

Only the app writes its entry, to `apps/<id>.json` in the catalog directory. Only the user
writes the allowlist, with `ergon catalog allow`. A registered app is not reachable until then.

- `var appPath: String?`  
  The `.app` bundle path, used to open the app when there is no bundle identifier.
- `var bundleID: String?`  
  The app's bundle identifier, when the executable is inside an app bundle. With `socket`, it lets `ergon catalog` open the app for a write when the user allowed that (`--launch`).
- `var command: [String]`  
  The executable and the arguments that start the app's MCP server, `mcp` included.
- `static let currentFormat: Int`  
  The format number this version writes. An entry with another number is skipped.
- `static func directory(environment: [String : String] = ProcessInfo.processInfo.environment, testRun: Bool = TestFolders.isTestRun) throws -> URL`  
  `$ERGON_CATALOG_DIR`, or `~/Library/Application Support/Ergon/Catalog`. A sandboxed app resolves the second inside its container and may not write the first, so it cannot share this catalog; such an app is registered with `ergon catalog register`, which runs `mcp --register` with `ERGON_CATALOG_PRINT=1` and writes the entry the app prints.
- `func encoded() throws -> Data`  
  The bytes of `apps/<id>.json`: sorted, pretty-printed JSON and a newline.
- `var format: Int`  
  The format number of this entry.
- `static func id(for name: String) -> String`  
  Kebab case with no underscores, so `<id>__<tool>` splits at its first `__`. `MaccyTesting` becomes `maccy-testing`, `My App` becomes `my-app`.
- `init(name: String, command: [String], tools: [Tool], bundleID: String? = nil, appPath: String? = nil, socket: String? = nil)`  
  An entry for the current format. The id is made from `name`.
- `var name: String`  
  The server name the app passes to `serveIfRequested`.
- `@discardableResult func register(in directory: URL) throws -> Bool`  
  Writes `apps/<id>.json` when it is missing or differs. Returns true when it wrote.
- `var sdk: String`  
  The Ergon version the app was built with.
- `var socket: String?`  
  The live socket the running app listens on, when the app serves one. Its writes are approved in the open app, so they fail while it is closed.
- `var tools: [Tool]`  
  The tools the app serves.

## CatalogEntry.Tool

```swift
struct Tool
```

One tool of the app, as the catalog lists it.

- `var effect: String`  
  `read` or `write`.
- `init(name: String, effect: String, description: String)`  
  A tool record.
- `var name: String`  
  The app's own name for the tool.

## DeviceOwnerCheck

```swift
struct DeviceOwnerCheck
```

Proof that the device owner is present, asked after the host approves a write whose tool
requires ``DynamicTool/ApprovalPolicy/deviceOwner``.

The default asks LocalAuthentication for `.deviceOwnerAuthentication`: Touch ID, or the
account password. The system draws that prompt, so a process that presses buttons through
Accessibility cannot answer it. Anything that is not a clear yes is a no.

- `init(_ confirm: @escaping @MainActor @Sendable (_ reason: String) async -> Bool)`  
  A custom check, for example in tests. Return true only when the owner proved presence.
- `static let localAuthentication: DeviceOwnerCheck`  
  Touch ID with password fallback. Denies when the device has neither, and when the task is cancelled, for example because the client disconnected.
- `static let unavailable: DeviceOwnerCheck`  
  Denies every write that needs it.

## LiveSocket

```swift
enum LiveSocket
```

The local channel between a running app and its own `<binary> mcp` relay.

The app listens on a Unix-domain socket in a private directory. The `mcp` process an AI client
launches connects to it and copies bytes both ways. Authority stays in the app: the tools, the
approval prompt and the receipt log all live there. The relay never decides anything.

Only a peer with the same user id is served, checked with `getpeereid`. A dropped connection
cancels any write waiting for approval, so it is denied and receipted, never run.

- `static func connect(to path: String) throws -> Int32`  
  Connect to a listening app. Throws if nothing listens there.
- `static func path(for name: String, in base: URL? = nil) throws -> String`  
  `<base>/ergon-<uid>/<name>.sock`, where `base` defaults to the process temporary directory.
- `static func peerUID(_ fd: Int32) -> uid_t?`  
  The effective user id of the process on the other end.
- `static func relay(socket fd: Int32, input: Int32, output: Int32) throws`  
  Copy `input` to `socket` and `socket` to `output` until the app closes the connection or `output` fails. Closing `input` half-closes the socket, which the app treats as a dropped peer. Refuses a socket owned by another user. Blocks the calling thread.

## LiveSocket.Failure

```swift
enum Failure
```

Why a live socket could not be served or reached.

- `case alreadyServing(String)`  
  Another process already serves this socket.
- `case foreignPeer(uid_t)`  
  The peer runs as another user.
- `case pathTooLong(String)`  
  `sun_path` holds 104 bytes including the terminator.
- `case system(String, Int32)`  
  A system call failed: which one, and its `errno`.
- `case unsafeDirectory(String)`  
  The directory is not a private directory owned by this user.

## LiveSocketServer

```swift
@MainActor final class LiveSocketServer
```

The app side of ``LiveSocket``. Serves several clients on the main actor, each with its own
handshake. Reads from different clients interleave. Writes share one lock in ``MCPServer``:
while one waits for the user, a write from any client is refused with `write_pending`.

Reads come off a dispatch source on the main queue and never block, and writes go out on a
private serial queue, so the UI keeps running while a client waits for an answer.

- `@MainActor var clientCount: Int { get }`  
  How many clients are connected now.
- `@MainActor var hasClient: Bool { get }`  
  True while at least one client is connected.
- `@MainActor var isStopped: Bool { get }`  
  True after the server was stopped. A stopped server does not start again.
- `@MainActor var maximumClients: Int`  
  Clients served at once. One more is told why it was refused, then closed.
- `@MainActor let path: String`  
  The path of the socket file.
- `@MainActor func stop()`  
  Stop listening, drop every client and remove the socket file. A write waiting for approval is cancelled, so it is denied.

## MCPCaller

```swift
enum MCPCaller
```

The client a write is being confirmed for, readable from inside `confirmWrite`.

- `static var name: String? { get }`  
  `clientInfo.name` as the client stated it in `initialize`, or nil when it never said. The client chooses this text, so show it as a claim, never as proof of who is asking.

## MCPServer

```swift
@MainActor final class MCPServer
```

The host chooses the tools and owns all write confirmations. One server can answer several
peers, each through its own ``Session``; at most one write waits for a decision at a time.

- `@MainActor var about: String?`  
  What this app is, in a sentence or two, for a model that has never seen it. Setting it turns on one MCP resource, `ergon://<app>/about`, that holds this text and the list of exposed actions with their rules. nil, the default, leaves resources off. Developer text only: never put user data here, because any connected client can read it with nobody asked.
- `@MainActor var approvalTimeout: Duration`  
  How long a write waits for the host's answer, and then for the device owner, before it is denied. This holds even when the host's `confirmWrite` never returns.
- `nonisolated static let correlationField: String`  
  `_meta` key of a call's optional correlation id: one id for every call of one client turn, written into each receipt the call produces, in whichever app it runs.
- `nonisolated static let errorField: String`  
  `_meta` key of a failed call's ``ToolErrorCode``.
- `@MainActor func handle(_ line: String) async -> String?`  
  Pass one JSON-RPC line at a time. Notifications do not produce responses.
- `@MainActor func handle(_ line: String, session: Session) async -> String?`  
  Like ``handle(_:)`` for one of several peers. Give each connection its own session.
- `nonisolated static let idempotencyKeyField: String`  
  `_meta` key of a write call's optional client key. See ``ActionRuntime/stage(named:argumentsJSON:clientKey:)``.
- `@MainActor init(name: String = "ergon", actions: [DynamicTool], exposing reads: Set<String>, allowingWrites writes: Set<String>, receiptsURL: URL, receiptContent: ReceiptContent = .digests, deviceOwner: DeviceOwnerCheck = .localAuthentication, confirmWrite: @escaping @MainActor @Sendable (Approval) async -> Bool) throws`  
  Confirm each staged write out of band. Never take the decision from the MCP peer. `name` is reported as `serverInfo.name`, so a client can tell apps apart.
- `@MainActor convenience init(name: String = "ergon", actions: [DynamicTool], exposing names: Set<String>, receiptsURL: URL, receiptContent: ReceiptContent = .digests) throws`  
  Publish selected reads. Nothing outside `names` can be listed or called. Receipts keep keyed digests of arguments and results unless `receiptContent` is `.full`.
- `@MainActor var limits: CallLimits { get set }`  
  How often clients may call. Set it before serving.
- `@MainActor var maximumWaitingWrites: Int`  
  How many writes may wait. One more is refused with `write_pending`.
- `nonisolated static let needsAppField: String`  
  `_meta` key on a listed tool that only the running app serves: `true`. With the app closed a call to it fails with `app_not_running`. See ``DynamicTool/runningAppOnly()``.
- `nonisolated static let pageField: String`  
  `_meta` key of a paged collection result: `total`, `offset`, `returned` and, when more remain, `nextOffset`. See ``ResultPage``.
- `@MainActor let pendingWrites: PendingWrites`  
  The writes waiting behind the one being decided. See ``PendingWrites``.
- `nonisolated static let sdkVersion: String`  
  The Ergon SDK version, also sent as `_meta["dev.ergon/sdk"]` so tooling can detect mismatches.
- `nonisolated static func serveIfRequested(name: String, actions: @autoclosure () -> [DynamicTool], reads: Set<String>, writes: Set<String> = [], arguments: [String] = CommandLine.arguments, receiptContent: ReceiptContent = .digests, receiptsDirectory: URL? = nil, liveSocket: String? = nil, whenAppIsClosed: LiveFallback = .refuse, prepare: @escaping @MainActor @Sendable () async throws -> Void = {}, registerInCatalog: Bool = true, about: String? = nil, confirmWrite: @escaping @MainActor @Sendable (Approval) async -> Bool = { _ in false })`  
  Serve the selected actions over stdio when the app binary is launched as `<binary> mcp`.
- `@MainActor static func serveOverSocket(name: String, socketName: String? = nil, actions: [DynamicTool], reads: Set<String>, writes: Set<String> = [], receiptContent: ReceiptContent = .digests, receiptsDirectory: URL? = nil, about: String? = nil, confirmWrite: @escaping @MainActor @Sendable (Approval) async -> Bool = { _ in false }) throws -> LiveSocketServer`  
  Build a server with the same rules as `serveIfRequested` and serve it on the socket. The receipt log is the app's own, so receipts from the live socket and from a fallback `mcp` process land in the same directory.
- `@MainActor func serveOverSocket(named socketName: String, in directory: URL? = nil) throws -> LiveSocketServer`  
  Serve this server to the app's own `mcp` relay over a Unix-domain socket.
- `nonisolated static let writeField: String`  
  `_meta` key on a listed write: how it is approved and when a repeat counts as a duplicate.

## MCPServer.ConfigurationError

```swift
enum ConfigurationError
```

Why a set of tools cannot be served. Thrown when the server is made.

- `case invalidSelection`  
  The chosen names are empty, name a tool that does not exist, or list one tool as both a read and a write.
- `case unsupportedTool(String)`  
  The tool cannot be served: its effect does not match how it was listed, its name or input schema is not one a client can use, or its result did not match its output schema. The value is its name.

## MCPServer.LiveFallback

```swift
enum LiveFallback
```

What the `mcp` relay does when the app behind `liveSocket` is not running.

- `case readsOnly`  
  Serve the reads from this process. Writes stay listed, and each call fails with a message that says to open the app, without running anything.
- `case refuse`  
  List every tool, and fail each call with a message that says to open the app.

## MCPServer.Session

```swift
@MainActor final class Session
```

One connected peer: its handshake, its name and whether it still sends.

- `@MainActor var clientName: String? { get }`  
  `clientInfo.name` from the peer's `initialize`, exactly as the peer stated it.
- `@MainActor init()`  
  A peer that has not said hello yet.

## PendingWrites

```swift
@MainActor final class PendingWrites
```

The other writes waiting behind the one the app is asking about, readable from inside
`confirmWrite` as ``current``. A prompt can show ``waiting`` and offer ``denyAll()``.

- `@MainActor var changed: (@MainActor () -> Void)?`  
  Called when ``waiting`` changes, so an open prompt can show the new number.
- `@MainActor static var current: PendingWrites? { get }`  
  The line of the server whose write is being confirmed in this task.
- `@MainActor func denyAll()`  
  Deny the write being asked about and every write waiting behind it. None of them runs, and the waiting ones are never shown. Requests that arrive later are asked as usual.
- `@MainActor var expired: Bool`  
  True once the request being asked about has run out of time. A prompt with its own timer sets it before it answers `false`, so the server records "expired" and not "denied"; the server sets it when its own timer ends first, so the prompt can tell the person.
- `@MainActor var waiting: Int { get set }`  
  Requests waiting their turn, not counting the one being asked about.

## PreviewText

```swift
enum PreviewText
```

Text for the approval prompt, with every character that can hide or reorder what the user reads
shown as a visible `\u{...}` escape.

Arguments come from the AI client. A right-to-left override, a zero-width space or another
invisible format or control character can make the prompt show something other than what will
run, so the prompt never renders one. Newlines and tabs stay as they are.

- `static func visible(_ text: String) -> String`  
  `text` with every invisible or reordering character written as a visible `\u{...}` escape.

## ToolErrorCode

```swift
enum ToolErrorCode
```

Stable codes for a failed `tools/call`, sent as `_meta["dev.ergon/error"].code` next to
`isError: true`. The text in `content` is for people and models and may change; the code is
for client code and will not. A tool's own ``ToolRefusal`` can add codes beyond these.

- `case accessOff`  
  The user turned AI access, or this tool, off in the app's settings. Do not retry; the text says where the switch is.
- `case appNotRunning`  
  The app is closed, and this call needs it open.
- `case approvalTimeout`  
  Nobody answered the prompt in time, so the write was denied.
- `case clientClosed`  
  The client closed its input before the write started.
- `case contextChanged`  
  The user approved, but the app's state changed meanwhile, so nothing ran.
- `case denied`  
  The user said no, or the client went away while the prompt was open.
- `case duplicate`  
  The same write already ran. It was not run again.
- `case inputRejected`  
  The arguments do not match the schema, or the tool's own check refused them.
- `case paused`  
  The user paused AI access to the app. Do not retry until they resume it.
- `case rateLimited`  
  Too many calls in a short time. Retry after `retryAfterSeconds`.
- `case strongAuthFailed`  
  The user approved in the app, but Touch ID or the password did not succeed.
- `case toolFailed`  
  The tool ran and failed. By contract it changed nothing.
- `case unresolved`  
  An earlier run of the same write never recorded how it ended. Check the app.
- `case unverified`  
  The outcome could not be recorded or read back. Check the app before retrying.
- `case writePending`  
  Another write is waiting for a decision. Retry after it is decided.

## WriteAlert

```swift
enum WriteAlert
```

The app's own approval prompt for a staged write: an `NSAlert` sheet on the app's window, or a
standalone panel when the app has no visible window, as a menu bar app often has none.

Pass it as `confirmWrite`. Deny is the default button and Escape denies. Approve has no key
equivalent and never takes keyboard focus, so only a deliberate click approves. If the task is
cancelled, for example because the client disconnected, the prompt closes and the answer is deny.
A prompt nobody answers closes as deny after `timeout`.

    confirmWrite: { approval in
        await WriteAlert.confirm(approval, attachedTo: NSApp.mainWindow)
    }

- `static func appName(info: [String : Any] = Bundle.main.infoDictionary ?? [:], process: String = ProcessInfo.processInfo.processName) -> String`  
  The name the person knows this app by: its display name, else its bundle name, else the name of the process. Invisible characters are escaped and it is at most 60 characters.
- `@MainActor static func confirm(_ approval: Approval, attachedTo window: NSWindow?, requester: String = WriteAlert.requester(), timeout: Duration = .seconds(300)) async -> Bool`  
  Asks the user to approve one write, as a sheet on `window` or a panel when there is none. Returns true only for a yes. No answer within `timeout`, a cancelled task, or no running application all count as no.
- `static func requester(named name: String? = MCPCaller.name) -> String`  
  Who the prompt says is asking. With several clients connected, the user should see which one this is: the name the client gave in `initialize`, shown as its own claim, with invisible characters escaped and at most 40 characters. "An AI client" when it gave none.

## Added to other types

- On `View` (SwiftUICore): `@MainActor func ergonLive(_ model: AnyObject) -> some View`  
  Says that this view's window shows `model`, so an action bound with `ergon add --receiver current` runs on the model of the window the user is working in.
- On `View` (SwiftUICore): `@MainActor func ergonLive<Value>(_ value: Binding<Value>) -> some View`  
  Says that this view's window edits `value`, such as the `FileDocument` struct of a `DocumentGroup` scene. A struct cannot be found again, so the window attaches a box around the binding and an action bound with `ergon add --receiver current` reads and writes through it.
