@testable import ErgonMCP
import Foundation
import Testing

/// What a client developer can rely on when a write does not run: a stable code, and the rules
/// for repeats. Headless: every decision is injected, so no prompt ever appears.
@MainActor
struct WriteContractTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "ergon-contract-\(UUID())")
    private let meta = #""io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}"#

    @MainActor private final class Host {
        var runs: [String] = []
        var approve = true
        var owner = true
        /// The host holds its answer, ignoring cancellation, until `release` is set.
        var neverAnswer = false
        var release = false
        var lateAnswers = 0
        var limit = 100
        var failWith: (any Error)?
        var callers: [String?] = []
        var onAsk: (() -> Void)?
    }

    private struct Busy: ToolRefusal {
        let code = "printer_busy"
        let reason = "The printer is busy."
    }

    private struct BadCode: ToolRefusal {
        let code = "Not A Code"
        let reason = "Odd."
    }

    private struct Boom: Error {}

    private struct Reply {
        let raw: String
        let text: String?
        let isError: Bool
        let code: String?
        let detail: [String: JSONValue]
        let rpcError: Double?
        var stage: String? { detail["stage"]?.stringValue }
    }

    private func tools(_ host: Host) -> [DynamicTool] {
        func write(_ name: String) -> DynamicTool {
            DynamicTool.approvalRequired(
                name, description: name, inputs: [.input("n", Int.self)],
                preview: { _ in ActionPreview(title: name, detail: "") }
            ) { inputs in
                let n: Int = try inputs.required("n")
                if let error = await MainActor.run(body: { host.failWith }) { throw error }
                await MainActor.run { host.runs.append("\(name):\(n)") }
                return "\(name) \(n)"
            }
        }
        return [
            write("log"),
            write("pay").exactlyOnce(),
            write("append").repeatable(),
            write("unlock").requiringDeviceOwner(),
            write("bounded").checked { inputs in
                let n: Int = try inputs.required("n")
                let limit = await MainActor.run { host.limit }
                if n > limit { throw InputRejected("n is above \(limit).") }
            },
            write("print").checked { _ in throw Busy() },
            write("odd").checked { _ in throw BadCode() },
            DynamicTool.read("peek", description: "peek") { "seen" },
        ]
    }

    private func server(_ host: Host, log: String = "log.jsonl") throws -> MCPServer {
        try MCPServer(
            name: "Ledger", actions: tools(host), exposing: ["peek"],
            allowingWrites: ["log", "pay", "append", "unlock", "bounded", "print", "odd"],
            receiptsURL: directory.appending(path: log),
            deviceOwner: DeviceOwnerCheck { _ in host.owner },
            confirmWrite: { _ in
                host.callers.append(MCPCaller.name)
                host.onAsk?()
                // A host that never answers and ignores cancellation, the worst case.
                if host.neverAnswer {
                    while !host.release { try? await Task.sleep(for: .milliseconds(10)) }
                    host.lateAnswers += 1
                }
                return host.approve
            })
    }

    private func call(
        _ server: MCPServer, _ name: String, n: Int = 1, key: String? = nil, rawKey: String? = nil,
        session: MCPServer.Session? = nil
    ) async -> Reply {
        var fields = meta
        if let key { fields += #","dev.ergon/idempotencyKey":"\#(key)""# }
        if let rawKey { fields += #","dev.ergon/idempotencyKey":\#(rawKey)"# }
        let arguments = name == "peek" ? "{}" : #"{"n":\#(n)}"#
        let line = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"_meta":{\#(fields)},"name":"\#(name)","arguments":\#(arguments)}}"#
        let raw: String
        if let session { raw = await server.handle(line, session: session) ?? "" } else { raw = await server.handle(line) ?? "" }
        guard case .object(let response)? = JSONValue(jsonString: raw) else {
            return Reply(raw: raw, text: nil, isError: false, code: nil, detail: [:], rpcError: nil)
        }
        if case .object(let error)? = response["error"], case .number(let code)? = error["code"] {
            return Reply(raw: raw, text: error["message"]?.stringValue, isError: true, code: nil, detail: [:], rpcError: code)
        }
        guard case .object(let result)? = response["result"] else {
            return Reply(raw: raw, text: nil, isError: false, code: nil, detail: [:], rpcError: nil)
        }
        var text: String?
        if case .array(let items)? = result["content"], case .object(let first)? = items.first { text = first["text"]?.stringValue }
        var detail: [String: JSONValue] = [:]
        if case .object(let resultMeta)? = result["_meta"], case .object(let error)? = resultMeta["dev.ergon/error"] { detail = error }
        return Reply(
            raw: raw, text: text, isError: result["isError"] == .bool(true), code: detail["code"]?.stringValue,
            detail: detail, rpcError: nil)
    }

    private func cleanup() { try? FileManager.default.removeItem(at: directory) }

    // MARK: Codes

    @Test func aSuccessCarriesNoErrorCode() async throws {
        defer { cleanup() }
        let host = Host()
        let reply = await call(try server(host), "log")
        #expect(!reply.isError && reply.code == nil && reply.text == "log 1")
    }

    @Test func aDuplicateSaysSoAndNamesTheWindow() async throws {
        defer { cleanup() }
        let host = Host()
        let server = try server(host)
        _ = await call(server, "log")
        let again = await call(server, "log")
        #expect(again.isError && again.code == "duplicate")
        #expect(again.detail["windowSeconds"] == .number(600))
        #expect(host.runs == ["log:1"])
    }

    @Test func aDenialAndAFailedOwnerCheckHaveTheirOwnCodes() async throws {
        defer { cleanup() }
        let host = Host()
        let server = try server(host)
        host.approve = false
        #expect(await call(server, "log").code == "denied")
        host.approve = true
        host.owner = false
        let strong = await call(server, "unlock")
        #expect(strong.isError && strong.code == "strong_auth_failed")
        #expect(host.runs.isEmpty)
        // Neither attempt ran, so neither blocks the real one.
        host.owner = true
        #expect(await call(server, "unlock").text == "unlock 1")
    }

    @Test(.timeLimit(.minutes(1))) func aHostThatNeverAnswersIsDeniedAfterTheTimeout() async throws {
        defer { cleanup() }
        let host = Host()
        let server = try server(host)
        server.approvalTimeout = .milliseconds(60)
        host.neverAnswer = true
        let reply = await call(server, "log")
        #expect(reply.isError && reply.code == "approval_timeout")
        #expect(host.lateAnswers == 0, "the write waited for the host instead of the timeout")
        // The log says it expired, not that the person said no. An older reader sees a denial.
        let expired = try String(contentsOf: directory.appending(path: "log.jsonl"), encoding: .utf8)
        #expect(expired.contains(#""decision":"denied""#) && expired.contains("ergon:expired") && !expired.contains(#""decision":"approved""#))
        #expect(server.pendingWrites.expired, "a prompt could not tell that time ran out")
        // The host says yes afterwards. Too late: nothing runs.
        host.release = true
        while host.lateAnswers == 0 { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(host.runs.isEmpty)
        let log = try String(contentsOf: directory.appending(path: "log.jsonl"), encoding: .utf8)
        #expect(log.contains(#""decision":"denied""#) && !log.contains(#""decision":"approved""#))
        // The lock is free again.
        host.neverAnswer = false
        #expect(await call(server, "log").text == "log 1")
    }

    /// A prompt with its own timer answers `false` when time runs out. That is not a denial: the
    /// prompt says so on the line it was given, and the client and the log hear "expired".
    @Test func aPromptWhoseOwnTimerEndsIsExpiredNotDenied() async throws {
        defer { cleanup() }
        let host = Host()
        let server = try server(host)
        host.approve = false
        host.onAsk = { PendingWrites.current?.expired = true }
        let expired = await call(server, "log")
        #expect(expired.code == "approval_timeout" && host.runs.isEmpty)
        // The next real "no" is a denial again: the mark does not stick.
        host.onAsk = nil
        #expect(await call(server, "log", n: 2).code == "denied")
        // And the expired call is free to be asked again.
        host.approve = true
        #expect(await call(server, "log").text == "log 1")
    }

    @Test func schemaAndCheckRefusalsAreInputRejected() async throws {
        defer { cleanup() }
        let host = Host()
        let server = try server(host)
        let line = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"_meta":{\#(meta)},"name":"log","arguments":{"n":"one"}}}"#
        let schema = await server.handle(line) ?? ""
        #expect(schema.contains(#""code":"input_rejected""#) && schema.contains("isError"))
        host.limit = 5
        let check = await call(server, "bounded", n: 9)
        #expect(check.code == "input_rejected" && check.text == "n is above 5.")
        #expect(host.callers.isEmpty, "the user was asked about a call the app refuses")
    }

    @Test func aToolsOwnRefusalKeepsItsCodeAndABadCodeFallsBack() async throws {
        defer { cleanup() }
        let host = Host()
        let server = try server(host)
        let busy = await call(server, "print")
        #expect(busy.code == "printer_busy" && busy.text == "The printer is busy.")
        #expect(await call(server, "odd").code == "input_rejected")
    }

    /// A client must be able to tell three things apart, in words and in `stage`: the app refused
    /// before anyone was asked, the person approved but the app's check then refused so nothing
    /// ran, and the write ran and its own code failed, which may have changed something.
    @Test func refusedBeforeRunningApprovedButNotRunAndRanAndFailedReadDifferently() async throws {
        defer { cleanup() }
        let host = Host()
        let server = try server(host)
        host.limit = 5
        let before = await call(server, "bounded", n: 9)
        #expect(before.text == "n is above 5." && before.stage == "refused" && host.callers.isEmpty)

        // The limit drops while the prompt is up: approved, then the check refuses.
        host.onAsk = { host.limit = 1 }
        let notRun = await call(server, "bounded", n: 3)
        #expect(notRun.text == "Approved, but not run: n is above 1." && notRun.stage == "not_run" && notRun.code == "context_changed")
        #expect(host.runs.isEmpty)
        host.onAsk = nil

        // The app's own error, as a generated binding reports it: its sentence, said as a failure of a write that ran.
        struct DiskFull: LocalizedError { var errorDescription: String? { "The disk is full." } }
        host.failWith = ToolFailure.report(DiskFull())
        let ran = await call(server, "log")
        #expect(ran.text == "Approved and run in Ledger, but it failed: The disk is full." && ran.stage == "ran" && ran.code == "tool_failed")
        // An error with only a description is not a sentence written for the client: its text stays in the app.
        struct Secretive: Error, CustomStringConvertible { var description: String { "row 7 of /Users/x/db" } }
        host.failWith = ToolFailure.report(Secretive())
        let silent = await call(server, "log", n: 2)
        #expect(silent.text?.contains("/Users/x") == false && silent.stage == "ran" && silent.code == "tool_failed")
        // With the app's switch off, the sentence stays in the app too.
        ToolFailure.sendsErrorDescriptions = false
        defer { ToolFailure.sendsErrorDescriptions = true }
        host.failWith = ToolFailure.report(DiskFull())
        let quiet = await call(server, "log", n: 3)
        #expect(quiet.text?.contains("disk") == false && quiet.stage == "ran")
    }

    @Test func aRefusalThrownWhileRunningIsReportedAndFreesTheCall() async throws {
        defer { cleanup() }
        let host = Host()
        let server = try server(host)
        host.failWith = Busy()
        let refused = await call(server, "log")
        #expect(refused.isError && refused.code == "printer_busy" && refused.text?.contains("The printer is busy.") == true)
        host.failWith = Boom()
        let failed = await call(server, "log", n: 2)
        #expect(failed.code == "tool_failed" && failed.text == "Approved and run in Ledger, but it failed. Ledger gave no reason to pass on.")
        #expect(failed.stage == "ran")
        // A failure made no change, so the same call may run once the cause is gone.
        host.failWith = nil
        #expect(await call(server, "log").text == "log 1")
    }

    @Test func stateThatChangesWhileTheUserDecidesIsContextChanged() async throws {
        defer { cleanup() }
        let host = Host()
        host.limit = 10
        let server = try MCPServer(
            name: "Ledger", actions: tools(host), exposing: [], allowingWrites: ["bounded"],
            receiptsURL: directory.appending(path: "log.jsonl"),
            confirmWrite: { _ in
                host.limit = 3
                return true
            })
        let reply = await call(server, "bounded", n: 5)
        #expect(reply.isError && reply.code == "context_changed" && host.runs.isEmpty)
    }

    @Test func aClosedAppIsAppNotRunning() async throws {
        defer { cleanup() }
        let standIn = try MCPServer.refusingStandIn(
            name: "Ledger", actions: tools(Host()), reads: ["peek"], writes: ["log"], message: "Ledger is not running.")
        #expect(await call(standIn, "peek").code == "app_not_running")
        #expect(await call(standIn, "log").code == "app_not_running")
    }

    @Test func aSecondWriteWhileOneWaitsIsNotShownUntilTheFirstIsDecided() async throws {
        defer { cleanup() }
        let host = Host()
        let server = try server(host)
        host.neverAnswer = true
        host.approve = false
        let first = MCPServer.Session()
        let second = MCPServer.Session()
        async let slow = call(server, "log", session: first)
        while host.callers.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        async let waiting = call(server, "log", n: 2, session: second)
        while server.pendingWrites.waiting == 0 { try await Task.sleep(for: .milliseconds(10)) }
        // One prompt at a time: the second request has not reached the user.
        #expect(host.callers.count == 1)
        // Reads are not held up by the prompt.
        #expect(await call(server, "peek", session: second).text == "seen")
        // With no room to wait, a write is told to come back.
        server.maximumWaitingWrites = 1
        let refused = await call(server, "log", n: 3, session: MCPServer.Session())
        #expect(refused.isError && refused.code == "write_pending")
        host.release = true
        #expect(await slow.code == "denied")
        #expect(await waiting.code == "denied")
        #expect(host.callers.count == 2 && host.runs.isEmpty)
    }

    // MARK: Repeats

    @Test func aRepeatableWriteRunsEveryTimeItIsApproved() async throws {
        defer { cleanup() }
        let host = Host()
        let server = try server(host)
        #expect(await call(server, "append").text == "append 1")
        #expect(await call(server, "append").text == "append 1")
        #expect(host.runs == ["append:1", "append:1"] && host.callers.count == 2)
    }

    @Test func aClientKeyMakesOneOperationOutOfRetriesAndTwoOutOfTwoKeys() async throws {
        defer { cleanup() }
        let host = Host()
        let server = try server(host)
        #expect(await call(server, "log", key: "op-1").text == "log 1")
        let retry = await call(server, "log", key: "op-1")
        #expect(retry.code == "duplicate" && retry.detail["windowSeconds"] == nil)
        // The client says this is a new operation. The user is asked again, and it runs.
        #expect(await call(server, "log", key: "op-2").text == "log 1")
        #expect(host.runs == ["log:1", "log:1"] && host.callers.count == 2)
    }

    @Test func anExactlyOnceToolIgnoresTheClientKey() async throws {
        defer { cleanup() }
        let host = Host()
        let server = try server(host)
        #expect(await call(server, "pay", key: "a").text == "pay 1")
        #expect(await call(server, "pay", key: "b").code == "duplicate")
        #expect(await call(server, "pay").code == "duplicate")
        #expect(host.runs == ["pay:1"])
    }

    @Test func aMalformedClientKeyIsAProtocolErrorAndNothingIsAsked() async throws {
        defer { cleanup() }
        let host = Host()
        let server = try server(host)
        for bad in ["7", #""""#, #""has space""#, "\"" + String(repeating: "k", count: 129) + "\"", #""caf\u00e9""#] {
            let reply = await call(server, "log", rawKey: bad)
            #expect(reply.rpcError == -32602, "accepted key \(bad)")
        }
        #expect(host.callers.isEmpty && host.runs.isEmpty)
    }

    @Test func aListedWriteStatesItsRules() async throws {
        defer { cleanup() }
        let server = try server(Host())
        let raw = await server.handle(#"{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{"_meta":{\#(meta)}}}"#) ?? ""
        guard case .object(let response)? = JSONValue(jsonString: raw), case .object(let result)? = response["result"],
            case .array(let listed)? = result["tools"]
        else {
            Issue.record("no tool list")
            return
        }
        var rules: [String: JSONValue] = [:]
        for case .object(let tool) in listed {
            guard let name = tool["name"]?.stringValue else { continue }
            if case .object(let toolMeta)? = tool["_meta"] { rules[name] = toolMeta["dev.ergon/write"] }
        }
        #expect(rules["log"] == .object([
            "approval": .string("prompt"), "duplicates": .string("window"), "windowSeconds": .number(600),
            "clientKey": .bool(true),
        ]))
        #expect(rules["pay"] == .object(["approval": .string("prompt"), "duplicates": .string("exactlyOnce")]))
        #expect(rules["append"] == .object(["approval": .string("prompt"), "duplicates": .string("repeatable")]))
        #expect(rules["unlock"] == .object([
            "approval": .string("deviceOwner"), "duplicates": .string("window"), "windowSeconds": .number(600),
            "clientKey": .bool(true),
        ]))
        #expect(rules["peek"] == nil)
    }

    @Test func theHostLearnsWhichClientAsks() async throws {
        defer { cleanup() }
        let host = Host()
        let server = try server(host)
        let named = MCPServer.Session()
        _ = await server.handle(
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"Codex","version":"1"}}}"#,
            session: named)
        _ = await call(server, "log", session: named)
        _ = await call(server, "log", n: 2, session: MCPServer.Session())
        #expect(host.callers == ["Codex", nil])
    }

    /// The activity list and `ergon log` need to say which client made a call.
    @Test func everyReceiptNamesTheClientThatCalled() async throws {
        defer { cleanup() }
        let host = Host()
        let server = try server(host)
        let named = MCPServer.Session()
        _ = await server.handle(
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"Co\u0007dex","version":"1"}}}"#,
            session: named)
        _ = await call(server, "peek", session: named)
        _ = await call(server, "log", session: named)
        host.approve = false
        _ = await call(server, "log", n: 2, session: named)
        _ = await call(server, "peek", session: MCPServer.Session())
        let lines = try String(contentsOf: directory.appending(path: "log.jsonl"), encoding: .utf8)
            .split(separator: "\n").map { JSONValue(jsonString: String($0)) }
        let clients = lines.map { line -> String? in
            guard case .object(let fields)? = line else { return "?" }
            return fields["client"]?.stringValue
        }
        // Control characters never reach the log. A client that gave no name leaves the field out.
        #expect(clients.count >= 4)
        #expect(clients.dropLast().allSatisfy { $0 == "Co\\u{7}dex" })
        #expect(clients.last == .some(nil))
        guard case .object(let last)? = lines.last else { return }
        #expect(last.keys.contains("client") == false)
    }
}
