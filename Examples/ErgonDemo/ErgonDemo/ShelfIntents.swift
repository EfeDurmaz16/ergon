import AppIntents
import Ergon
import Foundation

struct ErgonSearchBooksIntent: AppIntent {
    static let title: LocalizedStringResource = "Search Books"
    @Parameter(title: "Query") var inputQuery: String

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let arguments = ToolArguments(["query": .string(inputQuery)])
        let raw = try await ErgonIntentHost.invoke("searchBooks", arguments: arguments)
        return .result(value: raw)
    }
}
