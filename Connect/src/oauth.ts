import { isDeepStrictEqual } from "node:util"
import { createMCP, validMCPHeaders } from "./mcp.ts"
import { ErgonClient, parseTools, type App } from "./sdk.ts"

/** One issuer, one app-owned client, one static set of closed-world reads. */
export type ProtectedMCPConfig = {
  resource: string
  issuer: string
  introspectionURL: string
  introspectionClientId: string
  introspectionSecret: string
  clientId: string
  scope: string
  app: App
  bindings: { subject: string; url: string; token: string }[]
}

function requireConfig(value: unknown): asserts value {
  if (!value) throw new Error("Invalid protected MCP configuration")
}

function https(value: string) {
  requireConfig(typeof value === "string" && /^https:\/\/[a-z0-9.-]+(?::\d+)?(?:\/[A-Za-z0-9._~/-]*)?$/.test(value))
  requireConfig(URL.canParse(value))
  const url = new URL(value)
  requireConfig(url.href === value || url.origin === value)
  return url
}

function encode(value: string) {
  requireConfig(typeof value === "string" && value.trim())
  return new URLSearchParams([["", value]]).toString().slice(1)
}

function object(value: unknown): value is Record<string, unknown> {
  return !!value && typeof value === "object" && !Array.isArray(value)
}

async function read(body: ReadableStream<Uint8Array> | null, limit: number) {
  if (!body) throw new Error("Missing body")
  const reader = body.getReader()
  const bytes = new Uint8Array(limit)
  let size = 0
  try {
    while (true) {
      const chunk = await reader.read()
      if (chunk.done) break
      bytes.set(chunk.value, size)
      size += chunk.value.byteLength
    }
  } finally {
    void reader.cancel().catch(() => {})
  }
  const value: unknown = JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(bytes.subarray(0, size)))
  if (!object(value)) throw new Error("Expected object")
  return value
}

const json = (body: unknown, status = 200, headers: Record<string, string> = {}) =>
  Response.json(body, { status, headers: { "Cache-Control": "no-store", ...headers } })

// This resource server never issues or refreshes tokens. Only its pinned introspection endpoint
// receives the caller's bearer token. Downstream gateways receive their own reader credentials.
export function createProtectedMCP(config: ProtectedMCPConfig) {
  const { resource, issuer, introspectionURL, scope, clientId } = config
  const { origin, pathname } = https(resource)
  requireConfig(pathname === "/mcp")
  https(issuer)
  https(introspectionURL)
  requireConfig(typeof scope === "string" && /^[a-zA-Z0-9._:-]{1,96}$/.test(scope))
  requireConfig(typeof clientId === "string" && clientId.trim())
  const basic = Buffer.from(encode(config.introspectionClientId) + ":" + encode(config.introspectionSecret)).toString("base64")
  const { appId } = config.app
  requireConfig(typeof appId === "string" && /^[a-zA-Z][a-zA-Z0-9_]{0,31}$/.test(appId)
    && !Object.hasOwn(Object.prototype, appId))
  const tools = parseTools(config.app.tools)
  requireConfig(tools.every(t => t.effect === "read"))
  const readers = new Map<string, ErgonClient>()
  const origins = new Set<string>()
  const credentials = new Set<string>()
  requireConfig(Array.isArray(config.bindings) && config.bindings.length)
  for (const { subject, url, token } of config.bindings) {
    const reader = new ErgonClient({ url, token })
    const address = new URL(url).origin
    requireConfig(typeof subject === "string" && subject.trim() && !readers.has(subject)
      && !origins.has(address) && !credentials.has(token))
    origins.add(address)
    credentials.add(token)
    readers.set(subject, reader)
  }

  const metadata = origin + "/.well-known/oauth-protected-resource"
  const challenge = (status: 401 | 403, error = "", description = "") => {
    const value = 'Bearer resource_metadata="' + metadata + '/mcp", scope="' + scope +
      '"' + (error ? ', error="' + error + '", error_description="' + description + '"' : "")
    return json({ error: error || "unauthorized" }, status, { "WWW-Authenticate": value })
  }
  const invalid = () => challenge(401, "invalid_token", "Provide a valid access token")
  const denied = () => challenge(403, "insufficient_scope", "Access to this resource is required")

  async function authorize(request: Request): Promise<Response | { reader: ErgonClient; expires: number }> {
    if (!request.headers.has("authorization")) return challenge(401)
    const token = /^Bearer ([A-Za-z0-9._~+/-]+=*)$/i.exec(request.headers.get("authorization") ?? "")?.[1]
    if (!token || token.length > 8192) return invalid()
    const controller = new AbortController()
    const timer = setTimeout(() => controller.abort(), 5000)
    try {
      const reply = await fetch(introspectionURL, {
        method: "POST", redirect: "error", credentials: "omit", cache: "no-store",
        signal: AbortSignal.any([request.signal, controller.signal]),
        headers: { Authorization: "Basic " + basic, Accept: "application/json" },
        body: new URLSearchParams({ token, token_type_hint: "access_token" }),
      })
      if (reply.status !== 200 || reply.headers.get("content-type")?.split(";")[0].trim() !== "application/json") {
        throw new Error("Unavailable")
      }
      const c = await read(reply.body, 65536)
      const now = Math.floor(Date.now() / 1000)
      if (c.active !== true || c.token_use !== "access" || typeof c.token_type !== "string"
          || c.token_type.toLowerCase() !== "bearer" || "cnf" in c || c.iss !== issuer || c.client_id !== clientId
          || !(c.aud === resource || (Array.isArray(c.aud) && c.aud.length === 1 && c.aud[0] === resource))
          || typeof c.exp !== "number" || !Number.isSafeInteger(c.exp) || c.exp <= now
          || ("nbf" in c && (typeof c.nbf !== "number" || !Number.isSafeInteger(c.nbf) || c.nbf > now))
          || typeof c.sub !== "string" || !c.sub) return invalid()
      if (typeof c.scope !== "string" || !c.scope.split(" ").includes(scope)) return denied()
      const reader = readers.get(c.sub)
      return reader ? { reader, expires: c.exp * 1000 } : denied()
    } catch {
      return json({ error: "authorization_unavailable" }, 503)
    } finally {
      clearTimeout(timer)
      controller.abort()
    }
  }

  return async (request: Request): Promise<Response> => {
    if (request.headers.has("origin")) return json({ error: "origin" }, 403)
    if (request.method === "GET" && (request.url === metadata || request.url === metadata + "/mcp")) {
      return json({ resource, authorization_servers: [issuer], scopes_supported: [scope],
        bearer_methods_supported: ["header"] })
    }
    if (request.url !== resource) return json({ error: "unknown" }, 404)
    if (request.method !== "POST") return json({ error: "method" }, 405, { Allow: "POST" })
    const client = await authorize(request)
    if (client instanceof Response) return client
    if (request.headers.get("content-type")?.split(";")[0].trim().toLowerCase() !== "application/json") {
      return json({ error: "content_type" }, 415)
    }
    let message: Record<string, unknown>
    try { message = await read(request.body, 65536) }
    catch { return json({ error: "invalid" }, 400) }
    if (!validMCPHeaders(message, Object.fromEntries(request.headers))) {
      const id = typeof message.id === "string" || Number.isSafeInteger(message.id) ? message.id : null
      return json({ jsonrpc: "2.0", id, error: { code: -32020, message: "Header mismatch" } }, 400)
    }
    if (request.signal.aborted || Date.now() >= client.expires) return invalid()
    const handle = createMCP({
      // Discovery cannot add a tool or alter reviewed instructions at runtime.
      connectedApps: async () => [{ appId, tools }],
      async call(name, args) {
        const selected = tools.find(t => appId + "." + t.name === name)
        const actual = (await client.reader.listTools()).find(t => t.appId === appId && t.name === selected?.name)
        if (request.signal.aborted || Date.now() >= client.expires || !actual || actual.effect !== "read"
            || (actual.outputType ?? "string") !== (selected?.outputType ?? "string")
            || !isDeepStrictEqual(actual.inputSchema, selected?.inputSchema)) throw new Error("Unavailable")
        return client.reader.call(name, args, true, selected?.outputType ?? "string")
      },
    })
    const reply = await handle(message)
    if (!reply) return new Response(null, { status: 202 })
    if (message.method === "tools/list" && Array.isArray(reply.result?.tools)) {
      const securitySchemes = [{ type: "oauth2", scopes: [scope] }]
      for (const tool of reply.result.tools as unknown[]) {
        if (object(tool)) Object.assign(tool, {
          securitySchemes, _meta: { securitySchemes },
          annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false },
        })
      }
    }
    return json(reply)
  }
}
