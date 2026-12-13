import type { Arguments, Tool } from "./sdk.ts"

function input(property: string): Tool["inputSchema"] {
  return {
    type: "object", properties: { [property]: { type: "string" } },
    required: [property], additionalProperties: false,
  }
}

export const bookTools: Tool[] = [
  { name: "searchBooks", description: "Find a book by a keyword in its title.",
    effect: "read", inputSchema: input("query") },
  { name: "bookmarkBook", description: "Bookmark an exact book title.",
    effect: "approval", inputSchema: input("title") },
]

export const titles = Object.freeze(["Swift by Example", "A Guide to Urban Trees"])

export function createBooks() {
  const bookmarks = new Set<string>()
  async function run(name: string, args: Arguments): Promise<string> {
    if (name === "searchBooks" && typeof args.query === "string") {
      const term = args.query.toLowerCase()
      return titles.find(title => title.toLowerCase().includes(term)) ?? "No matching book."
    }
    if (name === "bookmarkBook" && typeof args.title === "string" && titles.includes(args.title)) {
      bookmarks.add(args.title)
      return "Bookmarked " + args.title
    }
    throw new Error("Unknown action or title.")
  }
  return { run, bookmarks }
}
