# Changelog

All notable changes to this project are listed here. Versions follow [Semantic Versioning](https://semver.org). Until 1.0, a minor version can break APIs, generated code and the `ergon.json` format.

## 0.1.0 (unreleased)

First version meant for outside developers. Not tagged yet.

### Privacy

- [docs/privacy.md](docs/privacy.md) lists every file Ergon writes and every case where data leaves the Mac, each tied to a test. A source scan fails the build if network code appears in what ships inside an app or in the `ergon` tool.
- `AnthropicBackend` keeps tool results on the device by default. `sharing: .ask` adds a consent step for each result and `.always` sends them. This changes the default: an app that relied on results reaching the remote model passes `.always`.
- A `ServiceDescriptor` read from JSON must use HTTPS (plain HTTP only to this Mac), and gets a stored secret only for a host the credential store lists for it: `InMemoryCredentials(_:hosts:)`, `KeychainCredentials(service:hosts:)`. The name `anthropic-api-key` is only ever sent to api.anthropic.com.

### Fixes found on real apps

- A line over 8 MiB on standard input is no longer read into memory. The stdio server drops it as it arrives, answers once with a JSON-RPC error (`-32600`, id null) and serves the next line. The live socket already had the same limit.
- Receipts say what can be undone. The receipt of an approved write that ran carries `undo` (`registered` or `nothing`, left out when not known) and `undoName`, reported by the write through `ReceiptUndo.recorder`. `MCPServer.recordUndo(of:)` writes one `undone` line with `undoOf` when the person takes a write back; nobody is asked. `ergon log` shows an UNDO column when a write says so. Older receipts keep their hashes. An `ergon` older than this release reports lines with the new fields as altered, as it did when `client` was added.
- Tests for a broken or hostile client: about a hundred malformed, oversized, deeply nested and wrongly typed requests each get a well formed answer and run nothing, and a flood of writes while an approval is open leaves one prompt on screen, eight in line and none stuck (`HostileClientTests`).
- An app that uses the generated entry can set its own call limits: `ergon add` and `ergon generate` take `--call-limits reads=N/M,writes=N/M`, ergon.json records `callLimits`, every generated server call passes them, and `ergon doctor` shows the numbers in effect. `serveIfRequested` and `serveOverSocket` take `limits:`. Generated `ErgonActions` gains `setAIPaused(_:)` and `isAIPaused` for the app's own pause control.
- An approval nobody answered is recorded and shown as expired, not as denied. The person finds a small panel saying which request expired and that nothing ran, in English and Turkish; the receipt is a denial with the marker `ergon:expired` (`Receipt.isExpired`), so older readers still read it; `ergon log` shows `expired` and counts it apart from denials. Nothing runs without approval, as before.
- Generated code has a test seam for approvals: `ErgonActions.confirmWriteForTesting` and `startLiveForTesting()`, compiled only under `DEBUG`. A release build of the fixture is checked to hold no trace of them. Run `ergon generate` to get it.
- A write that fails says how far it got: `dev.ergon/error.stage` is `refused`, `not_run` or `ran`, and the text of a write whose own code threw reads "Approved and run in <App>, but it failed: ..." instead of "Approved, but not run". The error's sentence still follows the `ToolFailure` rules; an error with only a `description` is not sent.
- A menu bar or agent app with no window gets the approval prompt as a panel made for that case: it comes to the space the person is on, also over a full screen app, takes the keyboard without the app having to activate, is titled with the app's name, and hands the keyboard back to the app the person was in once answered. The prompt names the app by its display name, not its executable.
- A write with no arguments, such as "move the front window left", is repeatable by default: `ergon add` records it and says so, and `--window` or `--exactly-once` changes it. The 10 minute duplicate rule stays for writes with arguments, and its refusal now names `--repeatable`. Every write still asks for approval.
- `<App> mcp` keeps standard output for the protocol. What the app prints, as it starts or inside a tool, goes to standard error instead of into the stream the client parses.
- `<App> mcp` runs the main run loop on the main thread, so a main actor tool body that touches AppKit no longer crashes.
- A receipt log has one writer across processes: a second process that opens the same file is refused instead of writing over the first one's lines.
- `ergon log --export` writes a file only the user can read, and `ergon log` ignores a link, pipe or folder named like a log.

### The `ergon` CLI (`Tools/`)

- `ergon scan` reads Swift sources only and lists functions, methods, computed properties and App Intents that can become MCP tools, with JSON types, the receiver to call, effect hints, the reason a candidate cannot be bound, and the exact id for `add`.
- `ergon add <id> --read | --write` records the tool in `ergon.json` and generates the binding, a new entry point for `<App> mcp`, and the `ErgonMCP` dependency in `Package.swift`. Every change is printed as a diff first; `--dry-run` writes nothing. The dependency is a local checkout (`--ergon-path`) or a URL and version (`--ergon-url`, `--ergon-from`).
- `ergon describe <tool> --with codex|claude` asks a model for a tool description through the developer's own `codex` or `claude` command line login. Ergon holds no key. The model is sent the declaration, doc comment, body and up to five callers, runs in an empty folder with its tools off, and its draft is shown next to the one built from the declaration. Nothing is stored until the developer accepts, and the source is never changed. It never runs on its own or in CI.
- `ergon verify --selection --with codex|claude` asks a model which tool it would call for each tool's own request (`ergon add ... --prompt "..."`), among all the app's tools, and reports per tool, naming the tool a miss went to. No tool is called. `--real` connects Codex to the app's own MCP server in empty home, catalog and receipts folders and records the tools it calls; writes are listed, cannot run there and are never approved.
- Scan tells apart three kinds of member an AppKit or UIKit app exposes to the Objective-C runtime. Plain work binds as before. A member the system calls (a lifecycle override, a delegate or data source method, a notification, timer, event or AppleScript handler) gets one reason, `systemCallback`, and is no longer offered as a tool. An action method whose parameter is the control that sent it gets `actionSender`: a wrapper to paste when the body never reads the sender, and a plain statement that it needs the real control when it does. Objective-C files are counted in `limits` and not read.
- A function with more than three default arguments is no longer refused by `ergon add` when the extra defaults are literals (a number, a string, `true`, `false`, `[]`, `.member`): those are repeated at the generated call. Only defaults that are expressions need one call form per combination, and more than three of those is still refused, by name.
- `--limit` puts value ranges, string lengths, allowed values and array sizes in the tool's input schema, and the server enforces the same schema. `--check` adds a typed hook for bounds that depend on app data.
- `--write` generates in-app approval: `<App> mcp` relays to the running app over a per-user Unix socket, and the app asks Approve or Deny. `--preview` adds a hook for the text of that prompt.
- `--receiver current` binds a member of a live app object, such as a document, a window or a text view, and finds the object the user is working in on every call. `--receiver hook` asks the app for it through a generated protocol.
- `--context selection` pins a write to the document, text and selection shown in the approval prompt. If any of them changed before the write runs, nothing is written and the client gets `context_changed`.
- Inputs and results cover `Date` (ISO 8601 with a time zone), `URL`, `UUID`, narrower integers and floats, optionals, `Codable` structs with nested structs and `CodingKeys` names, and arrays of those. When a candidate has no text a model could choose it by, `ergon add` builds a description from the declaration (the call read as a phrase, its owner, inputs, result and the owner's doc comment), prints it and stores it in `ergon.json`; `--describe "..."` replaces it and the source is never changed. Scan shows the same text under `describe` (`proposedDescription` in the JSON) and the ranking counts a thin description against a candidate. A list of entities takes ids or text when the entity's query is an `EntityStringQuery`. A generated read that returns an array is paged: optional `limit` (50, at most 200) and `offset` inputs, a "Truncated: ... N more" note and `_meta["dev.ergon/page"]` (`ResultPage`). Tool and input descriptions come from the source: a doc comment's first paragraph, `- Returns:` and `- Parameter` fields, argument labels read as the call phrase, an intent's description, title, parameter titles, defaults and `parameterSummary`. `ergon scan` prints a `describe` line under a bindable candidate whose description would be too thin for a model (`thinDescription` in the JSON). App Intents: an entity whose query is an `EntityStringQuery` is also found by text, `inclusiveRange` becomes the input's limits, and a value is checked against a plain `optionsProvider`. `ToolFailure.sendsErrorDescriptions = false` keeps an app's own error sentences out of tool errors. An error the app's code throws reaches the client as a sentence and a `dev.ergon/error` code where one is safe to give (`ToolFailure`): a `LocalizedError` keeps its sentence, an enum error gives its case name as the code (`projectNotFound` to `project_not_found`), common `CocoaError` and `URLError` codes get a fixed sentence without the path, and anything else is still "Tool call failed.". Not-bindable rows for private members, types with no instance and mutating members print the Swift to paste (`suggestion` in the JSON). `Relevance.ranked` and `Relevance.grouped` order bindable candidates by how likely they are to be a useful tool, with the reasons. `ergon scan` prints a pasteable `ergon add` line under every bindable candidate, with `--receiver current` or `--receiver hook` when the member runs on a live app object. `NSRange`, `CGPoint`, `CGSize` and `CGRect` are objects with named numbers, as parameters and as results, `Data` is a base64 string both ways, and an enum without a raw value is sent by case name. A stored property without a written type takes the type of a literal or no-argument initial value. An object input is published as a `$defs` entry, and the server refuses a tool whose schema it cannot enforce. Actors, `@MainActor` types and receivers with an async or throwing `init()` are called with the right `try` and `await`.
- App Intents with several parameters, App Entity parameters and no return value are generated. An entity parameter is a String id, found through the entity's own `EntityQuery` before `perform()` runs; an unknown id is an input error.
- `--show-changes` makes the approval prompt of a live write show the lines it would remove and add. The action is tried first with every edit refused, or on a copy for a value type document, so no preview code is needed.
- A live write is tied to the object it was approved for, also without `--context selection`: with two documents open it runs on the one that was in front when the prompt appeared, or the client gets `context_changed`. `DynamicTool.pinnedToReceiver` does it for handwritten tools. See [live context](docs/live-context.md).
- A live write that leaves an undo step gets a readable name in the Edit menu when the app gave it none, and the approval prompt says whether the write can be undone. `DynamicTool.registersUndo(as:on:)` does it for handwritten tools.
- `--read-context` adds a read of what a pinned write would act on: a bounded excerpt and a `context` value. A write that is passed a stale value is refused with `context_changed` before anyone is asked.
- A SwiftData `@Model` class or an `NSManagedObject` subclass binds with `--receiver hook`. The write is pinned to the record the hook returned, so another row selected at approval means nothing is written.
- `ergon menus` lists the commands of the main menu that a storyboard, a xib or SwiftUI `Commands` declare. `ergon add "menu:Text > Lines > Sort" --write` exposes one by its titles, and `--receiver menu` exposes an `@IBAction` as the menu command it is. The call is refused with `command_unavailable`, before anyone is asked, while the menu item is disabled, and the action gets the real menu item as its sender.
- An action bound with `--receiver current` or `--receiver hook` that a menu item can also send is refused while the app would show that item disabled.
- A member of the app delegate binds with `--receiver current` and runs on `NSApp.delegate`. Before, the only way in was a new delegate for every call.
- Fixed: a write on a newly opened document could be refused as a duplicate of the same write on a document that was closed before it, because the new object was allocated at the old one's address.
- Fixed: a write pinned to table rows could be refused right after the table reloaded, with nothing changed by the user.
- `ErgonLiveObject.replace(_:in:with:)` changes text from code the way AppKit expects. `insertText` is typing, so the user's automatic substitutions rewrite it after the approval.
- A `FileDocument` struct binds with `--receiver current` and `.ergonLive($document)`, mutating members included.
- `--receiver current` also finds the model class of the front SwiftUI window, attached with `.ergonLive(model)`. A table, an outline or a SwiftUI `List` pins a write to its selected rows. [docs/live-writes.md](docs/live-writes.md) is the guide.
- `ergon call` runs one read through the built app and prints the line that records its result as the example.
- `ergon verify` calls every read with an example through an isolated `codex app-server` and compares the result by type and value. `--direct` skips Codex. `--repeat N --json` reports timings.
- `ergon verify --writes` checks every write without running it: listed as a write, the approval and repeat rules from `ergon.json`, and refused with `app_not_running` while the app is closed. `--writes --live` walks Deny, Approve and a repeat in the open app with the developer pressing the buttons.
- `ergon add --write` takes `--strong`, `--exactly-once` and `--repeatable`.
- `ergon add --read` refuses a function whose body shows signs of changing something, such as a file write, a default, an assignment to state or a save. `--accept-effect` adds it anyway and records the accepted hints in `ergon.json`. `ergon doctor` (`read_with_effect`) and `ergon verify` warn when a read shows a hint nobody accepted.
- `ergon generate`, `ergon remove` and `ergon list` keep the generated files in step with `ergon.json` and refuse to overwrite hand-edited ones without `--force`.
- `scripts/install.sh` builds the CLI from a checkout and installs it to `~/.local/bin` or a chosen prefix.

### The `ErgonMCP` library

- A stdio MCP server for selected reads and approved writes, running on macOS 14 and later.
- `WriteAlert`: an approval sheet on the app's window, or a standalone panel for an app with no window. Deny is the default.
- Writes run once per call. The same call within 10 minutes is refused as a duplicate; `exactlyOnce()` makes that permanent and `repeatable()` turns it off. A client can name an operation with `_meta["dev.ergon/idempotencyKey"]`. A client that disconnects while the prompt is open gets a denial, and a prompt nobody answers for 300 seconds is denied.
- The live socket holds back a client that does not read its answers instead of buffering for it, reads a long line in linear time, and no longer dies of SIGPIPE when a client resets its connection.
- Optional `about:` text turns on one MCP resource, `ergon://<app>/about`, that describes the app and its exposed actions for a model. Off by default. `ergon add --about` and `ergon generate --about` record it in `ergon.json` and generate the argument.
- `ergon log --export <file>` writes an app's receipts to one signed file, and `ergon log verify <file> [--key fingerprint]` checks it from the file alone. `ergon log --export-key` prints the signing key's fingerprint.
- Fixed: `ergon log --limit` was ignored.
- 2026-07-28 clients are named from `io.modelcontextprotocol/clientInfo` on each request, so the prompt and the receipts say who asked without a handshake. Per-request fields without a protocol version now get `-32602` instead of `-32002`.
- Call limits: each client gets a burst and a steady rate for reads and for writes (`MCPServer.limits`, standard 60 reads then 10 a second, 5 writes then one every two seconds), and all clients together four times that. Over the limit a call fails with `rate_limited` and `retryAfterSeconds`.
- Writes that arrive while a prompt is open now wait in line (up to eight) instead of failing with `write_pending`. The sheet shows how many are waiting and has Deny All. `PendingWrites.current` gives a custom prompt the same count and `denyAll()`.
- `AIPause`: a switch the app can bind to a menu item. While set, every call fails with `paused`.
- Fixed: the duplicate rules were kept per log file. An app that got `receipts-<pid>.jsonl` because a client's own process held `receipts.jsonl` forgot its `exactlyOnce` writes and its 10 minute window at the next launch. The rules now read every receipt log in the app's folder, the logs share one key, and two processes reserve under a lock.
- A `receipts.jsonl` over 4 MiB is set aside as `receipts-archive-<time>.jsonl` at the next start. Nothing is deleted and its writes still count as duplicates.
- `docs/security.md` has a threat model that ties each claim to a test.
- Each receipt names the calling client in an optional `client` field. Older logs stay valid. A call refused because the user turned access off carries the code `access_off`.
- The in-app model path uses the same 10 minute duplicate window as MCP, instead of refusing a repeated intent forever.
- `requiringDeviceOwner()` asks for Touch ID or the password after the prompt for chosen writes.
- Several AI clients can be connected to one running app at once, with one write waiting for a decision at a time. The prompt names the client that asks.
- A failed call carries a stable code in `_meta["dev.ergon/error"].code`, listed in [docs/mcp.md](docs/mcp.md#what-a-client-can-rely-on).
- When the app is closed, reads are served from the `mcp` process and writes fail with a message to open the app.
- Local receipts in a hash-chained log, with keyed digests (HMAC-SHA256) of arguments and results instead of their text.

### Examples and docs

- [Quickstart](docs/quickstart.md) from a copy of `Examples/Timesheet` to a Codex-verified call, including limits, checks and writes.
- `Examples/Maccy`: an existing App Intent bound from source.
- `Examples/CotEditor/Live`: a live write in CotEditor with in-app approval and native Undo.

### Also in the repository

The `Ergon` library with on-device model routing, the playground and iOS demo, and the Node.js `Connect` kit. These are earlier experiments and are not part of the 0.1.0 install path.

### Not done

- No tagged release or Swift package index entry. `Formula/ergon.rb` is HEAD only and no tap serves it yet.
- Claude Desktop has not been tested.
- `ergon add` does not edit Xcode projects.
