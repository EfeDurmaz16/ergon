import { createMCP } from "./mcp.ts"
import { ErgonClient } from "./sdk.ts"
import { runStdio } from "./framing.ts"

async function main() {
  const handle = createMCP(new ErgonClient({
    url: process.env.ERGON_URL ?? "http://127.0.0.1:4783",
    token: process.env.ERGON_CLIENT_TOKEN ?? "",
  }), "stdio")
  await runStdio(handle)
}

main().catch(() => {
  console.error("Ergon MCP stopped. Check the gateway URL, client token and input framing.")
  process.exitCode = 1
})
