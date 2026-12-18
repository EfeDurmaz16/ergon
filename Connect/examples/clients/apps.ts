import { spawn, execFileSync } from "node:child_process"
import { accessSync, constants, existsSync, lstatSync, mkdirSync, realpathSync, statSync, writeFileSync } from "node:fs"
import { basename, extname, join } from "node:path"

// Client settings for Mac apps that serve MCP from their own binary.
// Each app is one stdio server entry, so a second app is a pure addition.
// Nothing here opens or edits a real client configuration file.

export type App = { id: string, executable: string, args: string[] }
export type Check = { name: string, ok: boolean, detail: string }
export type Report = { app: string, ok: boolean, checks: Check[], tools: string[] }

export const protocols = ["2025-11-25", "2026-07-28"]
// Ergon SDK lines these settings and checks were tested against (major.minor).
export const sdkLines = ["0.1"]
const toolName = /^[A-Za-z0-9_-]{1,64}$/

// Accept MyApp.app or the executable inside it. The id names the client entry.
export function resolveApp(path: string, id?: string): App {
  let executable = path
  if (extname(path) === ".app") {
    const plist = join(path, "Contents", "Info.plist")
    if (!existsSync(plist)) throw new Error(path + ": missing Contents/Info.plist")
    const name = execFileSync("plutil", ["-extract", "CFBundleExecutable", "raw", "-o", "-", plist],
      { encoding: "utf8" }).trim()
    if (!name || name.includes("/")) throw new Error(path + ": invalid CFBundleExecutable")
    executable = join(path, "Contents", "MacOS", name)
  }
  if (!existsSync(executable)) throw new Error(executable + ": executable not found")
  executable = realpathSync(executable)
  // Claude expands ${...} inside strings. Control characters break both formats.
  if (/[\x00-\x1f\x7f]|\$\{/.test(executable)) throw new Error(executable + ": unsupported characters in path")
  // An explicit id is used as given. A derived one is folded from the bundle name.
  const derived = id ?? basename(path, ".app").toLowerCase().replace(/[^a-z0-9_-]+/g, "-").replace(/^-+|-+$/g, "")
  if (!/^[a-z0-9][a-z0-9_-]{0,31}$/.test(derived)) throw new Error(path + ": choose an id with letters, digits, - or _")
  return { id: derived, executable, args: ["mcp"] }
}

export function renderCodex(apps: App[]): string {
  return unique(apps).map(app => [
    "[mcp_servers." + app.id + "]",
    "command = " + JSON.stringify(app.executable),
    "args = " + JSON.stringify(app.args),
    // App binaries launch slower than scripts. Codex defaults to 10 seconds.
    "startup_timeout_sec = 30",
    "",
  ].join("\n")).join("\n")
}

export function renderClaudeDesktop(apps: App[]): string {
  const mcpServers: Record<string, { command: string, args: string[] }> = {}
  for (const app of unique(apps)) mcpServers[app.id] = { command: app.executable, args: app.args }
  return JSON.stringify({ mcpServers }, null, 2) + "\n"
}

function unique(apps: App[]): App[] {
  const ids = new Set<string>()
  for (const app of apps) {
    if (ids.has(app.id)) throw new Error("Duplicate id " + app.id + ". Pass id=path for one of them.")
    ids.add(app.id)
  }
  return apps
}

// Write reviewable files into a new directory. Refuses to reuse a directory.
export function writeSettings(apps: App[], output: string) {
  if (!apps.length) throw new Error("Expected at least one app")
  const codex = renderCodex(apps), desktop = renderClaudeDesktop(apps)
  mkdirSync(output, { mode: 0o700 })
  const opts = { flag: "wx", mode: 0o600 } as const
  writeFileSync(join(output, "codex.toml"), codex, opts)
  writeFileSync(join(output, "claude_desktop_config.json"), desktop, opts)
  writeFileSync(join(output, "README.txt"), [
    "Review both files before merging them by hand.",
    "Codex: add the tables in codex.toml to ~/.codex/config.toml.",
    "Claude Desktop: add each mcpServers entry to",
    "  ~/Library/Application Support/Claude/claude_desktop_config.json",
    "  then quit Claude with Cmd+Q and open it again.",
    "Server stderr: ~/Library/Logs/Claude/mcp-server-<id>.log",
    "",
  ].join("\n"), opts)
}

// Launch the app the way a client does and check the first exchange.
export async function doctor(app: App, timeoutMs = 15000): Promise<Report> {
  const checks: Check[] = []
  let tools: string[] = []
  const add = (name: string, ok: boolean, detail: string) => { checks.push({ name, ok, detail }); return ok }
  const done = () => ({ app: app.id, ok: checks.every(c => c.ok), checks, tools })

  let file = false
  try { file = statSync(app.executable).isFile() && !lstatSync(app.executable).isDirectory() } catch {}
  if (!add("executable", file, file ? app.executable : "not found: " + app.executable)) return done()
  let runnable = true
  try { accessSync(app.executable, constants.X_OK) } catch { runnable = false }
  if (!add("permissions", runnable, runnable ? "executable bit set" : "chmod +x or rebuild the app")) return done()

  const child = spawn(app.executable, app.args, { stdio: ["pipe", "pipe", "pipe"], env: { PATH: process.env.PATH ?? "" } })
  let stdout = "", stderr = ""
  child.stdout.setEncoding("utf8").on("data", c => { stdout += c })
  child.stderr.setEncoding("utf8").on("data", c => { stderr = (stderr + c).slice(-2000) })
  child.stdin.on("error", () => {})
  let exited: number | null | undefined
  child.on("exit", code => { exited = code })
  child.on("error", () => { exited = -1 })

  const started = performance.now()
  async function reply(id: number): Promise<any> {
    while (performance.now() - started < timeoutMs) {
      const lines = stdout.split("\n")
      for (const line of lines.slice(0, -1)) {
        if (!line.trim()) continue
        let message: any
        try { message = JSON.parse(line) } catch { throw new Error("stdout: non-JSON output " + JSON.stringify(line.slice(0, 80)) + ". Log to stderr only.") }
        if (message?.id === id) return message
      }
      if (exited !== undefined) throw new Error("exited with " + exited + " before replying" + (stderr ? ". stderr: " + stderr.trim().slice(-300) : ""))
      await new Promise(r => setTimeout(r, 10))
    }
    throw new Error("no reply within " + timeoutMs + " ms. Does argv[1] == \"mcp\" start the server before the app UI?")
  }
  const send = (m: object) => child.stdin.write(JSON.stringify({ jsonrpc: "2.0", ...m }) + "\n")

  try {
    send({ id: 1, method: "initialize", params: { protocolVersion: protocols[0], capabilities: {},
      clientInfo: { name: "ergon-doctor", version: "1" } } })
    let init: any
    try { init = await reply(1) } catch (e) { add("connection", false, (e as Error).message); return done() }
    add("connection", true, Math.round(performance.now() - started) + " ms to initialize")
    if (init.error) { add("protocol", false, "initialize error: " + JSON.stringify(init.error).slice(0, 200)); return done() }
    const version = init.result?.protocolVersion
    if (!add("protocol", protocols.includes(version),
      protocols.includes(version) ? version : "server answered " + JSON.stringify(version) + ", clients speak " + protocols.join(" or "))) return done()
    const sdk = init.result?._meta?.["dev.ergon/sdk"]?.version
    add("server", typeof init.result?.serverInfo?.name === "string",
      init.result?.serverInfo?.name ?? "missing serverInfo")
    if (typeof sdk === "string") {
      const line = sdk.split(".").slice(0, 2).join(".")
      add("sdk", sdkLines.includes(line), sdkLines.includes(line) ? "Ergon " + sdk
        : "Ergon " + sdk + " is not a tested line (" + sdkLines.join(", ") + "). Update Connect or rebuild the app.")
    } else add("sdk", true, "Ergon version not reported, likely a non-Ergon server")
    send({ method: "notifications/initialized" })
    send({ id: 2, method: "tools/list" })
    let list: any
    try { list = await reply(2) } catch (e) { add("tools", false, (e as Error).message); return done() }
    const found = Array.isArray(list.result?.tools) ? list.result.tools : []
    tools = found.map((t: any) => String(t?.name))
    const bad = tools.filter(n => !toolName.test(n))
    add("tools", found.length > 0 && bad.length === 0,
      found.length === 0 ? "no tools exposed" : bad.length ? "invalid names: " + bad.join(", ") : found.length + " tools")
    return done()
  } finally {
    child.stdin.destroy()
    child.kill("SIGKILL")
  }
}

export function format(report: Report): string {
  return [report.app + (report.ok ? ": OK" : ": FAILED"),
    ...report.checks.map(c => "  " + (c.ok ? "ok  " : "FAIL") + " " + c.name + ": " + c.detail),
    ...(report.tools.length ? ["  tools: " + report.tools.join(", ")] : [])].join("\n")
}

function parseApps(args: string[]): App[] {
  return args.map(arg => {
    const at = arg.indexOf("=")
    return at > 0 && !arg.slice(0, at).includes("/") ? resolveApp(arg.slice(at + 1), arg.slice(0, at)) : resolveApp(arg)
  })
}

if (import.meta.main) {
  const [command, ...rest] = process.argv.slice(2)
  const usage = "Usage: apps.ts settings <new-directory> <App.app|id=path>... | apps.ts doctor <App.app|id=path>..."
  try {
    if (command === "settings" && rest.length >= 2) {
      writeSettings(parseApps(rest.slice(1)), rest[0])
      console.log("Wrote codex.toml and claude_desktop_config.json in " + rest[0] + ". Review before merging.")
    } else if (command === "doctor" && rest.length >= 1) {
      const reports = []
      for (const app of parseApps(rest)) reports.push(await doctor(app))
      console.log(reports.map(format).join("\n"))
      if (!reports.every(r => r.ok)) process.exitCode = 1
    } else {
      console.error(usage)
      process.exitCode = 2
    }
  } catch (error) {
    console.error((error as Error).message)
    process.exitCode = 1
  }
}
