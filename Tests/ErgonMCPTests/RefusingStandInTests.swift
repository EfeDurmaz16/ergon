import ErgonMCP
import Foundation
import Testing

@MainActor
struct RefusingStandInTests {
    /// The stand-in that answers while the app is closed runs nothing, so it leaves no file behind.
    @Test func theRefusingStandInKeepsNoReceiptFile() async throws {
        let temporary = URL.temporaryDirectory
        let before = Set(try FileManager.default.contentsOfDirectory(atPath: temporary.path))
        let read = DynamicTool(name: "lookup", description: "Echo", arguments: [], effect: .read, run: { _ in "ran" })
        let server = try MCPServer.refusingStandIn(
            name: "Test", actions: [read], reads: ["lookup"], writes: [], message: "Test is not running.")
        let meta = #""_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}"#
        let reply = try #require(await server.handle(
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{\#(meta),"name":"lookup","arguments":{}}}"#))
        #expect(reply.contains("Test is not running.") && !reply.contains("ran"))
        let after = Set(try FileManager.default.contentsOfDirectory(atPath: temporary.path))
        #expect(after.subtracting(before).filter { $0.hasPrefix("ergon-refuse") }.isEmpty)
    }
}
