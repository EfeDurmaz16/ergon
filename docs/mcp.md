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
`ErgonMCP` depends only on the model-free `ErgonCore`, so it runs on macOS 14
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
handler yourself. Reads can reveal private data, make network requests, and
record inputs and outputs in plaintext receipts. Only expose data the caller
may read. The host owns authorization, log retention, and permission checks.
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
request IDs and restarts with that log. Denied or failed writes can be requested
again. Completed or unresolved duplicates, denial and failure return `isError`.
Only a newly successful write returns the handler output.

After initialization, send this line to your own stdio host. Deny once, then
allow a fresh request. A third call with the same arguments must report a duplicate.

```json
{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"saveDraft","arguments":{"text":"demo"}}}
```

## Typed read results

For [typed Swift reads](swift-actions.md) returning a scalar, an array of supported scalars, or an `ActionOutputObject` (scalar, nullable, array and one level of nested object fields), both protocol revisions advertise an object output schema. Optional fields use `"type": ["string", "null"]` and are left out of `required`. Every result is checked against the schema first; a mismatch is a tool error, never partial structured content. A successful call returns the original text plus `structuredContent` with a `value` field. String results remain strings, including text like `true`. Integers outside the exact JSON range fail this check. Writes, legacy tools and custom output shapes outside this subset retain text results only.

## Protocol scope

- One newline-delimited JSON-RPC message at a time. No subscriptions, concurrent
  calls, in-flight cancellation, HTTP transport, or remote authentication.
- [2025-11-25](https://modelcontextprotocol.io/specification/2025-11-25/basic/lifecycle)
  supports `initialize`, `notifications/initialized`, and `ping`.
  [2026-07-28](https://modelcontextprotocol.io/specification/2026-07-28/basic/versioning)
  supports `server/discover` and requires protocol version and client capabilities
  in each request's `params._meta`.
- Both support `tools/list` (one page) and `tools/call` (text results). Tool
  arguments are flat objects containing strings, booleans, numbers, or integers.
  Unknown fields are rejected. Use string IDs for large values. Numeric request IDs
  and integer arguments must be within the exact JSON integer range of a Double.
