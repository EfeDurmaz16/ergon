import Ergon
import Foundation

#if os(macOS) && !SHELF_LIBRARY
    import ErgonMCP
#endif

/// Ordinary Swift app code. No App Intents are required to get started.
actor Shelf {
    private static let books = ["Swift by Example", "A Guide to Urban Trees"]
    private(set) var bookmarks: Set<String> = []

    static func search(_ query: String) -> String {
        books.first { $0.localizedCaseInsensitiveContains(query) } ?? "No matching book."
    }

    func bookmark(_ title: String) throws -> String {
        guard Self.books.contains(title) else { throw ErgonError.generation("Unknown title.") }
        bookmarks.insert(title)
        return "Bookmarked \(title)"
    }

    /// Plain actions. The MCP server needs nothing more, down to macOS 14.
    static func actions(_ shelf: Shelf = Shelf()) -> [DynamicTool] {
        let search = DynamicTool.read(
            "searchBooks", description: "Find a book by a keyword in its title.", argument: "query",
            run: { (query: String) in Shelf.search(query) })
        let bookmark = DynamicTool.approvalRequired(
            "bookmarkBook", description: "Bookmark an exact book title.", argument: "title",
            preview: { title in ActionPreview(title: "Bookmark book", detail: title) },
            run: { (title: String) in try await shelf.bookmark(title) })
        return [search, bookmark]
    }

    @available(macOS 26.0, iOS 26.1, *)
    static func toolsets(_ shelf: Shelf = Shelf()) -> [Toolset] {
        [Toolset(name: "books", description: "Sample bookshelf", dynamicTools: actions(shelf))]
    }
}

/// Used by the generated shortcut. Recheck the read policy in the running app.
@available(macOS 26.0, iOS 26.1, *)
enum ErgonIntentHost {
    @MainActor
    static func invoke(_ name: String, arguments: ToolArguments) async throws -> String {
        let sets = Shelf.toolsets()
        guard name == "searchBooks", try CapabilityCatalog(toolsets: sets)[name]?.effect == .read else {
            throw ErgonError.generation("This shortcut only supports book searches.")
        }
        let directory = URL.temporaryDirectory.appending(path: "shelf-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = try Ergon.localWorkflow(
            toolsets: sets, allowing: [name], receiptsURL: directory.appending(path: "search.jsonl"))
        return try await engine.invokeTool(named: name, argumentsJSON: arguments.jsonString)
    }
}

#if os(macOS) && !SHELF_LIBRARY
    @main
    @MainActor
    struct ErgonShelf {
        static func main() async {
            let directory = URL.temporaryDirectory.appending(path: "shelf-\(UUID())")
            defer { try? FileManager.default.removeItem(at: directory) }
            let log = directory.appending(path: "sample.jsonl")
            do {
                switch Array(CommandLine.arguments.dropFirst()) {
                case []:
                    let server = try MCPServer(actions: Shelf.actions(), exposing: ["searchBooks"], receiptsURL: log)
                    while let line = readLine() {
                        if let reply = await server.handle(line) {
                            try FileHandle.standardOutput.write(contentsOf: Data((reply + "\n").utf8))
                        }
                    }
                case _ where !modelAvailable:
                    throw ErgonError.generation("--demo, --ask and --generate need macOS 26.")
                case ["--generate"]:
                    guard #available(macOS 26.0, *) else { return }
                    let catalog = try CapabilityCatalog(toolsets: Shelf.toolsets())
                    print(try catalog.appIntentSource(exposing: ["searchBooks"]), terminator: "")
                case ["--demo"]:
                    guard #available(macOS 26.0, *) else { return }
                    try await demo(log)
                case ["--ask"]:
                    guard #available(macOS 26.0, *) else { return }
                    try await ask(log)
                default: throw ErgonError.generation("Expected --demo, --ask, --generate or no arguments for MCP.")
                }
            } catch {
                FileHandle.standardError.write(Data("Shelf failed. \(error.localizedDescription)\n".utf8))
                exit(1)
            }
        }

        static var modelAvailable: Bool {
            if #available(macOS 26.0, *) { return true }
            return false
        }

        @available(macOS 26.0, *)
        static func ask(_ log: URL) async throws {
            let engine = try Ergon.localWorkflow(
                toolsets: Shelf.toolsets(), allowing: ["searchBooks"], receiptsURL: log)
            for try await _ in engine.run("Search my bookshelf for the keyword Swift and return the matching title.") {}
            guard let read = await engine.receipts().last, read.toolName == "searchBooks",
                read.decision == .autoRead, read.outcome == .success("Swift by Example")
            else { throw ErgonError.generation("Missing successful book search receipt.") }
            print("Local model search verified: Swift by Example")
        }

        @available(macOS 26.0, *)
        static func demo(_ log: URL) async throws {
            print("Scripted decisions on an in-memory shelf")
            let shelf = Shelf()
            let engine = try Ergon.localWorkflow(
                toolsets: Shelf.toolsets(shelf), allowing: ["searchBooks", "bookmarkBook"], receiptsURL: log)
            let title = try await engine.invokeTool(named: "searchBooks", argumentsJSON: #"{"query":"Swift"}"#)
            guard title == "Swift by Example" else { throw ErgonError.generation("Book not found.") }
            print("Found \(title)")

            func stage() async throws -> UUID {
                let arguments = ToolArguments(["title": .string(title)])
                _ = try await engine.invokeTool(named: "bookmarkBook", argumentsJSON: arguments.jsonString)
                guard let action = engine.pendingApprovals.first, action.toolName == "bookmarkBook",
                    action.preview.detail == title, await shelf.bookmarks.isEmpty
                else { throw ErgonError.generation("Bookmark was not staged correctly.") }
                return action.id
            }

            let denied = try await engine.deny(stage())
            guard denied.outcome == .denied, await shelf.bookmarks.isEmpty else {
                throw ErgonError.generation("Denied bookmark changed the shelf.")
            }
            print("Denied first request. Shelf unchanged.")
            let approved = try await engine.approve(stage())
            guard approved.outcome == .success("Bookmarked \(title)"), await shelf.bookmarks == [title] else {
                throw ErgonError.generation("Could not verify approved bookmark.")
            }
            print("Approved second request. Bookmarked \(title).")
        }
    }
#endif
