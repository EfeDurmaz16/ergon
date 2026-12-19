import ErgonCore
import ErgonMCP
import Foundation
import Testing

/// These run on any supported macOS. Nothing here may need FoundationModels.
@MainActor
struct ActionRuntimeTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "ergon-core-\(UUID())")
    private var log: URL { directory.appending(path: "log.jsonl") }

    @MainActor private final class Shelf {
        var saved: [String] = []
        func save(_ text: String) -> String {
            saved.append(text)
            return "Saved \(text)"
        }
    }

    private func actions(_ shelf: Shelf) -> [DynamicTool] {
        [
            .read("echo", description: "Echo text", argument: "text") { (text: String) in text },
            .approvalRequired(
                "save", description: "Save text", argument: "text",
                preview: { ActionPreview(title: "Save", detail: $0) },
                run: { (text: String) in await shelf.save(text) }),
        ]
    }

    /// A write's receipts name the client and turn of the request that staged it, even when
    /// another request decides it, as when a failure denies every pending write at once.
    @Test func aWriteIsReceiptedWithTheTurnThatStagedIt() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let runtime = try ActionRuntime(actions: actions(Shelf()), receiptsURL: log)
        let first = try await ReceiptClient.$name.withValue("codex") {
            try await ReceiptCorrelation.$id.withValue("turn-a") { try await runtime.stage(named: "save", argumentsJSON: #"{"text":"a"}"#) }
        }
        let second = try await ReceiptClient.$name.withValue("claude-code") {
            try await ReceiptCorrelation.$id.withValue("turn-b") { try await runtime.stage(named: "save", argumentsJSON: #"{"text":"b"}"#) }
        }
        // Decided from a third request: its own client and turn must not be written.
        try await ReceiptClient.$name.withValue("other") {
            try await ReceiptCorrelation.$id.withValue("turn-c") {
                try await runtime.deny(first.id)
                try await runtime.approve(second.id)
            }
        }
        let written = await runtime.receipts().map { "\($0.client ?? "-") \($0.correlation?.id ?? "-") \($0.decision.rawValue)" }
        #expect(written.contains("codex turn-a denied"))
        #expect(written.contains("claude-code turn-b approved"))
        #expect(!written.contains { $0.hasPrefix("other") || $0.contains("turn-c") }, "\(written)")
    }

    @Test func coreAndMCPSourcesDoNotImportFoundationModels() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Sources")
        var checked = 0
        for module in ["ErgonCore", "ErgonMCP"] {
            let folder = root.appending(path: module)
            let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "swift" }
            #expect(!files.isEmpty)
            for file in files {
                let text = try String(contentsOf: file, encoding: .utf8)
                let imports = text.split(separator: "\n").filter {
                    $0.contains(/^\s*(@_exported\s+|@preconcurrency\s+)?import\s+(\w+\s+)?FoundationModels\b/)
                }
                #expect(imports.isEmpty, "\(module)/\(file.lastPathComponent)")
                checked += 1
            }
        }
        #expect(checked > 5)
    }

    @Test func readsRunAndLeaveAnAutoReadReceipt() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let runtime = try ActionRuntime(actions: actions(Shelf()), receiptsURL: log)
        let output = try await runtime.invoke(named: "echo", argumentsJSON: #"{"text":"hi"}"#)
        #expect(output == "hi")
        let receipt = try #require(await runtime.receipts().last)
        #expect(receipt.decision == .autoRead && receipt.outcome == .success("hi") && receipt.intent.isEmpty)
        await #expect(throws: ActionRuntime.InvocationError.notARead("save")) {
            try await runtime.invoke(named: "save", argumentsJSON: #"{"text":"x"}"#)
        }
        await #expect(throws: ActionRuntime.InvocationError.unknownAction("nope")) {
            try await runtime.invoke(named: "nope", argumentsJSON: "{}")
        }
    }

    @Test func writesRunOnlyAfterApprovalAndNeverTwice() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let shelf = Shelf()
        let runtime = try ActionRuntime(actions: actions(shelf), receiptsURL: log)

        let denied = try await runtime.stage(named: "save", argumentsJSON: #"{"text":"draft"}"#)
        #expect(denied.preview.detail == "draft" && shelf.saved.isEmpty && runtime.pendingApprovals == [denied])
        #expect(try await runtime.deny(denied.id).outcome == .denied)
        #expect(shelf.saved.isEmpty && runtime.pendingApprovals.isEmpty)

        let approval = try await runtime.stage(named: "save", argumentsJSON: #"{"text":"draft"}"#)
        // Same key as the model engine derives for an invokeTool call.
        #expect(approval.idempotencyKey == denied.idempotencyKey)
        let receipt = try await runtime.approve(approval.id)
        #expect(receipt.outcome == .success("Saved draft") && shelf.saved == ["draft"])
        await #expect(throws: ErgonError.unknownApproval) { try await runtime.approve(approval.id) }

        await #expect(throws: ActionRuntime.InvocationError.alreadyCompleted("save")) {
            try await runtime.stage(named: "save", argumentsJSON: #"{"text":"draft"}"#)
        }
        #expect(shelf.saved == ["draft"] && runtime.pendingApprovals.isEmpty)
        #expect(await runtime.receipts().last?.decision == .denied)
    }

    @Test func anInterruptedWriteIsNotOfferedAgain() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = IdempotencyKey.derive(intent: "", toolName: "save", argumentsJSON: #"{"text":"draft"}"#)
        do {
            let store = try ReceiptStore(url: log)
            _ = try await store.reserve(intent: "", toolName: "save", argumentsJSON: #"{"text":"draft"}"#, idempotencyKey: key)
        }
        let shelf = Shelf()
        // The first store lets go of the file when it is deallocated, which under load can be a
        // moment after its scope ends.
        var opened: ActionRuntime?
        for _ in 0..<200 where opened == nil {
            do { opened = try ActionRuntime(actions: actions(shelf), receiptsURL: log) } catch ErgonError.receiptLogInUse {
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        let runtime = try #require(opened, "the receipt log stayed in use")
        await #expect(throws: ActionRuntime.InvocationError.unresolved("save")) {
            try await runtime.stage(named: "save", argumentsJSON: #"{"text":"draft"}"#)
        }
        #expect(shelf.saved.isEmpty && runtime.pendingApprovals.isEmpty)
    }

    @Test func configurationIsCheckedBeforeAnythingRuns() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let echo = DynamicTool.read("echo", description: "Echo") { "x" }
        #expect(throws: ActionRuntime.ConfigurationError.duplicateAction("echo")) {
            try ActionRuntime.describe([echo, echo])
        }
        let undoable = DynamicTool(
            name: "undoable", description: "", arguments: [], effect: .reversible, run: { _ in "" }, undo: { _ in "" })
        #expect(throws: ActionRuntime.ConfigurationError.unsupportedEffect("undoable")) {
            try ActionRuntime(actions: [echo, undoable], receiptsURL: log)
        }
        let inverted = DynamicTool(
            name: "bad", description: "",
            arguments: [SchemaProperty(name: "n", description: "", schema: .integer(minimum: 2, maximum: 1))],
            effect: .read, run: { _ in "" })
        #expect(throws: ActionRuntime.ConfigurationError.invalidSchema("bad")) { try ActionRuntime.describe([inverted]) }
    }

    @Test func aRunningServerRefusesActionsItDidNotExpose() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let shelf = Shelf()
        let secret = DynamicTool.read("secret", description: "Registered but not exposed") { "private data" }
        let server = try MCPServer(actions: actions(shelf) + [secret], exposing: ["echo"], receiptsURL: log)
        let meta =
            #""_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}"#
        for name in ["secret", "save", "unknown"] {
            let reply = try #require(
                await server.handle(
                    #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{\#(meta),"name":"\#(name)","arguments":{"text":"x"}}}"#
                ))
            #expect(reply.contains(#""code":-32602"#) && !reply.contains("private data"), "\(name)")
        }
        let list = try #require(
            await server.handle(#"{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{\#(meta)}}"#))
        #expect(list.contains("echo") && !list.contains("secret") && !list.contains("save"))
        #expect(shelf.saved.isEmpty)
        let written = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        #expect(written.isEmpty)
    }

    @Test func nestedSchemasRenderAsDefinitions() {
        let inner = ErgonSchema.object(name: "inner", properties: [
            SchemaProperty(name: "x", description: "X", schema: .integer(minimum: nil, maximum: nil)),
        ])
        let schema = ErgonSchema.object(name: "outer", properties: [
            SchemaProperty(name: "items", description: "I", schema: .array(of: inner)),
            SchemaProperty(name: "flag", description: "F", schema: .boolean, isOptional: true),
        ])
        guard case .object(let root) = schema.jsonSchema, case .object(let defs) = root["$defs"] else {
            Issue.record("missing definitions")
            return
        }
        #expect(root["required"] == .array([.string("items")]))
        #expect(root["x-order"] == .array([.string("items"), .string("flag")]))
        #expect(defs["inner"] != nil && root["additionalProperties"] == .bool(false))
    }
}
