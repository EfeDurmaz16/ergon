import ErgonMCP
import Foundation
import Testing

/// How fast a client may call, and the switch that stops every call. Headless, with an injected clock.
@MainActor
struct CallLimitTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "ergon-limits-\(UUID())")
    private let meta = #""io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}"#

    @MainActor private final class Host {
        var reads = 0
        var writes = 0
        var asked = 0
        var approve = true
        var now = Date(timeIntervalSince1970: 1_800_000_000)
    }

    private func server(_ host: Host, limits: CallLimits) throws -> MCPServer {
        let actions: [DynamicTool] = [
            DynamicTool.read("peek", description: "peek") {
                await MainActor.run { host.reads += 1 }
                return "seen"
            },
            DynamicTool.approvalRequired(
                "save", description: "save", inputs: [.input("n", Int.self)], preview: { _ in ActionPreview(title: "save", detail: "") }
            ) { _ in
                await MainActor.run { host.writes += 1 }
                return "saved"
            }.repeatable(),
        ]
        let server = try MCPServer(
            name: "Ledger", actions: actions, exposing: ["peek"], allowingWrites: ["save"],
            receiptsURL: directory.appending(path: "receipts.jsonl"),
            confirmWrite: { _ in
                host.asked += 1
                return host.approve
            })
        server.limits = limits
        server.now = { host.now }
        return server
    }

    private struct Reply {
        let text: String
        let code: String?
        let retryAfter: Double?
        let listed: Int?
    }

    private func send(_ server: MCPServer, _ method: String, _ params: String = "", session: MCPServer.Session? = nil) async -> Reply {
        let line = #"{"jsonrpc":"2.0","id":1,"method":"\#(method)","params":{"_meta":{\#(meta)}\#(params)}}"#
        let raw: String
        if let session { raw = await server.handle(line, session: session) ?? "" } else { raw = await server.handle(line) ?? "" }
        guard case .object(let response)? = JSONValue(jsonString: raw), case .object(let result)? = response["result"] else {
            return Reply(text: raw, code: "no_result", retryAfter: nil, listed: nil)
        }
        var text = ""
        if case .array(let items)? = result["content"], case .object(let first)? = items.first, case .string(let value)? = first["text"] {
            text = value
        }
        var code: String?
        var retry: Double?
        if case .object(let resultMeta)? = result["_meta"], case .object(let error)? = resultMeta["dev.ergon/error"] {
            if case .string(let value)? = error["code"] { code = value }
            if case .number(let value)? = error["retryAfterSeconds"] { retry = value }
        }
        var listed: Int?
        if case .array(let tools)? = result["tools"] { listed = tools.count }
        return Reply(text: text, code: code, retryAfter: retry, listed: listed)
    }

    private func peek(_ server: MCPServer, session: MCPServer.Session? = nil) async -> Reply {
        await send(server, "tools/call", #","name":"peek","arguments":{}"#, session: session)
    }

    private func save(_ server: MCPServer, session: MCPServer.Session? = nil) async -> Reply {
        await send(server, "tools/call", #","name":"save","arguments":{"n":1}"#, session: session)
    }

    /// What generated code does with ergon.json's `callLimits`: it hands them to the entry points,
    /// and the server that answers has them.
    @Test func theLimitsAnAppPassesToItsLiveServerAreTheOnesInEffect() throws {
        defer { cleanup() }
        let limits = CallLimits(reads: .init(burst: 2, perMinute: 6), writes: nil)
        let live = try MCPServer.serveOverSocket(
            name: "Limits", socketName: "limits-\(UUID().uuidString.prefix(8))", actions: [DynamicTool.read("peek", description: "peek") { "seen" }], reads: ["peek"],
            receiptsDirectory: directory, limits: limits)
        defer { live.stop() }
        #expect(live.server.limits == limits)
    }

    private func cleanup() { try? FileManager.default.removeItem(at: directory) }

    // MARK: Rate

    @Test func aBurstOfReadsIsCutOffAndRefillsWithTime() async throws {
        defer { cleanup() }
        let host = Host()
        let server = try server(host, limits: CallLimits(reads: .init(burst: 5, perMinute: 60), writes: .init(burst: 2, perMinute: 6)))
        for _ in 0..<5 { #expect(await peek(server).code == nil) }
        let refused = await peek(server)
        #expect(refused.code == "rate_limited")
        #expect(refused.retryAfter == 1, "one call a second: the next is allowed in one second")
        #expect(refused.text.contains("Ledger") && refused.text.contains("1 second"))
        #expect(host.reads == 5, "a refused call does not run")
        // Half a second is not enough, a second is, and it buys exactly one call.
        host.now += 0.5
        #expect(await peek(server).code == "rate_limited")
        host.now += 0.5
        #expect(await peek(server).code == nil)
        #expect(await peek(server).code == "rate_limited")
        // A long quiet time refills to the burst and no further.
        host.now += 3600
        for _ in 0..<5 { #expect(await peek(server).code == nil) }
        #expect(await peek(server).code == "rate_limited")
        #expect(host.reads == 11)
    }

    @Test func writesHaveTheirOwnSmallerAllowanceAndARefusedOneNeverAsksTheUser() async throws {
        defer { cleanup() }
        let host = Host()
        let server = try server(host, limits: CallLimits(reads: .init(burst: 5, perMinute: 60), writes: .init(burst: 2, perMinute: 6)))
        host.approve = false
        // Denied writes count: the limit is there to stop a client that keeps asking.
        #expect(await save(server).code == "denied")
        #expect(await save(server).code == "denied")
        let refused = await save(server)
        #expect(refused.code == "rate_limited" && refused.retryAfter == 10)
        #expect(host.asked == 2, "the third request never reached the user")
        // Reads are counted apart from writes.
        #expect(await peek(server).code == nil)
        host.now += 10
        host.approve = true
        #expect(await save(server).text == "saved")
        #expect(host.writes == 1)
    }

    @Test func eachClientHasItsOwnAllowanceAndReconnectingDoesNotResetTheAppsTotal() async throws {
        defer { cleanup() }
        let host = Host()
        let server = try server(host, limits: CallLimits(reads: .init(burst: 3, perMinute: 60), writes: .init(burst: 1, perMinute: 6)))
        let first = MCPServer.Session(), second = MCPServer.Session()
        for _ in 0..<3 { #expect(await peek(server, session: first).code == nil) }
        #expect(await peek(server, session: first).code == "rate_limited")
        // Another client is not punished for the first one.
        for _ in 0..<3 { #expect(await peek(server, session: second).code == nil) }
        // A client that drops its connection and comes back as new gets a new allowance only
        // until all clients together have used four times one client's. Then everyone waits.
        var served = 6
        for _ in 0..<10 {
            let fresh = MCPServer.Session()
            for _ in 0..<3 where await peek(server, session: fresh).code == nil { served += 1 }
        }
        #expect(served == 12, "served \(served)")
        #expect(await peek(server, session: MCPServer.Session()).code == "rate_limited")
        #expect(host.reads == 12)
    }

    @Test func unlimitedMeansNoCountingAndCallsThatNeverReachAToolAreNotCounted() async throws {
        defer { cleanup() }
        let host = Host()
        do {
            let open = try server(host, limits: .unlimited)
            for _ in 0..<500 { #expect(await peek(open).code == nil) }
        }
        let server = try server(host, limits: CallLimits(reads: .init(burst: 2, perMinute: 60), writes: .init(burst: 1, perMinute: 6)))
        // Listing, pinging and a call to a tool that does not exist cost nothing.
        for _ in 0..<20 {
            #expect(await send(server, "tools/list").listed == 2)
            _ = await send(server, "ping")
            _ = await send(server, "tools/call", #","name":"nothing","arguments":{}"#)
        }
        #expect(await peek(server).code == nil)
        #expect(await peek(server).code == nil)
        #expect(await peek(server).code == "rate_limited")
    }

    @Test func theStandardLimitsLetAnOrdinaryAgentWork() async throws {
        defer { cleanup() }
        let host = Host()
        let server = try server(host, limits: .standard)
        // Sixty reads at once, then ten a second for a minute.
        for _ in 0..<60 { #expect(await peek(server).code == nil) }
        for _ in 0..<600 {
            host.now += 0.1
            #expect(await peek(server).code == nil)
        }
        #expect((CallLimits.standard.writes?.burst ?? 0) >= 5)
    }

    // MARK: Pause

    @Test func pausingRefusesEveryCallWithAReasonUntilResumed() async throws {
        defer { cleanup() }
        let host = Host()
        let server = try server(host, limits: .standard)
        #expect(await peek(server).code == nil)
        #expect(!AIPause.isPaused(in: directory))

        try AIPause.set(true, in: directory)
        #expect(AIPause.isPaused(in: directory))
        // A client that is already connected is refused at its next call.
        let read = await peek(server)
        #expect(read.code == "paused" && read.text == "AI access to Ledger is paused. Resume it in Ledger, then try again.")
        #expect(await save(server).code == "paused")
        #expect(host.reads == 1 && host.asked == 0 && host.writes == 0)
        // The tools stay listed, so the client still knows them when access resumes.
        #expect(await send(server, "tools/list").listed == 2)
        // Pausing twice and resuming twice are both fine.
        try AIPause.set(true, in: directory)
        try AIPause.set(false, in: directory)
        try AIPause.set(false, in: directory)
        #expect(await peek(server).code == nil)
        #expect(await save(server).text == "saved")
    }

    @Test func aPauseHoldsForAnotherProcessOfTheAppAndAcrossARestart() async throws {
        defer { cleanup() }
        let host = Host()
        do {
            let app = try server(host, limits: .standard)
            #expect(await peek(app).code == nil)
        }
        try AIPause.set(true, in: directory)
        // The next process to serve this folder, such as a client's own `mcp`, reads the same switch.
        let other = try server(host, limits: .standard)
        #expect(await peek(other).code == "paused")
        #expect(host.reads == 1)
    }

    @Test func aPausedCallIsNotCountedAgainstTheClient() async throws {
        defer { cleanup() }
        let host = Host()
        let server = try server(host, limits: CallLimits(reads: .init(burst: 2, perMinute: 60), writes: .init(burst: 1, perMinute: 6)))
        try AIPause.set(true, in: directory)
        for _ in 0..<10 { #expect(await peek(server).code == "paused") }
        try AIPause.set(false, in: directory)
        #expect(await peek(server).code == nil)
        #expect(await peek(server).code == nil)
    }
}
