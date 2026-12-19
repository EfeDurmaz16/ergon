# Calling Mac apps through the Ergon catalog

This page is for people who build an AI client, or an agent that runs inside one, and want to call Mac apps through Ergon. The user adds one MCP entry, `ergon catalog mcp`. You write one integration, and it covers every app the user allows.

The hard parts come first: writes, refusals, and what the catalog does not promise. Then discovery and naming.

A runnable client is in [Examples/CatalogClient](../Examples/CatalogClient/catalog_client.py). It uses only the Python standard library. A Swift app can use the `ErgonClient` library instead; see [Swift client](#swift-client).

## Writes

A write is any tool whose `annotations.readOnlyHint` is not `true`. Through the catalog, a write works the same as when the app is called directly:

- **The user approves it in the app.** The running app shows its own prompt, a sheet on its window or a panel. The prompt names the asking client by the `clientInfo.name` that reached the app; through the catalog, that is `<your client name> via Ergon catalog`. Your client cannot approve, skip or answer the prompt. The catalog cannot either.
- **One write is asked about at a time.** A write sent while a prompt is open waits in line and gets its answer when the user reaches it, so a write call can take as long as the prompts before it. Up to eight wait; one more gets `write_pending` at once, so retry later. The user can deny every waiting write at once, and each is then `denied`.
- **The prompt times out.** With no answer in 300 s (the default), the result is `approval_timeout` and nothing runs. Keep your own call timeout above that, or the user may approve after you stopped waiting.
- **A closed app cannot approve.** By default a write to a closed app fails with `app_not_running` and runs nothing. Tell the user to open the app, then retry. If the user ran `ergon catalog allow <app> --writes --launch`, the catalog opens the app first and waits up to 30 s for it. That can fail with `launch_failed` or `launch_timeout`, and nothing runs. `ergon_apps` tells you which case applies before you call (see below).
- **Repeats are governed by the app.** Each write tool lists its rule in `_meta["dev.ergon/write"]`, which the catalog passes through in `tools/list` unchanged:
  - `duplicates: "window"`: the same arguments within `windowSeconds` of a success return `duplicate`.
  - `duplicates: "exactlyOnce"`: the same arguments never run twice.
  - `duplicates: "repeatable"`: every call is asked again.
  - `approval: "deviceOwner"`: after the prompt, the system asks for Touch ID or the password.
- **Name your operation, so a retry is the same write.** Where the write's `clientKey` is `true`, send a key with the call:

  ```json
  {"method": "tools/call", "params": {"name": "timesheet__logWork", "arguments": {"minutes": 30},
    "_meta": {"dev.ergon/idempotencyKey": "9f1c2e7a"}}}
  ```

  The catalog forwards this one `_meta` field to the app and drops the rest of your `_meta`. Use the same key when you retry after a timeout or a lost connection: if the first call ran, the retry returns `duplicate` and does not run again. Use a new key for a new operation. The key is 1 to 128 visible ASCII characters.
- **When you cannot tell whether a write ran.** `app_unreachable` (the app's server did not answer or exited), `unresolved` and `unverified` all mean the outcome is unknown. Do not retry with a new key. Retry with the same key, or ask the user to check the app.

## Refusals and error codes

A failed call has a stable code. Read the code, not the text: the text is written for people and may change.

- A tool result with `isError: true` carries `_meta["dev.ergon/error"].code`. The app's codes reach you unchanged through the catalog. The full list, with "did anything run?", is in [What a client can rely on](mcp.md#what-a-client-can-rely-on).
- The catalog adds its own codes, listed in [the local catalog](local-catalog.md#error-codes):
  - `launch_failed`, `launch_timeout` and `app_missing` (the app was moved or deleted): nothing ran.
  - `app_unreachable`: for a write, the outcome is unknown.
- A tool your client may not reach is a JSON-RPC error `-32602`, with a code in `error.data["dev.ergon/error"].code`. Nothing ran. `unknown_tool` covers a tool that is not registered or not allowed for this client; an app sends the same error for a name it does not serve. When this client had a grant for the app, the code says what changed and the message says what the user runs: `command_changed` (the app registered from another path), `effect_changed` (a read became a write, or the reverse), `allowlist_unreadable` (`allowed.json` is damaged, so nothing is served), `app_paused` (the user paused this client's grant; it comes back when they resume it).

## Discovery: `ergon_apps`

`ergon_apps` is a read with no arguments, always first in `tools/list`. It returns the apps this client may use, without starting any of them:

```json
[{"id": "timesheet", "name": "Timesheet", "tools": 2, "running": false,
  "writes": ["timesheet__logWork"], "writesWhenClosed": "fail", "installed": true}]
```

- `running`: the app is open now.
- `writes`: the allowed writes, by catalog name.
- `writesWhenClosed`: what a write does while the app is closed.
  - `fail`: the user must open the app first.
  - `open`: the catalog opens it, then the app asks the user.
  - `run`: the app has no live window to approve in; its own server handles the write.
  - `none`: no writes are allowed.
- `installed`: false when the app was moved or deleted since it registered. Its calls fail with `app_missing` until the user opens it again.

Call `ergon_apps` before a write so the model can tell the user what will happen. For example: "Timesheet is closed; open it and I will log the time."

## Tool names

Every app tool is listed as `<app-id>__<tool>`, such as `timesheet__hoursLogged`.

- An app id is kebab case: lowercase letters and digits joined by single hyphens, starting with a letter, at most 32 characters, never `_`. Split a catalog name at its first `__`.
- A whole name is at most 64 characters. A longer one is left out of the list.
- Each description starts with `[App name] `.
- `ergon_apps` has no `__`, so no app tool can take its name.

The rules are pinned by tests: [naming contract](local-catalog.md#naming-contract).

## When the list changes

The user allows, denies and registers apps while your session is open. An allowed app also opens and quits. On each of these, the catalog sends `notifications/tools/list_changed`, and it declares `capabilities.tools.listChanged: true`. When you get the notification, call `tools/list` again.

If your client does not re-list, the first list goes stale, but calls stay correct. The catalog checks the allowlist on every call: a denied tool gets `unknown_tool`, and a newly allowed tool works when called by name.

The catalog also sends `notifications/resources/list_changed` at the same moments.

## Resources

`resources/list` returns one resource for each app your client may use: its about page at `ergon://<app-id>/about`. The catalog writes that page for your client: what the app is, and only the actions your client was granted, under their catalog names. Read it with `resources/read` before you pick a tool. A read never opens an app and runs no action. An address your client cannot reach gets JSON-RPC `-32002` with `unknown_resource`; a moved app gets `app_missing`, and an app that did not answer gets `app_unreachable` (both JSON-RPC `-32603`). Details are in [the local catalog](local-catalog.md#resources).

Codex 0.172 re-lists only with `features.mcp_tool_list_changed = true` in its config. Codex marks that setting as under development, and it is off by default. Without it, a new Codex session sees the change ([details](local-catalog.md#codex-and-toolslist_changed)).

## Protocol revisions

The catalog answers MCP 2026-07-28 per request (`server/discover`, `subscriptions/listen`, no handshake) and 2025-11-25 after `initialize`. On 2026-07-28, name your client in `_meta["io.modelcontextprotocol/clientInfo"].name` on every request: grants are per client name, and a request without it sees only what is allowed for every client. Details: [the local catalog](local-catalog.md#mcp-revisions).

## Lazy exposure

If the user turned on lazy mode (`ergon catalog expose lazy`, or `ergon catalog mcp --lazy`), `tools/list` holds `ergon_apps`, `ergon_search` and `ergon_activate` until you activate apps. Search with what the user wants to do, then either call `ergon_activate {"apps": [...]}` and list again after `notifications/tools/list_changed`, or call a returned tool by name: a granted tool runs whether or not its app is active. On 2026-07-28 the list never grows; `ergon_activate` returns the tools with their schemas in `descriptors` instead. `ergon_activate` with an app you may not use returns `isError` with `unknown_app`. Details: [the local catalog](local-catalog.md#lazy-exposure).

## Cross-app turns

A turn that reads from one app and writes to another is two plain calls. Send the same `_meta["dev.ergon/correlationId"]` on both, so both apps' receipts can be matched:

```json
{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"notes__findNote","arguments":{"title":"groceries"},
  "_meta":{"dev.ergon/correlationId":"7c3e5a1e-9b2d-4f60-8a41-2d9c0f6b3e58"}}}
{"jsonrpc":"2.0","id":8,"method":"tools/call","params":{"name":"tasks__addTask","arguments":{"text":"Buy milk"},
  "_meta":{"dev.ergon/correlationId":"7c3e5a1e-9b2d-4f60-8a41-2d9c0f6b3e58","dev.ergon/idempotencyKey":"7c3e5a1e-9b2d-4f60-8a41-2d9c0f6b3e58-1"}}}
```

- Each write is approved by the app that runs it, as always. The id grants nothing: a read does not make a later write approved, and a denied write in one app does not undo a read in another.
- There is no cross-app transaction. If the second app denies or fails, the first call has already happened; tell the user what ran.
- The id is your label, not a secret and not proof of anything: any client can send any id, the app does not tie it to your session, and the approval prompt does not show it. Use a fresh random one per turn, such as a UUID; it is 1 to 128 visible ASCII characters.
- `ergon log <app> --correlation 7c3e5a1e-9b2d-4f60-8a41-2d9c0f6b3e58` shows the turn's calls in each app. Receipt format: [MCP](mcp.md).

With the Swift client: `try await ergon.call("tasks__addTask", arguments: [...], correlationId: "7c3e5a1e-9b2d-4f60-8a41-2d9c0f6b3e58")`. Test: `CrossAppTests` in the root package.

## Per-client visibility

A user can allow an app for one client only, with `ergon catalog allow <app> --client <name>`. The catalog matches the `clientInfo.name` your client sends in `initialize`. Use a stable name with a fixed prefix. Known names are `codex-mcp-client`, `claude-code`, `claude-ai`, `cursor-vscode` and `Cursor` (Cursor CLI) ([table](local-catalog.md#per-client-grants)).

**This is a visibility preference, not a security boundary.** Your client names itself, and any local process can claim any name. Do not build access control on it. The boundaries that hold are the user's allowlist, which is read on every call, and the approval in the app for every write.

## What is not guaranteed

- **Text.** Error messages, descriptions and prompt wording may change. Codes and the fields above do not change without a version bump.
- **The list.** It reflects the moment you asked. An app can be denied or quit between `tools/list` and your call. Handle `unknown_tool` and `app_not_running` at any time.
- **Speed.** The first call to an app starts its server, and a write waits for a person. Neither has a time bound you can rely on, apart from the prompt timeout, 300 s by default.
- **Who sees the prompt.** The catalog does not know whether the user is at the Mac. A write to an unattended Mac ends in `approval_timeout`.
- **Opening apps.** The catalog never opens an app for a read. It opens one for a write only when the user allowed it with `--launch`.
- **Other `_meta`.** Only `dev.ergon/idempotencyKey` and `dev.ergon/correlationId` reach the app. Progress tokens and other `_meta` fields are dropped.
- **Identity.** `clientInfo.name` is a claim, both to the catalog and in the app's prompt.

## Swift client

`ErgonClient` is a library product of the root package for macOS 13 and later. It depends only on Foundation, and is a thin layer over the contract on this page. It starts `ergon catalog mcp`, speaks MCP over stdio, and turns refusals into typed errors.

```swift
import ErgonClient

let ergon = try await ErgonCatalogClient.connect(clientName: "my-assistant")
for app in try await ergon.apps() where app.writesWhenClosed == .fail && !app.running {
    print("\(app.name) must be open for a write")
}
let hours = try await ergon.call("timesheet__hoursLogged", arguments: ["project": "Acme"])
do {
    _ = try await ergon.call("timesheet__logWork", arguments: ["minutes": 30], idempotencyKey: "op-42")
} catch ErgonClientError.refused(let code, let message, _) {
    print(code, message)  // .appNotRunning, .denied, .duplicate, ...
}
await ergon.close()
```

The public surface:

```swift
public actor ErgonCatalogClient {
    /// Starts `<command> catalog mcp` and runs `initialize`. `command` defaults to `ergon` on PATH.
    public static func connect(
        command: URL? = nil, environment: [String: String]? = nil, clientName: String,
        clientVersion: String = "1", timeout: Duration = .seconds(600)
    ) async throws -> ErgonCatalogClient
    /// One element per `notifications/tools/list_changed`. Finishes when the client closes.
    public nonisolated let listChanges: AsyncStream<Void>
    /// `ergon_apps`.
    public func apps() async throws -> [ErgonApp]
    /// `tools/list`, without `ergon_apps`.
    public func tools() async throws -> [ErgonTool]
    /// `tools/call`. Throws `ErgonClientError` when the call fails.
    public func call(
        _ tool: String, arguments: [String: JSONValue] = [:], idempotencyKey: String? = nil, correlationId: String? = nil
    ) async throws -> ErgonResult
    /// `resources/list`: uri `ergon://<app-id>/<path>`, name, title, description, mimeType.
    public func resources() async throws -> [ErgonResource]
    /// `resources/read`. Throws `ErgonClientError.refused(.unknownResource, ...)` for an address you cannot reach.
    public func readResource(_ uri: String) async throws -> [ErgonResourceContents]
    public func close() async
}

public struct ErgonApp: Sendable, Equatable {
    public var id, name: String
    public var tools: Int
    public var running: Bool
    public var writes: [String]
    public var writesWhenClosed: WritesWhenClosed  // .fail, .open, .run, .none, .unknown(String)
    public var installed: Bool        // false: moved or deleted since it registered
}

public struct ErgonTool: Sendable, Equatable {
    public var name: String          // timesheet__hoursLogged
    public var appID, toolName: String
    public var description: String
    public var inputSchema: JSONValue
    public var outputSchema: JSONValue?
    public var effect: Effect         // .read when annotations.readOnlyHint is true, else .write
    public var writeRules: WriteRules? // _meta["dev.ergon/write"]: approval, duplicates, windowSeconds, clientKey
    public var needsApp: Bool          // _meta["dev.ergon/needsApp"]: only the running app answers; closed means app_not_running
}

public struct ErgonResult: Sendable, Equatable {
    public var structuredContent: JSONValue?
    public var value: JSONValue?      // structuredContent["value"], where tools put their result
    public var text: String           // the text content, joined
}

public enum ErgonClientError: Error, Sendable, Equatable {
    /// A refusal with a code: from the app, or from the catalog (`unknown_tool` included).
    /// `details` is the whole `dev.ergon/error` object, such as `windowSeconds` for a duplicate.
    case refused(ErgonErrorCode, message: String, details: JSONValue?)
    /// `isError` with no code.
    case failed(message: String)
    /// A JSON-RPC error with no Ergon code.
    case protocolError(code: Int, message: String)
    /// The catalog process could not start, exited, or did not answer in time.
    case transport(String)
}

public enum ErgonErrorCode: Sendable, Equatable {
    case appNotRunning, inputRejected, denied, approvalTimeout, strongAuthFailed, duplicate, unresolved,
         writePending, clientClosed, contextChanged, toolFailed, unverified,
         unknownTool, launchFailed, launchTimeout, appUnreachable,
         appMissing, commandChanged, effectChanged, allowlistUnreadable, unknownResource
    /// A code this version does not know. New codes never break a client.
    case unknown(String)
    public init(_ raw: String)
    public var rawValue: String
}
```

Everything it reads is described above, in [What a client can rely on](mcp.md#what-a-client-can-rely-on) and in [the local catalog](local-catalog.md). [Examples/SwiftCatalogClient](../Examples/SwiftCatalogClient) is a runnable command line version.
