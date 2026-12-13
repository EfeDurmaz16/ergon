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

In a Swift host that imports `Ergon`, `ErgonMCP`, and `Foundation`, construct one
server per peer on the main actor. Pass a new receipt file URL for each server.

```swift
let server = try MCPServer(
    toolsets: myToolsets,
    exposing: ["lookupProject"],
    receiptsURL: logURL
)
if let reply = await server.handle(line) {
    try FileHandle.standardOutput.write(contentsOf: Data((reply + "\n").utf8))
}
```

The allowlist applies to listing and dispatch. Unknown names and writes fail at
setup. Calls use `Ergon.invokeTool` and its read gate. Review every exposed
handler yourself. Reads can reveal private data, make network requests, and
record inputs and outputs in plaintext receipts. Only expose data the caller
may read. The host owns authorization, log retention, and permission checks.
Keep handler diagnostics off stdout.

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
