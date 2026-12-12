import AppIntents
import Ergon
import ErgonTools
import Foundation

/// Each invocation binds its own input. Receipts contain an empty argument
/// object and the resulting count, never the text the user supplied.
private func textTools(for text: String) -> Toolset {
    let count = DynamicTool(
        name: "countWords", description: "Count whitespace-separated words in the supplied text.",
        arguments: [], effect: .read,
        run: { _ in String(text.split(whereSeparator: \.isWhitespace).count) })
    return Toolset(name: "text", description: "Shortcuts text input", dynamicTools: [count])
}

/// Discovery describes the same tool without binding any user input.
private func shortcutCatalog() throws -> CapabilityCatalog {
    let books = Shelf.toolsets().compactMap { $0.selecting(["searchBooks"]) }
    return try CapabilityCatalog(toolsets: ErgonToolkit.allToolsets() + [textTools(for: "")] + books)
}

struct ErgonDomainOptions: DynamicOptionsProvider {
    func results() async throws -> [String] {
        try Set(shortcutCatalog().capabilities.map(\.domain)).sorted()
    }
}

struct ListErgonActionsIntent: AppIntent {
    static let title: LocalizedStringResource = "List Ergon Actions"
    static let description = IntentDescription(
        "Returns registered action names, optionally filtered by domain. No actions run or request access."
    )

    @Parameter(title: "Domain", optionsProvider: ErgonDomainOptions())
    var domain: String?

    func perform() async throws -> some IntentResult & ReturnsValue<[String]> & ProvidesDialog {
        let names = try shortcutCatalog().capabilities
            .filter { domain == nil || $0.domain == domain }
            .map { "\($0.domain).\($0.name)" }
            .sorted()
        let dialog: IntentDialog =
            switch names.count {
            case 0: "No matching actions."
            case 1: "Found one registered action."
            default: "Found \(names.count) registered actions."
            }
        return .result(value: names, dialog: dialog)
    }
}

struct CountWordsIntent: AppIntent {
    static let title: LocalizedStringResource = "Count Words"
    static let description = IntentDescription(
        "Count whitespace-separated words locally in up to 64 KiB of UTF-8 text."
    )

    @Parameter(title: "Text")
    var text: String

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        guard text.utf8.count <= 65_536 else {
            throw $text.needsValueError("Use at most 64 KiB of UTF-8 text.")
        }
        let directory = URL.temporaryDirectory.appending(path: "ergon-count-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = try Ergon.localWorkflow(
            toolsets: [textTools(for: text)], allowing: ["countWords"],
            receiptsURL: directory.appending(path: "reads.jsonl"))
        let output = try await engine.invokeTool(named: "countWords", argumentsJSON: "{}")
        guard let count = Int(output) else { throw ErgonError.generation("Could not count words.") }
        let dialog: IntentDialog = count == 1 ? "One word." : "\(count) words."
        return .result(value: count, dialog: dialog)
    }
}

struct ErgonAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ListErgonActionsIntent(),
            phrases: ["List actions in \(.applicationName)"],
            shortTitle: "List Actions",
            systemImageName: "list.bullet"
        )
        AppShortcut(
            intent: CountWordsIntent(),
            phrases: ["Count words with \(.applicationName)"],
            shortTitle: "Count Words",
            systemImageName: "text.word.spacing"
        )
    }
}
