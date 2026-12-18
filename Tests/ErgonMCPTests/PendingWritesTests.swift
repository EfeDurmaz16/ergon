@testable import ErgonMCP
import Foundation
import Testing

/// Several clients asking for writes at once: the requests wait in line, the user sees how
/// many, and one answer can deny them all. Headless: the app's answer is injected.
@MainActor
struct PendingWritesTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "ergon-pending-\(UUID())")
    private let meta = #""io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}"#

    @MainActor private final class Host {
        var runs: [Int] = []
        /// The preview title of each request as it reached the user, with how many were waiting behind it.
        var asked: [String] = []
        /// Answers the user gives, in order. With none left, the request stays on screen.
        var answers: [Answer] = []
        var counts: [Int] = []
    }

    private enum Answer { case approve, deny, denyAll }

    private func server(_ host: Host) throws -> MCPServer {
        let save = DynamicTool.approvalRequired(
            "save", description: "save", inputs: [.input("n", Int.self)],
            preview: { inputs in ActionPreview(title: "save \((try? inputs.required("n") as Int) ?? -1)", detail: "") }
        ) { inputs in
            let n: Int = try inputs.required("n")
            await MainActor.run { host.runs.append(n) }
            return "saved \(n)"
        }.repeatable()
        return try MCPServer(
            name: "Ledger", actions: [save, DynamicTool.read("peek", description: "peek") { "seen" }], exposing: ["peek"],
            allowingWrites: ["save"], receiptsURL: directory.appending(path: "receipts.jsonl"),
            confirmWrite: { approval in
                let queue = PendingWrites.current
                host.asked.append("\(approval.preview.title), \(queue?.waiting ?? -1) waiting")
                queue?.changed = { host.counts.append(queue?.waiting ?? -1) }
                while host.answers.isEmpty {
                    if Task.isCancelled { return false }
                    try? await Task.sleep(for: .milliseconds(5))
                }
                switch host.answers.removeFirst() {
                case .approve: return true
                case .deny: return false
                case .denyAll:
                    queue?.denyAll()
                    return false
                }
            })
    }

    private func save(_ server: MCPServer, _ n: Int, _ session: MCPServer.Session) async -> (text: String, code: String?) {
        let raw = await server.handle(
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"_meta":{\#(meta)},"name":"save","arguments":{"n":\#(n)}}}"#,
            session: session) ?? ""
        guard case .object(let response)? = JSONValue(jsonString: raw), case .object(let result)? = response["result"] else {
            return (raw, "no_result")
        }
        var text = ""
        if case .array(let items)? = result["content"], case .object(let first)? = items.first, case .string(let value)? = first["text"] {
            text = value
        }
        var code: String?
        if case .object(let resultMeta)? = result["_meta"], case .object(let error)? = resultMeta["dev.ergon/error"],
            case .string(let value)? = error["code"]
        {
            code = value
        }
        return (text, code)
    }

    private func until(_ what: String, _ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
        #expect(condition(), "\(what)")
    }

    private func cleanup() { try? FileManager.default.removeItem(at: directory) }

    @Test func writesFromSeveralClientsWaitInLineAndAreAskedOneAtATimeInOrder() async throws {
        defer { cleanup() }
        let host = Host()
        let server = try server(host)
        let sessions = (0..<3).map { _ in MCPServer.Session() }
        async let first = save(server, 1, sessions[0])
        try await until("the first is on screen") { host.asked.count == 1 }
        async let second = save(server, 2, sessions[1])
        try await until("the second waits") { server.pendingWrites.waiting == 1 }
        async let third = save(server, 3, sessions[2])
        try await until("the third waits") { server.pendingWrites.waiting == 2 }
        // Only one request is in front of the user, and the prompt was told as the line grew.
        #expect(host.asked == ["save 1, 0 waiting"])
        #expect(host.counts == [1, 2])
        // A read is not held up by the line.
        let read = await server.handle(
            #"{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"_meta":{\#(meta)},"name":"peek","arguments":{}}}"#, session: sessions[1])
        #expect(read?.contains("seen") == true)

        host.answers = [.approve, .deny, .approve]
        #expect(await first.text == "saved 1")
        #expect(await second.code == "denied")
        #expect(await third.text == "saved 3")
        #expect(host.asked == ["save 1, 0 waiting", "save 2, 1 waiting", "save 3, 0 waiting"])
        #expect(host.runs == [1, 3])
        #expect(server.pendingWrites.waiting == 0)
        // The line is free again.
        host.answers = [.approve]
        #expect(await save(server, 4, sessions[0]).text == "saved 4")
    }

    @Test func denyAllDeniesTheOneOnScreenAndEveryOneWaitingAndNoneRuns() async throws {
        defer { cleanup() }
        let host = Host()
        let server = try server(host)
        let sessions = (0..<4).map { _ in MCPServer.Session() }
        async let first = save(server, 1, sessions[0])
        try await until("the first is on screen") { host.asked.count == 1 }
        async let second = save(server, 2, sessions[1])
        async let third = save(server, 3, sessions[2])
        try await until("two wait") { server.pendingWrites.waiting == 2 }
        host.answers = [.denyAll]
        let results = await [first, second, third]
        #expect(results.map(\.code) == ["denied", "denied", "denied"])
        #expect(results[1].text.contains("with the other waiting requests"))
        #expect(host.asked.count == 1, "the waiting requests were never shown")
        #expect(host.runs.isEmpty && server.pendingWrites.waiting == 0)
        // Deny all is about the requests that were there. A later one is asked as usual.
        host.answers = [.approve]
        #expect(await save(server, 5, sessions[3]).text == "saved 5")
        // Every denied request left a receipt.
        let log = try String(contentsOf: directory.appending(path: "receipts.jsonl"), encoding: .utf8)
        #expect(log.components(separatedBy: #""decision":"denied""#).count - 1 == 3)
    }

    @Test func theLineHasALimitAndARequestPastItIsToldToComeBack() async throws {
        defer { cleanup() }
        let host = Host()
        let server = try server(host)
        server.maximumWaitingWrites = 2
        server.limits = .unlimited
        let sessions = (0..<4).map { _ in MCPServer.Session() }
        async let first = save(server, 1, sessions[0])
        try await until("the first is on screen") { host.asked.count == 1 }
        async let second = save(server, 2, sessions[1])
        async let third = save(server, 3, sessions[2])
        try await until("two wait") { server.pendingWrites.waiting == 2 }
        let fourth = await save(server, 4, sessions[3])
        #expect(fourth.code == "write_pending" && fourth.text.contains("2 other writes are already waiting"))
        host.answers = [.deny, .deny, .deny]
        _ = await [first, second, third]
        #expect(host.runs.isEmpty)
    }

    @Test func aClientThatLeavesWhileWaitingGivesUpItsPlaceAndIsNeverShown() async throws {
        defer { cleanup() }
        let host = Host()
        let server = try server(host)
        let sessions = (0..<3).map { _ in MCPServer.Session() }
        async let first = save(server, 1, sessions[0])
        try await until("the first is on screen") { host.asked.count == 1 }
        let leaving = Task { await save(server, 2, sessions[1]) }
        try await until("the second waits") { server.pendingWrites.waiting == 1 }
        async let third = save(server, 3, sessions[2])
        try await until("the third waits") { server.pendingWrites.waiting == 2 }
        leaving.cancel()
        #expect(await leaving.value.code == "denied")
        #expect(server.pendingWrites.waiting == 1)
        host.answers = [.approve, .approve]
        #expect(await first.text == "saved 1")
        #expect(await third.text == "saved 3")
        #expect(host.asked == ["save 1, 0 waiting", "save 3, 0 waiting"])
        #expect(host.runs == [1, 3])
    }

    @Test func thePromptShowsHowManyWaitAndItsDenyAllButtonDeniesThemAll() async throws {
        defer { cleanup() }
        #expect(WriteAlert.Prompt.waitingText(0).isEmpty)
        #expect(WriteAlert.Prompt.waitingText(1) == "1 more request is waiting. Deny All denies this one and that one.")
        #expect(WriteAlert.Prompt.waitingText(3).hasPrefix("3 more requests are waiting."))

        // The real prompt object, built and pressed without ever being put on screen.
        let host = Host()
        var seen: [String] = []
        var prompts = 0
        let tool = DynamicTool.approvalRequired(
            "save", description: "save", inputs: [.input("n", Int.self)], preview: { _ in ActionPreview(title: "save", detail: "") }
        ) { _ in
            await MainActor.run { host.runs.append(0) }
            return "saved"
        }.repeatable()
        let server = try MCPServer(
            name: "Ledger", actions: [tool], exposing: [], allowingWrites: ["save"],
            receiptsURL: directory.appending(path: "receipts.jsonl"),
            confirmWrite: { approval in
                prompts += 1
                let prompt = WriteAlert.Prompt(approval, requester: "An AI client")
                seen.append("\(prompt.waitingText)|\(prompt.denyAllButton.isHidden)")
                while host.answers.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
                host.answers.removeFirst()
                seen.append("\(prompt.waitingText)|\(prompt.denyAllButton.isHidden)")
                #expect(prompt.denyAllButton.title == "Deny All" && prompt.denyAllButton.keyEquivalent.isEmpty)
                prompt.choose(.denyAll)
                return false
            })
        let sessions = (0..<3).map { _ in MCPServer.Session() }
        async let first = save(server, 1, sessions[0])
        try await until("the prompt is built") { prompts == 1 }
        async let second = save(server, 2, sessions[1])
        async let third = save(server, 3, sessions[2])
        try await until("two wait") { server.pendingWrites.waiting == 2 }
        host.answers = [.denyAll]
        #expect(await [first, second, third].map(\.code) == ["denied", "denied", "denied"])
        // Alone at first: no line, no Deny All. With two waiting: the count and the button.
        #expect(seen == ["|true", "2 more requests are waiting. Deny All denies this one and all of those.|false"])
        #expect(prompts == 1 && host.runs.isEmpty)
    }

    @Test func theSameWriteWaitingTwiceRunsOnce() async throws {
        defer { cleanup() }
        let host = Host()
        let once = DynamicTool.approvalRequired(
            "pay", description: "pay", inputs: [], preview: { _ in ActionPreview(title: "pay", detail: "") }
        ) { _ in
            await MainActor.run { host.runs.append(0) }
            return "paid"
        }.exactlyOnce()
        let server = try MCPServer(
            name: "Ledger", actions: [once], exposing: [], allowingWrites: ["pay"],
            receiptsURL: directory.appending(path: "receipts.jsonl"),
            confirmWrite: { _ in
                host.asked.append("pay")
                while host.answers.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
                host.answers.removeFirst()
                return true
            })
        let line = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"_meta":{\#(meta)},"name":"pay","arguments":{}}}"#
        let a = MCPServer.Session(), b = MCPServer.Session()
        async let first = server.handle(line, session: a)
        try await until("the first is on screen") { host.asked.count == 1 }
        async let second = server.handle(line, session: b)
        try await until("the second waits") { server.pendingWrites.waiting == 1 }
        host.answers = [.approve]
        #expect(await first?.contains("paid") == true)
        // The second reaches the front after the first ran: a duplicate, and the user is not asked again.
        #expect(await second?.contains(#""code":"duplicate""#) == true)
        #expect(host.asked.count == 1 && host.runs.count == 1)
    }
}
