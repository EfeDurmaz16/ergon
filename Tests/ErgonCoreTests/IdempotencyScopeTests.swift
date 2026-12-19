import ErgonCore
import Foundation
import Testing

/// A write pinned to app state: the same call on the same state is a duplicate, and on other
/// state it is a new write.
@MainActor
struct IdempotencyScopeTests {
    private let log = FileManager.default.temporaryDirectory.appending(path: "ergon-scope-\(UUID())/log.jsonl")

    @MainActor private final class World: @unchecked Sendable {
        var revision = "r1"
        var runs = 0
    }

    @Test func theScopeSeparatesTheSameCallOnDifferentState() async throws {
        defer { try? FileManager.default.removeItem(at: log.deletingLastPathComponent()) }
        let world = World()
        let tool = DynamicTool(
            name: "dedupe", description: "Remove duplicate lines", arguments: [], effect: .irreversible,
            outputSchema: .object(["type": .string("string")]),
            prepare: { _ in
                var call = DynamicTool.Call(
                    preview: { ActionPreview(title: "dedupe", detail: "") },
                    execute: { await MainActor.run { world.runs += 1 }; return "done" })
                call.idempotencyScope = MainActor.assumeIsolated { world.revision }
                return call
            })
        let runtime = try ActionRuntime(actions: [tool], receiptsURL: log, content: .digests)
        try await runtime.approve(try await runtime.stage(named: "dedupe", argumentsJSON: "{}").id)
        await #expect(throws: ActionRuntime.InvocationError.alreadyCompleted("dedupe")) {
            try await runtime.stage(named: "dedupe", argumentsJSON: "{}")
        }
        world.revision = "r2"
        try await runtime.approve(try await runtime.stage(named: "dedupe", argumentsJSON: "{}").id)
        #expect(world.runs == 2)
    }
}
