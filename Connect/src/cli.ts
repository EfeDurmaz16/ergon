#!/usr/bin/env node
import { ErgonClient } from "./sdk.ts"

const version = "0.1.0-alpha.1"
const help = `Usage: ergon-connect <command>

  demo       Run the in-memory Books demo with synthetic decisions
  doctor     Check Node and optionally discover allowed tools
  mcp        Serve read-only tools on stdin and stdout
  --help     Show this help
  --version  Print the package version

Set ERGON_URL and ERGON_CLIENT_TOKEN for a gateway check.
Use a separate reader credential for MCP. Never pass tokens as arguments.`

async function doctor() {
  const [major, minor] = process.versions.node.split(".").map(Number)
  if (major < 22 || (major === 22 && minor < 18) || typeof fetch !== "function") {
    throw new Error("Unsupported runtime")
  }
  console.log("Node " + process.versions.node + " OK")
  const { ERGON_URL: url, ERGON_CLIENT_TOKEN: token } = process.env
  if (url === undefined && token === undefined) {
    console.log("Gateway check skipped. Set ERGON_URL and ERGON_CLIENT_TOKEN to test discovery.")
    return
  }
  if (!url || !token) throw new Error("Incomplete configuration")
  const apps = await new ErgonClient({ url, token }).connectedApps()
  const tools = apps.reduce((count, app) => count + app.tools.length, 0)
  console.log("Discovery OK. Apps " + apps.length + ", tools " + tools + ".")
}

const args = process.argv.slice(2)
const command = args.length > 1 ? undefined : args[0] ?? "--help"
try {
  switch (command) {
    case "--version": console.log(version); break
    case "--help": console.log(help); break
    case "demo": await import("./demo.ts"); break
    case "mcp": await import("./stdio.ts"); break
    case "doctor": await doctor(); break
    default:
      console.error("Unexpected arguments. Run ergon-connect --help.")
      process.exitCode = 2
  }
} catch {
  console.error("Check Node 22.18+, gateway access, ERGON_URL and ERGON_CLIENT_TOKEN.")
  process.exitCode = 1
}
