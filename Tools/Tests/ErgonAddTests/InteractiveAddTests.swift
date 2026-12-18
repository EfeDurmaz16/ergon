import Foundation
import Testing
@testable import ErgonAdd
@testable import ErgonScan

/// Four bindable free functions (no receiver needed), then two that are not bindable.
private let pickerSwift = """
import Foundation

enum Mode: String { case fast, careful }

func countNotes(in folder: String) -> Int { 0 }

func search(_ query: String, limit: Int, exact: Bool, ratio: Double, tags: [String], mode: Mode) -> [String] { [] }

func saveNote(_ text: String) {
    UserDefaults.standard.set(text, forKey: "note")
}

func entries(since date: Date) -> Int { 0 }

func runLater(_ block: () -> Void) -> Int { 0 }

private func secret() -> Int { 0 }

"""

private let pickerCountID = "Sources/Notes/Notes.swift#countNotes(in:)"
private let pickerSearchID = "Sources/Notes/Notes.swift#search(_:limit:exact:ratio:tags:mode:)"
private let pickerSaveID = "Sources/Notes/Notes.swift#saveNote(_:)"
private let pickerEntriesID = "Sources/Notes/Notes.swift#entries(since:)"

private func pickerReport(_ text: String = pickerSwift) -> ScanReport {
    ErgonScanner.scan(sources: [SourceFile(path: "Sources/Notes/Notes.swift", text: text)])
}

private func existingAction(_ id: String, _ name: String) -> ErgonManifest.Action {
    ErgonManifest.Action(id: id, name: name, effect: .read, description: "Existing.", snapshot: "sha256:0")
}

/// Scripted answers in; prompts, written lines, and the screen a terminal would show out.
private final class Terminal {
    private var answers: [String]
    private(set) var prompts: [String] = []
    private(set) var lines: [String] = []
    private(set) var screen: [String] = []

    init(_ answers: [String]) { self.answers = answers }

    func run(_ report: ScanReport, existing: [ErgonManifest.Action] = []) -> InteractiveAdd.Outcome {
        InteractiveAdd.run(report: report, existing: existing, readLine: { prompt in
            prompts.append(prompt)
            guard !answers.isEmpty else {
                screen.append(prompt + "<end of input>")
                return nil
            }
            let answer = answers.removeFirst()
            screen.append(prompt + answer)
            return answer
        }, write: { line in
            lines.append(line)
            screen.append(line)
        })
    }
}

@Suite struct InteractiveAddTests {
    @Test func twoPicksOneReadOneWriteTakeDefaultNames() {
        let terminal = Terminal(["1,3", "r", "", "w", ""])
        #expect(terminal.run(pickerReport()) == .selected([
            .init(candidateID: pickerCountID, name: "countNotes", effect: .read, suggestedArguments: #"{"folder":"example"}"#),
            .init(candidateID: pickerSaveID, name: "saveNote", effect: .write, suggestedArguments: #"{"text":"example"}"#),
        ]))
        #expect(terminal.prompts == [
            InteractiveAdd.selectionPrompt,
            "countNotes(in:): read or write? [r/w] ", "Tool name [countNotes]: ",
            "saveNote(_:): read or write? [r/w] ", "Tool name [saveNote]: ",
        ])
        #expect(terminal.lines.filter { $0 == InteractiveAdd.effectIntro }.count == 1)
        #expect(terminal.lines.suffix(3) == ["Selected:", "  countNotes (read)", "  saveNote (write, asks in the app)"])
    }

    @Test func rangesAndMixedSeparatorsPickInListOrder() {
        let terminal = Terminal(["4, 1 - 2", "r", "", "r", "", "r", ""])
        guard case let .selected(choices) = terminal.run(pickerReport()) else { Issue.record("not selected"); return }
        #expect(choices.map(\.candidateID) == [pickerCountID, pickerSearchID, pickerEntriesID])
    }

    @Test func invalidSelectionAsksAgainThenCancelsAfterThree() {
        let terminal = Terminal(["x", "9", "3-1", "1"])
        #expect(terminal.run(pickerReport()) == .cancelled("No valid selection after 3 tries. Nothing was added."))
        #expect(terminal.prompts == Array(repeating: InteractiveAdd.selectionPrompt, count: 3))
        #expect(terminal.lines.suffix(3) == [
            "x is not a number or a range. Type numbers from the list, such as 1,3 or 2-4.",
            "9 is not in the list. Choose from 1 to 4.",
            "3-1 runs backwards. Write it as 1-3.",
        ])
    }

    @Test func emptySelectionCancels() {
        let terminal = Terminal(["", "1"])
        #expect(terminal.run(pickerReport()) == .cancelled("Nothing selected."))
        #expect(terminal.prompts == [InteractiveAdd.selectionPrompt])
    }

    @Test func endOfInputMidwayCancelsWithNothingSelected() {
        let terminal = Terminal(["1,2", "r", ""])
        #expect(terminal.run(pickerReport()) == .cancelled(InteractiveAdd.endOfInput))
        #expect(terminal.prompts.last == "search(_:limit:exact:ratio:tags:mode:): read or write? [r/w] ")
        #expect(!terminal.lines.contains("Selected:"))
    }

    @Test func hintedReadAnsweredWithRIsNotAcceptedUntilReadIsTyped() {
        let terminal = Terminal(["3", "r", "r", "w", ""])
        #expect(terminal.run(pickerReport()) == .selected([
            .init(candidateID: pickerSaveID, name: "saveNote", effect: .write, suggestedArguments: #"{"text":"example"}"#),
        ]))
        #expect(terminal.lines.contains("The scan found signs that saveNote(_:) changes something:"))
        #expect(terminal.lines.contains("  userDefaultsWrite: UserDefaults.standard.set (line 10)"))
        #expect(terminal.lines.contains("Not added as a read. Choose again."))
        #expect(terminal.prompts.filter { $0 == "saveNote(_:): read or write? [r/w] " }.count == 2)
    }

    @Test func hintedReadIsAcceptedWhenReadIsTyped() {
        let terminal = Terminal(["3", "r", "read", ""])
        #expect(terminal.run(pickerReport()) == .selected([
            .init(candidateID: pickerSaveID, name: "saveNote", effect: .read, suggestedArguments: #"{"text":"example"}"#),
        ]))
    }

    @Test func alreadySelectedCandidateIsMarkedAndCannotBePicked() {
        let terminal = Terminal(["4", "1", "r", ""])
        let outcome = terminal.run(pickerReport(), existing: [existingAction(pickerCountID, "countNotes")])
        let row = terminal.lines.first { $0.contains("countNotes(in:)") }
        #expect(row?.hasPrefix("  -  countNotes(in:)") == true)
        #expect(row?.hasSuffix("  selected") == true)
        #expect(terminal.lines.contains("4 is not in the list. Choose from 1 to 3."))
        #expect(outcome == .selected([
            .init(candidateID: pickerSearchID, name: "search", effect: .read,
                  suggestedArguments: #"{"exact":true,"limit":1,"mode":"fast","query":"example","ratio":1.5,"tags":["example"]}"#),
        ]))
    }

    @Test func listShowsBindableCandidatesOnlyAndCountsTheRest() {
        let terminal = Terminal([""])
        _ = terminal.run(pickerReport())
        #expect(terminal.lines.count == 6)
        #expect(terminal.lines.first == "Candidates that can become tools:")
        #expect(!terminal.lines.contains { $0.contains("runLater") || $0.contains("secret") })
        #expect(terminal.lines.last == "2 candidates are not bindable; `ergon scan` shows why.")
        let save = terminal.lines.first { $0.contains("saveNote(_:)") } ?? ""
        #expect(save.hasPrefix("  3  saveNote(_:)"))
        #expect(save.contains("  function  "))
        #expect(save.contains("(text: string) -> void"))
        #expect(save.hasSuffix("  hints: nameSuggestsWrite, userDefaultsWrite, returnsNothing"))
    }

    @Test func noBindableCandidateCancelsAndPointsToScan() {
        let terminal = Terminal(["1"])
        let outcome = terminal.run(pickerReport("private func a() -> Int { 0 }\nfunc b(_ f: () -> Void) -> Int { 0 }\n"))
        #expect(outcome == .cancelled("None of the 2 candidates can become a tool yet. Run `ergon scan` to see why."))
        #expect(terminal.prompts.isEmpty)
        #expect(terminal.lines.isEmpty)
    }

    @Test func takenOrInvalidNameAsksAgain() {
        let terminal = Terminal(["1,2", "r", "", "r", "countNotes", "bad name", "findNotes"])
        let outcome = terminal.run(pickerReport(), existing: [existingAction("Sources/Other.swift#Other.search(_:)", "search")])
        guard case let .selected(choices) = outcome else { Issue.record("not selected: \(outcome)"); return }
        #expect(choices.map(\.name) == ["countNotes", "findNotes"])
        #expect(terminal.lines.contains(
            "No default name for search(_:limit:exact:ratio:tags:mode:): search is already the name of a tool in ergon.json (Other.search(_:))."))
        #expect(terminal.prompts.suffix(3) == ["Tool name: ", "Tool name: ", "Tool name: "])
        #expect(terminal.lines.contains("countNotes is already the name you gave countNotes(in:)."))
        #expect(terminal.lines.contains(
            "bad name is not a valid tool name. Start with a letter and use only letters, digits, and _ (at most 64)."))
    }

    @Test func suggestedArgumentsForSimpleAndComplexSignatures() throws {
        let candidates = pickerReport().candidates
        let search = try #require(candidates.first { $0.id == pickerSearchID })
        let entries = try #require(candidates.first { $0.id == pickerEntriesID })
        #expect(InteractiveAdd.suggestedArguments(for: search)
            == #"{"exact":true,"limit":1,"mode":"fast","query":"example","ratio":1.5,"tags":["example"]}"#)
        #expect(InteractiveAdd.suggestedArguments(for: entries) == nil)
    }

    @Test func controlCharactersInScannedTextAreNotEchoed() throws {
        var report = pickerReport()
        let index = try #require(report.candidates.firstIndex { $0.id == pickerCountID })
        let hostileID = "Sources/Notes/Notes.swift#count\u{1B}[2J\u{07}Notes\u{202E}(in:)"
        report.candidates[index].id = hostileID
        report.candidates[index].signature.name = "count\u{1B}[2JNotes"
        report.candidates[index].effectHints = [EffectHint(code: .network, evidence: "URLSession\u{1B}]0;title\u{07}.data", line: 3)]
        let terminal = Terminal(["1", "r", "read", "countNotes"])
        let outcome = terminal.run(report)
        #expect(outcome == .selected([
            .init(candidateID: hostileID, name: "countNotes", effect: .read, suggestedArguments: #"{"folder":"example"}"#),
        ]))
        let unsafe = terminal.screen.filter { line in
            line.unicodeScalars.contains { [.control, .format].contains($0.properties.generalCategory) }
        }
        #expect(unsafe.isEmpty)
        #expect(terminal.screen.contains { $0.contains("count[2JNotes(in:)") })
        #expect(terminal.screen.contains("  network: URLSession]0;title.data (line 3)"))
    }

    @Test func defaultNameMatchesWorkspaceDefaultName() throws {
        let intentSwift = """
        import AppIntents

        struct AddNoteIntent: AppIntent {
            static let title: LocalizedStringResource = "Add Note"
            @Parameter(title: "Text") var text: String
            func perform() async throws -> some IntentResult & ReturnsValue<String> { .result(value: text) }
        }

        """
        let report = ErgonScanner.scan(sources: [
            SourceFile(path: "Sources/Notes/Notes.swift", text: pickerSwift),
            SourceFile(path: "Sources/Notes/Intents.swift", text: intentSwift),
        ])
        #expect(report.candidates.contains { $0.kind == .appIntent })
        let workspace = try Workspace(root: FileManager.default.temporaryDirectory.path)
        for candidate in report.candidates {
            #expect(InteractiveAdd.defaultToolName(candidate) == workspace.defaultName(candidate))
        }
    }
}
