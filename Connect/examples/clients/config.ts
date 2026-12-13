import { lstatSync, mkdirSync, readFileSync, realpathSync, writeFileSync } from "node:fs"
import { join } from "node:path"

// Render into a new directory. Never open existing Codex or Claude settings.
export function generate(project: string, output: string, port = "4783") {
  if (!/^[1-9][0-9]{0,4}$/.test(port) || Number(port) > 65535) throw new Error("Invalid port")
  const base = join(realpathSync(project), "node_modules", "ergon-connect")
  const cli = join(base, "cli.js")
  if (!lstatSync(base).isDirectory() || !lstatSync(cli).isFile()) throw new Error("Expected a local npm install")
  const pkg = JSON.parse(readFileSync(join(base, "package.json"), "utf8"))
  if (pkg.name !== "ergon-connect" || pkg.bin?.["ergon-connect"] !== "cli.js") {
    throw new Error("Unexpected CLI entry")
  }
  const command = process.execPath
  // Claude expands environment expressions inside arguments, including paths.
  if ([command, cli].some(s => /[\x00-\x1f\x7f]|\$\{/.test(s))) throw new Error("Unsupported path")
  const args = [cli, "mcp"]
  const url = "http://127.0.0.1:" + port
  const codex = [
    "[mcp_servers.ergon]",
    "command = " + JSON.stringify(command),
    "args = " + JSON.stringify(args),
    'env = { ERGON_URL = "' + url + '" }',
    'env_vars = ["ERGON_CLIENT_TOKEN"]',
  ]
  const env = { ERGON_URL: url, ERGON_CLIENT_TOKEN: "${ERGON_CLIENT_TOKEN}" }
  const claude = { mcpServers: { ergon: { type: "stdio", command, args, env } } }
  mkdirSync(output, { mode: 0o700 })
  const opts = { flag: "wx", mode: 0o600 }
  writeFileSync(join(output, "codex.toml"), codex.join("\n") + "\n", opts)
  writeFileSync(join(output, ".mcp.json"), JSON.stringify(claude, null, 2) + "\n", opts)
}

if (import.meta.main) {
  const [project, output, port, extra] = process.argv.slice(2)
  if (!project || !output || extra !== undefined) throw new Error("Expected <npm project> <new directory> [port]")
  generate(project, output, port)
  console.log("Wrote codex.toml and .mcp.json. Review before installing.")
}
