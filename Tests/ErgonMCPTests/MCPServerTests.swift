@testable import ErgonMCP
import Foundation
import Testing

@MainActor
struct MCPServerTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "ergon-mcp-tests-\(UUID())")
    private let metadata =
        #""_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}"#

    private func server(_ names: Set<String> = ["lookup"]) throws -> MCPServer {
        let actions: [DynamicTool] = [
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
        ]
        return try MCPServer(actions: actions, exposing: names, receiptsURL: directory.appending(path: "log.jsonl"))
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
        let actions: [DynamicTool] = [
            DynamicTool(
                name: "save", description: "Save text",
                arguments: [SchemaProperty(name: "text", description: "Content", schema: .string(oneOf: []))],
                effect: .irreversible, run: { try await host.save($0.string("text") ?? "") }),
            DynamicTool(
                name: "undoable", description: "Auto-run", arguments: [], effect: .reversible,
                run: { _ in "unexpected" }, undo: { _ in "undone" }),
        ]
        return try MCPServer(
            actions: actions, exposing: [], allowingWrites: writes, receiptsURL: directory.appending(path: "log.jsonl")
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
            actions: reads,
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

extension MCPServerTests {
    @Test func optionalReadsReturnTheValueOrNull() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let reads: [DynamicTool] = [
            .read("found", description: "A key") { Optional("greeting") },
            .read("quoted", description: "A string that looks like null") { Optional("null") },
            .read("missing", description: "No key") { String?.none },
            .read("row", description: "A row") { Optional(3) },
        ]
        let server = try MCPServer(
            actions: reads,
            exposing: Set(reads.map(\.name)), receiptsURL: directory.appending(path: "test.jsonl"))
        let list = try #require(
            await server.handle(#"{"jsonrpc":"2.0","id":0,"method":"tools/list","params":{\#(metadata)}}"#))
        #expect(list.contains(#""value":{"type":["string","null"]}"#))

        func call(_ name: String) async throws -> [String: JSONValue] {
            let line = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{\#(metadata),"name":"\#(name)"}}"#
            let reply = try #require(await server.handle(line))
            let body = try JSONDecoder().decode([String: JSONValue].self, from: Data(reply.utf8))
            guard case .object(let result) = body["result"] else { throw MCPServer.ConfigurationError.invalidSelection }
            return result
        }
        #expect(try await call("found")["structuredContent"] == .object(["value": .string("greeting")]))
        #expect(try await call("quoted")["structuredContent"] == .object(["value": .string("null")]))
        #expect(try await call("missing")["structuredContent"] == .object(["value": .null]))
        #expect(try await call("row")["structuredContent"] == .object(["value": .number(3)]))
    }
}

extension MCPServerTests {
    /// A collection read hands out one page, says how much is left, and tells the client how
    /// to get the rest, in text and in `_meta["dev.ergon/page"]`.
    @Test func aPagedReadSaysWhatItLeftOut() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let numbers = DynamicTool.read(
            "numbers", description: "Numbers",
            inputs: [
                .input("limit", Int.self, optional: true, limits: InputLimits(minimum: 1, maximum: 200)),
                .input("offset", Int.self, optional: true, limits: InputLimits(minimum: 0)),
            ],
            run: { (inputs: ActionInputs) async throws -> [Int] in
                ResultPage.page(Array(1...120), limit: try inputs.optional("limit"), offset: try inputs.optional("offset"))
            })
        let server = try MCPServer(actions: [numbers], exposing: ["numbers"], receiptsURL: directory.appending(path: "test.jsonl"))
        func call(_ arguments: String) async throws -> [String: JSONValue] {
            let line = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{\#(metadata),"name":"numbers","arguments":\#(arguments)}}"#
            let reply = try #require(await server.handle(line))
            let body = try JSONDecoder().decode([String: JSONValue].self, from: Data(reply.utf8))
            guard case .object(let result) = body["result"] else { throw MCPServer.ConfigurationError.invalidSelection }
            return result
        }
        func texts(_ result: [String: JSONValue]) -> [String] {
            guard case .array(let blocks)? = result["content"] else { return [] }
            return blocks.compactMap { block in
                guard case .object(let fields) = block else { return nil }
                return fields["text"]?.stringValue
            }
        }
        func page(_ result: [String: JSONValue]) -> JSONValue? {
            guard case .object(let meta)? = result["_meta"] else { return nil }
            return meta[MCPServer.pageField]
        }

        // No limit: the first 50, with the note as a second block so the first stays the JSON value.
        let first = try await call("{}")
        guard case .object(let value)? = first["structuredContent"], case .array(let items)? = value["value"] else {
            Issue.record("no structured array"); return
        }
        #expect(items.count == 50 && items.first == .number(1))
        #expect(texts(first).count == 2)
        #expect(texts(first).last == "Truncated: showing items 1 to 50 of 120, 70 more. Call again with offset 50 for the next page.")
        #expect(page(first) == .object(["total": .number(120), "offset": .number(0), "returned": .number(50), "nextOffset": .number(50)]))

        // The last page has no next offset.
        let last = try await call(#"{"offset":100,"limit":200}"#)
        #expect(texts(last).last == "Showing items 101 to 120 of 120, the last page.")
        #expect(page(last) == .object(["total": .number(120), "offset": .number(100), "returned": .number(20)]))

        // Past the end: nothing, and a sentence that says why.
        #expect(texts(try await call(#"{"offset":500}"#)).last == "No items at offset 500: there are 120 in all.")

        // A limit over the cap is refused by the published schema, not silently cut.
        let tooMany = try await call(#"{"limit":500}"#)
        #expect(tooMany["isError"] == .bool(true))

        // Everything fits: one block, and the total is still reported.
        let whole = DynamicTool.read("few", description: "Few") { () async throws -> [Int] in ResultPage.page([1, 2], limit: nil, offset: nil) }
        let small = try MCPServer(actions: [whole], exposing: ["few"], receiptsURL: directory.appending(path: "few.jsonl"))
        let reply = try #require(await small.handle(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{\#(metadata),"name":"few"}}"#))
        #expect(!reply.contains("Truncated") && reply.contains(#""total":2"#))
    }
}
