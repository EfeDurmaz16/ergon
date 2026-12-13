import { ErgonClient, ErgonProvider, type App } from "ergon-connect"
import { bookTools, createBooks } from "ergon-connect/books"
import { demoConfig, startGateway } from "ergon-connect/gateway"
import { createMCP } from "ergon-connect/mcp"

const secret = () => crypto.randomUUID().replaceAll("-", "")
const token = secret()
const owner = secret()
const gateway = await startGateway(demoConfig(secret(), owner, token), 0, 5000)
try {
  const client = new ErgonClient({ url: gateway.url, token })
  const provider = new ErgonProvider({
    url: gateway.url, token: owner, appId: "books", tools: bookTools, run: createBooks().run,
  })
  await provider.register()
  const apps: App[] = await client.connectedApps()
  if (apps.length !== 1 || apps[0].appId !== "books" || apps[0].tools.length !== 1 ||
      apps[0].tools[0].name !== "searchBooks") throw new Error("Unexpected grant")

  const mcp = createMCP(client)
  const list = await mcp({ jsonrpc: "2.0", id: 1, method: "tools/list" })
  if (!Array.isArray(list?.result?.tools) || list.result.tools.length !== 1) throw new Error("Missing MCP read")

  async function serve() {
    for (let i = 0; i < 100; i++) {
      if (await provider.poll()) return
      await new Promise(resolve => setTimeout(resolve, 20))
    }
    throw new Error("Missing job")
  }
  const [title] = await Promise.all([client.call("books.searchBooks", { query: "Swift" }, true), serve()])
  if (title !== "Swift by Example") throw new Error("Incorrect book")
  console.log("Installed SDK discovered books.searchBooks and returned " + title)
} finally {
  await gateway.close()
}
