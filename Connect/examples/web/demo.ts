import { setTimeout as wait } from "node:timers/promises"
import { ErgonClient } from "../../src/sdk.ts"
import { openapi, startBooks } from "./books.ts"

const url = process.env.ERGON_URL ?? "http://127.0.0.1:4783"
switch (process.argv[2]) {
  case "openapi":
    console.log(JSON.stringify(openapi, null, 2))
    break
  case "provider": {
    const books = await startBooks()
    try {
      const provider = books.provider(url, process.env.ERGON_PROVIDER_TOKEN ?? "")
      await provider.register()
      console.log("Serving books.searchBooks using " + books.origin)
      for (;;) {
        await provider.poll()
        await wait(250)
      }
    } finally {
      await books.close()
    }
    break
  }
  case "client": {
    const client = new ErgonClient({ url, token: process.env.ERGON_CLIENT_TOKEN ?? "" })
    const tools = await client.listTools()
    if (!tools.some(t => t.appId === "books" && t.name === "searchBooks" && t.effect === "read")) {
      throw new Error("Book search unavailable")
    }
    console.log(await client.call("books.searchBooks", { query: process.argv[3] ?? "Swift" }, true))
    break
  }
  default:
    throw new Error("Expected openapi, provider or client [query]")
}
