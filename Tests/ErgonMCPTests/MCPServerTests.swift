import Ergon
import ErgonMCP
import Foundation
import FoundationModels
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

extension MCPServerTests {
    // A display hint alone does not opt a tool into automatic execution.
    private struct Edit: ConsequentialTool {
        struct Arguments: Generable {
            let text: String
            static var generationSchema: GenerationSchema {
                GenerationSchema(
                    type: Self.self, description: "Edit", properties: [.init(name: "text", type: String.self)])
            }
            init(_ content: GeneratedContent) throws { text = try content.value(forProperty: "text") }
            var generatedContent: GeneratedContent { GeneratedContent(properties: ["text": text]) }
        }
        let name = "save"
        let description = "Edit draft"
        let isReversible = true
        func preview(_ arguments: Arguments) -> ActionPreview {
            ActionPreview(title: "Edit", detail: arguments.text)
        }
        func call(arguments: Arguments) async throws -> String { "Edited" }
    }

    @Test func typedEditsStillRequireConsentWhenThePreviewSaysReversible() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let group = Toolset(name: "editor", description: "Synthetic", tools: [Edit()])
        let server = try MCPServer(
            toolsets: [group], exposing: [], allowingWrites: ["save"],
            receiptsURL: directory.appending(path: "log.jsonl")
        ) { action in
            #expect(action.isReversible && action.preview.detail == "text")
            return false
        }
        let result = try #require(await server.handle(save(#"{"text":"text"}"#)))
        #expect(result.contains("denied"))
    }

    @MainActor private final class Host {
        var confirmed = false
        var prompts: [Approval] = []
        var executions: [String] = []

        func save(_ text: String) throws -> String {
            enum Failure: Error { case confidentialDetail }
            if text == "fail" { throw Failure.confidentialDetail }
            executions.append(text)
            return "Saved \(text)"
        }
    }

    private func writer(_ host: Host, writes: Set<String> = ["save"]) throws -> MCPServer {
        let group = Toolset(
            name: "editor", description: "Synthetic",
            dynamicTools: [
                DynamicTool(
                    name: "save", description: "Save text",
                    arguments: [SchemaProperty(name: "text", description: "Content", schema: .string(oneOf: []))],
                    effect: .irreversible, run: { try await host.save($0.string("text") ?? "") }),
                DynamicTool(
                    name: "undoable", description: "Auto-run", arguments: [], effect: .reversible,
                    run: { _ in "unexpected" }, undo: { _ in "undone" }),
            ])
        return try MCPServer(
            toolsets: [group], exposing: [], allowingWrites: writes, receiptsURL: directory.appending(path: "log.jsonl")
        ) { action in
            host.prompts.append(action)
            return host.confirmed
        }
    }

    private func save(_ args: String, extra: String = "", id: Int = 1) -> String {
        #"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{\#(metadata),"name":"save","arguments":\#(args)\#(extra)}}"#
    }

    @Test func writesRequireHostConsentAndRejectClientApproval() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = Host()
        #expect(throws: MCPServer.ConfigurationError.unsupportedTool("undoable")) {
            try writer(host, writes: ["undoable"])
        }
        let server = try writer(host)
        let list = try #require(
            await server.handle(#"{"jsonrpc":"2.0","id":0,"method":"tools/list","params":{\#(metadata)}}"#))
        #expect(list.contains(#""readOnlyHint":false"#) && list.contains(#""destructiveHint":true"#))
        #expect(!list.contains("undoable"))
        let args = #"{"text":"draft"}"#
        let forged = try #require(await server.handle(save(args, extra: #","approved":true"#)))
        #expect(forged.contains("-32602"))
        for invalid in ["{}", #"{"text":2}"#, #"{"text":"draft","approved":true}"#] {
            let response = try #require(await server.handle(save(invalid)))
            #expect(response.contains(#""isError":true"#))
        }
        #expect(host.prompts.isEmpty)
        let denied = try #require(await server.handle(save(args)))
        #expect(denied.contains(#""isError":true"#) && denied.contains("denied"))
        #expect(host.executions.isEmpty && host.prompts.count == 1)
        let action = try #require(host.prompts.first)
        #expect(action.toolName == "save" && !action.isReversible)
        #expect(ToolArguments(jsonString: action.argumentsJSON).string("text") == "draft")

        host.confirmed = true
        let result = try #require(await server.handle(save(args, id: 2)))
        #expect(result.contains("Saved draft") && !result.contains("isError"))
        let duplicate = try #require(await server.handle(save(args, id: 3)))
        #expect(duplicate.contains(#""isError":true"#) && duplicate.contains("Duplicate"))
        #expect(!duplicate.contains("Saved draft"))
        #expect(host.executions == ["draft"] && host.prompts.count == 2)
    }

    @Test func completedWriteIsNotReplayedAfterReopeningTheLog() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let args = #"{"text":"draft"}"#
        do {
            let first = Host()
            first.confirmed = true
            let server = try writer(first)
            let result = try #require(await server.handle(save(args)))
            #expect(result.contains("Saved draft") && first.executions == ["draft"])
        }
        let newHost = Host()
        newHost.confirmed = true
        let restarted = try writer(newHost)
        let replay = try #require(await restarted.handle(save(args, id: 4)))
        #expect(replay.contains("Duplicate") && replay.contains(#""isError":true"#))
        #expect(newHost.prompts.isEmpty && newHost.executions.isEmpty)
    }

    @Test func writeFailuresAndCancellationDoNotReturnSuccessOrLeaveStagedActions() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = Host()
        host.confirmed = true
        let server = try writer(host)
        let request = save(#"{"text":"draft"}"#)
        let cancelled = Task { @MainActor in await server.handle(request) }
        cancelled.cancel()
        let denied = try #require(await cancelled.value)
        #expect(denied.contains(#""isError":true"#) && host.prompts.isEmpty)
        let failure = try #require(await server.handle(save(#"{"text":"fail"}"#)))
        #expect(failure.contains(#""isError":true"#) && !failure.contains("confidentialDetail"))
        #expect(host.executions.isEmpty)
        let result = try #require(await server.handle(request))
        #expect(result.contains("Saved draft") && host.executions == ["draft"])
    }
}

extension MCPServerTests {
    @Test func typedReadsReturnTheirAdvertisedValuesWithoutExposingWrites() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let reads: [DynamicTool] = [
            .read("title", description: "Text") { "true" },
            .read("counts", description: "Counts") { [2, 4] },
            .read("large", description: "Too large for lossless JSON") { Int.max },
            .read("ready", description: "Ready") { true },
        ]
        let server = try MCPServer(
            toolsets: [Toolset(name: "reads", description: "Test", dynamicTools: reads)],
            exposing: Set(reads.map(\.name)), receiptsURL: directory.appending(path: "test.jsonl"))
        let list = try #require(
            await server.handle(#"{"jsonrpc":"2.0","id":0,"method":"tools/list","params":{\#(metadata)}}"#))
        #expect(list.contains(#""outputSchema""#) && list.contains(#""required":["value"]"#))

        func call(_ name: String) async throws -> [String: JSONValue] {
            let line = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{\#(metadata),"name":"\#(name)"}}"#
            let reply = try #require(await server.handle(line))
            let body = try JSONDecoder().decode([String: JSONValue].self, from: Data(reply.utf8))
            guard case .object(let result) = body["result"] else { throw MCPServer.ConfigurationError.invalidSelection }
            return result
        }
        let title = try await call("title")
        #expect(title["structuredContent"] == .object(["value": .string("true")]))
        let counts = try await call("counts")
        #expect(counts["structuredContent"] == .object(["value": .array([.number(2), .number(4)])]))
        let ready = try await call("ready")
        #expect(ready["structuredContent"] == .object(["value": .bool(true)]))
        let large = try await call("large")
        #expect(large["isError"] == .bool(true) && large["structuredContent"] == nil)
    }
}
