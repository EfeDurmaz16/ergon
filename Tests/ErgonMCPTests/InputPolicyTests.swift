import ErgonMCP
import Foundation
import Testing

/// Static limits and app checks: what a client is shown is what the server enforces, and a
/// refused call never reaches the handler.
@MainActor
struct InputPolicyTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "ergon-policy-\(UUID())")
    private let metadata =
        #""_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}"#

    final class Counter: @unchecked Sendable {
        var runs = 0
        var prompts = 0
        var approve = true
        var limit = 3
    }

    private func limitedRead(_ counter: Counter) -> DynamicTool {
        DynamicTool.read(
            "pick", description: "Pick",
            inputs: [
                .input("number", Int.self, limits: InputLimits(minimum: 1, maximum: 10)),
                .input("weight", Double.self, optional: true, limits: InputLimits(maximum: 2.5)),
                .input("label", String.self, optional: true, limits: InputLimits(minLength: 2, maxLength: 4)),
                .input("unit", String.self, optional: true, limits: InputLimits(allowed: ["hours", "minutes"])),
                .choice("mode", ["a", "b", "c"], optional: true, limits: InputLimits(allowed: ["a", "b"])),
                .input("tags", [String].self, optional: true, limits: InputLimits(maxItems: 2)),
            ]
        ) { @MainActor inputs in
            counter.runs += 1
            let number: Int = try inputs.required("number")
            return number
        }
        .checked { @MainActor inputs in
            let number: Int = try inputs.required("number")
            if number > counter.limit { throw InputRejected("number must be at most \(counter.limit), the item count.") }
        }
    }

    private func call(_ server: MCPServer, _ name: String, _ arguments: String, id: Int = 1) async -> String {
        await server.handle(
            #"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{"name":"\#(name)","arguments":\#(arguments),\#(metadata)}}"#)
            ?? ""
    }

    @Test func advertisedSchemaIsTheEnforcedSchema() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let counter = Counter()
        let tool = limitedRead(counter)
        let server = try MCPServer(actions: [tool], exposing: ["pick"], receiptsURL: directory.appending(path: "r.jsonl"))
        let list = try #require(
            await server.handle(#"{"jsonrpc":"2.0","id":0,"method":"tools/list","params":{\#(metadata)}}"#))
        guard case .object(let response)? = JSONValue(jsonString: list), case .object(let result)? = response["result"],
            case .array(let tools)? = result["tools"], case .object(let described)? = tools.first
        else { Issue.record("no tools/list result"); return }
        let advertised = try #require(described["inputSchema"])
        // One document: the server publishes exactly what the tool renders, and it checks with it.
        #expect(advertised == tool.schema.jsonSchema)
        guard case .object(let root) = advertised, case .object(let fields) = root["properties"] else {
            Issue.record("no properties"); return
        }
        func field(_ name: String) -> [String: JSONValue] {
            if case .object(let value)? = fields[name] { return value }
            return [:]
        }
        #expect(field("number")["minimum"] == .number(1) && field("number")["maximum"] == .number(10))
        #expect(field("weight")["maximum"] == .number(2.5) && field("weight")["minimum"] == nil)
        #expect(field("label")["minLength"] == .number(2) && field("label")["maxLength"] == .number(4))
        #expect(field("unit")["enum"] == .array([.string("hours"), .string("minutes")]))
        #expect(field("mode")["enum"] == .array([.string("a"), .string("b")]))
        #expect(field("tags")["maxItems"] == .number(2))

        let cases: [(String, String?)] = [
            (#"{"number":1}"#, nil),
            (#"{"number":10}"#, "at most 3"),
            (#"{"number":0}"#, "number must be at least 1."),
            (#"{"number":11}"#, "number must be at most 10."),
            (#"{"number":1.5}"#, "number must be a whole number."),
            (#"{"number":2,"weight":2.5}"#, nil),
            (#"{"number":2,"weight":2.6}"#, "weight must be at most 2.5."),
            (#"{"number":2,"label":"ab"}"#, nil),
            (#"{"number":2,"label":"a"}"#, "label must be at least 2 characters long."),
            (#"{"number":2,"label":"abcde"}"#, "label must be at most 4 characters long."),
            (#"{"number":2,"label":"çğüş"}"#, nil),
            (#"{"number":2,"unit":"hours"}"#, nil),
            (#"{"number":2,"unit":"days"}"#, "unit must be one of: hours, minutes."),
            (#"{"number":2,"mode":"c"}"#, "mode must be one of: a, b."),
            (#"{"number":2,"tags":["x","y"]}"#, nil),
            (#"{"number":2,"tags":["x","y","z"]}"#, "tags must have at most 2 items."),
            (#"{"number":2,"tags":["x",1]}"#, "tags[1] must be a string."),
        ]
        var expectedRuns = 0
        for (index, (arguments, problem)) in cases.enumerated() {
            let response = await call(server, "pick", arguments, id: index + 1)
            if let problem {
                #expect(response.contains(#""isError":true"#) && response.contains(problem), "\(arguments): \(response)")
            } else {
                expectedRuns += 1
                #expect(!response.contains("isError"), "\(arguments): \(response)")
            }
            #expect(counter.runs == expectedRuns, "\(arguments) reached the handler")
        }
    }

    @Test func limitsHoldWithoutTheServer() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let counter = Counter()
        let runtime = try ActionRuntime(actions: [limitedRead(counter)], receiptsURL: directory.appending(path: "r.jsonl"))
        await #expect(throws: InputRejected("number must be at least 1.")) {
            try await runtime.invoke(named: "pick", argumentsJSON: #"{"number":0}"#)
        }
        await #expect(throws: InputRejected("number must be at most 3, the item count.")) {
            try await runtime.invoke(named: "pick", argumentsJSON: #"{"number":4}"#)
        }
        #expect(counter.runs == 0)
        #expect(try await runtime.invoke(named: "pick", argumentsJSON: #"{"number":3}"#) == "3")
    }

    @Test func limitsThatCannotHoldAreRefusedAtRegistration() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let bad: [SchemaProperty] = [
            .input("text", String.self, limits: InputLimits(minimum: 1)),
            .input("count", Int.self, limits: InputLimits(minimum: 5, maximum: 1)),
            .input("count", Int.self, limits: InputLimits(minimum: 1.5)),
            .input("count", Int.self, limits: InputLimits(maxLength: 3)),
            .input("rate", Double.self, limits: InputLimits(maximum: .infinity)),
            .input("flag", Bool.self, limits: InputLimits(allowed: ["true"])),
            .input("text", String.self, limits: InputLimits(allowed: [])),
            .input("text", String.self, limits: InputLimits(minLength: 3, allowed: ["ab"])),
            .choice("mode", ["a"], limits: InputLimits(allowed: ["z"])),
            .input("tags", [String].self, limits: InputLimits(maxItems: -1)),
        ]
        for property in bad {
            let tool = DynamicTool.read("bad", description: "Bad", inputs: [property]) { _ in "x" }
            #expect(throws: ActionRuntime.ConfigurationError.invalidSchema("bad"), "\(property)") {
                try ActionRuntime.describe([tool])
            }
        }
        let tool = DynamicTool.read("ok", description: "Ok", inputs: [.input("count", Int.self)]) { _ in "x" }
        #expect(throws: ErgonError.self) { try tool.limited(["missing": InputLimits(minimum: 1)]) }
    }

    @Test func aKeywordTheServerDoesNotCheckIsNeverPublished() {
        let schema: JSONValue = .object([
            "type": .string("object"),
            "properties": .object(["text": .object(["type": .string("string"), "pattern": .string("^a")])]),
        ])
        #expect(!InputValidation.supports(schema))
        let wrongKind: JSONValue = .object([
            "type": .string("object"),
            "properties": .object(["n": .object(["type": .string("integer"), "maxLength": .number(3)])]),
        ])
        #expect(!InputValidation.supports(wrongKind))
    }

    @Test func aRejectedWriteIsNeverOfferedAndARecheckStopsAnApprovedOne() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let counter = Counter()
        let write = DynamicTool.approvalRequired(
            "remove", description: "Remove",
            inputs: [.input("number", Int.self, limits: InputLimits(minimum: 1))],
            preview: { inputs in ActionPreview(title: "remove", detail: inputs.arguments.jsonString) }
        ) { @MainActor _ in
            counter.runs += 1
            return "removed"
        }
        .checked { @MainActor inputs in
            let number: Int = try inputs.required("number")
            if number > counter.limit { throw InputRejected("No item \(number).") }
        }
        let server = try MCPServer(
            actions: [write], exposing: [], allowingWrites: ["remove"], receiptsURL: directory.appending(path: "r.jsonl")
        ) { _ in
            counter.prompts += 1
            // The item disappears while the sheet is open.
            counter.limit = 1
            return counter.approve
        }
        let low = await call(server, "remove", #"{"number":0}"#)
        #expect(low.contains("number must be at least 1."))
        let high = await call(server, "remove", #"{"number":5}"#, id: 2)
        #expect(high.contains(#""isError":true"#) && high.contains("No item 5."))
        #expect(counter.prompts == 0 && counter.runs == 0)

        let stale = await call(server, "remove", #"{"number":2}"#, id: 3)
        #expect(stale.contains("Approved, but not run: No item 2."), "\(stale)")
        #expect(counter.prompts == 1 && counter.runs == 0)

        counter.limit = 3
        let ok = await call(server, "remove", #"{"number":1}"#, id: 4)
        #expect(ok.contains("removed") && !ok.contains("isError"))
        #expect(counter.runs == 1)

        let log = try String(contentsOf: directory.appending(path: "r.jsonl"), encoding: .utf8)
        #expect(log.contains(#""decision":"refused""#))
    }

    @Test func anotherErrorFromACheckDoesNotLeakItsText() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        struct Secret: Error {}
        let tool = DynamicTool.read("peek", description: "Peek", inputs: []) { _ in "x" }
            .checked { _ in throw Secret() }
        let server = try MCPServer(actions: [tool], exposing: ["peek"], receiptsURL: directory.appending(path: "r.jsonl"))
        let response = await call(server, "peek", "{}")
        #expect(response.contains("peek refused these arguments.") && !response.contains("Secret"))
    }
}
