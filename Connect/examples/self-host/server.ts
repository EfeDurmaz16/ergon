import { once } from "node:events"
import { createServer, type IncomingMessage } from "node:http"
import { bookTools } from "../../src/books.ts"
import { createProtectedMCP } from "../../src/oauth.ts"

function settings(value: unknown) {
  function record(v: unknown): Record<string, unknown> {
    if (!v || typeof v !== "object" || Array.isArray(v)) throw new Error("Invalid settings")
    return v as Record<string, unknown>
  }
  function string(v: unknown) {
    if (typeof v !== "string") throw new Error("Expected a string")
    return v
  }
  const c = record(value)
  if (!Array.isArray(c.bindings) || !c.bindings.length) throw new Error("Missing reader bindings")
  return {
    resource: string(c.resource), issuer: string(c.issuer), clientId: string(c.clientId),
    introspectionURL: string(c.introspectionURL), introspectionClientId: string(c.introspectionClientId),
    introspectionSecret: string(c.introspectionSecret),
    scope: "books:read",
    app: { appId: "books", tools: bookTools.filter(t => t.name === "searchBooks" && t.effect === "read") },
    bindings: c.bindings.map((item: unknown) => {
      const b = record(item)
      return { subject: string(b.subject), url: string(b.url), token: string(b.token) }
    }),
  }
}

const metadata = "/.well-known/oauth-protected-resource"
const forwarded = ["authorization", "content-type", "mcp-protocol-version", "mcp-method", "mcp-name"]
const limit = 65536

async function toRequest(req: IncomingMessage, origin: string, signal: AbortSignal) {
  const { method, url, headersDistinct: raw } = req
  if (req.headers.host !== "127.0.0.1:" + req.socket.localPort || raw.origin || raw["sec-fetch-site"]) return 403
  if (url !== "/mcp" && url !== metadata && url !== metadata + "/mcp") return 404
  if (method !== (url === "/mcp" ? "POST" : "GET")) return 405
  if (raw["content-encoding"]) return 415
  const headers = new Headers()
  if (raw.host?.length !== 1) return 400
  for (const name of forwarded) {
    const values = raw[name]
    if (values && values.length !== 1) return 400
    if (values) headers.set(name, values[0])
  }
  if (Number(req.headers["content-length"]) > limit) return 413
  const chunks: Buffer[] = []
  let size = 0
  for await (const chunk of req.iterator({ destroyOnReturn: false })) {
    if (method === "GET") return 400
    size += chunk.length
    if (size > limit) return 413
    chunks.push(chunk)
  }
  if (signal.aborted) return 400
  const body = size ? Buffer.concat(chunks) : undefined
  return new Request(origin + url, { method, headers, body, signal })
}

export async function startHost(value: unknown, port = 0) {
  const config = settings(value)
  const handle = createProtectedMCP(config)
  const origin = new URL(config.resource).origin
  let reset = 0
  let remaining = 0
  const server = createServer({
    headersTimeout: 5000, requestTimeout: 10000, maxHeaderSize: 16384, connectionsCheckingInterval: 1000,
  }, async (req, res) => {
    res.setHeader("Cache-Control", "no-store")
    const controller = new AbortController()
    res.once("close", () => controller.abort())
    try {
      const now = Date.now()
      if (now >= reset) {
        reset = now + 60000
        remaining = 60
      }
      const request = remaining-- > 0 ? await toRequest(req, origin, controller.signal) : 429
      if (typeof request === "number") {
        if (!req.complete) res.setHeader("Connection", "close")
        if (request === 405) res.setHeader("Allow", req.url === "/mcp" ? "POST" : "GET")
        if (request === 429) res.setHeader("Retry-After", Math.ceil((reset - now) / 1000))
        res.writeHead(request).end()
        return
      }
      const reply = await handle(request)
      const body = Buffer.from(await reply.arrayBuffer())
      reply.headers.forEach((value, name) => res.setHeader(name, value))
      res.writeHead(reply.status).end(body)
    } catch {
      res.writeHead(500, { Connection: "close" }).end()
    }
  })
  server.maxHeadersCount = 0 // Enforce the byte cap without silently dropping late headers.
  server.maxConnections = 32
  server.listen(port, "127.0.0.1")
  await once(server, "listening")
  return server
}

if (import.meta.main) {
  try {
    const port = Number(process.env.ERGON_MCP_PORT ?? 4784)
    if (!Number.isInteger(port) || port < 1 || port > 65535) throw new Error("Invalid port")
    await startHost(JSON.parse(process.env.ERGON_OAUTH_CONFIG ?? ""), port)
    console.log("Books MCP listening on http://127.0.0.1:" + port)
  } catch {
    console.error("Cannot start Books MCP. Check ERGON_OAUTH_CONFIG and ERGON_MCP_PORT.")
    process.exitCode = 1
  }
}
