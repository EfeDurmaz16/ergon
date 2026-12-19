# ErgonCore API

Actions, approvals, receipts and the settings every Ergon server reads.

This page is written by `scripts/render-api-docs.sh` from the doc comments in `Sources/ErgonCore`. Edit those, not this file.

## AccessSettings

```swift
struct AccessSettings
```

What the user of an app allows AI clients to reach, as they set it in the app's own settings.

One small JSON file next to the receipt log. The settings panel writes it; every server for the
app, in the app or in a `<binary> mcp` process, reads it on each request. A switch the user
turns off therefore holds for a client that is already connected.

A missing file means the user never changed anything, so everything the developer exposed is
on. A file that cannot be read or decoded turns everything off: the user's last choice is
unknown, and guessing "on" would be the unsafe guess.

- `func allows(_ action: String) -> Bool`  
  Whether a client may see and call this action right now.
- `static func directory(for name: String, override: URL? = nil, environment: [String : String] = ProcessInfo.processInfo.environment, testRun: Bool = TestFolders.isTestRun) -> URL`  
  The folder an app's servers keep their receipt log and these settings in: `override`, else `$ERGON_RECEIPTS_DIR`, else `~/Library/Application Support/<name>/Ergon` (under `TestFolders.root` inside a test process). Nothing is created.
- `var disabledActions: Set<String>`  
  Actions the user turned off one by one. Names the app no longer exposes are harmless.
- `var enabled: Bool`  
  The master switch. Off means no tool is listed and no call runs.
- `static let fileName: String`  
  The name of the settings file. It sits in the folder of the receipt log.
- `init(enabled: Bool = true, disabledActions: Set<String> = [])`  
  Settings with these values. With no arguments, everything is on.
- `static func load(from directory: URL) -> AccessSettings`  
  The settings in `directory`. Never throws: see the type comment for what each case means.
- `func save(to directory: URL) throws`  
  Replace the settings in `directory` in one step. Only this user can read the file.

## ActionInput

```swift
protocol ActionInput : ActionOutput
```

One required field. Decoding must be pure and reject values outside the advertised schema.

- `static var actionInputSchema: ErgonSchema { get }`  
  What kind of argument this type is, published in the tool's input schema.
- `static func decodeActionInput(_ value: JSONValue) -> Self?`  
  The value for an argument a client sent, or nil when it is not one this type accepts.

## ActionInputs

```swift
struct ActionInputs
```

Validated arguments for an action with any number of fields.

Generated bindings read their parameters through this type, so a missing required field, an
unknown field or a value outside the advertised schema never reaches the original function.

- `let arguments: ToolArguments`  
  The arguments as the client sent them, after they passed the schema.
- `func decoded<T>(_ name: String, as type: T.Type = T.self) throws -> T where T : Decodable`  
  A `Decodable` value, such as a Codable struct or an array of them, from a field whose schema is an object. The field has already passed the published schema, so a failure here means the type decodes differently from its stored properties.
- `func decodedIfPresent<T>(_ name: String, as type: T.Type = T.self) throws -> T? where T : Decodable`  
  Absent and null both mean "use the function's default".
- `func optional<T>(_ name: String) throws -> T? where T : ActionInput`  
  Absent and null both mean "use the function's default".
- `func required<T>(_ name: String) throws -> T where T : ActionInput`  
  The value of a required field. Throws when the field is missing or is not a `T`.

## ActionOutput

```swift
protocol ActionOutput : Encodable, Sendable
```

A result whose JSON representation can be described before running the action.

- `static var actionOutputSchema: JSONValue { get }`  
  The JSON Schema of the encoded value, published as the tool's output schema.

## ActionOutputObject

```swift
protocol ActionOutputObject : ActionOutput
```

An `Encodable` struct returned as a JSON object.

List the fields once; the schema is derived from them. The fields must
match what the type encodes. The MCP server checks every result against
the schema and reports a mismatch as a tool error instead of returning it.

```swift
struct Clip: ActionOutputObject {
    let text: String
    let pinned: Bool
    let app: String?
    static let actionOutputFields: [OutputField] = [
        .required("text", String.self), .required("pinned", Bool.self), .optional("app", String.self),
    ]
}
```

- `static var actionOutputFields: [OutputField] { get }`  
  The fields of the encoded object, by their coded names.
- `static var actionOutputSchema: JSONValue { get }`  
  An object schema made from ``actionOutputFields``. You do not write this yourself.

## ActionPoint

```swift
struct ActionPoint
```

`{"x": 1, "y": 2}` for a `CGPoint` parameter.

- `var value: CGPoint { get }`  
  The same point as a `CGPoint`.
- `let x: Double`  
  The horizontal position.
- `let y: Double`  
  The vertical position.

## ActionPreview

```swift
struct ActionPreview
```

What the approval sheet shows for a staged call.

- `static func changes<Value>(_ title: String, from before: Value, to after: Value, name: String? = nil, limit: Int = 60) -> ActionPreview`  
  The approval text for a change from `before` to `after`: which lines go and which come.
- `@MainActor static func changes(_ title: String, in object: Any?, limit: Int = 60, by action: () throws -> Void) -> ActionPreview`  
  The approval text for a write on a live object, made by trying `action` without letting it change anything: the lines it would remove and add. See ``ErgonLiveObject/dryRun(on:_:)`` for how, and what an action has to do for it to work.
- `var detail: String`  
  The specifics, e.g. "Dis randevusu, Fri Jul 25, 09:00-10:00".
- `init(title: String, detail: String)`  
  A preview with this headline and these specifics.
- `@MainActor static func selection(_ title: String, of object: Any?, limit: Int = 2000) -> ActionPreview`  
  The plain approval text for a write on the current selection: the document's name, how much is selected, and the selected text. Used when the app wrote no preview of its own.
- `var title: String`  
  Short imperative headline, e.g. "Create calendar event".

## ActionRange

```swift
struct ActionRange
```

`{"location": 3, "length": 5}` for an `NSRange` parameter.

- `let length: Int`  
  How many units it covers.
- `let location: Int`  
  Where the range starts.
- `var value: NSRange { get }`  
  The same range as an `NSRange`.

## ActionRect

```swift
struct ActionRect
```

`{"origin": {"x": 1, "y": 2}, "size": {"width": 30, "height": 40}}` for a `CGRect` parameter.

- `let origin: ActionPoint`  
  The corner the rectangle starts from.
- `let size: ActionSize`  
  Its width and height.
- `var value: CGRect { get }`  
  The same rectangle as a `CGRect`.

## ActionRuntime

```swift
@MainActor final class ActionRuntime
```

Runs registered actions without a language model.

This is the part of Ergon an app can ship on macOS 14: reads execute and
leave an `autoRead` receipt, writes are staged as an ``Approval`` and run
only through ``approve(_:)``, and a write whose idempotency key already
succeeded or never resolved is refused before anyone is asked again. The
MCP server drives exactly this object, so the protocol path and the model
path share receipts, keys, and the exactly-once rule.

Reversible actions are rejected: running without asking is only honest
when an undo affordance exists, and this runtime has no user interface.

- `@MainActor let actions: [Action]`  
  Registered actions in registration order.
- `@discardableResult @MainActor func approve(_ id: UUID) async throws -> Receipt`  
  Execute a staged write. Exactly-once, with the same rules as `Ergon.approve(_:)`: a key that already succeeded returns the prior receipt, an unresolved key throws, and a tool failure is a receipt.
- `@MainActor func approveReportingFailure(_ id: UUID) async throws -> (receipt: Receipt, output: String?, failure: (any ToolRefusal)?)`  
  Run an approved write and say how far it got.
- `@discardableResult @MainActor func deny(_ id: UUID) async throws -> Receipt`  
  Reject a staged write. Nothing executes; the denial is receipted.
- `@MainActor static func describe(_ tools: [DynamicTool]) throws -> [Action]`  
  Validate actions without opening a receipt log. Names must be unique and every schema must be expressible exactly as JSON Schema.
- `@discardableResult @MainActor func expire(_ id: UUID) async throws -> Receipt`  
  Give up on a staged write nobody answered in time. Nothing executes. The receipt says it expired (``Receipt/isExpired``), not that the person denied it.
- `@MainActor convenience init(actions tools: [DynamicTool], receiptsURL: URL, content: ReceiptContent = .full) throws`
- `@MainActor func invoke(named name: String, argumentsJSON: String) async throws -> String`  
  Run a read and record an `autoRead` receipt, success or failure.
- `@MainActor var pendingApprovals: [Approval] { get }`  
  Staged writes waiting for a decision.
- `@MainActor func receipts() async -> [Receipt]`  
  The verified receipt trail, oldest first.
- `@MainActor let receiptsURL: URL`  
  The receipt log this runtime writes to.
- `@discardableResult @MainActor func recordUndo(of receipt: Receipt, failure: String? = nil) async throws -> Receipt`  
  Record that the person took back the write of `receipt` themselves, from the app's history or its Edit menu. It is their own action, so nobody is asked; the caller has already done (or tried) the undo. One `undone` line links to the write through ``Receipt/undoOf``. `failure` is why it could not be undone, or nil when it was.
- `@MainActor func stage(named name: String, argumentsJSON: String) async throws -> Approval`  
  Stage a write. Nothing runs until ``approve(_:)``.
- `@MainActor func stage(named name: String, argumentsJSON: String, clientKey: String?) async throws -> Approval`  
  Stage a write under a key the caller chose for this one operation.

## ActionRuntime.Action

```swift
struct Action
```

A serializable description of one action. No callbacks.

- `let approval: DynamicTool.ApprovalPolicy`  
  How a write is approved.
- `let duplicates: DynamicTool.DuplicatePolicy`  
  When a write with the same arguments counts as a repeat.
- `let effect: DynamicTool.Effect`  
  Whether it only reads, or changes something.
- `let inputSchema: JSONValue`  
  JSON Schema for the arguments object.
- `let name: String`  
  The tool name a client calls.
- `let needsRunningApp: Bool`  
  See ``DynamicTool/runningAppOnly()``.
- `let outputSchema: JSONValue?`  
  Schema of a typed action's result. Legacy registrations omit it.

## ActionRuntime.ConfigurationError

```swift
enum ConfigurationError
```

Why a set of actions cannot be served. Thrown when the runtime is made, before any call.

- `case duplicateAction(String)`  
  Two actions have this name.
- `case invalidName(String)`  
  The tool name is not one a client can call. The value is the name.
- `case invalidSchema(String)`  
  The action's argument schema is not valid. The value says what is wrong.
- `case unsupportedEffect(String)`  
  Reversible actions need an undo surface this runtime does not have.

## ActionRuntime.InvocationError

```swift
enum InvocationError
```

Why one call did not run.

- `case alreadyCompleted(String)`  
  The same write already succeeded. It was not run or offered again.
- `case invalidArguments(String)`  
  The arguments do not match the schema. The value says which and why.
- `case notARead(String)`  
  ``ActionRuntime/invoke(named:argumentsJSON:)`` only runs reads.
- `case notAWrite(String)`  
  ``ActionRuntime/stage(named:argumentsJSON:)`` only stages writes.
- `case unknownAction(String)`  
  No action has this name.
- `case unresolved(String)`  
  A previous run of the same write never recorded an outcome.

## ActionSize

```swift
struct ActionSize
```

`{"width": 30, "height": 40}` for a `CGSize` parameter.

- `let height: Double`  
  The height.
- `var value: CGSize { get }`  
  The same size as a `CGSize`.
- `let width: Double`  
  The width.

## ActionValue

```swift
enum ActionValue
```

The text forms of dates and URLs in tool arguments and results.

- `static func date(_ text: String) -> Date?`  
  Parses an ISO 8601 date and time with a time zone, with or without fractional seconds.
- `static func text(_ date: Date) -> String`  
  A date as ISO 8601 in UTC, such as `2026-12-18T09:30:00Z`. Fractional seconds are written only when the date has them.
- `static func text(_ url: URL) -> String`  
  A URL as a string: the path for a file URL, the whole URL otherwise.
- `static func url(_ text: String) -> URL?`  
  Parses a URL that has a scheme, or an absolute file path.

## AIPause

```swift
enum AIPause
```

A switch that stops every AI call to the app until it is turned back on. Bind it to a menu
item or a button:

    Toggle("Pause AI access", isOn: Binding(
        get: { AIPause.isPaused(app: "Timesheet") },
        set: { try? AIPause.set($0, app: "Timesheet") }))

The switch is an empty file named `paused` next to the receipt log, so it holds for every
process that serves the app, including a client's own `<App> mcp`, and it stays set when
the app quits. While it is set, each call fails with the code `paused` and a sentence that
says where to resume. Tools stay listed. It is the user's quick stop, not a security
boundary: a program running as the user can remove the file.

- `static let fileName: String`  
  The name of the empty file that is the switch. It sits in the folder of the receipt log.
- `static func isPaused(app name: String, receiptsDirectory: URL? = nil) -> Bool`  
  The same switch, found by the app's name as `MCPServer.serveIfRequested(name:)` got it.
- `static func isPaused(in directory: URL) -> Bool`  
  Whether the switch is set in `directory`, the folder of the receipt log. Anything at that name counts, a link too.
- `static func set(_ paused: Bool, app name: String, receiptsDirectory: URL? = nil) throws`  
  Sets or clears the switch for the app of that name. Pass `receiptsDirectory` only when the app serves with its own receipts folder.
- `static func set(_ paused: Bool, in directory: URL) throws`  
  Sets or clears the switch in `directory`, making the folder when it is missing. Setting it twice, or clearing it when it is not set, is not an error. Throws when the file cannot be made or removed.

## AppHook

```swift
struct AppHook
```

An app conformance a generated binding asks for: a check that runs before the app's code, a
preview that writes the approval prompt, or a receiver that finds the object to act on.

- `let found: Bool`  
  Whether the app has a type that conforms to the protocol. A hook that was not found does nothing.
- `init(kind: Kind, name: String, found: Bool)`  
  A hook record. Generated code makes these.
- `let kind: Kind`  
  What the hook does.
- `let name: String`  
  The protocol name, such as `ErgonCheckLogTime`.

## AppHook.Kind

```swift
enum Kind
```

The three things an app can supply for a tool.

- `case check`  
  Checks the arguments and may refuse the call.
- `case preview`  
  Writes what the approval prompt shows.
- `case receiver`  
  Finds the object the action runs on.

## AppIntentAdapter

```swift
enum AppIntentAdapter
```

Exposes reviewed app-owned intents as tools. Direct calls to perform() have no
system parameter resolution, authentication, donation, or presentation context.
Only adapt self-contained, background-safe intents. Bind every required input.

- `static func approvalRequired<I, Input>(_ type: I.Type, name: String, description: String, argument: String, preview: @escaping @Sendable (Input) -> ActionPreview, authorize: @escaping @Sendable (Input) async -> Bool, bind: @escaping @Sendable (inout I, Input) throws -> Void) throws -> DynamicTool where I : AppIntent, Input : ActionInput, I.PerformResult : ReturnsValue, I.PerformResult.Value == String`  
  Stage the action first. Check current host policy after approval, before binding. A thrown error must mean no effect occurred. Use only reliable local writes.
- `static func approvalRequired<I, Input>(_ type: I.Type, name: String, description: String, argument: String, preview: @escaping @Sendable (Input) -> ActionPreview, authorize: @escaping @Sendable (Input) async -> Bool, bind: @escaping @Sendable (inout I, Input) throws -> Void, summary: @escaping @Sendable (I.PerformResult.Value) -> String) throws -> DynamicTool where I : AppIntent, Input : ActionInput, I.PerformResult : ReturnsValue`  
  Stage a write whose intent returns something other than a string.
- `static func entities<E>(_ type: E.Type, ids: [String], argument: String) async throws -> [E] where E : AppEntity`  
  The entities with these identifiers, in the order asked for. Every one must exist. When the entity's query is an `EntityStringQuery`, each item is an id or text to find one entity by, as in ``entity(_:id:argument:)``.
- `static func entity<E>(_ type: E.Type, id: String, argument: String) async throws -> E where E : AppEntity`  
  The entity with this identifier, found through the entity's own `defaultQuery`, which is how the system resolves an entity parameter. `id` is the text form of the entity's `id`. Throws ``InputRejected`` when the text is not an identifier or nothing has it.
- `static func identifier<E>(of entity: E) -> String where E : AppEntity`  
  The text form of an entity's identifier, which ``entity(_:id:argument:)`` takes back.
- `static func offered<P, Value>(_ value: Value, by provider: P, argument: String) async throws where P : DynamicOptionsProvider, Value : Equatable, Value : Sendable`  
  Checks `value` against what a parameter's options provider offers right now, which is the list the system shows in its picker. Throws ``InputRejected`` naming the values when it is not among them. A provider that offers nothing of this type restricts nothing.
- `static func read<I, Input>(_ type: I.Type, name: String, description: String, argument: String, authorize: @escaping @Sendable (Input) async -> Bool, bind: @escaping @Sendable (inout I, Input) throws -> Void) throws -> DynamicTool where I : AppIntent, Input : ActionInput, I.PerformResult : ReturnsValue, I.PerformResult.Value : ActionOutput`  
  Bind a single typed input to a fresh intent after checking access.
- `static func read<I, Input, Output>(_ type: I.Type, name: String, description: String, argument: String, authorize: @escaping @Sendable (Input) async -> Bool, bind: @escaping @Sendable (inout I, Input) throws -> Void, map: @escaping @Sendable (I.PerformResult.Value) throws -> Output) throws -> DynamicTool where I : AppIntent, Input : ActionInput, Output : ActionOutput, I.PerformResult : ReturnsValue`  
  A single bound input and a mapped result. See ``read(_:name:description:authorize:map:)``.
- `static func read<I>(_ type: I.Type, name: String, description: String, authorize: @escaping @Sendable () async -> Bool) throws -> DynamicTool where I : AppIntent, I.PerformResult : ReturnsValue, I.PerformResult.Value : ActionOutput`  
  Register a read with no required parameters and an explicit host policy.
- `static func read<I, Output>(_ type: I.Type, name: String, description: String, authorize: @escaping @Sendable () async -> Bool, map: @escaping @Sendable (I.PerformResult.Value) throws -> Output) throws -> DynamicTool where I : AppIntent, Output : ActionOutput, I.PerformResult : ReturnsValue`  
  Register a read whose result is not an ``ActionOutput``, such as an `AppEntity`. `map` picks the fields to publish; the entity type is not conformed or changed. `map` must be pure: it runs after `perform()`.

## Approval

```swift
struct Approval
```

A staged consequential call, waiting for the user's decision.
Nothing behind an Approval has executed yet, and nothing ever will
unless `Ergon.approve(_:)` is called with its id.

- `let argumentsJSON: String`  
  The resolved typed arguments, canonical JSON. What you approve is exactly what executes.
- `let idempotencyKey: String`  
  Derived from (intent, tool, arguments). Re-running a confirmed intent produces the same key, and a key that already succeeded is never executed again.
- `let intent: String`  
  The natural-language intent this call was resolved from, frozen at staging time. Receipts use this, not whatever the user typed later.
- `let isReversible: Bool`  
  Whether the change can be undone after it ran.
- `let preview: ActionPreview`  
  What to show the user before they decide.
- `let toolName: String`  
  The tool that would run.

## DynamicTool

```swift
struct DynamicTool
```

A tool defined by data instead of by a Swift type.

Hand-written tools stay the right answer for platform APIs: EventKit has no
Android equivalent, so nothing is gained by making it a descriptor. Remote
services are the opposite. They are identical on every platform, there is
an unbounded number of them, and adding one must not require an app
release. Those arrive here.

Effect is declared, not inferred, and it decides everything downstream:
whether the call runs during generation, stops to ask, or offers an undo.

- `var approval: ApprovalPolicy { get }`  
  How a write is approved. The host's prompt unless set.
- `static func approvalRequired<Input, Output>(_ name: String, description: String, argument: String, preview: @escaping @Sendable (Input) -> ActionPreview, run: @escaping @Sendable (Input) async throws -> Output) -> DynamicTool where Input : ActionInput, Output : ActionOutput`  
  A write with one argument. The preview is pure; the handler runs only after approval and must throw only if nothing was changed.
- `static func approvalRequired<A, B, Output>(_ name: String, description: String, arguments: (String, String), preview: @escaping @Sendable (A, B) -> ActionPreview, run: @escaping @Sendable (A, B) async throws -> Output) -> DynamicTool where A : ActionInput, B : ActionInput, Output : ActionOutput`  
  A write with two arguments. The preview is pure; the handler runs only after approval and must throw only if nothing was changed.
- `static func approvalRequired<Output>(_ name: String, description: String, inputs: [SchemaProperty], preview: @escaping @Sendable (ActionInputs) -> ActionPreview, run: @escaping @Sendable (ActionInputs) async throws -> Output) -> DynamicTool where Output : ActionOutput`  
  A write with any number of fields. The preview is pure; the handler runs only after approval.
- `static func approvalRequired<Output>(_ name: String, description: String, preview: @escaping @Sendable () -> ActionPreview, run: @escaping @Sendable () async throws -> Output) -> DynamicTool where Output : ActionOutput`  
  The preview is pure. Only approval can run the handler, which must throw only if no effect occurred.
- `let arguments: [SchemaProperty]`  
  The fields of the arguments object, in order.
- `func checked(_ check: @escaping @Sendable (ActionInputs) async throws -> Void) -> DynamicTool`  
  The same tool with a check that depends on app state, such as an index that must be within the current item count. Throw ``InputRejected`` with a sentence for the client; any other error is reported without its details. Nothing else of the tool runs then. A second `checked` runs after the first.
- `var duplicates: DuplicatePolicy { get }`  
  When a write with the same arguments counts as a repeat. Ten minutes unless set.
- `func duplicates(within seconds: TimeInterval) -> DynamicTool`  
  The same write with another duplicate window, in seconds.
- `let effect: Effect`  
  Whether it only reads, or changes something.
- `func enabledLikeItsMenuItem(_ selector: String, title: String, of receiver: @escaping @MainActor @Sendable () throws -> AnyObject?) -> DynamicTool`  
  The same tool, refused before anyone is asked when the app would show the action's menu item disabled. For an action bound with `--receiver` that is also a menu command, such as an `@IBAction`: `receiver` is the object the action runs on, and it is asked the way the menu asks it, with `validateMenuItem(_:)` or `validateUserInterfaceItem(_:)`.
- `func exactlyOnce() -> DynamicTool`  
  The same write, run at most once per distinct call for the life of the receipt log. Use it where repeating the same call is never right, such as sending one payment.
- `func hook(_ kind: AppHook.Kind, _ name: String, found: Bool) -> DynamicTool`  
  The same tool, recording that its binding asks the app for `name`, such as `ErgonCheckLogTime`, and whether the app conforms. `mcp --check` reports a missing one.
- `var hooks: [AppHook] { get }`  
  App conformances the binding asks for, and whether the app has each one.
- `init(name: String, description: String, arguments: [SchemaProperty], effect: Effect, preview: (@Sendable (ToolArguments) -> ActionPreview)? = nil, run: @escaping @Sendable (ToolArguments) async throws -> String, undo: (@Sendable (ToolArguments) async throws -> String)? = nil)`
- `func limited(_ limits: [String : InputLimits]) throws -> DynamicTool`  
  The same tool with static limits on named arguments, advertised in its schema and checked before anything else of the tool runs. Throws if a name is not one of its arguments.
- `static func liveContext(_ name: String, description: String, limit: Int = 2000, of receiver: @escaping @MainActor @Sendable () throws -> Any?) -> DynamicTool`  
  A read of what a pinned write would act on. `ergon add --read-context` generates one next to the write.
- `static func menuCommand(_ name: String, description: String, action: String, title: String) -> DynamicTool`  
  The same for a command known by the action it sends, such as `sortLines:`. This is what `ergon add --receiver menu` generates for an `@IBAction`: it keeps working when the menu is in another language. `title` is the English name for the prompt and for Undo.
- `static func menuCommand(_ name: String, description: String, path: [String]) -> DynamicTool`  
  A write that runs one command of the app's main menu, after approval.
- `let name: String`  
  The tool name a client calls.
- `var needsRunningApp: Bool { get }`  
  The tool answers from what the running app holds, so it never runs in the `mcp` process. See ``runningAppOnly()``.
- `let outputSchema: JSONValue?`  
  The schema of a typed Swift action's result, if known.
- `func pinned(to current: @escaping @MainActor @Sendable () throws -> ErgonContextToken?) -> DynamicTool`  
  The same write, pinned to the app context it is staged in.
- `func pinnedToReceiver(_ receiver: @escaping @MainActor @Sendable () throws -> Any?) -> DynamicTool`  
  The same write, pinned to the object it is staged for and to nothing else.
- `static func read<Input, Output>(_ name: String, description: String, argument: String, run: @escaping @Sendable (Input) async throws -> Output) -> DynamicTool where Input : ActionInput, Output : ActionOutput`  
  A read with one argument, named `argument` in the schema.
- `static func read<A, B, Output>(_ name: String, description: String, arguments: (String, String), run: @escaping @Sendable (A, B) async throws -> Output) -> DynamicTool where A : ActionInput, B : ActionInput, Output : ActionOutput`  
  A read with two arguments, named by `arguments` in that order.
- `static func read<Output>(_ name: String, description: String, inputs: [SchemaProperty], run: @escaping @Sendable (ActionInputs) async throws -> Output) -> DynamicTool where Output : ActionOutput`  
  A read with any number of fields. `ergon add` generates these.
- `static func read<Output>(_ name: String, description: String, run: @escaping @Sendable () async throws -> Output) -> DynamicTool where Output : ActionOutput`  
  Register a pure Swift read. The closure runs without confirmation.
- `func registersUndo(as actionName: String, on receiver: @escaping @MainActor @Sendable () throws -> Any?) -> DynamicTool`  
  The same write, as a named step on the undo stack of the object it runs on.
- `func repeatable() -> DynamicTool`  
  The same write, never refused as a duplicate. Every call still needs its own approval. Use it where the same arguments twice in a row is a normal request, such as appending a line or starting a timer. A client's blind retry then runs twice if the user approves twice.
- `func requiringDeviceOwner() -> DynamicTool`  
  The same write, approved only after the device owner authenticates. See ``ApprovalPolicy/deviceOwner``.
- `func runningAppOnly() -> DynamicTool`  
  The same tool, served only by the running app. Use it for a tool that reads or changes what the app holds in memory: an open document, the app delegate, a shared object. While the app is closed the `mcp` process would build a second copy of that state and answer from it, so there the call fails with `app_not_running` and none of the tool's code runs.
- `var schema: ErgonSchema { get }`  
  The argument shape as one object schema, which is what a model backend needs to constrain generation.

## DynamicTool.ApprovalPolicy

```swift
enum ApprovalPolicy
```

How a write is approved.

- `case deviceOwner`  
  The host's prompt, and then the device owner proves presence with Touch ID or the account password. A process that can press buttons through Accessibility cannot answer it.
- `case prompt`  
  The host's own prompt, such as ``WriteAlert``.

## DynamicTool.DuplicatePolicy

```swift
enum DuplicatePolicy
```

When a write with the same arguments counts as a duplicate of one that already succeeded.
Used by ``ActionRuntime``, the model-free path the MCP server drives.

- `static let defaultWindow: TimeInterval`  
  Ten minutes: long enough to catch a client's retries, short enough that "clear the history" works again later.
- `case exactlyOnce`  
  Each distinct call runs at most once for the life of the receipt log.
- `case repeatable`  
  Never a duplicate: every approved call runs, also with the same arguments a second later. For writes whose repeat is the point, such as "add one more line".
- `case within(TimeInterval)`  
  A success within this many seconds makes the same call a duplicate. After that it may run again, after a new approval.

## DynamicTool.Effect

```swift
enum Effect
```

What a tool does to the world. It is declared, never guessed.

- `case irreversible`  
  Changes the world and cannot be put back. Stages an approval.
- `case read`  
  No side effects. Runs during generation.
- `case reversible`  
  Changes the world and can be put back, so it runs and offers an undo rather than interrupting.

## ErgonContextChanged

```swift
struct ErgonContextChanged
```

The context a write was approved for is not the current one. Nothing was written.

- `static func between(_ pinned: ErgonContextToken, and current: ErgonContextToken?) -> ErgonContextChanged?`  
  Why `current` is not the context `pinned` describes, or nil when it is.
- `let cause: Cause`  
  What differs.
- `var code: String { get }`  
  The code a client gets: `context_changed`.
- `static let code: String`  
  The code a client can match on.
- `init(_ cause: Cause)`  
  A refusal for this cause.
- `var reason: String { get }`  
  One sentence for the client.

## ErgonContextChanged.Cause

```swift
enum Cause
```

What differs between the context a write was approved for and the current one.

- `case closed`  
  The object is gone: its document or window was closed.
- `case content`  
  The content was edited.
- `case document`  
  Another document is in front.
- `case object`  
  It would run on another object, such as another selected record.
- `case read`  
  What the client read before the call is not what is there now.
- `case selection`  
  The selection moved.
- `case window`  
  Another window is in front.

## ErgonContextProviding

```swift
protocol ErgonContextProviding
```

An object that knows its own context, for types Ergon cannot read a selection from. A custom
canvas or table conforms and returns the document, a version that changes on every edit, and
the selection.

- `@MainActor func contextToken() -> ErgonContextToken?`  
  The context as it is now, or nil when the object has none, such as after its window closed.

## ErgonContextToken

```swift
struct ErgonContextToken
```

What a write was approved against: which object, which document and window, which version of
the content, and which selection.

A write pinned with ``DynamicTool/pinned(to:)`` takes one token when it is staged, before the
user is asked, and another right before it runs. If the two differ, nothing is written and the
client gets `context_changed`.

The fields are opaque strings so any app can fill them. Two tokens are the same context only
when every field is equal.

- `var digest: String { get }`  
  One string for the whole token. Equal tokens have equal digests.
- `var document: String`  
  The document the object shows.
- `init(object: String, document: String, window: String? = nil, version: String, selection: [Selection] = [], items: [String] = [])`  
  A token from its parts. `items` are sorted, so the order you pass them in does not matter.
- `var items: [String]`  
  The ids of the selected items, for a selection that is a set of things and not a range, such as the notes selected in a list. Sorted, so the order of a set does not matter.
- `var object: String`  
  The object the action runs on, such as one text view. Stable while that object lives.
- `static func receiver(_ object: Any?) -> ErgonContextToken?`  
  The context of a write that only has to land on the same object: `object` itself, with no version and no selection. Nil when there is no object. See ``DynamicTool/pinnedToReceiver(_:)``.
- `var selection: [Selection]`  
  The selected ranges, in order: text ranges, or rows of a table. Empty when the context has no such selection.
- `static func selection<Content>(in object: AnyObject, selected: some Sequence<String>, content: Content) -> ErgonContextToken where Content : Hashable`  
  The token of a model object that keeps its own selection, for ``ErgonContextProviding``.
- `@MainActor static func selection(of object: Any?) -> ErgonContextToken?`  
  The selection context of a live object, for `--context selection`.
- `var version: String`  
  The content version: a digest of the text or a change counter. It must change on every edit.
- `static func version(ofText text: String) -> String`  
  A content version for text: the SHA-256 of its UTF-8 bytes.
- `var window: String?`  
  The window the object is in, if it is in one.

## ErgonContextToken.Selection

```swift
struct Selection
```

A UTF-16 range, like `NSRange`.

- `init(location: Int, length: Int)`  
  A range from its start and length.
- `var length: Int`  
  How many units or rows it covers.
- `var location: Int`  
  Where the range starts, in UTF-16 units, or the first row.

## ErgonError

```swift
enum ErgonError
```

The only error type Ergon's public API throws. FoundationModels error
types never leak through: Apple already deprecated its iOS 26 error enum
for iOS 27, so hosts should not couple to it.

- `case contextOverflow`  
  The session transcript outgrew the model's context window.
- `case corruptReceiptLog(String)`  
  The receipt log failed hash-chain verification or does not decode.
- `case generation(String)`  
  Any other generation failure, with a debug description.
- `case guardrailRefusal`  
  The system safety layer refused the request. Happens on benign input occasionally; surface it as an exception state, not a crash.
- `case modelUnavailable(ErgonUnavailableReason)`  
  The on-device model cannot run on this device or is not ready.
- `case receiptKeyUnusable(String)`  
  The key that seals digest receipts cannot be read or created safely.
- `case receiptLogInUse(String)`  
  Another Ergon instance in this process already writes this receipt log. Two writers would fork the hash chain.
- `case unknownApproval`  
  approve/deny was called with an id that is not pending.
- `case unresolvedExecution(idempotencyKey: String)`  
  An execution with the same idempotency key was interrupted before recording an outcome, or is in flight right now. Ergon fails closed instead of risking a double execution; the user should check the target app.
- `case unsupportedLanguage`  
  The intent's language or locale is not supported by the model. Turkish requires iOS 26.1 or later.

## ErgonLiveContext

```swift
struct ErgonLiveContext
```

What a pinned write would act on right now: where, a bounded excerpt, and a reference.

A client reads this, decides, and passes ``context`` back to the write as its `context`
argument. The write then runs on exactly what was read or not at all: if the document, its
content or the selection changed in between, the client gets `context_changed` and the user
is never asked.

- `static var actionOutputFields: [OutputField] { get }`
- `static let argument: String`  
  The name of the write's optional argument that takes ``context``.
- `let context: String`  
  Stands for the object, its content and its selection at the time of the read.
- `let document: String`  
  The document's name, or the window's title.
- `let excerpt: String`  
  What is selected, as text. Cut at ``DynamicTool/liveContext(_:description:limit:of:)``'s limit.
- `init(document: String, excerpt: String, truncated: Bool, context: String)`  
  A result with these values. A generated read makes them; an app rarely needs to.
- `let truncated: Bool`  
  True when ``excerpt`` is shorter than the selection.

## ErgonLiveObject

```swift
@MainActor enum ErgonLiveObject
```

Finds the live object the user is working in: the front document, its window, or the text view
that has focus. `ergon add --receiver current` generates calls to it.

A fresh `MyDocument()` is not the document on screen. An action on a live object has to run on
the one the user sees, and which one that is changes with every click.

- `@MainActor static func attach(_ object: AnyObject, to window: NSWindow)`  
  Says that `window` shows `object`, so `current` can find a model that no AppKit object leads to. Both are held weakly. In SwiftUI, `.ergonLive(model)` on a view does this.
- `@MainActor static func current<T>(_ type: T.Type = T.self) -> T?`  
  The current object of type `T`, or nil when there is none, for example when no document is open or the process is not the running app.
- `@MainActor static func name(of object: Any?) -> String?`  
  The name of what `object` is shown in: its document's name, or its window's title.
- `@discardableResult @MainActor static func replace(_ range: NSRange, in textView: NSTextView, with string: String, actionName: String? = nil) -> Bool`  
  Changes text from code the way AppKit expects: ask the text view, change the storage, tell it. The change is on the undo stack, `--show-changes` can show it before it happens, and the text stays exactly as written. Returns false when the view refused.
- `@MainActor static func tableView(for object: Any) -> NSTableView?`  
  The table whose selected rows stand for `object`, found the same way. An outline view is a table, and so is a SwiftUI `List` or `Table` underneath.
- `@MainActor static func textView(for object: Any) -> NSTextView?`  
  The text view whose selection stands for `object`: the object itself, or the focused text view of its window, or the first one in its views. Field editors do not count. A SwiftUI `TextEditor` is a text view underneath, so a model attached to its window finds it.

## ErgonLiveValue

```swift
@MainActor final class ErgonLiveValue<Value>
```

A value a SwiftUI window edits through a binding, such as a `FileDocument` struct. A struct
has no identity, so the window attaches this box and generated code reads and writes through it.

`.ergonLive($document)` on a view creates and attaches one. `ErgonLiveObject.current` finds
the one of the front window.

- `@MainActor init(get: @escaping () -> Value, set: @escaping (Value) -> Void)`  
  A box that reads and writes through these two closures. `.ergonLive(_:)` makes one for you.
- `@MainActor var value: Value { get set }`  
  The value the window shows now. Setting it goes through the binding, so the window updates and, in a `DocumentGroup`, the change is on the undo stack.

## ErgonLocalization

```swift
enum ErgonLocalization
```

The language of the text Ergon itself shows a person: the approval prompt, the access pane
and the activity history. English and Turkish ship in `Resources/Localizable.xcstrings`.

Text for the AI client (tool descriptions, refusals, error codes) is protocol text and stays
English. Text your app passes in, such as a preview from your own hook, is shown as given.

- `static var current: String { get }`  
  The language in use now.
- `static var isLoaded: Bool { get }`  
  Whether the translations were found. False means every text is English.
- `static var language: String? { get set }`  
  Set to `"en"` or `"tr"` to choose the language yourself. nil, the default, follows your app: the first language of `Bundle.main.preferredLocalizations` that Ergon has, else English. So an app that is not localized into Turkish does not get a Turkish prompt.
- `static let languages: [String]`  
  The languages Ergon has text for. The first is the one the keys are written in.

## ErgonMenuCommand

```swift
@MainActor struct ErgonMenuCommand
```

One command of the app's main menu, found by its titles: `["Text", "Sort Lines"]`.

A mature app already has its features in the menu bar, each with a title, an action and a
rule for when it is enabled. A tool made from a menu command runs exactly what the menu item
runs, on what the menu item would run it on, and refuses when the menu item is disabled.

The target is found the way AppKit finds it, with one difference: the search starts at the
app's front window even when the app is not the active one. An AI client asks while the user
is in another app, where `NSApp.keyWindow` is nil and AppKit itself would disable every
command that acts on a document.

- `@MainActor static func find(_ path: [String], in mainMenu: NSMenu? = nil, windows: [NSWindow]? = nil) throws -> ErgonMenuCommand`  
  Finds the command and asks the app whether it is enabled, as opening the menu would.
- `@MainActor static func find(action: String, title: String, in mainMenu: NSMenu? = nil, windows: [NSWindow]? = nil) throws -> ErgonMenuCommand`  
  Finds the command by the action its menu item sends, such as `sortLines:`. Titles change with the user's language; the action does not.
- `@MainActor let isEnabled: Bool`  
  What the app would show for the item right now: enabled or greyed out.
- `@MainActor let item: NSMenuItem`  
  The menu item, which is also what the action gets as its sender.
- `@MainActor var name: String { get }`  
  The item's titles from the menu bar down, as the user reads them.
- `nonisolated static func name(_ path: [String]) -> String`  
  The titles joined the way the user reads them.
- `@MainActor func perform() throws`  
  Sends the item's action to its target, as a click on the item would.
- `@MainActor let target: AnyObject?`  
  What the action is sent to. Nil when nothing handles it.
- `@MainActor let window: NSWindow?`  
  The window the command acts in, when it goes through a window's responder chain.

## ErgonMenuUnavailable

```swift
struct ErgonMenuUnavailable
```

The app's menu command cannot run right now. Nothing was done and nobody was asked.

- `let cause: Cause`  
  Why the command cannot run.
- `var code: String { get }`  
  `command_unavailable`, the code a client gets.
- `let command: String`  
  The path as the user reads it, such as `Text > Sort Lines`.
- `var reason: String { get }`  
  One sentence for the client's user.

## ErgonMenuUnavailable.Cause

```swift
enum Cause
```

Why the command cannot run.

- `case ambiguous`  
  Several menu items send the same action, and they differ only in what the action reads from the item, such as its tag.
- `case disabled`  
  The app says the item is disabled: its target's validation returned false, or nothing in the front window handles it.
- `case missing`  
  The main menu has no item at that path.
- `case needsFocus`  
  A SwiftUI command that follows the focused window, asked for while the app is not the one in front. SwiftUI turns such a command off until the app is active again.
- `case notACommand`  
  The item is a submenu or a separator, or it has no action.

## ErgonPinnedContext

```swift
enum ErgonPinnedContext
```

The context of the pinned write that is running now.

- `static var token: ErgonContextToken? { get }`  
  The token the running write was approved for, or nil outside a pinned write.
- `@MainActor static func verify() throws`  
  Throws ``ErgonContextChanged`` if the context is no longer the approved one. Outside a pinned write it does nothing. Call it with no suspension point before the change.

## ErgonSchema

```swift
indirect enum ErgonSchema
```

A tool's argument shape, as data rather than as a Swift type.

This is the seam the whole catalog turns on. While a tool's arguments are
expressed as a Swift generic, a tool can only be added by shipping an app
build, and only on a platform that has Swift macros. Expressed as a value,
the same tool can arrive from a descriptor at runtime and be rendered for
whatever the model backend happens to be.

- `case array(of: ErgonSchema)`  
  A list whose elements all have this schema.
- `case boolean`  
  `true` or `false`.
- `case formatted(StringFormat)`  
  A string in one fixed format, such as an ISO 8601 date. Published as the JSON Schema `format` keyword and checked with the same parser that decodes the value.
- `case integer(minimum: Int?, maximum: Int?)`  
  A whole number, within the bounds that are set.
- `case number(minimum: Double?, maximum: Double?)`  
  A number, within the bounds that are set.
- `case object(name: String, properties: [SchemaProperty])`  
  An object with these named fields.
- `case string(oneOf: [String])`  
  Free text, or a closed set of allowed strings when `oneOf` is non-empty.

## ErgonUnavailableReason

```swift
enum ErgonUnavailableReason
```

Why the on-device model cannot run. Lives in the model-free core so that
``ErgonError`` does too; `Ergon.UnavailableReason` names the same type.

- `case appleIntelligenceNotEnabled`  
  Apple Intelligence is turned off in System Settings.
- `case deviceNotEligible`  
  This device cannot run the on-device model.
- `case modelNotReady`  
  The model is still downloading or preparing.
- `case unknown`  
  The system gave a reason this version does not know.

## ErgonUndoStep

```swift
@MainActor final class ErgonUndoStep
```

One write, watched for what it leaves on an undo stack.

- `@discardableResult @MainActor func finish() -> Outcome?`  
  Names the step if the action left one without a name, and remembers whether it left one.
- `@MainActor init(_ actionName: String, tool: String, on object: Any?)`  
  Starts watching the undo manager of `object`. Call ``finish()`` after the write.
- `@MainActor static func note(for object: Any?, tool: String, actionName: String) -> String`  
  The line for the approval prompt.
- `@MainActor static func undoManager(for object: Any?) -> UndoManager?`  
  The undo manager a change to `object` would be registered with, or nil when there is none: no window shows it, or it is a text view with undo turned off.

## ErgonUndoStep.Outcome

```swift
enum Outcome
```

What a finished write left behind.

- `case nothing`  
  Nothing was registered: the write cannot be undone.
- `case registered`  
  The action registered an undo. The user can take the write back from the Edit menu.

## InputLimits

```swift
struct InputLimits
```

Static bounds for one input field, named after the JSON Schema keywords they render as.

Each applies to one kind of field: `minimum` and `maximum` to numbers and integers,
`minLength`, `maxLength` and `allowed` (rendered as `enum`) to strings, `maxItems` to arrays.
A limit on the wrong kind of field, or an empty or inverted range, makes the schema invalid,
so the action is refused at registration instead of publishing a bound nobody enforces.
String lengths count Unicode scalars, as JSON Schema does.

- `var allowed: [String]?`  
  The only strings allowed.
- `init(minimum: Double? = nil, maximum: Double? = nil, minLength: Int? = nil, maxLength: Int? = nil, maxItems: Int? = nil, allowed: [String]? = nil)`  
  Limits with the bounds you name. Anything left out is not limited.
- `var isEmpty: Bool { get }`  
  Whether nothing is limited.
- `var maximum: Double?`  
  The largest number allowed.
- `var maxItems: Int?`  
  The most elements a list may have.
- `var maxLength: Int?`  
  The longest string allowed.
- `var minimum: Double?`  
  The smallest number allowed.
- `var minLength: Int?`  
  The shortest string allowed.
- `static let none: InputLimits`  
  No limit at all.

## InputRejected

```swift
struct InputRejected
```

Thrown by an input check to refuse a call. `reason` becomes the tool error the client sees,
so write it as one plain sentence that says what to change, without private data.

- `var code: String { get }`  
  The code a client gets: `input_rejected`.
- `init(_ reason: String)`  
  A refusal with this sentence.
- `let reason: String`  
  One plain sentence that says what to change. The client sees it.

## JSONValue

```swift
indirect enum JSONValue
```

A JSON value. Tool arguments arrive as one, HTTP bodies are built from one,
and descriptors are parsed into one, so it is the single shape data takes
as it crosses the boundary between the model, the catalog, and the network.

One numeric case, not two: JSON has one number type, and carrying the
integer/float distinction here only creates two ways to be wrong about the
same value.

- `case array([JSONValue])`  
  An array.
- `case bool(Bool)`  
  `true` or `false`.
- `var boolValue: Bool? { get }`  
  The boolean, or nil when this is not a boolean.
- `var doubleValue: Double? { get }`  
  The number, or nil when this is not a number.
- `init?(jsonString: String)`  
  Decodes JSON text. Returns nil rather than throwing: every caller here is handling untrusted model output and has a sensible fallback.
- `var intValue: Int? { get }`  
  The number with its fraction dropped, or nil when this is not a number or does not fit.
- `var jsonString: String { get }`  
  The value as JSON text with sorted keys, so equal values give equal text.
- `case null`  
  JSON `null`.
- `case number(Double)`  
  A number. Whole numbers are kept as doubles too.
- `case object([String : JSONValue])`  
  An object. The order of its keys is not kept.
- `case string(String)`  
  A string.
- `var stringValue: String? { get }`  
  The string, or nil when this is not a string.

## OutputField

```swift
struct OutputField
```

One property of an object result. Build fields with ``required(_:_:)``
and ``optional(_:_:)`` so every schema comes from an ``ActionOutput`` type.

- `let isOptional: Bool`  
  Optional fields may be missing or `null`. `JSONEncoder` omits `nil`.
- `let name: String`  
  The encoded key. With custom `CodingKeys`, use the coded name.
- `static func optional<T>(_ name: String, _ type: T.Type) -> OutputField where T : ActionOutput`  
  A field that may be missing or `null`.
- `static func required<T>(_ name: String, _ type: T.Type) -> OutputField where T : ActionOutput`  
  A field that is always present.
- `let schema: JSONValue`  
  The JSON Schema of the field's value.

## Receipt

```swift
struct Receipt
```

One line in the append-only execution log. Every consequential execution,
denial, refusal, and read-tool call produces a receipt. Receipts form a
hash chain: each hash covers the receipt body plus the previous receipt's
hash. Edits and deletions that break a link are detected, and a sidecar
head anchor exposes trailing truncation. A writer who rewrites the whole
file AND its anchor with recomputed hashes can still forge: resisting
that needs a key or anchor outside the file system (planned, not in v0.1).

- `let argumentsJSON: String`  
  The arguments as canonical JSON, or what the receipt content setting leaves of them.
- `let client: String?`  
  The name the calling client gave for itself (`clientInfo.name` over MCP), cleaned and capped. It is the client's own claim, not proof. Absent when the client gave none, for a call made by the in-app model, and in every receipt written before this field existed; an absent value is left out of the line, so those receipts keep their hash.
- `let correlation: Correlation?`  
  The id a client gave to every call of one turn (`_meta["dev.ergon/correlationId"]`), so receipts in several apps' logs can be matched. Not part of `hash`, so a reader that does not know this field still verifies the chain. It is bound to the line through `id` instead: see ``Correlation``. Absent when the client sent none.
- `var correlationIntact: Bool { get }`  
  False when the line's correlation does not determine its `id`, or when an `id` made from a correlation has lost it. Ids without a correlation are random version 4 UUIDs.
- `let decision: Decision`  
  Who decided that the call may run, or that it may not.
- `static let expiredReason: String`  
  The failure text of a request that nobody answered in time. It is a fixed marker, not the person's data, so it is written as it is in a log that keeps digests too.
- `let hash: String`  
  The hash of this receipt, which covers its fields and `prevHash`. A changed or removed line breaks the chain from there on.
- `let idempotencyKey: String?`  
  The key that marks two calls as the same write. nil for a read.
- `let intent: String`  
  What the call is for, as the host recorded it.
- `var isExpired: Bool { get }`  
  True for a write nobody answered before the approval timed out. It did not run. The decision is `denied`, so a reader that does not know about expiry shows it as denied; the outcome tells the two apart: the person did not say no.
- `let latencyMS: Int`  
  How long the call took, in milliseconds.
- `let outcome: Outcome`  
  How the call ended.
- `let prevHash: String`  
  The hash of the receipt before this one in the log.
- `let timestamp: Date`  
  When the receipt was written.
- `let toolName: String`  
  The tool that was called.
- `let undo: Undo?`  
  On the receipt of an approved write that ran: whether the write left a step the person can undo from the Edit menu. Absent when it is not known (the tool does not report it, or an undo group was already open), on every other kind of receipt, and in receipts written before this field existed; an absent value is left out of the line, so those keep their hash.
- `let undoName: String?`  
  The Edit menu name of the step when ``undo`` is `registered`, cleaned and capped.
- `let undoOf: UUID?`  
  On an `undone` receipt: the `id` of the receipt of the write that was taken back.

## Receipt.Correlation

```swift
struct Correlation
```

A correlation id and the random seal that, with it, determines the receipt's `id`.
`id` is in the hash chain, so an edit to the correlation alone (changed, added, removed)
breaks the line for a reader that checks ``Receipt/correlationIntact``, while a reader that
does not know the field ignores it and sees a valid chain. There is no key: like the chain,
this detects edits that do not rebuild the chain, not a rewrite of the log and its head.
The id itself is the client's claim, a label like ``client``.

- `let seal: String`  
  Random hex chosen when the receipt was written; with `id` it determines the receipt's `id`.

## Receipt.Decision

```swift
enum Decision
```

Who decided that the call may run, or that it may not.

- `case approved`  
  The user approved a write.
- `case autoRead`  
  A read ran without asking, because it changes nothing.
- `case autoRun`  
  A reversible tool ran without asking, because it can be undone.
- `case denied`  
  The user said no, or the approval ended without a yes.
- `case refused`  
  The user approved, but the runtime refused to execute: a prior execution of the same idempotency key is unresolved or in flight.
- `case undone`  
  The user undid a previously auto-run action.

## Receipt.Outcome

```swift
enum Outcome
```

How the call ended.

- `case denied`  
  The user rejected the staged call. Nothing executed.
- `case failure(String)`  
  The tool threw; by contract that means it made no external effect.
- `case pending`  
  Approval was granted and execution is in flight. A `pending` receipt with no later terminal receipt for the same idempotency key means the process died mid-execution; Ergon then refuses to re-execute that key (fail closed).
- `case success(String)`  
  The tool ran; the payload is the tool's own summary of what happened.

## Receipt.Undo

```swift
enum Undo
```

Whether a write left an undo step. See ``Receipt/undo``.

- `case nothing`  
  The write registered nothing, so it cannot be undone from the Edit menu.
- `case registered`  
  The write registered an undo step.

## ReceiptContent

```swift
enum ReceiptContent
```

What a receipt keeps of an action's arguments and result.

- `case digests`  
  Keyed digests only: HMAC-SHA256 under a random key kept in a 0600 file next to the log (`<log>.key`). The chain, decisions, timing and duplicate detection still work, and the log holds no argument or result text. A reader of the log alone cannot test a guess of a short value. A reader who also has the key file can, so keep both private.
- `case full`  
  Arguments and results in plain text. Useful while developing.

## ReceiptUndo

```swift
enum ReceiptUndo
```

How a write tells its receipt whether it left an undo step. The runtime sets ``recorder``
around an approved write; whatever runs the write (``ErgonUndoStep`` for a live write) calls
``Recorder/record(_:name:)`` once it knows. A write that says nothing leaves the fields out.

- `static var recorder: Recorder? { get }`  
  Set by the runtime around one approved write.

## ReceiptUndo.Recorder

```swift
final class Recorder
```

Collects what the write running in this task left behind.

- `init()`  
  An empty recorder: nothing recorded yet.
- `var receiptID: UUID? { get }`  
  The id of the write's receipt, once the write has ended well and its receipt is written. Nil before that, and for a write that failed. An app keeps what it needs to undo a write with the recorder the write reported to, and finds it by this id.
- `func record(_ undo: Receipt.Undo, name: String? = nil)`  
  `name` is the Edit menu name of the step, kept only with `registered`.
- `var value: (undo: Receipt.Undo, name: String?)? { get }`  
  What was recorded, or nil when nothing was.

## ResultPage

```swift
enum ResultPage
```

One page of a collection result, so a read cannot flood a client.

A generated binding for a read that returns an array takes two optional inputs, `limit` and
`offset`, and passes the app's whole array through ``ResultPage/page(_:limit:offset:)``. The
array the client gets is the page. How much was left out goes to the server through
``ResultPage/recorder``, which adds a plain note and `_meta["dev.ergon/page"]` to the result.

- `static let defaultLimit: Int`  
  Items returned when the client does not say.
- `static let maxLimit: Int`  
  The most items one call returns, whatever the client asks for.
- `static func page<Item>(_ items: [Item], limit: Int?, offset: Int?) -> [Item]`  
  The items from `offset`, at most `limit` of them. `limit` defaults to ``defaultLimit`` and is never more than ``maxLimit``; a negative `offset` counts as 0.

## ResultPage.Info

```swift
struct Info
```

What one call returned out of the whole collection.

- `var nextOffset: Int? { get }`  
  Where the next page starts, nil when this page reached the end.
- `var note: String? { get }`  
  A sentence for the client when items were left out, nil when the result is complete.
- `let offset: Int`  
  The position of the first item returned.
- `let returned: Int`  
  How many items this call returned.
- `let total: Int`  
  How many items the whole collection has.

## SchemaProperty

```swift
struct SchemaProperty
```

One named field of a tool's arguments or of an object result.

- `static func choice(_ name: String, _ values: [String], description: String? = nil, optional: Bool = false, limits: InputLimits = .none) -> SchemaProperty`  
  A string field limited to a closed set, for enums with String raw values.
- `init(name: String, description: String, schema: ErgonSchema, isOptional: Bool = false, limits: InputLimits = .none)`  
  A field. It is required and has no limits unless you say otherwise.
- `static func input<T>(_ name: String, _ type: T.Type, description: String? = nil, optional: Bool = false, limits: InputLimits = .none) -> SchemaProperty where T : ActionInput`  
  One input field for a generated binding.
- `let isOptional: Bool`  
  Whether the client may leave the field out.
- `func limited(_ limits: InputLimits) -> SchemaProperty`  
  The same field with other limits.
- `let limits: InputLimits`  
  Bounds a client must stay within. Advertised in the JSON Schema and enforced before the action runs, from that same document.
- `let name: String`  
  The field name, as the client sends it.
- `static func object(_ name: String, type: String, _ properties: [SchemaProperty], description: String? = nil, optional: Bool = false) -> SchemaProperty`  
  An object field, such as a Codable struct, described by its properties. Read it with ``ActionInputs/decoded(_:as:)``.
- `static func objects(_ name: String, type: String, _ properties: [SchemaProperty], description: String? = nil, optional: Bool = false, limits: InputLimits = .none) -> SchemaProperty`  
  A list of objects of one type.
- `let schema: ErgonSchema`  
  What kind of value the field holds.

## StringFormat

```swift
enum StringFormat
```

The string formats an input can declare. Each one names a JSON Schema `format` and has one
parser, used both to check an argument and to decode it, so the two cannot drift apart.

- `func accepts(_ text: String) -> Bool`  
  Whether `text` is a value of this format.
- `case dateTime`  
  An ISO 8601 date and time with a time zone, such as `2026-12-18T09:30:00Z`.
- `case uriReference`  
  A URL with a scheme, such as `https://example.com/a`, or an absolute file path such as `/Users/me/a.txt`, which is read as a file URL.
- `case uuid`  
  A UUID, such as `8E2B1C4A-0D7F-4B6E-9A3C-5F1D2E7B8C90`.

## TestFolders

```swift
enum TestFolders
```

Where Ergon's per-user folders go inside a test process.

An app's receipts and settings, and the shared catalog, default to folders under
`~/Library/Application Support`. A test must never write there: it is the developer's own
data. Inside a test process (XCTest or Swift Testing, the same check `DeviceOwnerCheck` uses)
with no override and no environment variable set, those defaults move under
`$TMPDIR/ergon-test-<pid>/`. A process a test starts is not a test process, so a test that
starts an app or `ergon` still sets `ERGON_CATALOG_DIR`, `ERGON_RECEIPTS_DIR` and
`ERGON_CATALOG_REGISTER=0` for it.

- `static var isTestRun: Bool { get }`  
  True under XCTest or Swift Testing.
- `static var root: URL { get }`  
  `$TMPDIR/ergon-test-<pid>`, the stand-in for `~/Library/Application Support` in a test.

## ToolArguments

```swift
struct ToolArguments
```

The arguments a tool was called with, already decoded. Accessors return
optionals because the values came from a model: a missing or mistyped
field is an ordinary Tuesday, not an exceptional condition.

- `func bool(_ key: String) -> Bool?`  
  The argument as a boolean, or nil when it is missing or not a boolean.
- `let fields: [String : JSONValue]`  
  The arguments by name.
- `init(_ fields: [String : JSONValue])`  
  Arguments from values you already have.
- `init(jsonString: String)`  
  Arguments from JSON text. Text that is not a JSON object gives no arguments.
- `func integer(_ key: String) -> Int?`  
  The argument as a whole number, or nil when it is missing or not a number.
- `var jsonString: String { get }`  
  All arguments as JSON text with sorted keys.
- `func number(_ key: String) -> Double?`  
  The argument as a number, or nil when it is missing or not a number.
- `func string(_ key: String) -> String?`  
  The argument as a string, or nil when it is missing or not a string.
- `subscript(key: String) -> JSONValue? { get }`  
  The argument of that name, or nil when it was not sent.

## ToolFailure

```swift
struct ToolFailure
```

What a client is told when the app's own code throws: one sentence and a stable code.

A generated binding passes every error its call throws through ``ToolFailure/report(_:)``.
Errors written for people keep their sentence, and well-known system errors get a fixed one.
Everything else stays as it was and reaches the client as "Tool call failed." with the code
`tool_failed`, so an app's internal error text is not sent by accident.

- `let code: String`  
  A short stable word for programs, in lower case with underscores, such as `project_not_found`.
- `init(code: String, reason: String)`  
  A failure with your own code and sentence. Throw it from an action to tell the client exactly this.
- `let reason: String`  
  One sentence for the client to show. It must not name paths or other private details.
- `static func report(_ error: any Error) -> any Error`  
  The error to throw in place of `error`. Returns `error` itself when it already says what to tell the client, or when nothing safe is known about it.
- `static var sendsErrorDescriptions: Bool { get set }`  
  The one switch for an app that does not want its own error sentences sent to clients. Set it to false once at launch, for example in `ErgonSetup.setUp()`. A `LocalizedError` or App Intents error then gives only its code, with the fixed "The tool failed" text. Fixed system sentences and case-name codes are not affected. The default is true.

## ToolRefusal

```swift
protocol ToolRefusal : Error
```

An error a tool or its check throws on purpose: a sentence for the client and a stable code.

The runtime hands both to the caller as they are. Any other error is reported without its
details, so an app's internal error text does not reach the client. The MCP server puts the
code in `_meta["dev.ergon/error"].code`, where a client can branch on it without reading text.

- `var code: String { get }`  
  Lowercase letters, digits and underscores, at most 64, such as `input_rejected`. Anything else is reported as `input_rejected`.
- `var reason: String { get }`  
  One sentence the client may show.

## Added to other types

- On `Array` (Swift): `static var actionInputSchema: ErgonSchema { get }`
- On `Array` (Swift): `static var actionOutputSchema: JSONValue { get }`
- On `Array` (Swift): `static func decodeActionInput(_ value: JSONValue) -> `Self`?`
- On `Bool` (Swift): `static var actionInputSchema: ErgonSchema { get }`
- On `Bool` (Swift): `static var actionOutputSchema: JSONValue { get }`
- On `Bool` (Swift): `static func decodeActionInput(_ value: JSONValue) -> `Self`?`
- On `Date` (Foundation): `static var actionInputSchema: ErgonSchema { get }`
- On `Date` (Foundation): `static var actionOutputSchema: JSONValue { get }`
- On `Date` (Foundation): `static func decodeActionInput(_ value: JSONValue) -> `Self`?`
- On `Double` (Swift): `static var actionInputSchema: ErgonSchema { get }`
- On `Double` (Swift): `static var actionOutputSchema: JSONValue { get }`
- On `Double` (Swift): `static func decodeActionInput(_ value: JSONValue) -> `Self`?`
- On `Int` (Swift): `static var actionInputSchema: ErgonSchema { get }`
- On `Int` (Swift): `static var actionOutputSchema: JSONValue { get }`
- On `Int` (Swift): `static func decodeActionInput(_ value: JSONValue) -> `Self`?`
- On `Optional` (Swift): `static var actionOutputSchema: JSONValue { get }`
- On `String` (Swift): `static var actionInputSchema: ErgonSchema { get }`
- On `String` (Swift): `static var actionOutputSchema: JSONValue { get }`
- On `String` (Swift): `static func decodeActionInput(_ value: JSONValue) -> `Self`?`
- On `URL` (Foundation): `static var actionInputSchema: ErgonSchema { get }`
- On `URL` (Foundation): `static var actionOutputSchema: JSONValue { get }`
- On `URL` (Foundation): `static func decodeActionInput(_ value: JSONValue) -> `Self`?`
- On `UUID` (Foundation): `static var actionInputSchema: ErgonSchema { get }`
- On `UUID` (Foundation): `static var actionOutputSchema: JSONValue { get }`
- On `UUID` (Foundation): `static func decodeActionInput(_ value: JSONValue) -> `Self`?`
