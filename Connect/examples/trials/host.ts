// Run one known read per isolated host. The caller cannot select a binary, path or flag.
import { execFile } from "node:child_process"
import { randomBytes } from "node:crypto"
import { setTimeout as wait } from "node:timers/promises"
import { runStdio } from "../../src/framing.ts"
import { startGateway } from "../../src/gateway.ts"
import { createMCP } from "../../src/mcp.ts"
import { ErgonClient, ErgonProvider, type Tool } from "../../src/sdk.ts"

type Trial = {
  name: string
  description: string
  executable: string
  flags: string[]
  numeric?: "integer" | "number"
  fixedInput?: string
}

const trials: Record<string, Trial> = {
  jq: {
    name: "sortNames", description: "Sort a JSON array of names into a comma-separated list.",
    executable: "/usr/bin/jq", flags: ["-r", 'sort | join(", ")'],
  },
  git: {
    name: "blobId", description: "Compute the Git blob ID of UTF-8 text.",
    executable: "/opt/homebrew/bin/git", flags: ["hash-object", "--stdin"],
  },
  rg: {
    name: "countLines", description: "Count lines containing the literal book.",
    executable: "/opt/homebrew/bin/rg", flags: ["--no-config", "--count", "--include-zero", "--fixed-strings", "book", "-"],
    numeric: "integer",
  },
  pandoc: {
    name: "plainText", description: "Convert Markdown to plain text.",
    executable: "/opt/homebrew/bin/pandoc", flags: ["--sandbox", "--from=markdown", "--to=plain", "--wrap=none"],
  },
  sqlite: {
    name: "sampleMean", description: "Compute the average of a fixed synthetic dataset.",
    executable: "/usr/bin/sqlite3", flags: ["-safe", "-batch", "-init", "/dev/null", ":memory:"],
    numeric: "number", fixedInput: "SELECT avg(column1) FROM (VALUES (9),(6),(3));\n",
  },
  brotli: {
    name: "compress", description: "Compress UTF-8 text and return the bytes as Base64.",
    executable: "/opt/homebrew/bin/brotli", flags: ["-c", "-q", "0"],
  },
}

function execute(trial: Trial, text: string) {
  return new Promise<Buffer>((resolve, reject) => {
    const child = execFile(trial.executable, trial.flags, {
      cwd: "/", encoding: "buffer", timeout: 4000, maxBuffer: 8192, killSignal: "SIGKILL",
      env: { HOME: "/var/empty", LC_ALL: "C", GIT_CONFIG_NOSYSTEM: "1", GIT_CONFIG_GLOBAL: "/dev/null" },
    }, (error, stdout) => {
      if (error && !(trial === trials.rg && error.code === 1 && stdout.toString() === "0\n")) {
        reject(new Error("Application failed"))
      } else resolve(stdout)
    })
    child.stdin?.on("error", reject).end(text)
  })
}

export function app(appId: string) {
  if (!Object.hasOwn(trials, appId)) throw new Error("Select jq, git, rg, pandoc, sqlite or brotli")
  const trial = trials[appId]
  const tool: Tool = {
    name: trial.name, description: trial.description, effect: "read",
    ...(trial.numeric && { outputType: trial.numeric }),
    inputSchema: {
      type: "object", additionalProperties: false,
      properties: trial.fixedInput ? {} : { text: { type: "string" } },
      required: trial.fixedInput ? [] : ["text"],
    },
  }
  return {
    appId, tools: [tool],
    async run(name: string, args: Record<string, unknown>) {
      const text = trial.fixedInput ?? args.text
      if (name !== trial.name || typeof text !== "string" || Buffer.byteLength(text) > 1024 || text.includes("\0")) {
        throw new Error("Invalid request")
      }
      const bytes = await execute(trial, text)
      if (trial === trials.brotli) return bytes.toString("base64")
      const value = bytes.toString("utf8").replace(/\n$/, "")
      if (!trial.numeric) return value
      if (!/^\d+(\.\d+)?$/.test(value)) throw new Error("Expected a number")
      return Number(value)
    },
  }
}

if (import.meta.main) {
  const selected = app(process.argv[2])
  const owner = randomBytes(32).toString("hex")
  const token = randomBytes(32).toString("hex")
  const gateway = await startGateway({
    providers: [{ appId: selected.appId, tools: selected.tools, token: owner }],
    clients: [{ name: "reader", token, allow: [selected.appId + "." + selected.tools[0].name] }],
  })
  const provider = new ErgonProvider({ ...selected, url: gateway.url, token: owner })
  const client = new ErgonClient({ url: gateway.url, token })
  let stop = false
  try {
    await provider.register()
    const poll = async () => {
      while (!stop) {
        await provider.poll()
        await wait(10)
      }
    }
    await Promise.all([poll(), runStdio(createMCP(client, "stdio")).finally(() => { stop = true })])
  } finally {
    await gateway.close()
  }
}
