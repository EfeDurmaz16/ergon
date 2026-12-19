import { once } from "node:events"
import type { createMCP } from "./mcp.ts"

export async function runStdio(handle: ReturnType<typeof createMCP>) {
  // Cap each frame before decoding, including lines split across many reads.
  const frame = Buffer.alloc(256 * 1024)
  const decoder = new TextDecoder("utf-8", { fatal: true })
  let offset = 0
  for await (const chunk of process.stdin) {
    const data = Buffer.from(chunk)
    let start = 0
    while (start < data.length) {
      const end = data.indexOf(10, start)
      const part = data.subarray(start, end < 0 ? data.length : end)
      if (offset + part.length > frame.length) throw new Error("Frame too large")
      offset += part.copy(frame, offset)
      if (end < 0) break
      let input: unknown
      try {
        input = JSON.parse(decoder.decode(frame.subarray(0, offset)))
      } catch {
        input = undefined
      }
      start = end + 1
      offset = 0
      const reply = input === undefined
        ? { jsonrpc: "2.0", id: null, error: { code: -32700, message: "Parse error" } }
        : await handle(input)
      if (reply && !process.stdout.write(JSON.stringify(reply) + "\n")) await once(process.stdout, "drain")
    }
  }
}
