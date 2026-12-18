# ErgonMCP API

The MCP server an app runs, the approval prompt, and the local catalog.

This page is written by `scripts/render-api-docs.sh` from the doc comments in `Sources/ErgonMCP`. Edit those, not this file.

## AccessSettings

```swift
struct AccessSettings
```

- `func allows(_ action: String) -> Bool`
- `static func directory(for name: String, override: URL? = nil, environment: [String : String] = ProcessInfo.processInfo.environment, testRun: Bool = TestFolders.isTestRun) -> URL`
- `var disabledActions: Set<String>`
- `var enabled: Bool`
- `static let fileName: String`
- `init(enabled: Bool = true, disabledActions: Set<String> = [])`
- `static func load(from directory: URL) -> AccessSettings`
- `func save(to directory: URL) throws`

## ActionInput

```swift
protocol ActionInput : ActionOutput
```

- `static var actionInputSchema: ErgonSchema { get }`
- `static func decodeActionInput(_ value: JSONValue) -> Self?`

## ActionInputs

```swift
struct ActionInputs
```

- `let arguments: ToolArguments`
- `func decoded<T>(_ name: String, as type: T.Type = T.self) throws -> T where T : Decodable`
- `func decodedIfPresent<T>(_ name: String, as type: T.Type = T.self) throws -> T? where T : Decodable`
- `func optional<T>(_ name: String) throws -> T? where T : ActionInput`
- `func required<T>(_ name: String) throws -> T where T : ActionInput`

## ActionOutput

```swift
protocol ActionOutput : Encodable, Sendable
```

- `static var actionOutputSchema: JSONValue { get }`

## ActionOutputObject

```swift
protocol ActionOutputObject : ActionOutput
```

- `static var actionOutputFields: [OutputField] { get }`
- `static var actionOutputSchema: JSONValue { get }`

## ActionPoint

```swift
struct ActionPoint
```

- `var value: CGPoint { get }`
- `let x: Double`
- `let y: Double`

## ActionPreview

```swift
struct ActionPreview
```

- `static func changes<Value>(_ title: String, from before: Value, to after: Value, name: String? = nil, limit: Int = 60) -> ActionPreview`
- `@MainActor static func changes(_ title: String, in object: Any?, limit: Int = 60, by action: () throws -> Void) -> ActionPreview`
- `var detail: String`
- `init(title: String, detail: String)`
- `@MainActor static func selection(_ title: String, of object: Any?, limit: Int = 2000) -> ActionPreview`
- `var title: String`

## ActionRange

```swift
struct ActionRange
```

- `let length: Int`
- `let location: Int`
- `var value: NSRange { get }`

## ActionRect

```swift
struct ActionRect
```

- `let origin: ActionPoint`
- `let size: ActionSize`
- `var value: CGRect { get }`

## ActionRuntime

```swift
@MainActor final class ActionRuntime
```

- `@MainActor let actions: [ActionRuntime.Action]`
- `@discardableResult @MainActor func approve(_ id: UUID) async throws -> Receipt`
- `@MainActor func approveReturningOutput(_ id: UUID) async throws -> (receipt: Receipt, output: String?)`
- `@discardableResult @MainActor func deny(_ id: UUID) async throws -> Receipt`
- `@MainActor static func describe(_ tools: [DynamicTool]) throws -> [ActionRuntime.Action]`
- `@MainActor convenience init(actions tools: [DynamicTool], receiptsURL: URL, content: ReceiptContent = .full) throws`
- `@MainActor func invoke(named name: String, argumentsJSON: String) async throws -> String`
- `@MainActor var pendingApprovals: [Approval] { get }`
- `@MainActor func receipts() async -> [Receipt]`
- `@MainActor let receiptsURL: URL`
- `@MainActor func stage(named name: String, argumentsJSON: String) async throws -> Approval`
- `@MainActor func stage(named name: String, argumentsJSON: String, clientKey: String?) async throws -> Approval`

## ActionRuntime.Action

```swift
struct Action
```

- `let approval: DynamicTool.ApprovalPolicy`
- `let duplicates: DynamicTool.DuplicatePolicy`
- `let effect: DynamicTool.Effect`
- `let inputSchema: JSONValue`
- `let name: String`
- `let needsRunningApp: Bool`
- `let outputSchema: JSONValue?`

## ActionRuntime.ConfigurationError

```swift
enum ConfigurationError
```

- `case duplicateAction(String)`
- `case invalidName(String)`
- `case invalidSchema(String)`
- `case unsupportedEffect(String)`

## ActionRuntime.InvocationError

```swift
enum InvocationError
```

- `case alreadyCompleted(String)`
- `case invalidArguments(String)`
- `case notARead(String)`
- `case notAWrite(String)`
- `case unknownAction(String)`
- `case unresolved(String)`

## ActionSize

```swift
struct ActionSize
```

- `let height: Double`
- `var value: CGSize { get }`
- `let width: Double`

## ActionValue

```swift
enum ActionValue
```

- `static func date(_ text: String) -> Date?`
- `static func text(_ date: Date) -> String`
- `static func text(_ url: URL) -> String`
- `static func url(_ text: String) -> URL?`

## AIPause

```swift
enum AIPause
```

- `static let fileName: String`
- `static func isPaused(app name: String, receiptsDirectory: URL? = nil) -> Bool`
- `static func isPaused(in directory: URL) -> Bool`
- `static func set(_ paused: Bool, app name: String, receiptsDirectory: URL? = nil) throws`
- `static func set(_ paused: Bool, in directory: URL) throws`

## AppHook

```swift
struct AppHook
```

- `let found: Bool`
- `init(kind: AppHook.Kind, name: String, found: Bool)`
- `let kind: AppHook.Kind`
- `let name: String`

## AppHook.Kind

```swift
enum Kind
```

- `case check`
- `case preview`
- `case receiver`

## AppIntentAdapter

```swift
enum AppIntentAdapter
```

- `static func approvalRequired<I, Input>(_ type: I.Type, name: String, description: String, argument: String, preview: @escaping @Sendable (Input) -> ActionPreview, authorize: @escaping @Sendable (Input) async -> Bool, bind: @escaping @Sendable (inout I, Input) throws -> Void) throws -> DynamicTool where I : AppIntent, Input : ActionInput, I.PerformResult : ReturnsValue, I.PerformResult.Value == String`
- `static func approvalRequired<I, Input>(_ type: I.Type, name: String, description: String, argument: String, preview: @escaping @Sendable (Input) -> ActionPreview, authorize: @escaping @Sendable (Input) async -> Bool, bind: @escaping @Sendable (inout I, Input) throws -> Void, summary: @escaping @Sendable (I.PerformResult.Value) -> String) throws -> DynamicTool where I : AppIntent, Input : ActionInput, I.PerformResult : ReturnsValue`
- `static func entities<E>(_ type: E.Type, ids: [String], argument: String) async throws -> [E] where E : AppEntity`
- `static func entity<E>(_ type: E.Type, id: String, argument: String) async throws -> E where E : AppEntity`
- `static func identifier<E>(of entity: E) -> String where E : AppEntity`
- `static func offered<P, Value>(_ value: Value, by provider: P, argument: String) async throws where P : DynamicOptionsProvider, Value : Equatable, Value : Sendable`
- `static func read<I, Input>(_ type: I.Type, name: String, description: String, argument: String, authorize: @escaping @Sendable (Input) async -> Bool, bind: @escaping @Sendable (inout I, Input) throws -> Void) throws -> DynamicTool where I : AppIntent, Input : ActionInput, I.PerformResult : ReturnsValue, I.PerformResult.Value : ActionOutput`
- `static func read<I, Input, Output>(_ type: I.Type, name: String, description: String, argument: String, authorize: @escaping @Sendable (Input) async -> Bool, bind: @escaping @Sendable (inout I, Input) throws -> Void, map: @escaping @Sendable (I.PerformResult.Value) throws -> Output) throws -> DynamicTool where I : AppIntent, Input : ActionInput, Output : ActionOutput, I.PerformResult : ReturnsValue`
- `static func read<I>(_ type: I.Type, name: String, description: String, authorize: @escaping @Sendable () async -> Bool) throws -> DynamicTool where I : AppIntent, I.PerformResult : ReturnsValue, I.PerformResult.Value : ActionOutput`
- `static func read<I, Output>(_ type: I.Type, name: String, description: String, authorize: @escaping @Sendable () async -> Bool, map: @escaping @Sendable (I.PerformResult.Value) throws -> Output) throws -> DynamicTool where I : AppIntent, Output : ActionOutput, I.PerformResult : ReturnsValue`
- `static func runsDirectly<I>(_ type: I.Type) -> Bool where I : AppIntent`

## Approval

```swift
struct Approval
```

- `let argumentsJSON: String`
- `let idempotencyKey: String`
- `let intent: String`
- `let isReversible: Bool`
- `let preview: ActionPreview`
- `let toolName: String`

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
- `var reads: Rate?`  
  nil means not limited.
- `static let standard: CallLimits`  
  60 reads at once and 10 a second after that; 5 writes at once and one every two seconds. Every write still waits for a person, so the write limit is about how often they are asked.
- `static let unlimited: CallLimits`
- `var writes: Rate?`

## CallLimits.Rate

```swift
struct Rate
```

- `var burst: Int`
- `init(burst: Int, perMinute: Int)`
- `var perMinute: Int`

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
- `static func directory(environment: [String : String] = ProcessInfo.processInfo.environment, testRun: Bool = TestFolders.isTestRun) throws -> URL`  
  `$ERGON_CATALOG_DIR`, or `~/Library/Application Support/Ergon/Catalog`. A sandboxed app resolves the second inside its container and may not write the first, so it cannot share this catalog; such an app is registered with `ergon catalog register`, which runs `mcp --register` with `ERGON_CATALOG_PRINT=1` and writes the entry the app prints.
- `func encoded() throws -> Data`  
  The bytes of `apps/<id>.json`: sorted, pretty-printed JSON and a newline.
- `var format: Int`
- `static func id(for name: String) -> String`  
  Kebab case with no underscores, so `<id>__<tool>` splits at its first `__`. `MaccyTesting` becomes `maccy-testing`, `My App` becomes `my-app`.
- `init(name: String, command: [String], tools: [Tool], bundleID: String? = nil, appPath: String? = nil, socket: String? = nil)`
- `var name: String`  
  The server name the app passes to `serveIfRequested`.
- `@discardableResult func register(in directory: URL) throws -> Bool`  
  Writes `apps/<id>.json` when it is missing or differs. Returns true when it wrote.
- `var sdk: String`
- `var socket: String?`  
  The live socket the running app listens on, when the app serves one. Its writes are approved in the open app, so they fail while it is closed.
- `var tools: [Tool]`

## CatalogEntry.Tool

```swift
struct Tool
```

- `var effect: String`  
  `read` or `write`.
- `init(name: String, effect: String, description: String)`
- `var name: String`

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

## DynamicTool

```swift
struct DynamicTool
```

- `var approval: DynamicTool.ApprovalPolicy { get }`
- `static func approvalRequired<Input, Output>(_ name: String, description: String, argument: String, preview: @escaping @Sendable (Input) -> ActionPreview, run: @escaping @Sendable (Input) async throws -> Output) -> DynamicTool where Input : ActionInput, Output : ActionOutput`
- `static func approvalRequired<A, B, Output>(_ name: String, description: String, arguments: (String, String), preview: @escaping @Sendable (A, B) -> ActionPreview, run: @escaping @Sendable (A, B) async throws -> Output) -> DynamicTool where A : ActionInput, B : ActionInput, Output : ActionOutput`
- `static func approvalRequired<Output>(_ name: String, description: String, inputs: [SchemaProperty], preview: @escaping @Sendable (ActionInputs) -> ActionPreview, run: @escaping @Sendable (ActionInputs) async throws -> Output) -> DynamicTool where Output : ActionOutput`
- `static func approvalRequired<Output>(_ name: String, description: String, preview: @escaping @Sendable () -> ActionPreview, run: @escaping @Sendable () async throws -> Output) -> DynamicTool where Output : ActionOutput`
- `let arguments: [SchemaProperty]`
- `func checked(_ check: @escaping @Sendable (ActionInputs) async throws -> Void) -> DynamicTool`
- `var duplicates: DynamicTool.DuplicatePolicy { get }`
- `func duplicates(within seconds: TimeInterval) -> DynamicTool`
- `let effect: DynamicTool.Effect`
- `func enabledLikeItsMenuItem(_ selector: String, title: String, of receiver: @escaping @MainActor @Sendable () throws -> AnyObject?) -> DynamicTool`
- `func exactlyOnce() -> DynamicTool`
- `func hook(_ kind: AppHook.Kind, _ name: String, found: Bool) -> DynamicTool`
- `var hooks: [AppHook] { get }`
- `init(name: String, description: String, arguments: [SchemaProperty], effect: DynamicTool.Effect, preview: (@Sendable (ToolArguments) -> ActionPreview)? = nil, run: @escaping @Sendable (ToolArguments) async throws -> String, undo: (@Sendable (ToolArguments) async throws -> String)? = nil)`
- `func limited(_ limits: [String : InputLimits]) throws -> DynamicTool`
- `static func liveContext(_ name: String, description: String, limit: Int = 2000, of receiver: @escaping @MainActor @Sendable () throws -> Any?) -> DynamicTool`
- `static func menuCommand(_ name: String, description: String, action: String, title: String) -> DynamicTool`
- `static func menuCommand(_ name: String, description: String, path: [String]) -> DynamicTool`
- `let name: String`
- `var needsRunningApp: Bool { get }`
- `let outputSchema: JSONValue?`
- `func pinned(to current: @escaping @MainActor @Sendable () throws -> ErgonContextToken?) -> DynamicTool`
- `func pinnedToReceiver(_ receiver: @escaping @MainActor @Sendable () throws -> Any?) -> DynamicTool`
- `static func read<Input, Output>(_ name: String, description: String, argument: String, run: @escaping @Sendable (Input) async throws -> Output) -> DynamicTool where Input : ActionInput, Output : ActionOutput`
- `static func read<A, B, Output>(_ name: String, description: String, arguments: (String, String), run: @escaping @Sendable (A, B) async throws -> Output) -> DynamicTool where A : ActionInput, B : ActionInput, Output : ActionOutput`
- `static func read<Output>(_ name: String, description: String, inputs: [SchemaProperty], run: @escaping @Sendable (ActionInputs) async throws -> Output) -> DynamicTool where Output : ActionOutput`
- `static func read<Output>(_ name: String, description: String, run: @escaping @Sendable () async throws -> Output) -> DynamicTool where Output : ActionOutput`
- `func registersUndo(as actionName: String, on receiver: @escaping @MainActor @Sendable () throws -> Any?) -> DynamicTool`
- `func repeatable() -> DynamicTool`
- `func requiringDeviceOwner() -> DynamicTool`
- `func runningAppOnly() -> DynamicTool`
- `var schema: ErgonSchema { get }`

## DynamicTool.ApprovalPolicy

```swift
enum ApprovalPolicy
```

- `case deviceOwner`
- `case prompt`

## DynamicTool.DuplicatePolicy

```swift
enum DuplicatePolicy
```

- `static let defaultWindow: TimeInterval`
- `case exactlyOnce`
- `case repeatable`
- `case within(TimeInterval)`

## DynamicTool.Effect

```swift
enum Effect
```

- `case irreversible`
- `case read`
- `case reversible`

## ErgonContextChanged

```swift
struct ErgonContextChanged
```

- `static func between(_ pinned: ErgonContextToken, and current: ErgonContextToken?) -> ErgonContextChanged?`
- `let cause: ErgonContextChanged.Cause`
- `var code: String { get }`
- `static let code: String`
- `init(_ cause: ErgonContextChanged.Cause)`
- `var reason: String { get }`

## ErgonContextChanged.Cause

```swift
enum Cause
```

- `case closed`
- `case content`
- `case document`
- `case object`
- `case read`
- `case selection`
- `case window`

## ErgonContextProviding

```swift
protocol ErgonContextProviding
```

- `@MainActor func contextToken() -> ErgonContextToken?`

## ErgonContextToken

```swift
struct ErgonContextToken
```

- `var digest: String { get }`
- `var document: String`
- `init(object: String, document: String, window: String? = nil, version: String, selection: [ErgonContextToken.Selection] = [], items: [String] = [])`
- `var items: [String]`
- `var object: String`
- `static func receiver(_ object: Any?) -> ErgonContextToken?`
- `var selection: [ErgonContextToken.Selection]`
- `static func selection<Content>(in object: AnyObject, selected: some Sequence<String>, content: Content) -> ErgonContextToken where Content : Hashable`
- `@MainActor static func selection(of object: Any?) -> ErgonContextToken?`
- `var version: String`
- `static func version(ofText text: String) -> String`
- `var window: String?`

## ErgonContextToken.Selection

```swift
struct Selection
```

- `init(location: Int, length: Int)`
- `var length: Int`
- `var location: Int`

## ErgonError

```swift
enum ErgonError
```

- `case contextOverflow`
- `case corruptReceiptLog(String)`
- `case generation(String)`
- `case guardrailRefusal`
- `case modelUnavailable(ErgonUnavailableReason)`
- `case receiptKeyUnusable(String)`
- `case receiptLogInUse(String)`
- `case unknownApproval`
- `case unresolvedExecution(idempotencyKey: String)`
- `case unsupportedLanguage`

## ErgonLiveContext

```swift
struct ErgonLiveContext
```

- `static var actionOutputFields: [OutputField] { get }`
- `static let argument: String`
- `let context: String`
- `let document: String`
- `let excerpt: String`
- `init(document: String, excerpt: String, truncated: Bool, context: String)`
- `let truncated: Bool`

## ErgonLiveObject

```swift
@MainActor enum ErgonLiveObject
```

- `@MainActor static func attach(_ object: AnyObject, to window: NSWindow)`
- `@MainActor static func current<T>(_ type: T.Type = T.self) -> T?`
- `@MainActor static func detach(_ object: AnyObject, from window: NSWindow? = nil)`
- `@MainActor static func name(of object: Any?) -> String?`
- `@discardableResult @MainActor static func replace(_ range: NSRange, in textView: NSTextView, with string: String, actionName: String? = nil) -> Bool`
- `@MainActor static func tableView(for object: Any) -> NSTableView?`
- `@MainActor static func textView(for object: Any) -> NSTextView?`

## ErgonLiveValue

```swift
@MainActor final class ErgonLiveValue<Value>
```

- `@MainActor init(get: @escaping () -> Value, set: @escaping (Value) -> Void)`
- `@MainActor func rebind(get: @escaping () -> Value, set: @escaping (Value) -> Void)`
- `@MainActor var value: Value { get set }`

## ErgonLocalization

```swift
enum ErgonLocalization
```

- `nonisolated static let $scoped: TaskLocal<String?>`
- `static var current: String { get }`
- `static var isLoaded: Bool { get }`
- `static var language: String? { get set }`
- `static let languages: [String]`
- `static var scoped: String? { get }`

## ErgonMenuCommand

```swift
@MainActor struct ErgonMenuCommand
```

- `@MainActor static func find(_ path: [String], in mainMenu: NSMenu? = nil, windows: [NSWindow]? = nil) throws -> ErgonMenuCommand`
- `@MainActor static func find(action: String, title: String, in mainMenu: NSMenu? = nil, windows: [NSWindow]? = nil) throws -> ErgonMenuCommand`
- `@MainActor let isEnabled: Bool`
- `@MainActor let item: NSMenuItem`
- `@MainActor var name: String { get }`
- `nonisolated static func name(_ path: [String]) -> String`
- `@MainActor func perform() throws`
- `@MainActor let target: AnyObject?`
- `@MainActor let window: NSWindow?`

## ErgonMenuUnavailable

```swift
struct ErgonMenuUnavailable
```

- `let cause: ErgonMenuUnavailable.Cause`
- `var code: String { get }`
- `let command: String`
- `var reason: String { get }`

## ErgonMenuUnavailable.Cause

```swift
enum Cause
```

- `case ambiguous`
- `case disabled`
- `case missing`
- `case needsFocus`
- `case notACommand`

## ErgonPinnedContext

```swift
enum ErgonPinnedContext
```

- `static var token: ErgonContextToken? { get }`
- `@MainActor static func verify() throws`

## ErgonSchema

```swift
indirect enum ErgonSchema
```

- `case array(of: ErgonSchema)`
- `case boolean`
- `case formatted(StringFormat)`
- `case integer(minimum: Int?, maximum: Int?)`
- `case number(minimum: Double?, maximum: Double?)`
- `case object(name: String, properties: [SchemaProperty])`
- `case string(oneOf: [String])`

## ErgonUnavailableReason

```swift
enum ErgonUnavailableReason
```

- `case appleIntelligenceNotEnabled`
- `case deviceNotEligible`
- `case modelNotReady`
- `case unknown`

## ErgonUndoStep

```swift
@MainActor final class ErgonUndoStep
```

- `@discardableResult @MainActor func finish() -> ErgonUndoStep.Outcome?`
- `@MainActor init(_ actionName: String, tool: String, on object: Any?)`
- `@MainActor static func note(for object: Any?, tool: String, actionName: String) -> String`
- `@MainActor static func undoManager(for object: Any?) -> UndoManager?`

## ErgonUndoStep.Outcome

```swift
enum Outcome
```

- `case nothing`
- `case registered`

## InputLimits

```swift
struct InputLimits
```

- `var allowed: [String]?`
- `init(minimum: Double? = nil, maximum: Double? = nil, minLength: Int? = nil, maxLength: Int? = nil, maxItems: Int? = nil, allowed: [String]? = nil)`
- `var isEmpty: Bool { get }`
- `var maximum: Double?`
- `var maxItems: Int?`
- `var maxLength: Int?`
- `var minimum: Double?`
- `var minLength: Int?`
- `static let none: InputLimits`

## InputRejected

```swift
struct InputRejected
```

- `var code: String { get }`
- `init(_ reason: String)`
- `let reason: String`

## JSONValue

```swift
indirect enum JSONValue
```

- `case array([JSONValue])`
- `case bool(Bool)`
- `var boolValue: Bool? { get }`
- `var doubleValue: Double? { get }`
- `init?(jsonString: String)`
- `var intValue: Int? { get }`
- `var jsonString: String { get }`
- `case null`
- `case number(Double)`
- `case object([String : JSONValue])`
- `case string(String)`
- `var stringValue: String? { get }`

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

- `case alreadyServing(String)`  
  Another process already serves this socket.
- `case foreignPeer(uid_t)`  
  The peer runs as another user.
- `case pathTooLong(String)`  
  `sun_path` holds 104 bytes including the terminator.
- `case system(String, Int32)`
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
- `@MainActor var maximumClients: Int`  
  Clients served at once. One more is told why it was refused, then closed.
- `@MainActor let path: String`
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

- `case invalidSelection`
- `case unsupportedTool(String)`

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

## OutputField

```swift
struct OutputField
```

- `let isOptional: Bool`
- `let name: String`
- `static func optional<T>(_ name: String, _ type: T.Type) -> OutputField where T : ActionOutput`
- `static func required<T>(_ name: String, _ type: T.Type) -> OutputField where T : ActionOutput`
- `let schema: JSONValue`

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

## Receipt

```swift
struct Receipt
```

- `let argumentsJSON: String`
- `let client: String?`
- `let decision: Receipt.Decision`
- `let hash: String`
- `let idempotencyKey: String?`
- `let intent: String`
- `let latencyMS: Int`
- `let outcome: Receipt.Outcome`
- `let prevHash: String`
- `let timestamp: Date`
- `let toolName: String`

## Receipt.Decision

```swift
enum Decision
```

- `case approved`
- `case autoRead`
- `case autoRun`
- `case denied`
- `case refused`
- `case undone`

## Receipt.Outcome

```swift
enum Outcome
```

- `case denied`
- `case failure(String)`
- `case pending`
- `case success(String)`

## ReceiptContent

```swift
enum ReceiptContent
```

- `case digests`
- `case full`

## ResultPage

```swift
enum ResultPage
```

- `nonisolated static let $recorder: TaskLocal<ResultPage.Recorder?>`
- `static let defaultLimit: Int`
- `static let maxLimit: Int`
- `static func page<Item>(_ items: [Item], limit: Int?, offset: Int?) -> [Item]`
- `static var recorder: ResultPage.Recorder? { get }`

## ResultPage.Info

```swift
struct Info
```

- `var nextOffset: Int? { get }`
- `var note: String? { get }`
- `let offset: Int`
- `let returned: Int`
- `let total: Int`

## ResultPage.Recorder

```swift
final class Recorder
```

- `var info: ResultPage.Info? { get }`
- `init()`

## SchemaProperty

```swift
struct SchemaProperty
```

- `static func choice(_ name: String, _ values: [String], description: String? = nil, optional: Bool = false, limits: InputLimits = .none) -> SchemaProperty`
- `init(name: String, description: String, schema: ErgonSchema, isOptional: Bool = false, limits: InputLimits = .none)`
- `static func input<T>(_ name: String, _ type: T.Type, description: String? = nil, optional: Bool = false, limits: InputLimits = .none) -> SchemaProperty where T : ActionInput`
- `let isOptional: Bool`
- `func limited(_ limits: InputLimits) -> SchemaProperty`
- `let limits: InputLimits`
- `let name: String`
- `static func object(_ name: String, type: String, _ properties: [SchemaProperty], description: String? = nil, optional: Bool = false) -> SchemaProperty`
- `static func objects(_ name: String, type: String, _ properties: [SchemaProperty], description: String? = nil, optional: Bool = false, limits: InputLimits = .none) -> SchemaProperty`
- `let schema: ErgonSchema`

## StringFormat

```swift
enum StringFormat
```

- `func accepts(_ text: String) -> Bool`
- `case dateTime`
- `case uriReference`
- `case uuid`

## TestFolders

```swift
enum TestFolders
```

- `static var isTestRun: Bool { get }`
- `static var root: URL { get }`

## ToolArguments

```swift
struct ToolArguments
```

- `func bool(_ key: String) -> Bool?`
- `let fields: [String : JSONValue]`
- `init(_ fields: [String : JSONValue])`
- `init(jsonString: String)`
- `func integer(_ key: String) -> Int?`
- `var jsonString: String { get }`
- `func number(_ key: String) -> Double?`
- `func string(_ key: String) -> String?`
- `subscript(key: String) -> JSONValue? { get }`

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

## ToolFailure

```swift
struct ToolFailure
```

- `let code: String`
- `static let fallbackCode: String`
- `init(code: String, reason: String)`
- `let reason: String`
- `static func report(_ error: any Error) -> any Error`
- `static var sendsErrorDescriptions: Bool { get set }`

## ToolRefusal

```swift
protocol ToolRefusal : Error
```

- `var code: String { get }`
- `var reason: String { get }`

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

- `@MainActor static func confirm(_ approval: Approval, attachedTo window: NSWindow?, requester: String = WriteAlert.requester(), timeout: Duration = .seconds(300)) async -> Bool`
- `static func requester(named name: String? = MCPCaller.name) -> String`  
  Who the prompt says is asking. With several clients connected, the user should see which one this is: the name the client gave in `initialize`, shown as its own claim, with invisible characters escaped and at most 40 characters. "An AI client" when it gave none.

## Added to other types

- On `Array` (Swift): `static var actionInputSchema: ErgonSchema { get }`
- On `Array` (Swift): `static var actionOutputSchema: JSONValue { get }`
- On `Array` (Swift): `static func decodeActionInput(_ value: JSONValue) -> Array<Element>?`
- On `Bool` (Swift): `static var actionInputSchema: ErgonSchema { get }`
- On `Bool` (Swift): `static var actionOutputSchema: JSONValue { get }`
- On `Bool` (Swift): `static func decodeActionInput(_ value: JSONValue) -> Bool?`
- On `Date` (Foundation): `static var actionInputSchema: ErgonSchema { get }`
- On `Date` (Foundation): `static var actionOutputSchema: JSONValue { get }`
- On `Date` (Foundation): `static func decodeActionInput(_ value: JSONValue) -> Date?`
- On `Double` (Swift): `static var actionInputSchema: ErgonSchema { get }`
- On `Double` (Swift): `static var actionOutputSchema: JSONValue { get }`
- On `Double` (Swift): `static func decodeActionInput(_ value: JSONValue) -> Double?`
- On `Int` (Swift): `static var actionInputSchema: ErgonSchema { get }`
- On `Int` (Swift): `static var actionOutputSchema: JSONValue { get }`
- On `Int` (Swift): `static func decodeActionInput(_ value: JSONValue) -> Int?`
- On `Optional` (Swift): `static var actionOutputSchema: JSONValue { get }`
- On `String` (Swift): `static var actionInputSchema: ErgonSchema { get }`
- On `String` (Swift): `static var actionOutputSchema: JSONValue { get }`
- On `String` (Swift): `static func decodeActionInput(_ value: JSONValue) -> String?`
- On `URL` (Foundation): `static var actionInputSchema: ErgonSchema { get }`
- On `URL` (Foundation): `static var actionOutputSchema: JSONValue { get }`
- On `URL` (Foundation): `static func decodeActionInput(_ value: JSONValue) -> URL?`
- On `UUID` (Foundation): `static var actionInputSchema: ErgonSchema { get }`
- On `UUID` (Foundation): `static var actionOutputSchema: JSONValue { get }`
- On `UUID` (Foundation): `static func decodeActionInput(_ value: JSONValue) -> UUID?`
- On `View` (SwiftUICore): `@MainActor func ergonLive(_ model: AnyObject) -> some View`  
  Says that this view's window shows `model`, so an action bound with `ergon add --receiver current` runs on the model of the window the user is working in.
- On `View` (SwiftUICore): `@MainActor func ergonLive<Value>(_ value: Binding<Value>) -> some View`  
  Says that this view's window edits `value`, such as the `FileDocument` struct of a `DocumentGroup` scene. A struct cannot be found again, so the window attaches a box around the binding and an action bound with `ergon add --receiver current` reads and writes through it.
