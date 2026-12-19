// Protocol fixture standing in for an app binary launched with `mcp`.
// Not an Ergon app. Mode comes from the wrapper script, never from the client.
import { createInterface } from "node:readline"

const [, , , app = "fixture", mode = "ok"] = process.argv
if (mode === "crash") { console.error("fatal: could not open store"); process.exit(3) }
if (mode === "noisy") console.log("App launched, loading window")
const tool = { name: "search", description: "Search " + app + " items",
  inputSchema: { type: "object", properties: { query: { type: "string" } }, required: ["query"] },
  annotations: { readOnlyHint: true } }
const send = m => process.stdout.write(JSON.stringify({ jsonrpc: "2.0", ...m }) + "\n")
createInterface({ input: process.stdin }).on("line", line => {
  const m = JSON.parse(line)
  if (mode === "hang") return
  if (m.method === "initialize") send({ id: m.id, result: {
    protocolVersion: mode === "old" ? "2024-11-05" : m.params.protocolVersion,
    capabilities: { tools: {} }, serverInfo: { name: app, version: "1.0" }, _meta: { "dev.ergon/sdk": { version: mode === "newsdk" ? "9.0.0" : "0.1.0" } } } })
  else if (m.method === "tools/list") send({ id: m.id, result: { tools: mode === "notools" ? [] : [tool] } })
  else if (m.method === "tools/call") {
    const value = app + ": " + m.params.arguments.query
    send({ id: m.id, result: { content: [{ type: "text", text: value }], structuredContent: { value } } })
  } else if (m.id !== undefined) send({ id: m.id, error: { code: -32601, message: "Method not found" } })
})
