import { spawnSync } from "node:child_process"
import { setTimeout as sleep } from "node:timers/promises"
import { fileURLToPath } from "node:url"
import { isDeepStrictEqual } from "node:util"
import { bookTools } from "../../src/books.ts"
import { ErgonProvider, validateValue } from "../../src/sdk.ts"

// Only launch the developer-built, read-only Shelf example. Never take a command from a peer.
const binary = fileURLToPath(new URL("../../../.build/debug/ErgonShelf", import.meta.url))

function object(value: unknown): Record<string, unknown> {
  if (!value || typeof value !== "object" || Array.isArray(value)) throw new Error("Invalid Shelf reply")
  return value as Record<string, unknown>
}

function request(method: "tools/list" | "tools/call", params: object = {}) {
  const _meta = {
    "io.modelcontextprotocol/protocolVersion": "2026-07-28",
    "io.modelcontextprotocol/clientCapabilities": {},
  }
  const message = { jsonrpc: "2.0", id: 1, method, params: { ...params, _meta } }
  const child = spawnSync(binary, [], {
    env: {}, input: JSON.stringify(message) + "\n", encoding: "utf8",
    timeout: 5000, killSignal: "SIGKILL", maxBuffer: 65536,
  })
  if (child.error || child.status !== 0) throw new Error("Build and check ErgonShelf first")
  const reply = object(JSON.parse(child.stdout))
  if (reply.jsonrpc !== "2.0" || reply.id !== 1 || reply.error) throw new Error("Shelf RPC failed")
  const result = object(reply.result)
  if (result.resultType !== "complete" || result.isError) throw new Error("Shelf tool failed")
  return result
}

export function shelfProvider(url: string, token: string) {
  const search = bookTools.find(tool => tool.name === "searchBooks" && tool.effect === "read")
  const { tools } = request("tools/list")
  if (!search || !Array.isArray(tools) || tools.length !== 1) throw new Error("Unexpected Shelf catalog")
  const tool = object(tools[0])
  const input = object(tool.inputSchema)
  const fields = object(input.properties)
  if (tool.name !== search.name || object(tool.annotations).readOnlyHint !== true ||
      input.type !== "object" || input.additionalProperties !== false ||
      !isDeepStrictEqual(input.required, ["query"]) ||
      !isDeepStrictEqual(Object.keys(fields), ["query"]) ||
      object(fields.query).type !== "string") {
    throw new Error("Unexpected Shelf tool")
  }
  return new ErgonProvider({
    url, token, appId: "books", tools: [search],
    async run(name, args) {
      if (name !== "searchBooks") throw new Error("Unknown Shelf tool")
      const reply = request("tools/call", { name, arguments: args })
      return validateValue(object(reply.structuredContent).value)
    },
  })
}

if (import.meta.main) {
  const provider = shelfProvider(process.env.ERGON_URL ?? "http://127.0.0.1:4783", process.env.ERGON_PROVIDER_TOKEN ?? "")
  await provider.register()
  console.log("Serving books.searchBooks from ErgonShelf")
  for (;;) {
    await provider.poll()
    await sleep(250)
  }
}
