import { spawn } from "node:child_process"
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { dirname, isAbsolute, join } from "node:path"
import type { Readable } from "node:stream"

type Options = {
  command: string
  args: string[]
  tool: string
  input: Record<string, unknown>
  expected: unknown
  repeat: number
}

/** A JSON document: finite numbers only, plain objects, at most 32 levels deep. */
export function isJSON(x: unknown, depth = 0): boolean {
  if (depth > 32) return false
  if (x === null || typeof x === "string" || typeof x === "boolean") return true
  if (typeof x === "number") return Number.isFinite(x)
  if (Array.isArray(x)) return x.every(item => isJSON(item, depth + 1))
  if (!object(x) || Object.getPrototypeOf(x) !== Object.prototype) return false
  return Object.values(x).every(item => isJSON(item, depth + 1))
}

/**
 * Structural equality of two parsed JSON values. Types must match exactly, so
 * "2" is not 2 and null is not {}. Arrays compare in order and objects need the
 * same keys, so an extra or missing field fails. Numbers compare by value, and
 * an integer never equals a fraction; JSON text cannot tell 2 from 2.0 apart.
 */
export function sameJSON(a: unknown, b: unknown): boolean {
  if (a === null || b === null) return a === b
  if (Array.isArray(a) || Array.isArray(b)) {
    return Array.isArray(a) && Array.isArray(b) && a.length === b.length && a.every((item, i) => sameJSON(item, b[i]))
  }
  if (object(a) || object(b)) {
    if (!object(a) || !object(b)) return false
    const keys = Object.keys(a)
    return keys.length === Object.keys(b).length
      && keys.every(key => Object.hasOwn(b, key) && sameJSON(a[key], b[key]))
  }
  if (typeof a === "number" && typeof b === "number") {
    return Number.isInteger(a) === Number.isInteger(b) && a === b
  }
  return typeof a === typeof b && a === b
}

function object(x: unknown): x is Record<string, unknown> {
  return !!x && typeof x === "object" && !Array.isArray(x)
}

async function* messages(stream: Readable) {
  let pending = ""
  for await (const chunk of stream.setEncoding("utf8")) {
    pending += chunk
    if (pending.length > 4 * 1024 * 1024) throw new Error()
    let end: number
    while ((end = pending.indexOf("\n")) >= 0) {
      const value: unknown = JSON.parse(pending.slice(0, end))
      pending = pending.slice(end + 1)
      if (!object(value)) throw new Error()
      yield value
    }
  }
}

// Only run a trusted local stdio server. MCP annotations are declarations, not sandboxing.
// The experimental Codex 0.172.0 app-server protocol needs a thread, never a model turn.
export async function verifyCodex(options: Options) {
  const { command, args, tool, input, expected, repeat } = options
  if (typeof command !== "string" || !isAbsolute(command) || !Array.isArray(args)
      || ![command, ...args].every(s => typeof s === "string" && !/[\x00-\x1f\x7f]/.test(s))
      || typeof tool !== "string" || !/^[A-Za-z][A-Za-z0-9_-]{0,127}$/.test(tool) || !object(input)
      || expected === undefined || !isJSON(expected)
      || !Number.isInteger(repeat) || repeat < 0 || repeat > 100) {
    throw new Error("Check the absolute server path, arguments, tool name, input, expected JSON value and repeat count (0 to 100).")
  }
  let stage = "Cannot prepare Codex. Check temporary directory permissions."
  let home: string | undefined
  try {
    const start = performance.now()
    home = mkdtempSync(join(tmpdir(), "ergon-verify-"))
    const codex = join(home, "codex")
    mkdirSync(codex)
    writeFileSync(join(codex, "config.toml"), `check_for_update_on_startup = false
cli_auth_credentials_store = "file"
mcp_oauth_credentials_store = "file"
analytics.enabled = false
chatgpt_base_url = "http://127.0.0.1:1"
model_provider = "offline"
model_providers.offline.name = "Offline"
model_providers.offline.base_url = "http://127.0.0.1:1/v1"
model_providers.offline.supports_websockets = false
features.apps = false
features.workspace_dependencies = false
features.code_mode_host = false
features.shell_tool = false
features.browser_use = false
features.computer_use = false
features.api_key_model_discovery = false
features.remote_plugin = false
features.plugins = false
features.hooks = false
features.shell_snapshot = false
features.skip_host_skill_discovery = true
features.mcp_lazy_stdio_startup = false
[mcp_servers.ergon]
command = ${JSON.stringify(command)}
args = ${JSON.stringify(args)}
env_vars = ["HOME", "TMPDIR"]
`, { mode: 0o600 })
    stage = "Codex startup failed. Check codex on PATH and app-server compatibility."
    const child = spawn("codex", ["app-server", "--stdio"], {
      cwd: home, stdio: ["pipe", "pipe", "ignore"],
      env: { HOME: home, CODEX_HOME: codex, CFFIXED_USER_HOME: home, TMPDIR: home,
        GIT_CEILING_DIRECTORIES: dirname(home), PATH: process.env.PATH,
        HTTP_PROXY: "http://127.0.0.1:1", HTTPS_PROXY: "http://127.0.0.1:1", NO_PROXY: "127.0.0.1" },
    })
    const closed = new Promise<void>(resolve => child.once("close", () => resolve()))
    const stop = () => {
      child.stdin.destroy()
      child.stdout.destroy()
      child.kill("SIGKILL")
    }
    child.on("error", () => child.stdout.destroy())
    child.stdin.on("error", () => child.stdout.destroy())
    const replies = messages(child.stdout)
    let id = 0
    async function request(method: string, params: object) {
      const timeout = setTimeout(() => {
        stage = "Timed out after 65 seconds during " + method + ". Check local Codex and server startup."
        stop()
      }, 65000)
      try {
        child.stdin.write(JSON.stringify({ method, params, id: ++id }) + "\n")
        while (true) {
          const { value: reply, done } = await replies.next()
          if (done) throw new Error()
          if (!("id" in reply) && typeof reply.method === "string") continue
          if (reply.id !== id || "method" in reply || "error" in reply || !object(reply.result)) throw new Error()
          return reply.result
        }
      } finally { clearTimeout(timeout) }
    }
    try {
      await request("initialize", { clientInfo: { name: "ergon_verify", version: "1" }, capabilities: { experimentalApi: true } })
      child.stdin.write('{"method":"initialized","params":{}}\n')
      const { thread } = await request("thread/start", { ephemeral: true, cwd: home, sandbox: "read-only",
        baseInstructions: "Local tool verification only." })
      if (!object(thread) || typeof thread.id !== "string" || !thread.id) throw new Error()
      const threadId = thread.id
      const ready = performance.now()
      stage = "Discovery failed. Check the stdio command, tool name and connection."
      const { data } = await request("mcpServerStatus/list", { threadId, serverName: "ergon" })
      if (!Array.isArray(data) || data.length !== 1 || !object(data[0])) throw new Error()
      const server = data[0]
      if (server.name !== "ergon" || server.runtimeStatus !== "connected"
          || !object(server.tools) || !Object.hasOwn(server.tools, tool)) throw new Error()
      const descriptor = server.tools[tool]
      stage = "Verification requires a read-only tool with readOnlyHint set to true."
      if (!object(descriptor) || descriptor.name !== tool || !object(descriptor.annotations)
          || descriptor.annotations.readOnlyHint !== true || descriptor.annotations.destructiveHint === true) throw new Error()
      const discoveryMs = performance.now() - ready
      const times: number[] = []
      for (let i = 0; i <= repeat; i++) {
        stage = "Tool call failed. Check the input schema and provider availability."
        const before = performance.now()
        const result = await request("mcpServer/tool/call", { threadId, server: "ergon", tool, arguments: input })
        times.push(performance.now() - before)
        if (result.isError !== undefined && result.isError !== false) throw new Error()
        stage = "Unexpected structured result. Check the expected value and type."
        if (!object(result.structuredContent) || !Object.hasOwn(result.structuredContent, "value")
            || !sameJSON(result.structuredContent.value, expected)) throw new Error()
      }
      return { startupMs: ready - start, discoveryMs, firstCallMs: times[0], warmMs: times.slice(1) }
    } finally {
      child.stdin.end()
      const timer = setTimeout(stop, 2000)
      try { await closed } finally { clearTimeout(timer) }
    }
  } catch {
    throw new Error(stage)
  } finally {
    if (home) {
      try { rmSync(home, { recursive: true, force: true, maxRetries: 2 }) }
      catch { throw new Error("Could not remove the temporary Codex directory.") }
    }
  }
}
