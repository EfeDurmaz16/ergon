import ErgonMCP
import Foundation
import Testing

@MainActor
struct GeneratedActionsTests {
    nonisolated static func total(for project: String, hourlyRate: Int, roundUp: Bool = false) -> Int {
        project == "Acme" ? 5 * hourlyRate + (roundUp ? 1 : 0) : 0
    }

    func server() throws -> MCPServer {
        let tool = DynamicTool.read(
            "invoiceTotal", description: "Billable amount",
            inputs: [.input("project", String.self), .input("hourlyRate", Int.self), .input("roundUp", Bool.self, optional: true)]
        ) { inputs in
            let roundUp: Bool? = try inputs.optional("roundUp")
            return Self.total(
                for: try inputs.required("project"), hourlyRate: try inputs.required("hourlyRate"),
                roundUp: roundUp ?? false)
        }
        let log = URL.temporaryDirectory.appending(path: "ergon-generated-\(UUID()).jsonl")
        return try MCPServer(actions: [tool], exposing: ["invoiceTotal"], receiptsURL: log)
    }

    func call(_ server: MCPServer, _ arguments: String) async -> JSONValue? {
        _ = await server.handle(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#)
        _ = await server.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        let line = await server.handle(
            #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"invoiceTotal","arguments":\#(arguments)}}"#)
        guard case .object(let response)? = line.flatMap(JSONValue.init(jsonString:)),
            case .object(let result)? = response["result"]
        else { return nil }
        return result["isError"] == .bool(true) ? nil : result["structuredContent"]
    }

    @Test func threeInputsReachTheOriginalFunctionTyped() async throws {
        let value = await call(try server(), #"{"project":"Acme","hourlyRate":120}"#)
        #expect(value == .object(["value": .number(600)]))
        let rounded = await call(try server(), #"{"project":"Acme","hourlyRate":120,"roundUp":true}"#)
        #expect(rounded == .object(["value": .number(601)]))
    }

    @Test func missingWrongOrExtraArgumentsNeverRun() async throws {
        #expect(await call(try server(), #"{"project":"Acme"}"#) == nil)
        #expect(await call(try server(), #"{"project":"Acme","hourlyRate":"120"}"#) == nil)
        #expect(await call(try server(), #"{"project":"Acme","hourlyRate":120,"extra":1}"#) == nil)
    }
}

@MainActor
struct SDKVersionTests {
    @Test func initializeCarriesTheSDKVersion() async throws {
        let tool = DynamicTool.read("ping", description: "p", inputs: []) { _ in "pong" }
        let server = try MCPServer(
            actions: [tool], exposing: ["ping"],
            receiptsURL: URL.temporaryDirectory.appending(path: "ergon-sdk-\(UUID()).jsonl"))
        let line = await server.handle(
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#)
        guard case .object(let response)? = line.flatMap(JSONValue.init(jsonString:)),
            case .object(let result)? = response["result"], case .object(let meta)? = result["_meta"]
        else { Issue.record("no _meta"); return }
        #expect(meta["dev.ergon/sdk"] == .object(["version": .string(MCPServer.sdkVersion)]))
    }
}
