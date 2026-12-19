import { createServer, type IncomingMessage, type ServerResponse } from "node:http"
import { once } from "node:events"
import { Broker, Fault, parseCall, requireValid, type Policy } from "./broker.ts"
import { createMCP, validMCPHeaders } from "./mcp.ts"
import { bookTools } from "./books.ts"

export function demoConfig(clientToken: string, providerToken: string, readerToken?: string): Policy {
  const clients = [{ name: "assistant", token: clientToken, allow: ["books.searchBooks", "books.bookmarkBook"] }]
  if (readerToken !== undefined) clients.push({ name: "reader", token: readerToken, allow: ["books.searchBooks"] })
  return { clients, providers: [{ appId: "books", token: providerToken, tools: bookTools }] }
}

async function readJSON(req: IncomingMessage) {
  if (req.headers["content-type"]?.split(";")[0].trim().toLowerCase() !== "application/json") {
    throw new Fault(415, "content_type")
  }
  const chunks: Buffer[] = []
  let size = 0
  for await (const chunk of req.iterator({ destroyOnReturn: false })) {
    size += chunk.length
    if (size > 256 * 1024) throw new Fault(413, "oversized")
    chunks.push(chunk)
  }
  const body: unknown = JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(Buffer.concat(chunks)))
  requireValid(body && typeof body === "object" && !Array.isArray(body))
  return body as Record<string, unknown>
}

async function dispatch(broker: Broker, req: IncomingMessage, res: ServerResponse) {
  const path = req.url ?? ""
  if (req.headers.host !== "127.0.0.1:" + req.socket.localPort || req.headers.origin !== undefined) {
    throw new Fault(403, "origin")
  }
  if (req.method !== "POST") {
    res.setHeader("Allow", "POST")
    throw new Fault(405, "method")
  }
  // Authenticate both before reading a body and after the asynchronous read.
  broker.authenticate(req.headers.authorization)
  const body = await readJSON(req)
  const peer = broker.authenticate(req.headers.authorization)
  if (peer.role === "provider") return broker.provider(peer, path, body)
  const controller = new AbortController()
  if (res.destroyed) throw new Fault(409, "disconnected")
  res.once("close", () => controller.abort())
  const client = broker.client(peer, controller.signal)
  if (path === "/v1/apps") {
    requireValid(Object.keys(body).length === 0)
    const apps = await client.connectedApps()
    // Older peers require exactly four descriptor fields and consume only the wire text.
    if (req.headers["x-ergon-typed-outputs"] !== "1") {
      for (const app of apps) for (const tool of app.tools) delete tool.outputType
    }
    return { apps }
  }
  if (path === "/v1/call") {
    const call = parseCall(body)
    return { value: await client.call(call.qualified, call.args, call.readOnly, call.outputType) }
  }
  if (path === "/mcp") {
    if (!validMCPHeaders(body, req.headers)) {
      res.statusCode = 400
      const id = typeof body.id === "string" || Number.isSafeInteger(body.id) ? body.id : null
      return { jsonrpc: "2.0", id, error: { code: -32020, message: "Header mismatch" } }
    }
    const result = await createMCP(client)(body)
    if (result === undefined) res.statusCode = 202
    return result
  }
  throw new Fault(404, "unknown")
}

export async function startGateway(policy: Policy, port = 0, timeout = 45000) {
  const broker = new Broker(policy, timeout)
  const server = createServer({
    headersTimeout: 5000, requestTimeout: 10000, maxHeaderSize: 8192, connectionsCheckingInterval: 1000,
  }, async (req, res) => {
    res.setHeader("Cache-Control", "no-store")
    res.setHeader("Content-Type", "application/json")
    try {
      res.end(JSON.stringify(await dispatch(broker, req, res)))
    } catch (error) {
      const fault = error instanceof Fault ? error : new Fault(400, "invalid")
      if (!req.complete) res.setHeader("Connection", "close")
      if (fault.status === 401) res.setHeader("WWW-Authenticate", "Bearer")
      res.statusCode = fault.status
      res.end(JSON.stringify({ error: fault.message }))
    }
  })
  server.maxConnections = 128
  server.listen(port, "127.0.0.1")
  await once(server, "listening")
  const address = server.address()
  requireValid(address && typeof address === "object")
  return {
    url: "http://127.0.0.1:" + address.port,
    revoke: (name: string) => broker.revoke(name),
    history: () => broker.history(),
    async close() {
      broker.close()
      const closed = once(server, "close")
      server.close()
      server.closeAllConnections()
      await closed
    },
  }
}
