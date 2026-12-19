@testable import ErgonMCP
import Foundation
import Testing

/// A broken or hostile client: whatever it sends, the app does not crash, every request gets a
/// well formed answer, nothing runs that was not approved, and no prompt is left open. Headless:
/// the approval is a closure, so nothing appears on screen.
@MainActor
struct HostileClientTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "ergon-hostile-\(UUID())")

    @MainActor private final class Host {
        var runs = 0
        var asked = 0
        var open = 0
        var mostOpen = 0
        var hold = false
        var approve = true
    }

    private func server(_ host: Host) throws -> MCPServer {
        let write = DynamicTool.approvalRequired(
            "append", description: "append", inputs: [.input("n", Int.self)],
            preview: { _ in ActionPreview(title: "append", detail: "") }
        ) { _ in
            await MainActor.run { host.runs += 1 }
            return "appended"
        }.repeatable()
        return try MCPServer(
            name: "Ledger", actions: [write, DynamicTool.read("peek", description: "peek") { "seen" }],
            exposing: ["peek"], allowingWrites: ["append"], receiptsURL: directory.appending(path: "log.jsonl"),
            confirmWrite: { _ in
                host.asked += 1
                host.open += 1
                host.mostOpen = max(host.mostOpen, host.open)
                while host.hold { try? await Task.sleep(for: .milliseconds(5)) }
                host.open -= 1
                return host.approve
            })
    }

    private func cleanup() { try? FileManager.default.removeItem(at: directory) }

    private static let meta = #""_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}"#
    private static func call(_ name: String, id: String = "1", arguments: String = "{}", meta: String = HostileClientTests.meta) -> String {
        #"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{\#(meta),"name":"\#(name)","arguments":\#(arguments)}}"#
    }

    private static func nested(_ open: String, _ close: String, _ depth: Int) -> String {
        String(repeating: open, count: depth) + String(repeating: close, count: depth)
    }

    /// Lines no honest client sends. None of them may run the write.
    private static let lines: [String] = {
        let big = String(repeating: "A", count: 2_000_000)
        var lines = [
            "", " ", "\u{0}", "null", "true", "42", "\"text\"", "[]", "{}", "{", "}{", "[1,2", #"{"jsonrpc":"2.0""#,
            "\u{FEFF}{}", String(repeating: "\u{202E}", count: 1000), #"{"jsonrpc":"2.0","id":1}"#,
            #"{"jsonrpc":"1.0","id":1,"method":"tools/list"}"#, #"{"jsonrpc":2.0,"id":1,"method":"tools/list"}"#,
            #"{"jsonrpc":"2.0","id":1,"method":5}"#, #"{"jsonrpc":"2.0","id":1,"method":null}"#,
            #"{"jsonrpc":"2.0","id":1,"method":""}"#, #"{"jsonrpc":"2.0","id":1,"method":"tools/call"}"#,
            #"{"jsonrpc":"2.0","id":{"a":1},"method":"tools/list"}"#, #"{"jsonrpc":"2.0","id":[1],"method":"tools/list"}"#,
            #"{"jsonrpc":"2.0","id":1e400,"method":"tools/list"}"#, #"{"jsonrpc":"2.0","id":-0.5,"method":"tools/list"}"#,
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":[]}"#,
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":"append"}"#,
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":5}}"#,
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":["append"],"arguments":{"n":1}}}"#,
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"append","arguments":[1]}}"#,
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"append","arguments":"{\"n\":1}"}}"#,
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"append","arguments":null}}"#,
            #"{"jsonrpc":"2.0","id":1,"method":"resources/read","params":{"uri":5}}"#,
            #"{"jsonrpc":"2.0","id":1,"method":"resources/read","params":{"uri":"file:///etc/passwd"}}"#,
            #"{"jsonrpc":"2.0","id":1,"method":"resources/read","params":{"uri":"ergon://Ledger/../../etc/passwd"}}"#,
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":7,"clientInfo":"x","capabilities":[]}}"#,
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"\#(big)"}}"#,
            #"{"jsonrpc":"2.0","id":1,"method":"\#(big)"}"#, #"{"jsonrpc":"2.0","id":"\#(big)","method":"tools/list"}"#,
            #"[{"jsonrpc":"2.0","id":1,"method":"tools/list"},{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"append","arguments":{"n":1}}}]"#,
            call(big), call("append", arguments: #"{"n":"\#(big)"}"#), call("append", arguments: #"{"n":1e999}"#),
            call("append", arguments: #"{"n":1.5}"#), call("append", arguments: #"{"n":true}"#),
            call("append", arguments: #"{"n":{"n":1}}"#), call("append", arguments: #"{"n":1,"extra":\#(nested("[", "]", 400))}"#),
            call("append", arguments: nested(#"{"n":"#, "}", 400).replacingOccurrences(of: #":}"#, with: ":1}")),
            call("peek", arguments: nested("[", "]", 100_000)),
            #"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":\#(nested("[", "]", 100_000))}"#,
            nested("[", "]", 1_000_000), nested("{\"a\":", "}", 200_000),
        ]
        // `_meta` of every wrong type, on a write, and each known field with a wrong value.
        for value in ["null", "5", "\"x\"", "[]", "true", "[{}]"] {
            lines.append(call("append", arguments: #"{"n":1}"#, meta: #""_meta":\#(value)"#))
        }
        for field in [
            "io.modelcontextprotocol/protocolVersion", "io.modelcontextprotocol/clientInfo", "io.modelcontextprotocol/clientCapabilities",
            "dev.ergon/idempotencyKey", "dev.ergon/correlationId", "progressToken",
        ] {
            for value in ["null", "5", "{}", "[]", "true", "\"\"", "\"\\u0000\\u202e\\n\"", "\"\(String(repeating: "k", count: 100_000))\"", nested("[", "]", 300)] {
                lines.append(call(
                    "append", arguments: #"{"n":"not a number"}"#,
                    meta: #""_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","\#(field)":\#(value)}"#))
            }
        }
        return lines
    }()

    private func wellFormed(_ answer: String?, for line: String) -> Bool {
        guard let answer else { return true }  // a notification, or nothing to answer
        guard !answer.contains("\n"), case .object(let response)? = JSONValue(jsonString: answer),
            response["jsonrpc"] == .string("2.0"), response["id"] != nil
        else { return false }
        return (response["error"] != nil) != (response["result"] != nil)
    }

    @Test(.timeLimit(.minutes(2)))
    func linesNoHonestClientSendsGetAnAnswerAndRunNothing() async throws {
        defer { cleanup() }
        let host = Host()
        let server = try server(host)
        for (index, line) in Self.lines.enumerated() {
            let answer = await server.handle(line, session: MCPServer.Session())
            #expect(wellFormed(answer, for: line), "line \(index) (\(line.prefix(80))) got \((answer ?? "nil").prefix(200))")
            // A request with an id is owed an answer, whatever else is wrong with it.
            if case .object(let request)? = JSONValue(jsonString: line), request["id"] != nil, request["id"] != .null {
                #expect(answer != nil, "line \(index) (\(line.prefix(80))) was dropped without an answer")
            }
        }
        // Every one of them was wrong somewhere, so nobody was asked and nothing ran.
        #expect(host.asked == 0 && host.runs == 0)
        // The server still serves an honest client afterwards.
        let after = await server.handle(Self.call("peek"), session: MCPServer.Session())
        #expect(after?.contains("seen") == true)
    }

    @Test(.timeLimit(.minutes(2)))
    func aFloodWhileAnApprovalIsOpenLeavesOnePromptAndNoneStuck() async throws {
        defer { cleanup() }
        let host = Host()
        host.hold = true
        let server = try server(host)
        server.limits = .unlimited
        let first = Task { await server.handle(Self.call("append", id: "1", arguments: #"{"n":1}"#), session: MCPServer.Session()) }
        while host.open == 0 { try await Task.sleep(for: .milliseconds(5)) }

        // 400 more writes and every hostile line again, from many peers, while the prompt is open.
        var flood: [Task<String?, Never>] = []
        for n in 0..<400 {
            flood.append(Task { await server.handle(Self.call("append", id: "\(n + 2)", arguments: #"{"n":\#(n)}"#), session: MCPServer.Session()) })
        }
        for line in Self.lines { flood.append(Task { await server.handle(line, session: MCPServer.Session()) }) }
        // Reads are answered while the prompt is open.
        let read = await server.handle(Self.call("peek"), session: MCPServer.Session())
        #expect(read?.contains("seen") == true)
        try await Task.sleep(for: .milliseconds(200))
        #expect(host.mostOpen == 1 && host.asked == 1, "more than one prompt was open at once")
        #expect(server.pendingWrites.waiting <= server.maximumWaitingWrites)

        // The person answers. The ones in line are asked one at a time, the rest were refused.
        host.hold = false
        #expect(await first.value?.contains("appended") == true)
        var ran = 1, refused = 0
        for task in flood {
            let answer = await task.value ?? ""
            if answer.contains("appended") { ran += 1 }
            if answer.contains("write_pending") { refused += 1 }
        }
        #expect(ran == 1 + server.maximumWaitingWrites && refused == 400 - server.maximumWaitingWrites, "ran \(ran), refused \(refused)")
        #expect(host.runs == ran && host.asked == ran && host.mostOpen == 1 && host.open == 0)
        #expect(server.pendingWrites.waiting == 0)
    }

    @Test(.timeLimit(.minutes(2)))
    func aPeerThatLeavesWithItsWriteOnScreenDoesNotLeaveThePromptOrTheLineStuck() async throws {
        defer { cleanup() }
        let host = Host()
        host.hold = true
        let server = try server(host)
        server.approvalTimeout = .milliseconds(300)
        let gone = Task { await server.handle(Self.call("append", id: "1", arguments: #"{"n":1}"#), session: MCPServer.Session()) }
        while host.open == 0 { try await Task.sleep(for: .milliseconds(5)) }
        let behind = Task { await server.handle(Self.call("append", id: "2", arguments: #"{"n":2}"#), session: MCPServer.Session()) }
        // The host never answers: the server's own timer ends the first, and the second gets its turn.
        let expired = await gone.value ?? ""
        #expect(expired.contains("approval_timeout"), "\(expired.prefix(200))")
        host.hold = false
        #expect(await behind.value?.contains("appended") == true)
        #expect(host.runs == 1 && server.pendingWrites.waiting == 0)
    }
}
