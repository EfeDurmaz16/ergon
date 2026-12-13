import { app, dialog } from "electron/main"
import { setTimeout as sleep } from "node:timers/promises"
import { bookTools, createBooks, titles } from "../../src/books.ts"
import { ErgonClient, ErgonProvider } from "../../src/sdk.ts"

const mode = process.argv.at(-1)
const url = process.env.ERGON_URL ?? "http://127.0.0.1:4783"
const token = (mode === "books" ? process.env.ERGON_PROVIDER_TOKEN : process.env.ERGON_CLIENT_TOKEN) ?? ""
delete process.env.ERGON_PROVIDER_TOKEN
delete process.env.ERGON_CLIENT_TOKEN

async function serve() {
  const books = createBooks()
  const provider = new ErgonProvider({
    url, token, appId: "books", tools: bookTools, run: books.run,
    async approve(caller, name, args) {
      // Only display known, unambiguous titles in this native prompt.
      if (name !== "bookmarkBook" || typeof args.title !== "string" ||
          !titles.includes(args.title)) return false
      const started = performance.now()
      const { response } = await dialog.showMessageBox({
        type: "question",
        message: `Bookmark “${args.title}”?`,
        detail: `${caller} requested books.bookmarkBook. This saves the title in memory until Books quits.`,
        buttons: ["Cancel", "Bookmark"], cancelId: 0, defaultId: 0,
        signal: AbortSignal.timeout(30_000),
      })
      // An unparented macOS dialog can block beyond the abort signal.
      return response === 1 && performance.now() - started < 30_000
    },
  })
  await provider.register()
  console.log("Books connected")
  while (true) {
    await provider.poll()
    await sleep(250)
  }
}

async function ask() {
  const client = new ErgonClient({ url, token })
  const tools = (await client.listTools()).filter(tool => tool.appId === "books")
  if (!tools.some(tool => tool.name === "searchBooks" && tool.effect === "read")) throw new Error("offline")
  const title = await client.call("books.searchBooks", { query: "Swift" }, true)
  if (title !== "Swift by Example") throw new Error("unexpected title")
  if (mode === "bookmark") {
    if (!tools.some(tool => tool.name === "bookmarkBook" && tool.effect === "approval")) throw new Error("unavailable")
    const result = await client.call("books.bookmarkBook", { title })
    if (result !== "Bookmarked " + title) throw new Error("unexpected receipt")
    console.log(result)
  } else {
    console.log(title)
  }
}

app.whenReady().then(async () => {
  if (mode === "books") await serve()
  else if (mode === "search" || mode === "bookmark") await ask()
  else throw new Error("unknown mode")
  app.quit()
}).catch(() => {
  console.error("Books could not complete the request. Check the role, grant and gateway.")
  app.exit(1)
})
