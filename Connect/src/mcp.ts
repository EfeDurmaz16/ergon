import { decodeOutput, encodeOutput, parseTools, type Arguments, type Tool, type ErgonClient, validateArgs } from "./sdk.ts"

const modern = "2026-07-28"
const legacy = "2025-11-25"
const versionKey = "io.modelcontextprotocol/protocolVersion"
const info = { name: "ergon-connect", version: "0.1.0-alpha.1" }
const capabilities = { tools: {} }
const outputSchema = (type = "string") => ({
  type: "object", additionalProperties: false, required: ["value"], properties: { value: { type } },
})

function object(value: unknown): value is Record<string, unknown> {
  return value !== null && typeof value === "object" && !Array.isArray(value)
}

// Node normalizes incoming header names to lowercase. No tool declares x-mcp-header.
export function validMCPHeaders(message: unknown, headers: Record<string, string | string[] | undefined>) {
  if (!object(message)) return false
  const params = object(message.params) ? message.params : {}
  const version = object(params._meta) ? params._meta[versionKey] : undefined
  const protocol = headers["mcp-protocol-version"]
  const method = headers["mcp-method"]
  const name = headers["mcp-name"]
  if (version !== undefined) {
    if (typeof version !== "string" || version !== protocol || typeof method !== "string") return false
    if (message.method === "tools/call" && typeof name !== "string") return false
  } else if (protocol !== legacy && !(protocol === undefined && message.method === "initialize")) {
    return false
  }
  if (method !== undefined && method !== message.method) return false
  return name === undefined || (message.method === "tools/call" && name === params.name)
}

type Reply = { jsonrpc: "2.0", id: string | number | null } & (
  { result: Record<string, unknown>, error?: never }
  | { result?: never, error: { code: number, message: string, data?: object } }
)
type Reader = Pick<ErgonClient, "connectedApps" | "call">

// Each HTTP request uses the authenticated peer's own client. Only a legacy
// stdio peer needs per-connection initialization state.
export function createMCP(client: Reader, transport: "http" | "stdio" = "http") {
  return handler(client, transport, false)
}

// A local stdio server publishes exactly one explicitly selected read.
export function localRead(tool: Tool, run: (input: Arguments) => unknown) {
  const [read] = parseTools([tool])
  if (read.effect !== "read") throw new Error("Expected a read")
  return handler({
    connectedApps: async () => [{ appId: "local", tools: [read] }],
    async call(name, args) {
      if (name !== "local." + read.name) throw new Error("Unknown read")
      return encodeOutput(await run(args), read.outputType)
    },
  }, "stdio", true)
}

function handler(client: Reader, transport: "http" | "stdio", local: boolean) {
  let phase: "new" | "starting" | "ready" = "new"
  return async (message: unknown): Promise<Reply | undefined> => {
    const invalid: Reply = { jsonrpc: "2.0", id: null, error: { code: -32600, message: "Invalid request" } }
    if (!object(message) || message.jsonrpc !== "2.0" || typeof message.method !== "string") return invalid
    const { id, method } = message
    if (id === undefined) {
      if (method === "notifications/initialized" && phase === "starting") phase = "ready"
      return undefined
    }
    if (typeof id !== "string" && !(typeof id === "number" && Number.isSafeInteger(id))) return invalid

    const error = (code: number, message: string, data?: object): Reply =>
      ({ jsonrpc: "2.0", id, error: { code, message, ...(data && { data }) } })
    const { params = {} } = message
    if (!object(params)) return error(-32602, "Invalid parameters")
    const { _meta = {} } = params
    if (!object(_meta)) return error(-32602, "Invalid metadata")
    const version = _meta[versionKey]
    const supported = [modern, legacy]
    const envelope: Record<string, unknown> = {}
    const ok = (body: object): Reply => ({ jsonrpc: "2.0", id, result: { ...envelope, ...body } })

    if (version !== undefined) {
      if (typeof version !== "string") return error(-32602, "Invalid version")
      if (version !== modern) return error(-32022, "Unsupported protocol version", { requested: version, supported })
      if (!object(_meta["io.modelcontextprotocol/clientCapabilities"])) return error(-32602, "Missing capabilities")
      envelope.resultType = "complete"
      envelope._meta = { "io.modelcontextprotocol/serverInfo": info }
      if (method === "server/discover" || method === "tools/list") {
        envelope.ttlMs = 0
        envelope.cacheScope = "private"
      }
      if (method === "server/discover") return ok({ supportedVersions: supported, capabilities })
    } else if (method === "initialize") {
      const clientInfo = params.clientInfo
      if (phase !== "new" || typeof params.protocolVersion !== "string" || !object(params.capabilities)
        || !object(clientInfo) || typeof clientInfo.name !== "string" || typeof clientInfo.version !== "string") {
        return error(-32602, "Invalid initialization")
      }
      if (transport === "stdio") phase = "starting"
      return ok({ protocolVersion: legacy, serverInfo: info, capabilities })
    } else if (method === "ping") {
      return ok({})
    } else if (transport === "stdio" && phase !== "ready") {
      return error(-32002, "Server not initialized")
    }

    if (method !== "tools/list" && method !== "tools/call") return error(-32601, "Method not found")
    if (method === "tools/list" && params.cursor !== undefined) return error(-32602, "Invalid cursor")
    try {
      // A hyphen cannot appear in either identifier. Refresh permissions on every
      // request, and pin the effect again during atomic dispatch at the gateway.
      const reads = (await client.connectedApps()).flatMap(({ appId, tools }) =>
        tools.filter(t => t.effect === "read").map(tool => ({ name: local ? tool.name : appId + "-" + tool.name, appId, tool })))
      if (method === "tools/list") {
        return ok({ tools: reads.map(({ name, tool }) => ({
          name, description: tool.description, inputSchema: tool.inputSchema,
          outputSchema: outputSchema(tool.outputType),
          annotations: { readOnlyHint: true },
        })) })
      }
      const read = reads.find(r => r.name === params.name)
      if (!read) return error(-32602, "Unknown tool")
      const { arguments: args = {} } = params
      try {
        const name = read.appId + "." + read.tool.name
        const input = validateArgs(read.tool, args)
        const type = read.tool.outputType
        const text = type ? await client.call(name, input, true, type) : await client.call(name, input, true)
        const value = decodeOutput(text, type ?? "string")
        return ok({ content: [{ type: "text", text }], structuredContent: { value } })
      } catch {
        return ok({ isError: true, content: [{ type: "text", text: "Read failed. Check arguments and access." }] })
      }
    } catch {
      return error(-32603, "Cannot discover tools")
    }
  }
}
