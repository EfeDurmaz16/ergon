import { spawn } from "node:child_process"
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { dirname, join } from "node:path"
import { createInterface } from "node:readline"

// Load a generated codex.toml unchanged into a throwaway, offline Codex home,
// then list every server and call one read per app through codex app-server.
// No model turn, no network, no access to ~/.codex.

const offline = `check_for_update_on_startup = false
cli_auth_credentials_store = "file"
mcp_oauth_credentials_store = "file"
analytics.enabled = false
chatgpt_base_url = "http://127.0.0.1:1"
model_provider = "offline"
model_providers.offline.name = "Offline"
model_providers.offline.base_url = "http://127.0.0.1:1/v1"
model_providers.offline.supports_websockets = false
features.apps = false
features.plugins = false
features.hooks = false
features.shell_tool = false
features.mcp_lazy_stdio_startup = false
`

export type Call = { server: string, tool: string, arguments: Record<string, unknown>, expected: unknown }
export type Run = { codex: string, servers: Record<string, { status: string, tools: string[] }>,
  calls: (Call & { ok: boolean, value: unknown, ms: number })[], startupMs: number }

export async function checkCodex(settings: string, calls: Call[], timeoutMs = 60000): Promise<Run> {
  const home = mkdtempSync(join(tmpdir(), "ergon-codex-"))
  const codexHome = join(home, "codex")
  mkdirSync(codexHome)
  writeFileSync(join(codexHome, "config.toml"), offline + "\n" + readFileSync(settings, "utf8"), { mode: 0o600 })
  const child = spawn("codex", ["app-server", "--stdio"], { cwd: home, stdio: ["pipe", "pipe", "ignore"],
    env: { HOME: home, CODEX_HOME: codexHome, CFFIXED_USER_HOME: home, TMPDIR: home, PATH: process.env.PATH,
      GIT_CEILING_DIRECTORIES: dirname(home),
      HTTP_PROXY: "http://127.0.0.1:1", HTTPS_PROXY: "http://127.0.0.1:1", NO_PROXY: "127.0.0.1" } })
  const waiting = new Map<number, (m: any) => void>()
  createInterface({ input: child.stdout }).on("line", line => {
    const m = JSON.parse(line)
    if (typeof m.id === "number" && !("method" in m)) waiting.get(m.id)?.(m)
  })
  let id = 0
  const request = (method: string, params: object) => new Promise<any>((resolve, reject) => {
    const n = ++id
    const timer = setTimeout(() => reject(new Error("Codex timed out during " + method)), timeoutMs)
    waiting.set(n, m => { clearTimeout(timer); m.error ? reject(new Error(method + ": " + JSON.stringify(m.error))) : resolve(m.result) })
    child.stdin.write(JSON.stringify({ method, params, id: n }) + "\n")
  })
  try {
    const start = performance.now()
    const init = await request("initialize", { clientInfo: { name: "ergon_apps", version: "1" }, capabilities: { experimentalApi: true } })
    child.stdin.write('{"method":"initialized","params":{}}\n')
    const { thread } = await request("thread/start", { ephemeral: true, cwd: home, sandbox: "read-only",
      baseInstructions: "Local tool verification only." })
    const startupMs = performance.now() - start
    const servers: Run["servers"] = {}
    for (const name of new Set(calls.map(c => c.server))) {
      const { data } = await request("mcpServerStatus/list", { threadId: thread.id, serverName: name })
      const s = data?.[0]
      servers[name] = { status: String(s?.runtimeStatus), tools: Object.keys(s?.tools ?? {}) }
    }
    const results: Run["calls"] = []
    for (const call of calls) {
      const before = performance.now()
      const r = await request("mcpServer/tool/call", { threadId: thread.id, server: call.server, tool: call.tool,
        arguments: call.arguments }).catch(e => ({ isError: true, structuredContent: { value: String(e.message) } }))
      const value = r?.structuredContent?.value
      results.push({ ...call, ok: !r?.isError && value === call.expected, value, ms: Math.round(performance.now() - before) })
    }
    return { codex: String(init?.userAgent ?? "codex"), servers, calls: results, startupMs: Math.round(startupMs) }
  } finally {
    child.stdin.end()
    child.kill("SIGKILL")
    rmSync(home, { recursive: true, force: true, maxRetries: 2 })
  }
}

if (import.meta.main) {
  const [settings, callsFile] = process.argv.slice(2)
  if (!settings || !callsFile) {
    console.error("Usage: codex-apps.ts <codex.toml> <calls.json>")
    process.exit(2)
  }
  const run = await checkCodex(settings, JSON.parse(readFileSync(callsFile, "utf8")))
  console.log(JSON.stringify(run, null, 2))
  if (!run.calls.every(c => c.ok)) process.exitCode = 1
}
