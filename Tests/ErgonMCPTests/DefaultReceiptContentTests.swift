import ErgonMCP
import Foundation
import Testing

@MainActor
struct DefaultReceiptContentTests {
    /// docs/mcp.md builds the server directly. Its log must not keep the user's data by default,
    /// the same default `serveIfRequested` and `serveOverSocket` use.
    @Test func aServerBuiltDirectlyKeepsDigestsByDefault() async throws {
        let log = URL.temporaryDirectory.appending(path: "ergon-default-\(UUID()).jsonl")
        defer { try? FileManager.default.removeItem(at: log) }
        let secret = "card-4111-secret"
        let read = DynamicTool(
            name: "lookup", description: "Echo", arguments: [
                SchemaProperty(name: "text", description: "Value", schema: .string(oneOf: []))
            ], effect: .read, run: { $0.string("text") ?? "" })
        let server = try MCPServer(actions: [read], exposing: ["lookup"], receiptsURL: log)
        let meta = #""_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}"#
        let reply = await server.handle(
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{\#(meta),"name":"lookup","arguments":{"text":"\#(secret)"}}}"#)
        #expect(reply?.contains(secret) == true)
        let written = try String(contentsOf: log, encoding: .utf8)
        #expect(!written.isEmpty && !written.contains(secret))
    }
}
