import Ergon
import ErgonMCP
import Foundation
import Testing

@MainActor
struct MCPServerTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "ergon-mcp-tests-\(UUID())")
    private let metadata =
        #""_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}"#

    private func server(_ names: Set<String> = ["lookup"]) throws -> MCPServer {
        let group = Toolset(
            name: "examples", description: "Test only",
            dynamicTools: [
                DynamicTool(
                    name: "lookup", description: "Echo a string",
                    arguments: [
                        SchemaProperty(name: "text", description: "Value", schema: .string(oneOf: []))
                    ], effect: .read, run: { $0.string("text") ?? "Invalid input reached the handler" }),
                DynamicTool(
                    name: "privateRead", description: "Unlisted", arguments: [], effect: .read,
                    run: { _ in "private data" }),
                DynamicTool(
                    name: "remove", description: "Write", arguments: [], effect: .irreversible,
                    run: { _ in "removed" }),
            ])
        return try MCPServer(toolsets: [group], exposing: names, receiptsURL: directory.appending(path: "log.jsonl"))
    }

    @Test func onlyExplicitReadsCanBePublished() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(throws: MCPServer.ConfigurationError.invalidSelection) { try server([]) }
        #expect(throws: MCPServer.ConfigurationError.invalidSelection) { try server(["unknown"]) }
        #expect(throws: MCPServer.ConfigurationError.unsupportedTool("remove")) { try server(["lookup", "remove"]) }
    }

    @Test func legacyRequestsWaitForInitializationAndNotificationsAreSilent() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = try server()
        let list = #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#
        let initialize =
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"test","version":"1"}}}"#
        let hello = await server.handle(initialize)
        #expect(hello?.contains("2025-11-25") == true)
        let early = await server.handle(list)
        #expect(early?.contains("-32002") == true)
        let silent = await server.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        #expect(silent == nil)
        let result = try #require(await server.handle(list))
        #expect(result.contains("lookup") && !result.contains("remove") && !result.contains("privateRead"))
        let refused = await server.handle(
            #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"privateRead"}}"#)
        #expect(refused?.contains("-32602") == true)
    }

    @Test func statelessCallsUseTheGateAndRejectInvalidArgumentsBeforeDispatch() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = try server()
        let discover = await server.handle(
            #"{"jsonrpc":"2.0","id":1,"method":"server/discover","params":{\#(metadata)}}"#)
        #expect(discover?.contains("supportedVersions") == true)
        let wrongVersion = metadata.replacingOccurrences(of: "2026-07-28", with: "unknown")
        let refused = await server.handle(
            #"{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{\#(wrongVersion)}}"#)
        #expect(refused?.contains("-32022") == true)
        func call(_ args: String) async -> String? {
            await server.handle(
                #"{"jsonrpc":"2.0","id":"call","method":"tools/call","params":{\#(metadata),"name":"lookup","arguments":\#(args)}}"#
            )
        }
        for args in ["{}", #"{"text":true}"#, #"{"text":"OK","other":2}"#] {
            let failure = await call(args)
            #expect(failure?.contains(#""isError":true"#) == true)
        }
        let result = try #require(await call(#"{"text":"hello\nworld"}"#))
        #expect(!result.contains("\n") && result.contains(#""text":"hello\nworld""#))
        let log = try String(contentsOf: directory.appending(path: "log.jsonl"), encoding: .utf8)
        #expect(log.split(separator: "\n").count == 1)
    }
}
