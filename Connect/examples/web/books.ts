import { once } from "node:events"
import { createServer } from "node:http"
import { createBooks } from "../../src/books.ts"
import { ErgonProvider, validateValue, type Tool } from "../../src/sdk.ts"

// The reviewed service contract lives in source. Nothing is imported from a caller's URL.
export const openapi = {
  openapi: "3.1.2",
  info: { title: "Books", version: "1.0.0" },
  paths: {
    "/search": {
      get: {
        operationId: "searchBooks",
        summary: "Find a book by a keyword in its title.",
        parameters: [{ name: "query", in: "query", required: true, schema: { type: "string" } }],
        responses: {
          "200": {
            description: "The first matching title or a message if no book matches.",
            content: { "application/json": { schema: {
              type: "object", required: ["title"], properties: { title: { type: "string" } },
            } } },
          },
          "400": { description: "Expected one query parameter." },
        },
      },
    },
  },
} as const

const operation = openapi.paths["/search"].get
const [query] = operation.parameters
const search: Tool = {
  name: operation.operationId,
  description: operation.summary,
  effect: "read",
  inputSchema: {
    type: "object", properties: { [query.name]: query.schema },
    required: [query.name], additionalProperties: false,
  },
}

// This synthetic loopback service stands in for the app's own backend.
export async function startBooks() {
  const books = createBooks()
  const server = createServer(async (req, res) => {
    if (req.method !== "GET" || (req.url !== "/search" && !req.url?.startsWith("/search?"))) {
      res.writeHead(404).end()
      return
    }
    const params = new URL(req.url, "http://127.0.0.1").searchParams
    const term = params.get("query")
    if (params.size !== 1 || term === null) {
      res.writeHead(400).end()
      return
    }
    const title = await books.run("searchBooks", { query: term })
    res.writeHead(200, { "Content-Type": "application/json" })
    res.end(JSON.stringify({ title, internalId: 42 }))
  })
  server.listen(0, "127.0.0.1")
  await once(server, "listening")
  const address = server.address()
  if (!address || typeof address === "string") throw new Error("No TCP listener")
  const origin = "http://127.0.0.1:" + address.port

  function provider(url: string, token: string) {
    return new ErgonProvider({
      url, token, appId: "books", tools: [search],
      async run(name, args) {
        if (name !== search.name || typeof args.query !== "string") throw new Error("Unsupported read")
        const target = new URL("/search", origin)
        target.searchParams.set("query", args.query)
        const response = await fetch(target, {
          redirect: "error", credentials: "omit", signal: AbortSignal.timeout(2000),
        })
        if (response.status !== 200) throw new Error("Search failed")
        const data: unknown = await response.json()
        if (!data || typeof data !== "object" || !("title" in data)) throw new Error("No title")
        return validateValue(data.title)
      },
    })
  }

  return { origin, provider, close: () => server[Symbol.asyncDispose]() }
}
