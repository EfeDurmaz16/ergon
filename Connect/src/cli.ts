#!/usr/bin/env node
import { ErgonClient } from "./sdk.ts"
import { inspect } from "./inspect.ts"
import { initialize, ProjectError, serve, verify } from "./project.ts"

const version = "0.1.0-alpha.1"
const help = `Usage: ergon-connect <command>

  init <new-directory> [--swift <Ergon-checkout>] [--verify]
  inspect [directory]
  serve <trusted-js-project>
  verify --client codex [--repeat N] <trusted-project>
  verify --client codex [--repeat N] --case <file> -- <absolute-server> [args...]

  demo       Run the in-memory Books demo with synthetic decisions
  doctor     Check Node and optionally discover allowed tools
  mcp        Serve read-only tools on stdin and stdout
  --help     Show this help
  --version  Print the package version

Only serve and verify trusted code. Use synthetic inputs. Repeat sends N extra reads.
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

const [command = "--help", ...args] = process.argv.slice(2)
const usage = "Unexpected arguments. Run ergon-connect --help."
async function main() {
  if (command === "init") {
    const check = args.at(-1) === "--verify"
    if (check) args.pop()
    if (!args[0] || args[0].startsWith("-") || !(args.length === 1 || (args.length === 3 && args[1] === "--swift"))) {
      throw new ProjectError(usage)
    }
    const start = performance.now()
    try { initialize(args[0], args[2]) }
    catch { throw new ProjectError("Choose a new directory with an existing writable parent and check the optional Swift package path.") }
    const scaffoldMs = performance.now() - start
    const report = check ? await verify([args[0]], 0).catch(error => {
      const reason = error instanceof ProjectError ? error.message : "Check the project files."
      throw new ProjectError("Project created. " + reason + " Retry with ergon-connect verify --client codex <directory>.")
    }) : {}
    console.log(JSON.stringify({ created: true, scaffoldMs, ...report }))
    return
  }
  if (command === "inspect" && args.length <= 1) {
    try { console.log(JSON.stringify(inspect(args[0] ?? "."), null, 2)) }
    catch { throw new ProjectError("Choose a readable source directory. Avoid links or scan a smaller folder.") }
    return
  }
  if (command === "serve" && args.length === 1) {
    await serve(args[0])
    return
  }
  if (command === "verify" && args[0] === "--client" && args[1] === "codex") {
    const repeat = args[2] === "--repeat" ? args[3] : "0"
    if (!/^(?:[0-9]|[1-9][0-9]|100)$/.test(repeat)) throw new ProjectError(usage)
    console.log(JSON.stringify(await verify(args.slice(args[2] === "--repeat" ? 4 : 2), Number(repeat))))
    return
  }
  if (args.length) throw new ProjectError(usage)
  switch (command) {
    case "--version": console.log(version); break
    case "--help": console.log(help); break
    case "demo": await import("./demo.ts"); break
    case "mcp": await import("./stdio.ts"); break
    case "doctor": await doctor(); break
    default: throw new ProjectError(usage)
  }
}

main().catch((error: unknown) => {
  const fallback = ["init", "verify", "serve"].includes(command)
    ? "Check the trusted project, read tool and case.json. Run ergon-connect --help."
    : "Check Node 22.18+, gateway access, ERGON_URL and ERGON_CLIENT_TOKEN."
  console.error(error instanceof ProjectError ? error.message : fallback)
  process.exitCode = error instanceof ProjectError && error.message === usage ? 2 : 1
})
