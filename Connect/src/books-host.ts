import { setTimeout as wait } from "node:timers/promises"
import { bookTools, createBooks } from "./books.ts"
import { ErgonProvider } from "./sdk.ts"

const books = createBooks()
const provider = new ErgonProvider({
  url: process.env.ERGON_URL ?? "http://127.0.0.1:4783",
  token: process.env.ERGON_PROVIDER_TOKEN ?? "",
  appId: "books",
  tools: bookTools.filter(t => t.effect === "read"),
  run: books.run,
})
await provider.register()
console.log("Books ready (read only)")
while (true) {
  await provider.poll()
  await wait(250)
}
