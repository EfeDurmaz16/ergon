import ErgonCore
import ErgonMCP
import Foundation
import Testing

@MainActor
struct DuplicateWindowTests {
    private let log = FileManager.default.temporaryDirectory.appending(path: "ergon-window-\(UUID())/log.jsonl")

    private final class Clock: @unchecked Sendable {
        var offset: TimeInterval = 0
        var now: Date { Date().addingTimeInterval(offset) }
    }

    @MainActor private final class Counter: @unchecked Sendable { var runs = 0 }

    private func write(_ counter: Counter, strict: Bool) -> DynamicTool {
        let tool = DynamicTool(
            name: "clear", description: "Clear the history", arguments: [], effect: .irreversible,
            run: { _ in await MainActor.run { counter.runs += 1 }; return "cleared" })
        return strict ? tool.exactlyOnce() : tool
    }

    private func runOnce(_ runtime: ActionRuntime) async throws {
        let approval = try await runtime.stage(named: "clear", argumentsJSON: "{}")
        try await runtime.approve(approval.id)
    }

    @Test func theSameWriteRunsAgainAfterTheWindow() async throws {
        defer { try? FileManager.default.removeItem(at: log.deletingLastPathComponent()) }
        let clock = Clock()
        let counter = Counter()
        let runtime = try ActionRuntime(actions: [write(counter, strict: false)], receiptsURL: log, now: { clock.now })
        try await runOnce(runtime)
        // A retry inside the window is a duplicate: never offered, never run.
        clock.offset = 9 * 60
        await #expect(throws: ActionRuntime.InvocationError.alreadyCompleted("clear")) {
            try await runtime.stage(named: "clear", argumentsJSON: "{}")
        }
        clock.offset = DynamicTool.DuplicatePolicy.defaultWindow + 1
        try await runOnce(runtime)
        #expect(counter.runs == 2)
    }

    @Test func anExactlyOnceWriteNeverRunsTwice() async throws {
        defer { try? FileManager.default.removeItem(at: log.deletingLastPathComponent()) }
        let clock = Clock()
        let counter = Counter()
        let runtime = try ActionRuntime(actions: [write(counter, strict: true)], receiptsURL: log, now: { clock.now })
        try await runOnce(runtime)
        clock.offset = 30 * 24 * 3600
        await #expect(throws: ActionRuntime.InvocationError.alreadyCompleted("clear")) {
            try await runtime.stage(named: "clear", argumentsJSON: "{}")
        }
        #expect(counter.runs == 1)
    }

    @Test func aRaceInsideTheWindowStillRunsOnce() async throws {
        defer { try? FileManager.default.removeItem(at: log.deletingLastPathComponent()) }
        let counter = Counter()
        let runtime = try ActionRuntime(actions: [write(counter, strict: false)], receiptsURL: log)
        let first = try await runtime.stage(named: "clear", argumentsJSON: "{}")
        let second = try await runtime.stage(named: "clear", argumentsJSON: "{}")
        try await runtime.approve(first.id)
        let again = try await runtime.approve(second.id)
        #expect(counter.runs == 1)
        #expect(again.decision == .approved)
    }
}
