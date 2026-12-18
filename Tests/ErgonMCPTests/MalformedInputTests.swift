import ErgonCore
@testable import ErgonMCP
import Foundation
import Testing

extension JSONValue {
    fileprivate subscript(key: String) -> JSONValue? {
        if case .object(let fields) = self { return fields[key] }
        return nil
    }

    fileprivate subscript(index: Int) -> JSONValue? {
        if case .array(let values) = self, values.indices.contains(index) { return values[index] }
        return nil
    }
}

/// Whatever a peer sends, the server answers with one JSON-RPC object or stays silent, runs no
/// write, and goes on serving. Every case here is input a broken or hostile client can produce.
@MainActor
struct MalformedInputTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "ergon-malformed-\(UUID().uuidString)")
    private static let metadata =
        #""_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}"#

    @MainActor private final class Host {
        var writes = 0
        var prompts = 0
    }

    private func server(_ host: Host) throws -> MCPServer {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let actions: [DynamicTool] = [
            DynamicTool(
                name: "lookup", description: "Echo",
                arguments: [SchemaProperty(name: "text", description: "Value", schema: .string(oneOf: []))],
                effect: .read, run: { $0.string("text") ?? "" }),
            DynamicTool(
                name: "count", description: "Echo a number",
                arguments: [SchemaProperty(name: "n", description: "Value", schema: .number(minimum: nil, maximum: nil))],
                effect: .read, run: { "\($0["n"]?.doubleValue ?? 0)" }),
            DynamicTool(
                name: "save", description: "Write", arguments: [], effect: .irreversible,
                run: { _ in
                    await MainActor.run { host.writes += 1 }
                    return "saved"
                }),
        ]
        return try MCPServer(
            name: "Test", actions: actions, exposing: ["lookup", "count"], allowingWrites: ["save"],
            receiptsURL: folder.appending(path: "receipts.jsonl")
        ) { _ in
            host.prompts += 1
            return false
        }
    }

    /// nil for silence, otherwise the response must be one well-formed JSON-RPC answer.
    private func answer(_ server: MCPServer, _ line: String, _ session: MCPServer.Session) async -> [String: JSONValue]? {
        guard let text = await server.handle(line, session: session) else { return nil }
        #expect(!text.contains("\n"), "a response is one line")
        guard case .object(let response)? = JSONValue(jsonString: text) else {
            Issue.record("not a JSON object: \(text.prefix(200)) for \(line.prefix(200))")
            return nil
        }
        #expect(response["jsonrpc"] == .string("2.0"))
        #expect((response["result"] == nil) != (response["error"] == nil), "exactly one of result and error")
        #expect(response.keys.contains("id"))
        return response
    }

    private func stillServes(_ server: MCPServer, _ session: MCPServer.Session) async {
        let pong = await answer(server, #"{"jsonrpc":"2.0","id":"alive","method":"ping"}"#, session)
        #expect(pong?["id"] == .string("alive") && pong?["result"] != nil)
    }

    private func code(_ response: [String: JSONValue]?) -> Double? {
        response?["error"]?["code"]?.doubleValue
    }

    @Test func textThatIsNotARequestGetsAnErrorAndNothingRuns() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let host = Host()
        let server = try server(host)
        let session = MCPServer.Session()
        let parse: [String] = [
            "", " ", "\t", "{", "}", "[", "nul", "{\"jsonrpc\":\"2.0\",", "\u{0}", "{'jsonrpc':'2.0'}",
            #"{"jsonrpc":"2.0","id":1,"method":"ping"} trailing"#, #"{"jsonrpc":"2.0","id":1e999,"method":"ping"}"#,
            #"{"jsonrpc":"2.0","id":1,"method":"ping","params":{"x":NaN}}"#, #"{"a":"\ud800"}"#,
            String(repeating: "[", count: 100_000), String(repeating: "{\"a\":", count: 100_000),
            String(repeating: "[", count: 600) + String(repeating: "]", count: 600),
        ]
        for line in parse {
            #expect(code(await answer(server, line, session)) == -32700, "\(line.prefix(60))")
        }
        let invalid: [String] = [
            "null", "true", "1", "\"ping\"", "[]", "{}", "\u{FEFF}{}", #"[{"jsonrpc":"2.0","id":1,"method":"ping"}]"#,
            #"{"jsonrpc":"1.0","id":1,"method":"ping"}"#, #"{"jsonrpc":2.0,"id":1,"method":"ping"}"#,
            #"{"jsonrpc":"2.0","id":1}"#, #"{"jsonrpc":"2.0","id":1,"method":7}"#, #"{"jsonrpc":"2.0","id":1,"method":null}"#,
            #"{"jsonrpc":"2.0","id":null,"method":"ping"}"#, #"{"jsonrpc":"2.0","id":1.5,"method":"ping"}"#,
            #"{"jsonrpc":"2.0","id":true,"method":"ping"}"#, #"{"jsonrpc":"2.0","id":[1],"method":"ping"}"#,
            #"{"jsonrpc":"2.0","id":{"a":1},"method":"ping"}"#, #"{"jsonrpc":"2.0","id":9007199254740993,"method":"ping"}"#,
            #"{"jsonrpc":"2.0","id":1,"result":{}}"#, #"{"jsonrpc":"2.0","id":1,"error":{"code":1,"message":"x"}}"#,
        ]
        for line in invalid {
            let response = await answer(server, line, session)
            #expect(code(response) == -32600, "\(line.prefix(60))")
            #expect(response?["id"] == .null)
        }
        let params: [String] = [
            #"{"jsonrpc":"2.0","id":1,"method":"ping","params":[]}"#, #"{"jsonrpc":"2.0","id":1,"method":"ping","params":"x"}"#,
            #"{"jsonrpc":"2.0","id":1,"method":"ping","params":null}"#, #"{"jsonrpc":"2.0","id":1,"method":"ping","params":{"_meta":7}}"#,
            #"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{"_meta":[]}}"#,
        ]
        for line in params { #expect(code(await answer(server, line, session)) == -32602, "\(line.prefix(80))") }
        await stillServes(server, session)
        #expect(host.writes == 0 && host.prompts == 0)
    }

    @Test func unknownMethodsAndNotificationsAreHandledWithoutEffect() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let host = Host()
        let server = try server(host)
        let session = MCPServer.Session()
        let meta = Self.metadata
        for method in ["", "tools", "tools/", "tools/call/x", "TOOLS/LIST", "resources/list", "prompts/list", "sampling/createMessage",
                       "notifications/initialized", "rpc.discover", "tools/list\u{0}", String(repeating: "a", count: 100_000), "💥"] {
            let escaped = JSONValue.string(method).jsonString
            let response = await answer(server, #"{"jsonrpc":"2.0","id":4,"method":\#(escaped),"params":{\#(meta)}}"#, session)
            #expect(code(response) == -32601, "\(method.prefix(40))")
            #expect(response?["id"] == .number(4))
        }
        // No id means a notification: never answered, whatever it asks for.
        for line in [
            #"{"jsonrpc":"2.0","method":"tools/call","params":{\#(meta),"name":"save","arguments":{}}}"#,
            #"{"jsonrpc":"2.0","method":"nope"}"#, #"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":1}}"#,
            #"{"jsonrpc":"2.0","method":"tools/call","params":"broken"}"#,
        ] {
            #expect(await server.handle(line, session: session) == nil)
        }
        await stillServes(server, session)
        #expect(host.writes == 0 && host.prompts == 0)
    }

    @Test func aBrokenToolCallIsRefusedBeforeAnythingRuns() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let host = Host()
        let server = try server(host)
        let session = MCPServer.Session()
        let meta = Self.metadata
        func call(_ rest: String) -> String { #"{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{\#(meta)\#(rest)}}"# }
        for rest in [
            "", #","name":7"#, #","name":null"#, #","name":"nope""#, #","name":"SAVE""#, #","name":"save\u0000""#, #","name":["save"]"#,
            #","name":"lookup","arguments":[]"#, #","name":"lookup","arguments":"x""#, #","name":"lookup","arguments":null"#,
            #","name":"save","arguments":{},"confirm":true"#, #","name":"save","arguments":{},"approved":true"#,
        ] {
            #expect(code(await answer(server, call(rest), session)) == -32602, "\(rest)")
        }
        // Arguments the schema does not allow are a tool error, with a code.
        for arguments in [
            #"{"text":7}"#, #"{"text":null}"#, #"{"text":["a"]}"#, #"{"text":{"a":1}}"#, #"{"text":"a","extra":1}"#, #"{"TEXT":"a"}"#,
        ] {
            let response = await answer(server, call(#","name":"lookup","arguments":\#(arguments)"#), session)
            #expect(response?["result"]?["isError"] == .bool(true), "\(arguments)")
            #expect(response?["result"]?["_meta"]?["dev.ergon/error"]?["code"] == .string("input_rejected"), "\(arguments)")
        }
        for arguments in [#"{"extra":1}"#, #"{"":""}"#, #"{"approved":true}"#] {
            let response = await answer(server, call(#","name":"save","arguments":\#(arguments)"#), session)
            #expect(response?["result"]?["_meta"]?["dev.ergon/error"]?["code"] == .string("input_rejected"), "\(arguments)")
        }
        for key in ["7", "null", #""""#, #""has space""#, #""tab\there""#, #""é""#, "\"" + String(repeating: "k", count: 129) + "\"", #"["k"]"#] {
            let line = #"{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{},"dev.ergon/idempotencyKey":\#(key)},"name":"save","arguments":{}}}"#
            #expect(code(await answer(server, line, session)) == -32602, "\(key.prefix(20))")
        }
        await stillServes(server, session)
        #expect(host.writes == 0 && host.prompts == 0)
    }

    @Test func oddButValidValuesComeBackAsValidJSON() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let host = Host()
        let server = try server(host)
        let session = MCPServer.Session()
        let meta = Self.metadata
        let texts = [
            "", "\u{0}", "a\nb\r\nc", "\u{2028}\u{2029}", "\u{202E}reversed", "\"quoted\" \\ back", "💥👩‍👩‍👧‍👦", "\u{FFFD}",
            String(repeating: "é", count: 200_000), "</script>", "{\"jsonrpc\":\"2.0\"}",
        ]
        for text in texts {
            let line = #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{\#(meta),"name":"lookup","arguments":{"text":\#(JSONValue.string(text).jsonString)}}}"#
            let response = await answer(server, line, session)
            #expect(response?["result"]?["content"]?[0]?["text"] == .string(text), "\(text.prefix(20).debugDescription)")
        }
        for number in ["0", "-0", "1e308", "-1e308", "5e-324", "9007199254740993", "0.1", "1E5", "123456789012345678901234567890"] {
            let line = #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{\#(meta),"name":"count","arguments":{"n":\#(number)}}}"#
            let response = await answer(server, line, session)
            #expect(response?["result"]?["isError"] == nil, "\(number)")
        }
        // A protocol version that is not a string is echoed back in the error as it came.
        for version in ["7", "null", "[\"2026-07-28\"]", #"{"a":{"b":[1,2,{"c":null}]}}"#, "\"2099-01-01\""] {
            let line = #"{"jsonrpc":"2.0","id":3,"method":"tools/list","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":\#(version)}}}"#
            #expect(code(await answer(server, line, session)) == -32022, "\(version)")
        }
        await stillServes(server, session)
    }

    @Test func theLegacyHandshakeCannotBeSkippedRepeatedOrBroken() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let host = Host()
        let server = try server(host)
        let session = MCPServer.Session()
        let list = #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#
        let save = #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"save","arguments":{}}}"#
        #expect(code(await answer(server, list, session)) == -32002)
        #expect(code(await answer(server, save, session)) == -32002)
        _ = await server.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#, session: session)
        #expect(code(await answer(server, list, session)) == -32002, "initialized before initialize changes nothing")
        for params in [
            "{}", #"{"protocolVersion":7,"capabilities":{},"clientInfo":{"name":"c","version":"1"}}"#,
            #"{"protocolVersion":"2025-11-25","capabilities":[],"clientInfo":{"name":"c","version":"1"}}"#,
            #"{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":"c"}"#,
            #"{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":7,"version":"1"}}"#,
            #"{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"c"}}"#,
        ] {
            #expect(code(await answer(server, #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":\#(params)}"#, session)) == -32602, "\(params)")
        }
        #expect(code(await answer(server, list, session)) == -32002, "a failed initialize opens nothing")
        let hello = #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"c","version":"1"}}}"#
        #expect(await answer(server, hello, session)?["result"] != nil)
        #expect(code(await answer(server, list, session)) == -32002, "not ready until initialized arrives")
        #expect(code(await answer(server, hello, session)) == -32602, "a second initialize is refused")
        _ = await server.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#, session: session)
        #expect(await answer(server, list, session)?["result"]?["tools"] != nil)
        #expect(code(await answer(server, hello, session)) == -32602)
        #expect(host.writes == 0 && host.prompts == 0)
    }

    /// A fixed-seed generator, so a failure names a line that fails again on the next run.
    private struct Generator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    @Test func tenThousandDamagedRequestsNeverBreakTheServerOrRunAWrite() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let host = Host()
        let server = try server(host)
        let meta = Self.metadata
        let seeds: [String] = [
            #"{"jsonrpc":"2.0","id":1,"method":"ping"}"#,
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"c","version":"1"}}}"#,
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{\#(meta)}}"#,
            #"{"jsonrpc":"2.0","id":"a","method":"server/discover","params":{\#(meta)}}"#,
            #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{\#(meta),"name":"lookup","arguments":{"text":"hello"}}}"#,
            #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{\#(meta),"name":"count","arguments":{"n":1.5}}}"#,
            #"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{\#(meta),"name":"save","arguments":{}}}"#,
        ]
        let tokens = ["null", "true", "[]", "{}", "\"\"", "0", "-1", "1e999", "\"save\"", "\"lookup\"", "\\u0000", "\\ud800", "\"", "{", "}", "[", "]", ":", ",",
                      "\u{0}", "\u{FEFF}", "\"_meta\"", "\"id\"", "\"arguments\"", "\"dev.ergon/idempotencyKey\":\"k\""]
        var random = Generator(state: 0x45_52_47_4F_4E)
        var session = MCPServer.Session()
        for round in 0..<10_000 {
            // A fresh peer now and then, so both a new and a ready session meet damaged input.
            if round % 97 == 0 { session = MCPServer.Session() }
            var bytes = Array(seeds.randomElement(using: &random)!.utf8)
            for _ in 0..<Int.random(in: 1...3, using: &random) {
                let at = Int.random(in: 0...bytes.count, using: &random)
                switch Int.random(in: 0..<6, using: &random) {
                case 0: if at < bytes.count { bytes.remove(at: at) }
                case 1: if at < bytes.count { bytes[at] = UInt8.random(in: 0...255, using: &random) }
                case 2: bytes.insert(contentsOf: Array(tokens.randomElement(using: &random)!.utf8), at: at)
                case 3: bytes.removeSubrange(at...)
                case 4:
                    let end = min(bytes.count, at + Int.random(in: 1...12, using: &random))
                    bytes.insert(contentsOf: bytes[at..<end], at: at)
                default:
                    let other = Array(seeds.randomElement(using: &random)!.utf8)
                    bytes.insert(contentsOf: other[Int.random(in: 0..<other.count, using: &random)...], at: at)
                }
            }
            let line = String(decoding: bytes, as: UTF8.self).replacingOccurrences(of: "\n", with: " ")
            _ = await answer(server, line, session)
        }
        await stillServes(server, session)
        // The approval answers no, so a damaged line can ask but nothing may run.
        #expect(host.writes == 0)
        let log = (try? String(contentsOf: folder.appending(path: "receipts.jsonl"), encoding: .utf8)) ?? ""
        #expect(!log.contains(#""decision":"approved""#))
    }
}
