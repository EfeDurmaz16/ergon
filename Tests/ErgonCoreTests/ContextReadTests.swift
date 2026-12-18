#if canImport(AppKit)
import AppKit
import ErgonMCP
import Foundation
import Testing

// Read, then write to exactly what was read.

private final class Shelf: ErgonContextProviding, @unchecked Sendable {
    var books = ["Dune", "Emma", "Ulysses"]
    var selected: Set<String> = ["Emma"]
    var sawArguments: [String] = []

    func contextToken() -> ErgonContextToken? {
        .selection(in: self, selected: selected, content: books)
    }
}

@MainActor
struct ContextReadTests {
    private final class Asked: @unchecked Sendable {
        var count = 0
    }

    private func server(_ shelf: Shelf, asked: Asked) throws -> MCPServer {
        let write = DynamicTool.approvalRequired(
            "removeSelected", description: "Remove the selected books", inputs: [],
            preview: { _ in ActionPreview(title: "Remove", detail: "") },
            run: { @MainActor inputs -> String in
                shelf.sawArguments.append(inputs.arguments.jsonString)
                try ErgonPinnedContext.verify()
                shelf.books.removeAll { shelf.selected.contains($0) }
                return "removed"
            }
        ).pinned { ErgonContextToken.selection(of: shelf) }
        let read = DynamicTool.liveContext("removeSelectedContext", description: "What removeSelected would act on") { shelf }
        return try MCPServer(
            actions: [read, write], exposing: ["removeSelectedContext"], allowingWrites: ["removeSelected"],
            receiptsURL: URL.temporaryDirectory.appending(path: "ergon-read-\(UUID()).jsonl")
        ) { _ in
            asked.count += 1
            return true
        }
    }

    private func call(_ server: MCPServer, _ name: String, _ arguments: String = "{}", id: Int) async throws -> JSONValue {
        if id == 2 {
            _ = await server.handle(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#)
            _ = await server.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        }
        let line = try #require(await server.handle(#"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{"name":"\#(name)","arguments":\#(arguments)}}"#))
        return try #require(JSONValue(jsonString: line))
    }

    private func text(_ response: JSONValue) -> String {
        guard case .object(let root) = response, case .object(let result)? = root["result"], case .array(let content)? = result["content"],
            case .object(let first)? = content.first
        else { return "" }
        return first["text"]?.stringValue ?? ""
    }

    private func reference(_ response: JSONValue) throws -> String {
        guard case .object(let fields)? = JSONValue(jsonString: text(response)) else { return "" }
        return try #require(fields["context"]?.stringValue)
    }

    @Test func aWriteWithTheReferenceOfTheCurrentStateRunsAndNeverSeesTheArgument() async throws {
        let shelf = Shelf()
        let asked = Asked()
        let server = try server(shelf, asked: asked)
        let read = try await call(server, "removeSelectedContext", id: 2)
        let context = try reference(read)
        #expect(context == shelf.contextToken()?.digest)
        _ = try await call(server, "removeSelected", #"{"context":"\#(context)"}"#, id: 3)
        #expect(shelf.books == ["Dune", "Ulysses"] && asked.count == 1)
        #expect(shelf.sawArguments == ["{}"])
    }

    @Test func aStaleReferenceIsRefusedBeforeAnyoneIsAsked() async throws {
        let shelf = Shelf()
        let asked = Asked()
        let server = try server(shelf, asked: asked)
        let context = try reference(try await call(server, "removeSelectedContext", id: 2))
        shelf.selected = ["Dune"]
        let refused = try await call(server, "removeSelected", #"{"context":"\#(context)"}"#, id: 3)
        #expect(refused.jsonString.contains("context_changed") && text(refused).contains("not what was read"))
        #expect(asked.count == 0 && shelf.books.count == 3)
        // Without a reference the same call is an ordinary pinned write.
        _ = try await call(server, "removeSelected", id: 4)
        #expect(shelf.books == ["Emma", "Ulysses"] && asked.count == 1)
    }

    @Test func thePinnedWriteAdvertisesTheOptionalArgument() async throws {
        let server = try server(Shelf(), asked: Asked())
        _ = try await call(server, "removeSelectedContext", id: 2)
        let list = try #require(await server.handle(#"{"jsonrpc":"2.0","id":9,"method":"tools/list"}"#))
        #expect(list.contains(#""context":{"#))
        #expect(!list.contains(#""required":["context"]"#))
    }
}
#endif
