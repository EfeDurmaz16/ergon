import assert from "node:assert/strict"
import { spawn } from "node:child_process"
import { randomBytes } from "node:crypto"
import { once } from "node:events"
import { mkdtemp, rm } from "node:fs/promises"
import { tmpdir } from "node:os"
import { isAbsolute, join } from "node:path"
import { fileURLToPath } from "node:url"
import { demoConfig, startGateway } from "../../src/gateway.ts"
import { ErgonClient } from "../../src/sdk.ts"

const binary = process.argv[2]
if (!binary || !isAbsolute(binary)) throw new Error("Supply an absolute Electron binary path.")
const main = fileURLToPath(new URL("./main.mjs", import.meta.url))
const client = randomBytes(32).toString("hex")
const provider = randomBytes(32).toString("hex")
const root = await mkdtemp(join(tmpdir(), "ergon-electron-"))
const gateway = await startGateway(demoConfig(client, provider))

function launch(role: "books" | "search") {
  const key = role === "books" ? "ERGON_PROVIDER_TOKEN" : "ERGON_CLIENT_TOKEN"
  const child = spawn(binary, ["--user-data-dir=" + join(root, role), main, role], {
    env: { HOME: root, TMPDIR: root, PATH: process.env.PATH,
      ERGON_URL: gateway.url, [key]: role === "books" ? provider : client },
    stdio: ["ignore", "pipe", "inherit"], timeout: 20_000,
  })
  return { child, closed: once(child, "close") }
}

try {
  const books = launch("books")
  try {
    const ready = once(books.child.stdout, "data").then(([line]) => String(line).trim())
    assert.equal(await Promise.race([ready, books.closed]), "Books connected")
    const assistant = launch("search")
    let output = ""
    assistant.child.stdout.on("data", chunk => { output += chunk })
    const [status] = await assistant.closed
    assert.equal(status, 0)
    assert.equal(output.trim(), "Swift by Example")
    const peer = new ErgonClient({ url: gateway.url, token: client })
    await assert.rejects(peer.call("books.bookmarkBook", { title: "Unknown\nCancel" }), /^Error: denied$/)
    console.log("Electron discovered Books, read the expected title and denied an unknown title.")
  } finally {
    books.child.kill()
    await books.closed
  }
} finally {
  await gateway.close()
  await rm(root, { recursive: true, force: true })
}
