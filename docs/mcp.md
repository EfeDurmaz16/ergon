# Local MCP server

Run `swift build --product ErgonMCPServer` on macOS. Use the absolute path from
`swift build --show-bin-path` followed by `/ErgonMCPServer` as your MCP client's
stdio command. No arguments, model, API key, or network connection are needed.
The example exposes only `getNextMeeting` from an in-memory workspace. It never
registers EventKit or the rest of the device toolkit.

## Try it from a shell

Run from the package root after building.

```sh
"$(swift build --show-bin-path)/ErgonMCPServer" <<'JSON'
{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"example","version":"1"}}}
{"jsonrpc":"2.0","method":"notifications/initialized"}
{"jsonrpc":"2.0","id":2,"method":"tools/list"}
{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"getNextMeeting","arguments":{}}}
JSON
```

Expect three replies, one for each request with an ID. The last reply contains
`Design Review at 10:00`. Closing stdin exits the process and removes its
temporary receipt directory on normal shutdown.

## Embed a read tool

In a Swift host that imports `ErgonMCP` and `Foundation`, construct one
server per peer on the main actor. Pass a new receipt file URL for each server.
`ErgonMCP` depends only on the model-free `ErgonCore`, so it runs on macOS 13
and does not load FoundationModels.

```swift
let server = try MCPServer(
    actions: myActions,  // [DynamicTool]
    exposing: ["lookupProject"],
    receiptsURL: logURL
)
if let reply = await server.handle(line) {
    try FileHandle.standardOutput.write(contentsOf: Data((reply + "\n").utf8))
}
```

The allowlist applies to listing and dispatch. Unknown names and writes in
`exposing` fail at setup. Calls run through `ActionRuntime`, which records the same receipts and
derives the same idempotency keys as `Ergon.invokeTool`. Review every exposed
handler yourself. Reads can reveal private data and make network requests. Receipts
hold keyed digests of inputs and outputs by default, and their text only with
`receiptContent: .full`. Only expose data the caller may read. See
[what Ergon protects](security.md). The host owns authorization, log retention, and permission checks.
Keep handler diagnostics off stdout.

## Opt into host-confirmed writes

The bundled executable stays read-only. A host can separately allow actions
whose effect is `.irreversible`. Auto-running reversible tools are rejected.

```swift
let server = try MCPServer(
    actions: myActions, exposing: ["lookupProject"],
    allowingWrites: ["saveDraft"], receiptsURL: privateLogURL
) { action in
    await editor.confirm(action)  // Host UI, separate from the MCP connection.
}
```

For every new action, show the tool name, preview and resolved `argumentsJSON`.
Return true only on explicit consent for that action. Deny on dismissal. Never
take consent from client input or metadata. Expose only local handlers whose
return means success and whose throw guarantees no effect. Avoid HTTP writes
with ambiguous delivery. Keep previews pure and successful outputs safe to share.

Use a dedicated, persistent receipt log per trusted peer and workspace, with
one writer at a time. The same tool and resolved arguments share a key across
request IDs and restarts with that log, and a success counts as a duplicate for
10 minutes unless the tool says otherwise (see Repeats below). Denied or failed
writes can be requested again. Duplicates, unresolved runs, denial and failure return `isError`.
Only a newly successful write returns the handler output.

After initialization, send this line to your own stdio host. Deny once, then
allow a fresh request. A third call with the same arguments must report a duplicate.

```json
{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"saveDraft","arguments":{"text":"demo"}}}
```

## What a client can rely on

This is the contract for code that calls an Ergon app. The text in `content` is written for people and models and may change. The fields below will not change without a version bump.

**Error codes.** A failed `tools/call` has `isError: true` and a code in `_meta["dev.ergon/error"].code`:

| Code | Meaning | Did anything run? |
|---|---|---|
| `app_not_running` | The app is closed and this call needs it open | No |
| `input_rejected` | The arguments do not match the schema, or the app's own check refused them | No |
| `denied` | The user said no, or the client went away while the prompt was open | No |
| `approval_timeout` | Nobody answered the prompt in time (300 s by default) | No |
| `strong_auth_failed` | Approved in the app, but Touch ID or the password did not succeed | No |
| `duplicate` | The same write already ran. `windowSeconds` is set when a time window applies | Not again |
| `unresolved` | An earlier run of the same write never recorded how it ended | Unknown, check the app |
| `write_pending` | Too many other writes are waiting for a decision. Retry after they are decided | No |
| `client_closed` | The client closed its input before the write started | No |
| `context_changed` | Approved, but the app's state changed meanwhile | No |
| `tool_failed` | The tool's own code ran and threw. For a write, part of its change may have happened | No effect |
| `unverified` | The outcome could not be recorded or read back | Unknown, check the app |
| `access_off` | The user turned AI access, or this tool, off in the app's settings | No |
| `paused` | The user paused AI access to the app | After they resume |
| `rate_limited` | Too many calls in a short time. `retryAfterSeconds` says how long to wait | Yes, after that time |

Through `ergon catalog mcp` a client can also get the catalog's own codes, explained in [local-catalog.md](local-catalog.md#error-codes): `unknown_tool`, `command_changed`, `effect_changed`, `app_paused`, `unknown_app`, `allowlist_unreadable`, `app_missing`, `unknown_resource`, `launch_failed`, `launch_timeout` and `app_unreachable`. `ErgonClient` knows every code on this page; any other arrives as `.unknown` with its text.

An app can add its own codes by throwing a `ToolRefusal`. Codes are lowercase letters, digits and underscores.

**Repeats.** Each listed write states its rules in `_meta["dev.ergon/write"]`:

```json
{"approval": "prompt", "duplicates": "window", "windowSeconds": 600, "clientKey": true}
```

- `duplicates: "window"`: the same tool and arguments within `windowSeconds` of a success is a `duplicate`. Later it can run again, after a new approval.
- `duplicates: "exactlyOnce"`: the same tool and arguments never runs twice.
- `duplicates: "repeatable"`: never a duplicate. Every call is asked and runs if approved. `ergon add` chooses this for a write with no arguments.
- `approval: "deviceOwner"`: after the prompt in the app, the system asks for Touch ID or the password.

**Tools that need the running app.** A tool that answers from what the app holds in memory is listed with `_meta["dev.ergon/needsApp"]: true`, a read as well as a write. While the app is closed a call to it fails with `app_not_running` and nothing of the tool runs, where other reads are still served. A client can use the mark to ask the user to open the app first. See [tools that need the running app](live-context.md#tools-that-need-the-running-app).

**Client keys.** Where `clientKey` is true, a write call may name its operation:

```json
{"method": "tools/call", "params": {"name": "logWork", "arguments": {"minutes": 30},
  "_meta": {"dev.ergon/idempotencyKey": "9f1c2e7a"}}}
```

The key is 1 to 128 visible ASCII characters. The same key with the same tool and arguments is the same operation: a retry is a `duplicate` for as long as the receipt log lives. A new key is a new operation, so the same arguments can run again inside the window, after the user approves again. Without a key the window decides. `exactlyOnce` tools ignore the key.

**Correlation id.** A client can send `_meta["dev.ergon/correlationId"]` on any `tools/call`, read or write: one id for every call of one turn, 1 to 128 visible ASCII characters (anything else is a JSON-RPC `-32602` and nothing runs). Each receipt the call writes, including a write's pending marker, carries it as `correlation: {id, seal}`. It changes nothing about approval: each write is still approved in the app that runs it. The field sits outside `hash`, so an `ergon log` built before it verifies the chain and ignores the field. It is tied to the line through `id` instead: a receipt with a correlation has a version 8 `id`, the first 16 bytes of SHA-256 over `dev.ergon/correlation/v1`, the id and the random `seal`, joined by newlines. An edit to the correlation alone (changed, added, removed or moved to another line) then breaks that line for the store and for `ergon log`, which reports "its correlation id does not match its receipt id". Like the chain, this detects edits that do not rebuild the chain: there is no key, so someone who can rewrite the log and its `.head` can also make a new id and rehash every line after it. A keyed seal (HMAC under the log's `.key`) would not change that, because the same user can read the key, and it would stop an exported log from being checked without the key. Two limits follow:

- The id is the client's claim, a label like the client name. Any client can send any id, nothing ties it to the client's session, and the approval prompt does not show it. Use it to find one turn's calls, not to prove who made them.
- An `ergon log` built before the field does not check it. On a log or export whose correlation was stripped or changed, an older `ergon log --verify` says the chain holds while a current one reports the broken line. Verify with a current `ergon log`.

`ergon log --correlation <id>` shows one turn's calls in an app's log.

**Several clients.** A running app serves up to eight clients at once over its socket, each with its own handshake. Reads are answered for all of them. One write is put to the user at a time across all clients. A write that arrives meanwhile waits in line, up to eight of them (`MCPServer.maximumWaitingWrites`), and is shown when its turn comes, with a preview made then; one more gets `write_pending` at once. The sheet says how many are waiting and offers Deny All, which denies the request on screen and every waiting one. A waiting write whose client goes away gives up its place and is never shown. The prompt names the asking client by the `clientInfo.name` it sent in `initialize`. That name is the client's own claim, not an identity check. The same name, cleaned and cut to 64 characters, is written to each receipt as `client`; receipts from a client that gave no name leave the field out. A client that sends requests faster than it reads the answers is held back: the app stops reading from it until its answers have left, and other clients are served meanwhile. A line longer than 8 MiB closes that connection. Through the catalog the app is told `<client> via Ergon catalog`, with the client's name cleaned and cut to 20 characters. That is a label too: a client that connects to the app's socket directly can send the same text.

## Your own approval prompt and the line behind it

`WriteAlert.confirm` shows the count and Deny All for you. A prompt of your own reads the same from `PendingWrites.current` inside `confirmWrite`:

```swift
confirmWrite: { approval in
    let line = PendingWrites.current        // nil outside confirmWrite
    line?.changed = { updateBadge(line?.waiting ?? 0) }
    switch await myPrompt(approval, waiting: line?.waiting ?? 0) {
    case .approve: return true
    case .deny: return false
    case .denyAll:
        line?.denyAll()
        return false
    }
}
```

`denyAll()` denies the write being asked about and every write waiting behind it. None runs, the waiting ones are never shown, and each gets a denied receipt. A request that arrives later is asked as usual.

## Call limits and the pause switch

Each client may make 60 reads at once and 10 a second after that, and 5 writes at once and one every two seconds after that. All clients together have four times one client's allowance, so reconnecting does not buy a new one for long. A call over the limit fails with `rate_limited` and `retryAfterSeconds`. It does not run, and for a write nobody is asked. Listing, `ping` and malformed requests are not counted.

```swift
server.limits = CallLimits(reads: .init(burst: 20, perMinute: 120), writes: .init(burst: 2, perMinute: 6))
server.limits = .unlimited
```

`limits` is a property of `MCPServer`, and a parameter of `serveIfRequested` and the static `serveOverSocket`. Generated code uses the standard limits unless ergon.json has `callLimits`: `ergon generate --call-limits reads=120/1200,writes=5/30` sets them for the `mcp` entry and the live server alike, `--call-limits standard` removes them, and `ergon doctor` shows the numbers in effect.

Generated code also gives the app `ErgonActions.setAIPaused(_:)` and `ErgonActions.isAIPaused`, to wire the pause to a menu item or a button of its own.

The pause switch stops every call until it is turned back on. Bind it to a menu item:

```swift
Toggle("Pause AI access", isOn: Binding(
    get: { AIPause.isPaused(app: "Timesheet") },
    set: { try? AIPause.set($0, app: "Timesheet") }))
```

While paused, each call fails with `paused` and the text "AI access to Timesheet is paused. Resume it in Timesheet, then try again." Tools stay listed. The switch is an empty file named `paused` next to the receipt log, so it holds for a client's own `<App> mcp` process too, and it stays set when the app quits. Use the app name you gave `serveIfRequested`.

## The about resource

Off by default. Turn it on with a sentence or two on what the app is:

```bash
ergon generate --about 'Tracks hours per project for freelancers.'
```

`ergon add` takes the same `--about`. The text is kept in `ergon.json` and passed to every generated server call; `--about ''` removes it. In hand-written code, pass `about:` to `MCPServer.serveIfRequested` and `serveOverSocket`, or set `MCPServer.about`.

The server then declares the `resources` capability and serves one resource, `ergon://<app>/about` (the app's name in lowercase letters, digits and hyphens), as `text/markdown`: the app's name, your summary, and every exposed action with its description and rules. `resources/list` returns that one entry, `resources/templates/list` is empty, and `resources/read` of any other address is an error (`-32602`, or `-32002` for a 2025-11-25 client).

The text holds nothing `tools/list` does not: it follows the user's access switches and says when the app is closed. It is read with nobody asked, so write only what you would put on the app's website. The summary is cut to 2000 characters and stripped of control and format characters. There are no subscriptions and no other resources. `ergon catalog mcp` does not forward it yet.

## Typed read results

For [typed Swift reads](swift-actions.md) returning a scalar, an array of supported scalars, or an `ActionOutputObject` (scalar, nullable, array and one level of nested object fields), both protocol revisions advertise an object output schema. Optional fields use `"type": ["string", "null"]` and are left out of `required`. Every result is checked against the schema first; a mismatch is a tool error, never partial structured content. A successful call returns the original text plus `structuredContent` with a `value` field. String results remain strings, including text like `true`. Integers outside the exact JSON range fail this check. Writes, legacy tools and custom output shapes outside this subset retain text results only.

## Large results

A generated read that returns an array hands out one page per call, so one call cannot flood a client. The tool gains two optional inputs: `limit` (50 unless given, 200 at most) and `offset`. When items are left out, the result carries a second text block, `Truncated: showing items 1 to 50 of 120, 70 more. Call again with offset 50 for the next page.`, and `_meta["dev.ergon/page"]` with `total`, `offset`, `returned` and, when more remain, `nextOffset`. The first text block and `structuredContent.value` stay the page itself. A function that already has an input named `limit` or `offset` is left as it is. In hand-written tools, call `ResultPage.page(items, limit:offset:)`.

## Errors the app throws

A write that ends without its result says how far it got, in its text and in `dev.ergon/error.stage`:

| `stage` | Text starts | What happened |
|---|---|---|
| `refused` | the app's sentence | The app's check refused the call. Nobody was asked. |
| `not_run` | "Approved, but not run:" | The person approved, then the app's check refused, or the write refused on purpose before changing anything. |
| `ran` | "Approved and run in <App>, but it failed" | The write's own code ran and threw. Do not assume nothing changed. |

An error from the app's own code reaches the client as a sentence and a `dev.ergon/error` code only where that is safe (`ToolFailure`): a `LocalizedError` keeps its sentence, an enum error gives its case name as the code (`projectNotFound` as `project_not_found`), common `CocoaError` and `URLError` codes get a fixed sentence with no path, and anything else stays "Tool call failed." with `tool_failed`. Associated values are never sent. An app that wants its own sentences kept in the app sets `ToolFailure.sendsErrorDescriptions = false` once at launch; codes still go out.

## Protocol scope

- One newline-delimited JSON-RPC message at a time. No subscriptions, concurrent
  calls, in-flight cancellation, HTTP transport, or remote authentication.
- [2025-11-25](https://modelcontextprotocol.io/specification/2025-11-25/basic/lifecycle)
  supports `initialize`, `notifications/initialized`, and `ping`.
  [2026-07-28](https://modelcontextprotocol.io/specification/2026-07-28/basic/versioning)
  supports `server/discover` and requires protocol version and client capabilities
  in each request's `params._meta`.
- A 2026-07-28 client needs no handshake: it may send `server/discover` first, or go straight
  to `tools/list` and `tools/call`. Each result carries `resultType: "complete"`, and the lists
  and `server/discover` carry `ttlMs: 0` and `cacheScope: "private"`, because what is listed
  follows the user's switches. The client is named from `io.modelcontextprotocol/clientInfo`
  in the request's `_meta`, for the prompt and the receipt, as its own claim.
- One connection may use both: a client can probe `server/discover` and then still `initialize`.
  A version the server does not speak gets `-32022` with `data.supported` and `data.requested`.
  Modern per-request fields without the version get `-32602`. `ping` and the handshake exist
  only in 2025-11-25.
- No push of list changes. The app's server declares no `listChanged`, answers
  `subscriptions/listen` with `-32601`, and marks its lists `ttlMs: 0`, so a client asks again
  before it relies on a list. A switch the person flips is enforced at the next call whether or
  not the client has asked again. Why not `subscriptions/listen`: the revision makes it optional,
  it would have this server write to the client while a request is still open, and the server
  answers one message at a time on purpose, since that order is what the approval queue and the
  receipt log rely on. The catalog (`ergon catalog mcp`) does send
  `notifications/tools/list_changed` to 2025-11-25 clients when an app is allowed or denied.
- Both support `tools/list` (one page) and `tools/call` (text results). Tool
  arguments are flat objects containing strings, booleans, numbers, or integers.
  Unknown fields are rejected. Use string IDs for large values. Numeric request IDs
  and integer arguments must be within the exact JSON integer range of a Double.
