import Ergon
import Foundation
import Synchronization
import Testing

@MainActor
struct SwiftActionsTests {
    private let log = temporaryLogURL()

    @available(macOS 26.0, iOS 26.1, *)
    @Test func infersInputAndOutputWithoutCallingHandlers() async throws {
        defer { try? FileManager.default.removeItem(at: log.deletingLastPathComponent()) }
        let calls = Mutex(0)
        let tools: [DynamicTool] = [
            .read("available", description: "Check stock.") { true },
            .read("lookup", description: "Search books.", argument: "query") { (query: String) in
                calls.withLock { $0 += 1 }
                return [query, "Swift"]
            },
            .read("discount", description: "Compute discount.", arguments: ("price", "member")) {
                (price: Double, member: Bool) in member ? price / 2 : price
            },
            DynamicTool(name: "legacy", description: "", arguments: [], effect: .read, run: { _ in "" }),
        ]
        let set = Toolset(name: "store", description: "", dynamicTools: tools)
        let catalog = try CapabilityCatalog(toolsets: [set])
        #expect(catalog["available"]?.outputSchema == .object(["type": .string("boolean")]))
        #expect(catalog["discount"]?.outputSchema == .object(["type": .string("number")]))
        #expect(catalog["legacy"]?.outputSchema == nil)
        let lookup = try #require(catalog["lookup"])
        #expect(lookup.outputSchema == JSONValue(jsonString: #"{"type":"array","items":{"type":"string"}}"#))
        #expect(ToolArguments(jsonString: lookup.inputSchema.jsonString)["required"] == .array([.string("query")]))
        #expect(
            try JSONDecoder().decode([Capability].self, from: JSONEncoder().encode(catalog.capabilities))
                == catalog.capabilities)
        #expect(calls.withLock { $0 } == 0)

        let engine = try Ergon(tools: [], dynamicTools: tools, receiptsURL: log)
        let result = try await engine.invokeTool(named: "lookup", argumentsJSON: #"{"query":"İzmir"}"#)
        #expect(JSONValue(jsonString: result) == .array([.string("İzmir"), .string("Swift")]))
        #expect(calls.withLock { $0 } == 1)
        let amount = try await engine.invokeTool(named: "discount", argumentsJSON: #"{"member":true,"price":15}"#)
        #expect(amount == "7.5")
        #expect(try await engine.invokeTool(named: "available", argumentsJSON: "{}") == "true")
        #expect(await engine.receipts().map(\.decision) == [.autoRead, .autoRead, .autoRead])
    }

    @available(macOS 26.0, iOS 26.1, *)
    @Test func customStringOutputsHaveNoExtraJSONQuotes() async throws {
        defer { try? FileManager.default.removeItem(at: log.deletingLastPathComponent()) }
        enum Status: String, ActionOutput {
            case ready
            static var actionOutputSchema: JSONValue { String.actionOutputSchema }
        }
        let tool = DynamicTool.read("status", description: "Read status.") { Status.ready }
        let engine = try Ergon(tools: [], dynamicTools: [tool], receiptsURL: log)
        #expect(try await engine.invokeTool(named: "status", argumentsJSON: "{}") == "ready")
    }

    @available(macOS 26.0, iOS 26.1, *)
    @Test func duplicateNamesCannotAliasTwoInputsEvenWithoutTheCatalog() throws {
        defer { try? FileManager.default.removeItem(at: log.deletingLastPathComponent()) }
        let read = DynamicTool.read("join", description: "", arguments: ("a", "a")) { (a: String, b: String) in a + b }
        #expect(throws: CapabilityCatalog.CatalogError.invalidSchema("join")) {
            try Ergon(tools: [], dynamicTools: [read], receiptsURL: log)
        }
    }

    @available(macOS 26.0, iOS 26.1, *)
    @Test func rejectsBadFieldsBeforePreviewOrExecution() async throws {
        defer { try? FileManager.default.removeItem(at: log.deletingLastPathComponent()) }
        let change = DynamicTool.approvalRequired(
            "setCount", description: "Set stock.", argument: "count",
            preview: { (value: Int) in
                Issue.record("Unexpected preview")
                return ActionPreview(title: "", detail: String(value))
            },
            run: { _ in
                Issue.record("Unexpected call")
                return true
            })
        let noArgs = DynamicTool.read("status", description: "Check status.") {
            Issue.record("Unexpected read")
            return ""
        }
        let engine = try Ergon(tools: [], dynamicTools: [change, noArgs], receiptsURL: log)
        for input in [
            "{}", #"{"other":1}"#, #"{"count":1,"extra":false}"#, #"{"count":1.5}"#, #"{"count":true}"#,
            #"{"count":"1"}"#, #"{"count":null}"#, #"{"count":9007199254740993}"#,
        ] {
            await #expect(throws: (any Error).self) {
                try await engine.invokeTool(named: "setCount", argumentsJSON: input)
            }
        }
        for input in ["[]", #"{"other":1}"#] {
            await #expect(throws: (any Error).self) {
                try await engine.invokeTool(named: "status", argumentsJSON: input)
            }
        }
        #expect(engine.pendingApprovals.isEmpty)
        #expect(await engine.receipts().isEmpty)
    }

    @available(macOS 26.0, iOS 26.1, *)
    @Test func previewAndExecutionUseTheSameValuesOnlyAfterApproval() async throws {
        defer { try? FileManager.default.removeItem(at: log.deletingLastPathComponent()) }
        let changes = Mutex([String]())
        let change = DynamicTool.approvalRequired(
            "addStock", description: "Add copies.", arguments: ("title", "copies"),
            preview: { (title: String, copies: Int) in ActionPreview(title: title, detail: String(copies)) },
            run: { title, copies in
                changes.withLock { $0.append("\(title):\(copies)") }
                return title
            })
        let engine = try Ergon(tools: [], dynamicTools: [change], receiptsURL: log)
        let input = #"{"title":"Dune","copies":3}"#
        _ = try await engine.invokeTool(named: "addStock", argumentsJSON: input)
        let denied = try #require(engine.pendingApprovals.first)
        #expect(denied.preview == ActionPreview(title: "Dune", detail: "3"))
        try await engine.deny(denied.id)
        _ = try await engine.invokeTool(named: "addStock", argumentsJSON: input)
        let staged = try #require(engine.pendingApprovals.first)
        #expect(changes.withLock { $0.isEmpty })
        let receipt = try await engine.approve(staged.id)
        #expect(receipt.outcome == .success("Dune"))
        #expect(changes.withLock { $0 } == ["Dune:3"])
    }

    @available(macOS 26.0, iOS 26.1, *)
    @Test func invalidOutputAfterSuccessCannotEnableAnotherWrite() async throws {
        defer { try? FileManager.default.removeItem(at: log.deletingLastPathComponent()) }
        let calls = Mutex(0)
        let change = DynamicTool.approvalRequired(
            "save", description: "Save.", preview: { ActionPreview(title: "Save", detail: "") },
            run: {
                calls.withLock { $0 += 1 }
                return Double.nan
            })
        let engine = try Ergon(tools: [], dynamicTools: [change], receiptsURL: log)
        for _ in 0..<2 {
            _ = try await engine.invokeTool(named: "save", argumentsJSON: "{}")
            let action = try #require(engine.pendingApprovals.first)
            let receipt = try await engine.approve(action.id)
            #expect(receipt.outcome == .success("Action completed. Result encoding failed."))
        }
        #expect(calls.withLock { $0 } == 1)
    }
}
