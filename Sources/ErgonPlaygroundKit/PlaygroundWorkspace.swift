import Ergon
import Foundation

/// A fresh, in-memory sample app. No EventKit, local notes directory, or credentials.
public actor PlaygroundWorkspace {
    public static let meeting = "Design Review at 10:00"
    public private(set) var note: String?
    public private(set) var reminder: String?
    private var lastLookup: String?

    public init() {}

    private func lookup() -> String {
        lastLookup = Self.meeting
        return Self.meeting
    }

    /// The read alone, for hosts without a model, such as the MCP server.
    public nonisolated var readOnlyActions: [DynamicTool] {
        let lookup = DynamicTool(
            name: "getNextMeeting",
            description: "Find the next meeting in the sample calendar. Returns its title and time.",
            arguments: [], effect: .read,
            run: { _ in await self.lookup() })
        return [lookup]
    }

    @available(macOS 26.0, iOS 26.1, *)
    public nonisolated var readOnlyToolsets: [Toolset] {
        [Toolset(name: "calendar", description: "Sample meetings", dynamicTools: readOnlyActions)]
    }

    @available(macOS 26.0, iOS 26.1, *)
    public nonisolated var toolsets: [Toolset] {
        let text = SchemaProperty(
            name: "text", description: "The complete string returned by getNextMeeting, unchanged.",
            schema: .string(oneOf: []))
        let lead = SchemaProperty(
            name: "minutesBefore", description: "Number of minutes before the meeting to send the reminder.",
            schema: .integer(minimum: 1, maximum: 600))
        let note = DynamicTool(
            name: "saveNote", description: "Save the exact meeting text to an in-memory note.",
            arguments: [text], effect: .reversible,
            run: { try await self.updateNote($0, undo: false) },
            undo: { try await self.updateNote($0, undo: true) })
        let reminder = DynamicTool(
            name: "createReminder", description: "Store an in-memory reminder for the meeting.",
            arguments: [text, lead], effect: .reversible,
            run: { try await self.updateReminder($0, undo: false) },
            undo: { try await self.updateReminder($0, undo: true) })
        return readOnlyToolsets + [
            Toolset(name: "notes", description: "Sample notes", dynamicTools: [note]),
            Toolset(name: "reminders", description: "Sample reminders", dynamicTools: [reminder]),
        ]
    }

    // A model may guess a plausible meeting. Enforce the dependency inside the app.
    private func checkedText(_ arguments: ToolArguments) throws -> String {
        guard let lastLookup, arguments.string("text") == lastLookup else {
            throw ErgonError.generation("Call getNextMeeting first, then copy its exact result into text.")
        }
        return lastLookup
    }

    private func updateNote(_ arguments: ToolArguments, undo: Bool) throws -> String {
        let text = try checkedText(arguments)
        guard note == (undo ? text : nil) else { throw ErgonError.generation("Unexpected note contents.") }
        note = undo ? nil : text
        return undo ? "Removed note." : "Saved note."
    }

    private func updateReminder(_ arguments: ToolArguments, undo: Bool) throws -> String {
        let text = try checkedText(arguments)
        guard let lead = arguments.number("minutesBefore"), (1...600).contains(lead), lead.rounded() == lead else {
            throw ErgonError.generation("Enter a whole number of minutes from 1 to 600.")
        }
        let minutes = 10 * 60 - Int(lead)
        let time = String(format: "%02d:%02d", minutes / 60, minutes % 60)
        let value = "\(time) for \(text)"
        guard reminder == (undo ? value : nil) else { throw ErgonError.generation("Unexpected reminder contents.") }
        reminder = undo ? nil : value
        return undo ? "Removed reminder." : "Reminder set for \(time)."
    }
}
