import Ergon
import ErgonPlaygroundKit
import Foundation
import Testing

@MainActor
struct PlaygroundTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "ergon-lab-\(UUID())")
    private let app = PlaygroundWorkspace()

    @available(macOS 26.0, iOS 26.1, *)
    private func engine() throws -> Ergon {
        try Ergon.localWorkflow(
            toolsets: app.toolsets, allowing: ["getNextMeeting", "saveNote", "createReminder"],
            receiptsURL: directory.appending(path: "sample.jsonl"))
    }

    @available(macOS 26.0, iOS 26.1, *)
    @Test func meetingFlowsIntoTwoIndependentUndoableWrites() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let runtime = try engine()
        let meeting = try await runtime.invokeTool(named: "getNextMeeting", argumentsJSON: "{}")
        let text = JSONValue.string(meeting)
        _ = try await runtime.invokeTool(named: "saveNote", argumentsJSON: ToolArguments(["text": text]).jsonString)
        _ = try await runtime.invokeTool(
            named: "createReminder",
            argumentsJSON: ToolArguments(["text": text, "minutesBefore": .number(30)]).jsonString)
        #expect(await app.note == "Design Review at 10:00")
        #expect(await app.reminder == "09:30 for Design Review at 10:00")
        let note = try #require(runtime.undoable.first { $0.toolName == "saveNote" })
        _ = try await runtime.undo(note.id)
        #expect(await app.note == nil)
        #expect(await app.reminder != nil)
        let reminder = try #require(runtime.undoable.first { $0.toolName == "createReminder" })
        _ = try await runtime.undo(reminder.id)
        #expect(await app.reminder == nil)
        #expect(runtime.undoable.isEmpty)
    }

    @available(macOS 26.0, iOS 26.1, *)
    @Test func guessedMeetingAndInvalidLeadTimeCannotWrite() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let runtime = try engine()
        let text = JSONValue.string(PlaygroundWorkspace.meeting)
        _ = try await runtime.invokeTool(named: "saveNote", argumentsJSON: ToolArguments(["text": text]).jsonString)
        _ = try await runtime.invokeTool(named: "getNextMeeting", argumentsJSON: "{}")
        _ = try await runtime.invokeTool(named: "saveNote", argumentsJSON: #"{"text":"A different meeting"}"#)
        _ = try await runtime.invokeTool(
            named: "createReminder",
            argumentsJSON: ToolArguments(["text": text, "minutesBefore": .number(0.5)]).jsonString)
        #expect(await app.note == nil)
        #expect(await app.reminder == nil)
        #expect(runtime.undoable.isEmpty)
    }
}
