// A disposable operator starts one trusted Swift provider and one read-only consumer.
import { randomBytes } from "node:crypto"
import { spawn } from "node:child_process"
import { once } from "node:events"
import { setTimeout as wait } from "node:timers/promises"
import { fileURLToPath } from "node:url"
import { demoConfig, startGateway } from "../src/gateway.ts"
import { shelfProvider } from "./swift/provider.ts"

const mode = process.argv[2]
if (mode !== "apple" && mode !== "codex") throw new Error("Choose apple or codex")
const key = () => randomBytes(32).toString("hex")
const host = key(), reader = key()
const gateway = await startGateway(demoConfig(key(), host, reader))
const cwd = fileURLToPath(new URL("../", import.meta.url))
const provider = shelfProvider(gateway.url, host)

async function check(program: string, args: string[]) {
  const child = spawn(program, args, {
    cwd, stdio: "inherit", timeout: 120000,
    env: {
      PATH: process.env.PATH, HOME: process.env.HOME, TMPDIR: process.env.TMPDIR,
      ERGON_CLIENT_TOKEN: reader, ERGON_URL: gateway.url,
    },
  })
  const [code] = await once(child, "close")
  if (code !== 0) throw new Error("Client check failed")
}

let done = false
async function serve() {
  while (!done) {
    await provider.poll()
    await wait(100)
  }
}

try {
  await provider.register()
  const polling = serve()
  try {
    const checks = async () => {
      if (mode === "apple") return check("examples/assistant/check.sh", [])
      for (const transport of ["stdio", "http"]) {
        console.log("Codex via " + transport)
        await check("python3", ["../Examples/CotEditor/check_codex.py", "--connect", transport])
      }
    }
    await Promise.race([polling, checks()])
  } finally {
    done = true
    await polling
  }
} finally {
  await gateway.close()
}
