import Foundation
import Testing

@testable import Ergon

@MainActor
struct LocalWorkflowTests {
    @available(macOS 26.0, iOS 26.1, *)
    @Test func invalidSelectionFailsBeforeOpeningTheReceiptLog() {
        let url = temporaryLogURL()
        let source = Toolset(name: "source", description: "", tools: [SpyReadTool()])
        let duplicate = Toolset(name: "other", description: "", tools: [SpyReadTool()])
        for selection in [[], ["1", "2", "3", "4", "5", "6"]] {
            #expect(throws: ErgonError.self) {
                try Ergon.localWorkflow(toolsets: [source], allowing: selection, receiptsURL: url)
            }
        }
        #expect(throws: CapabilityCatalog.CatalogError.unknownTool("missing")) {
            try Ergon.localWorkflow(toolsets: [source], allowing: ["spyRead", "missing"], receiptsURL: url)
        }
        #expect(throws: CapabilityCatalog.CatalogError.duplicateTool("spyRead")) {
            try Ergon.localWorkflow(toolsets: [source], allowing: ["spyRead", "spyRead"], receiptsURL: url)
        }
        #expect(throws: CapabilityCatalog.CatalogError.duplicateTool("spyRead")) {
            try Ergon.localWorkflow(toolsets: [source, duplicate], allowing: ["spyRead"], receiptsURL: url)
        }
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @available(macOS 26.0, iOS 26.1, *)
    @Test func crossDomainCallsRetainGatesAndExcludeUnselectedTools() async throws {
        let url = temporaryLogURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let read = DynamicTool(
            name: "nextMeeting", description: "Find the next meeting.", arguments: [], effect: .read,
            run: { _ in "Design review" })
        let excluded = DynamicTool(
            name: "privateMeeting", description: "Read a restricted meeting.", arguments: [], effect: .read,
            run: { _ in "Private meeting" })
        let write = SpyReversibleTool()
        let delete = SpyConsequentialTool()
        let hidden = SpyReadTool()
        let engine = try Ergon.localWorkflow(
            toolsets: [
                Toolset(name: "calendar", description: "", tools: [hidden], dynamicTools: [read, excluded]),
                Toolset(name: "notes", description: "", tools: [write, delete]),
            ],
            allowing: [read.name, write.name, delete.name],
            receiptsURL: url)
        #expect(Set(engine.backendTools.map(\.name)) == [read.name, write.name, delete.name])
        _ = try await engine.invokeTool(named: hidden.name, argumentsJSON: #"{"value":"private"}"#)
        #expect(hidden.executions.withLock { $0 } == 0)

        // Supply the model's calls deterministically to check the execution boundary offline.
        let meeting = try await engine.invokeTool(named: read.name, argumentsJSON: "{}")
        let arguments = ToolArguments(["value": .string(meeting)]).jsonString
        let output = try await engine.invokeTool(named: write.name, argumentsJSON: arguments)
        #expect(output == "did Design review")
        #expect(write.executionCount == 1)
        _ = try await engine.invokeTool(named: delete.name, argumentsJSON: arguments)
        let pending = try #require(engine.pendingApprovals.first)
        #expect(pending.preview.detail == "Design review")
        try await engine.deny(pending.id)
        #expect(delete.executionCount == 0)
        let action = try #require(engine.undoable.first)
        try await engine.undo(action.id)
        #expect(write.undoCount == 1)
    }
}
