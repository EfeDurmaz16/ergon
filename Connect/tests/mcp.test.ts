import assert from "node:assert/strict"
import { test } from "node:test"
import { spawnSync } from "node:child_process"
import { fileURLToPath } from "node:url"
import { bookTools } from "../src/books.ts"
import { createMCP, validMCPHeaders } from "../src/mcp.ts"

const app = { appId: "books", tools: bookTools }
const legacy = "2025-11-25"
const modern = "2026-07-28"
const _meta = { "io.modelcontextprotocol/protocolVersion": modern, "io.modelcontextprotocol/clientCapabilities": {} }
const call = { name: "books-searchBooks", arguments: { query: "Swift" } }
const init = { protocolVersion: legacy, capabilities: {}, clientInfo: { name: "test", version: "1" } }
const rpc = (method: string, params: object = {}) => ({ jsonrpc: "2.0", id: "sample", method, params })

test("legacy stdio requires initialization, ignores notifications and rechecks reads for each call", async () => {
  let online = true
  const calls: unknown[] = []
  const handle = createMCP({
    connectedApps: async () => online ? [app] : [],
    async call(...args) { calls.push(args); return "Swift by Example" },
  }, "stdio")
  const invoke = (params: object) => handle(rpc("tools/call", params))
  assert.equal((await invoke(call))?.error?.code, -32002)
  assert.equal((await handle(rpc("initialize", init)))?.result?.protocolVersion, legacy)
  assert.equal((await invoke(call))?.error?.code, -32002)
  await handle({ jsonrpc: "2.0", method: "notifications/initialized" })
  const listed = await handle(rpc("tools/list"))
  assert.deepEqual(listed?.result?.tools, [{
    name: call.name, description: bookTools[0]!.description, inputSchema: bookTools[0]!.inputSchema,
    outputSchema: { type: "object", properties: { value: { type: "string" } }, required: ["value"], additionalProperties: false },
    annotations: { readOnlyHint: true },
  }])
  assert.equal(await handle({ jsonrpc: "2.0", method: "tools/call", params: call }), undefined)
  assert.equal((await invoke({ name: "books-bookmarkBook", arguments: { title: "Swift" } }))?.error?.code, -32602)
  for (const args of [null, {}, { query: 1 }, { ...call.arguments, approval: true }]) {
    assert.equal((await invoke({ ...call, arguments: args }))?.result?.isError, true)
  }
  assert.deepEqual((await invoke(call))?.result, {
    content: [{ type: "text", text: "Swift by Example" }], structuredContent: { value: "Swift by Example" },
  })
  online = false
  assert.equal((await invoke(call))?.error?.code, -32602)
  assert.deepEqual(calls, [["books.searchBooks", call.arguments, true]])
})

test("modern requests carry inline metadata and never reveal upstream errors", async () => {
  const handle = createMCP({
    connectedApps: async () => [app],
    async call() { throw new Error("private") },
  })
  const discover = await handle(rpc("server/discover", { _meta }))
  assert.deepEqual(discover?.result?.supportedVersions, [modern, legacy])
  const wrong = { "io.modelcontextprotocol/protocolVersion": "wrong" }
  assert.equal((await handle(rpc("tools/list", { _meta: wrong })))?.error?.code, -32022)
  const missing = { "io.modelcontextprotocol/protocolVersion": modern }
  assert.equal((await handle(rpc("tools/call", { ...call, _meta: missing })))?.error?.code, -32602)
  assert.equal((await handle(rpc("tools/list", { _meta })))?.result?.cacheScope, "private")
  const failure = await handle(rpc("tools/call", { ...call, _meta }))
  assert.equal(failure?.result?.resultType, "complete")
  assert.equal(failure?.result?.isError, true)
  assert.doesNotMatch(JSON.stringify(failure), /private/)
})

test("HTTP request metadata must agree with the routing headers", () => {
  assert.equal(validMCPHeaders(rpc("initialize", init), {}), true)
  const request = rpc("tools/call", { ...call, _meta })
  const headers = { "mcp-method": "tools/call", "mcp-name": call.name, "mcp-protocol-version": modern }
  assert.equal(validMCPHeaders(request, headers), true)
  for (const field of Object.keys(headers)) {
    assert.equal(validMCPHeaders(request, { ...headers, [field]: "other" }), false)
    assert.equal(validMCPHeaders(request, { ...headers, [field]: undefined }), false)
  }
  assert.equal(validMCPHeaders(rpc("tools/call", call), headers), false)
})

test("stdio emits JSON only and recovers from a malformed frame", () => {
  const script = fileURLToPath(new URL("../src/stdio.ts", import.meta.url))
  const result = spawnSync(process.execPath, ["--experimental-strip-types", script], {
    env: { ERGON_CLIENT_TOKEN: "x".repeat(32) },
    input: "broken\n" + JSON.stringify(rpc("initialize", init)) + "\n",
    encoding: "utf8", timeout: 5000,
  })
  assert.equal(result.status, 0)
  const lines = result.stdout.trim().split("\n")
  assert.equal(lines.length, 2)
  assert.equal(JSON.parse(lines[0]!).error.code, -32700)
  assert.equal(JSON.parse(lines[1]!).result.protocolVersion, legacy)
})
