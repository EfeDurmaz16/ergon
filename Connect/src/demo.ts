import assert from "node:assert/strict"
import { randomBytes } from "node:crypto"
import { setTimeout as wait } from "node:timers/promises"
import { bookTools, createBooks } from "./books.ts"
import { demoConfig, startGateway } from "./gateway.ts"
import { ErgonClient, ErgonProvider } from "./sdk.ts"

const secret = () => randomBytes(32).toString("hex")
const clientToken = secret()
const providerToken = secret()
const gateway = await startGateway(demoConfig(clientToken, providerToken))
const client = new ErgonClient({ url: gateway.url, token: clientToken })
const books = createBooks()
const decisions = [false, true]
const provider = new ErgonProvider({
  url: gateway.url, token: providerToken, appId: "books", tools: bookTools, run: books.run,
  async approve(caller, name, args) {
    const allow = decisions.shift() === true
    console.log("Scripted decision:", caller, name, args.title, allow ? "approve" : "deny")
    return allow
  },
})

async function serveOne() {
  for (let i = 0; i < 100; i++) {
    if (await provider.poll()) return
    await wait(25)
  }
  throw new Error("Missing job")
}

try {
  await provider.register()
  console.log("Available:", (await client.listTools()).map(t => t.appId + "." + t.name).join(", "))
  const [title] = await Promise.all([client.call("books.searchBooks", { query: "Swift" }, true), serveOne()])
  assert.equal(title, "Swift by Example")
  const bookmark = () => client.call("books.bookmarkBook", { title })
  await Promise.all([assert.rejects(bookmark(), /^Error: denied$/), serveOne()])
  assert.equal(books.bookmarks.size, 0)
  const [saved] = await Promise.all([bookmark(), serveOne()])
  assert.equal(saved, "Bookmarked " + title)
  assert.deepEqual([...books.bookmarks], [title])
  gateway.revoke("assistant")
  await assert.rejects(client.listTools(), /^Error: unauthorized$/)
  console.log(saved + ". Revoked access verified.")
} finally {
  await gateway.close()
}
