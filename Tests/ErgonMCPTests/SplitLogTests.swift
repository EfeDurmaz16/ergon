@testable import ErgonCore
import ErgonMCP
import Foundation
import Testing

/// An app's receipts can sit in more than one file: `receipts.jsonl`, and `receipts-<pid>.jsonl`
/// for a process that started while another held the first. That happens every day: a client
/// starts `<App> mcp` while the app is closed, the user then opens the app, and the app writes
/// to its own file. The duplicate rules must hold across the files. Headless: no prompt appears.
@MainActor
struct SplitLogTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "ergon-split-\(UUID())")
    private let meta = #""io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}"#

    @MainActor private final class Host { var runs: [String] = [] }

    private func server(_ host: Host, log: String, content: ReceiptContent = .digests) throws -> MCPServer {
        func write(_ name: String) -> DynamicTool {
            DynamicTool.approvalRequired(
                name, description: name, inputs: [.input("n", Int.self)], preview: { _ in ActionPreview(title: name, detail: "") }
            ) { inputs in
                let n: Int = try inputs.required("n")
                await MainActor.run { host.runs.append("\(name):\(n)") }
                return "\(name) \(n)"
            }
        }
        return try MCPServer(
            name: "Ledger", actions: [write("log"), write("pay").exactlyOnce(), DynamicTool.read("peek", description: "peek") { "seen" }],
            exposing: ["peek"], allowingWrites: ["log", "pay"], receiptsURL: directory.appending(path: log),
            receiptContent: content, confirmWrite: { _ in true })
    }

    private func call(_ server: MCPServer, _ name: String, n: Int = 1) async -> (text: String?, code: String?) {
        let arguments = name == "peek" ? "{}" : #"{"n":\#(n)}"#
        let raw = await server.handle(
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"_meta":{\#(meta)},"name":"\#(name)","arguments":\#(arguments)}}"#) ?? ""
        guard case .object(let response)? = JSONValue(jsonString: raw), case .object(let result)? = response["result"] else {
            return (raw, "no_result")
        }
        var text: String?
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

    private func cleanup() { try? FileManager.default.removeItem(at: directory) }

    @Test(arguments: [ReceiptContent.digests, .full])
    func aWriteDoneUnderAnotherLogFileIsStillADuplicateAfterARelaunch(content: ReceiptContent) async throws {
        defer { cleanup() }
        let host = Host()
        do {
            // The app, launched while a client's own process held receipts.jsonl.
            let app = try server(host, log: "receipts-4242.jsonl", content: content)
            #expect(await call(app, "pay").text == "pay 1")
            #expect(await call(app, "log").text == "log 1")
        }
        // The next launch gets receipts.jsonl.
        let relaunched = try server(host, log: "receipts.jsonl", content: content)
        #expect(await call(relaunched, "pay").code == "duplicate", "an exactly-once write ran again after a relaunch")
        #expect(await call(relaunched, "log").code == "duplicate", "the 10 minute window did not survive a relaunch")
        // Only the window's refusal tells the developer how to allow a repeat. For a write marked
        // exactly once the refusal is the point.
        #expect(await call(relaunched, "log").text?.contains("--repeatable") == true)
        #expect(await call(relaunched, "pay").text?.contains("--repeatable") == false)
        #expect(await call(relaunched, "log", n: 2).text == "log 2")
        #expect(host.runs == ["pay:1", "log:1", "log:2"])
    }

    @Test func twoProcessesOpenAtOnceSeeEachOthersWrites() async throws {
        defer { cleanup() }
        let host = Host()
        let first = try server(host, log: "receipts.jsonl")
        let second = try server(host, log: "receipts-4242.jsonl")
        #expect(await call(first, "pay").text == "pay 1")
        #expect(await call(second, "pay").code == "duplicate")
        #expect(await call(second, "pay", n: 2).text == "pay 2")
        #expect(await call(first, "pay", n: 2).code == "duplicate")
        #expect(host.runs == ["pay:1", "pay:2"])
    }

    @Test func aDamagedLogFileOfTheAppStopsWritesAndLeavesReads() async throws {
        defer { cleanup() }
        let host = Host()
        do {
            let app = try server(host, log: "receipts-4242.jsonl")
            #expect(await call(app, "pay").text == "pay 1")
            #expect(await call(app, "log").text == "log 1")
        }
        // Someone removes the line that says the payment ran.
        let other = directory.appending(path: "receipts-4242.jsonl")
        let lines = try String(contentsOf: other, encoding: .utf8).split(separator: "\n")
        try (lines.dropFirst(2).joined(separator: "\n") + "\n").write(to: other, atomically: true, encoding: .utf8)

        let relaunched = try server(host, log: "receipts.jsonl")
        let refused = await call(relaunched, "pay")
        #expect(refused.code != nil && refused.code != "duplicate", "\(refused)")
        #expect(refused.text?.contains("receipts-4242.jsonl") == true, "\(refused)")
        #expect(await call(relaunched, "peek").text == "seen")
        #expect(host.runs == ["pay:1", "log:1"])
    }

    @Test func aLogOutsideTheAppsNamesIsNotRead() async throws {
        defer { cleanup() }
        let host = Host()
        do {
            let other = try server(host, log: "other.jsonl")
            #expect(await call(other, "pay").text == "pay 1")
        }
        // A file that is not one of the app's receipt logs is someone else's.
        let app = try server(host, log: "receipts.jsonl")
        #expect(await call(app, "pay").text == "pay 1")
    }
}

/// The size cap: a long-used log is set aside, not deleted, and still counts.
struct ReceiptRotationTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "ergon-rotate-\(UUID())")
    private var log: URL { directory.appending(path: "receipts.jsonl") }

    private func names() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).filter { $0.hasSuffix(".jsonl") }.sorted()
    }

    @Test func aLargeLogIsSetAsideAtOpenAndItsWritesStillCount() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            let store = try ReceiptStore(url: log, shared: true)
            _ = try await store.reserve(intent: "", toolName: "pay", argumentsJSON: "{}", idempotencyKey: "paid")
            try await store.append(
                intent: "", toolName: "pay", argumentsJSON: "{}", idempotencyKey: "paid", decision: .approved,
                outcome: .success("ok"), latencyMS: 1)
            _ = try await store.reserve(intent: "", toolName: "pay", argumentsJSON: "{}", idempotencyKey: "interrupted")
            for _ in 0..<20 {
                try await store.append(
                    intent: "", toolName: "peek", argumentsJSON: "{}", idempotencyKey: nil, decision: .autoRead,
                    outcome: .success("seen"), latencyMS: 1)
            }
        }
        // Under the limit nothing moves.
        do {
            let same = try ReceiptStore(url: log, shared: true, rotateAbove: 1 << 20)
            #expect(await same.all().count == 23)
        }
        #expect(names() == ["receipts.jsonl"])
        // A crash left half a line at the end.
        let handle = try FileHandle(forWritingTo: log)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"id":"torn"#.utf8))
        try handle.close()

        let store = try ReceiptStore(url: log, shared: true, rotateAbove: 2000)
        let files = names()
        #expect(files.count == 2 && files.contains("receipts.jsonl"), "\(files)")
        let archive = try #require(files.first { $0.hasPrefix("receipts-archive-") })
        #expect(await store.all().isEmpty)
        // The archive is whole: 23 receipts, its chain and head agree, the torn line is gone.
        #expect(ReceiptStore.verifyChain(at: directory.appending(path: archive)))
        #expect(try ReceiptStore.loadAndVerify(url: directory.appending(path: archive)).receipts.count == 23)
        #expect(FileManager.default.fileExists(atPath: directory.appending(path: archive + ".head").path))
        // What ran before still ran, and what never ended is still unresolved.
        #expect(try await store.successReceipt(for: "paid") != nil)
        guard case .alreadySucceeded = try await store.reserve(intent: "", toolName: "pay", argumentsJSON: "{}", idempotencyKey: "paid")
        else {
            Issue.record("a write in the archive ran again")
            return
        }
        await #expect(throws: ErgonError.self) {
            try await store.reserve(intent: "", toolName: "pay", argumentsJSON: "{}", idempotencyKey: "interrupted")
        }
        // The new log starts its own chain and is used from here on.
        try await store.append(
            intent: "", toolName: "peek", argumentsJSON: "{}", idempotencyKey: nil, decision: .autoRead, outcome: .success("seen"),
            latencyMS: 1)
        #expect(ReceiptStore.verifyChain(at: log))
        #expect(await store.all().count == 1)
    }

    @Test func onlyTheAppsMainLogIsSetAside() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        for (name, shared) in [("receipts-77.jsonl", true), ("receipts.jsonl", false)] {
            let url = directory.appending(path: name)
            do {
                let store = try ReceiptStore(url: url, shared: shared)
                for _ in 0..<10 {
                    try await store.append(
                        intent: "", toolName: "peek", argumentsJSON: "{}", idempotencyKey: nil, decision: .autoRead,
                        outcome: .success("seen"), latencyMS: 1)
                }
            }
            // The first store lets go of the file when it is deallocated, which under load can
            // be a moment after its scope ends.
            var opened: ReceiptStore?
            for _ in 0..<200 where opened == nil {
                do { opened = try ReceiptStore(url: url, shared: shared, rotateAbove: 100) } catch ErgonError.receiptLogInUse {
                    try await Task.sleep(for: .milliseconds(10))
                }
            }
            let reopened = try #require(opened, "\(name) stayed in use")
            #expect(await reopened.all().count == 10, "\(name)")
        }
        #expect(names() == ["receipts-77.jsonl", "receipts.jsonl"])
    }
}
