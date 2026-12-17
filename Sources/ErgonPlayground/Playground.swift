import Ergon
import ErgonPlaygroundKit
import ErgonTools
import Foundation

@available(macOS 26.0, iOS 26.1, *)
@main
@MainActor
struct Playground {
    static let usage = """
        swift run ErgonPlayground capabilities [--json]
        swift run ErgonPlayground demo
        swift run ErgonPlayground ask "Find my next meeting, save it in a note and remind me 30 minutes before."
        swift run ErgonPlayground ask --note-only "Find my next meeting and save it in a note."
        """

    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        do {
            if args.isEmpty || args == ["--help"] {
                print(usage)
            } else if args == ["capabilities"] || args == ["capabilities", "--json"] {
                try list(json: args.contains("--json"))
            } else if args == ["demo"] {
                try await run(prompt: nil, noteOnly: false)
            } else if args.first == "ask" {
                let noteOnly = args.dropFirst().first == "--note-only"
                let prompt = args.dropFirst(noteOnly ? 2 : 1).joined(separator: " ")
                guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw ErgonError.generation(usage)
                }
                try await run(prompt: prompt, noteOnly: noteOnly)
            } else {
                throw ErgonError.generation(usage)
            }
        } catch {
            FileHandle.standardError.write(Data("Playground failed. \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    static func list(json: Bool) throws {
        let sets = PlaygroundWorkspace().toolsets
        let available = sets.flatMap(\.dynamicTools).reduce(into: [String: Capability.Metadata]()) {
            $0[$1.name] = .init(availability: .available)
        }
        let sample = try CapabilityCatalog(toolsets: sets, metadata: available)
        let builtins = try ErgonToolkit.capabilityCatalog()
        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(["builtins": builtins.capabilities, "sample": sample.capabilities])
            print(String(decoding: data, as: UTF8.self))
            return
        }
        for (title, catalog) in [("Built-ins (inspection only)", builtins), ("Sample app (in memory)", sample)] {
            print("\(title) · \(catalog.capabilities.count) tools")
            for item in catalog.capabilities {
                let permissions = item.permissions.isEmpty ? "" : " · " + item.permissions.joined(separator: ", ")
                print("  \(item.domain).\(item.name) · \(item.effect) · \(item.availability)\(permissions)")
            }
        }
    }

    static func run(prompt: String?, noteOnly: Bool) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "ergon-sample-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = PlaygroundWorkspace()
        let names = ["getNextMeeting", "saveNote"] + (noteOnly ? [] : ["createReminder"])
        let engine = try Ergon.localWorkflow(
            toolsets: app.toolsets, allowing: names,
            instructions: """
                Call getNextMeeting first. For each requested write, copy the entire result verbatim into text.
                Never translate the meeting title or change its time. Use createReminder only if requested and available.
                """,
            receiptsURL: directory.appending(path: "receipts.jsonl"))
        if let prompt {
            print("On-device model · synthetic workspace")
            for try await event in engine.run(prompt) {
                if case .reply(let text) = event { print("Model reply: \(text)") }
            }
        } else {
            print("Scripted tool calls · synthetic workspace · no model")
            let meeting = try await engine.invokeTool(named: "getNextMeeting", argumentsJSON: "{}")
            let note = ToolArguments(["text": .string(meeting)])
            let reminder = ToolArguments(["text": .string(meeting), "minutesBefore": .number(30)])
            _ = try await engine.invokeTool(named: "saveNote", argumentsJSON: note.jsonString)
            _ = try await engine.invokeTool(named: "createReminder", argumentsJSON: reminder.jsonString)
        }

        // The model reply alone cannot prove that the tools ran.
        for receipt in await engine.receipts() where receipt.outcome != .pending {
            print("\(receipt.toolName) · \(receipt.outcome)")
        }
        let note = await app.note
        let reminder = await app.reminder
        if let note { print("Note · \(note)") }
        if let reminder { print("Reminder · \(reminder)") }
        let expected = noteOnly ? nil : "09:30 for \(PlaygroundWorkspace.meeting)"
        for action in engine.undoable.reversed() {
            let receipt = try await engine.undo(action.id)
            guard case .success = receipt.outcome else { throw ErgonError.generation("Undo failed.") }
            print("Undo · \(action.toolName)")
        }
        guard await app.note == nil, await app.reminder == nil, engine.undoable.isEmpty else {
            throw ErgonError.generation("The workspace was not restored.")
        }
        guard note == PlaygroundWorkspace.meeting, reminder == expected else {
            throw ErgonError.generation("The requested sample workflow did not produce the expected state.")
        }
        print("Verified meeting details and undo.")
    }
}
