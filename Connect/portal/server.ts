// The portal owns a disposable Books instance. It never accepts a target URL or a credential.
import { createHash, randomBytes } from "node:crypto"
import { once } from "node:events"
import { readFile } from "node:fs/promises"
import { createServer, type IncomingMessage } from "node:http"
import { setTimeout as delay } from "node:timers/promises"
import { bookTools, createBooks } from "../src/books.ts"
import { startGateway } from "../src/gateway.ts"
import { ErgonClient, ErgonProvider } from "../src/sdk.ts"

const archiveName = "ergon-connect-0.1.0-alpha.1.tgz"
const pages = new Map([
  ["/", ["index.html", "text/html"]],
  ["/guide", ["guide.html", "text/html"]],
  ["/chatgpt", ["chatgpt.html", "text/html"]],
  ["/app.js", ["app.js", "text/javascript"]],
  ["/styles.css", ["styles.css", "text/css"]],
])

async function keyword(req: IncomingMessage) {
  if (req.headers["content-type"]?.split(";")[0].trim().toLowerCase() !== "application/json"
      || req.headers["x-ergon-demo"] !== "1") return
  const parts: Buffer[] = []
  let size = 0
  for await (const chunk of req.iterator({ destroyOnReturn: false })) {
    size += chunk.length
    if (size > 1024) return
    parts.push(chunk)
  }
  try {
    const input: unknown = JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(Buffer.concat(parts)))
    if (input && typeof input === "object" && Object.keys(input).length === 1 && "query" in input
        && typeof input.query === "string" && input.query.length <= 80 && encodeURIComponent(input.query).length > 0) {
      return input.query.trim()
    }
  } catch { return }
}

export async function startPortal(port = 0) {
  const archive = await readFile(new URL("../build/" + archiveName, import.meta.url))
  const checksum = createHash("sha256").update(archive).digest("hex")
  const owner = randomBytes(32).toString("hex")
  const reader = randomBytes(32).toString("hex")
  const tools = bookTools.filter(t => t.name === "searchBooks" && t.effect === "read")
  const gateway = await startGateway({
    providers: [{ appId: "books", token: owner, tools }],
    clients: [{ name: "reader", token: reader, allow: ["books.searchBooks"] }],
  }, 0, 4000)
  const client = new ErgonClient({ url: gateway.url, token: reader })
  const host = new ErgonProvider({ url: gateway.url, token: owner, appId: "books", tools, run: createBooks().run })
  const stats = { calls: 0, successes: 0, failures: 0, lastMs: null as number | null }
  let serving = true
  let busy = false
  const server = createServer({ requestTimeout: 8000, headersTimeout: 5000 }, async (req, res) => {
    res.setHeader("Content-Security-Policy",
      "default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'")
    res.setHeader("Cache-Control", "no-store")
    res.setHeader("X-Content-Type-Options", "nosniff")
    res.setHeader("Referrer-Policy", "no-referrer")
    res.setHeader("Cross-Origin-Resource-Policy", "same-origin")
    const json = (status: number, data: object) => {
      if (!req.complete) res.setHeader("Connection", "close")
      res.writeHead(status, { "Content-Type": "application/json" }).end(JSON.stringify(data))
    }
    try {
      const authority = "127.0.0.1:" + req.socket.localPort
      const origin = "http://" + authority
      if (req.headers.host !== authority || (req.headers.origin && req.headers.origin !== origin)) {
        return json(403, { error: "origin" })
      }
      const path = req.url ?? ""
      if (req.method === "GET") {
        const page = pages.get(path)
        if (page) {
          const bytes = await readFile(new URL("./public/" + page[0], import.meta.url))
          return res.writeHead(200, { "Content-Type": page[1] + "; charset=utf-8" }).end(bytes)
        }
        if (path === "/sdk.tgz") {
          return res.writeHead(200, {
            "Content-Type": "application/gzip", "Content-Disposition": 'attachment; filename="' + archiveName + '"',
          }).end(archive)
        }
        if (path === "/sdk.sha256") {
          return res.writeHead(200, { "Content-Type": "text/plain" }).end(checksum + "  " + archiveName + "\n")
        }
        if (path === "/api/catalog") return json(200, { apps: await client.connectedApps() })
        if (path === "/api/stats") return json(200, stats)
      }
      if (req.method !== "POST" || path !== "/api/search") return json(404, { error: "unknown" })
      if (req.headers.origin !== origin) return json(403, { error: "origin" })
      const query = await keyword(req)
      if (!query) return json(400, { error: "invalid_query" })
      if (busy) return json(409, { error: "busy" })
      busy = true
      const start = performance.now()
      stats.calls++
      try {
        const value = await client.call("books.searchBooks", { query }, true)
        stats.successes++
        stats.lastMs = Math.round((performance.now() - start) * 10) / 10
        json(200, { value, elapsedMs: stats.lastMs })
      } catch {
        stats.failures++
        json(503, { error: "unavailable" })
      } finally {
        busy = false
      }
    } catch {
      json(503, { error: "unavailable" })
    }
  })
  server.maxConnections = 32
  try {
    await host.register()
    server.listen(port, "127.0.0.1")
    await once(server, "listening")
    const address = server.address()
    if (!address || typeof address === "string") throw new Error("Missing portal address")
    const poll = async () => {
      while (serving) {
        await host.poll()
        await delay(100)
      }
    }
    const loop = poll().catch(() => { if (serving) console.error("Books stopped. Restart the playground.") })
    return {
      url: "http://127.0.0.1:" + address.port,
      async close() {
        serving = false
        server.close()
        server.closeAllConnections()
        await loop
        await gateway.close()
      },
    }
  } catch (error) {
    server.close()
    await gateway.close()
    throw error
  }
}

if (import.meta.main) {
  const portal = await startPortal()
  console.log("Ergon Connect playground " + portal.url)
  process.once("SIGINT", () => void portal.close())
  process.once("SIGTERM", () => void portal.close())
}
