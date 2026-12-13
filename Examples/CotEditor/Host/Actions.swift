import Ergon
import Foundation
import LineEnding
import StringUtils

enum EditorActions {
    static let names = ["countWords", "inspectLineEndings"]
    static let limit = 65_536

    // An editor selection stays in the closure. A standalone MCP client supplies its own text.
    static func tools(selection: String? = nil) -> [Toolset] {
        func read(
            _ name: String, _ description: String, _ analyze: @Sendable @escaping (String) -> String
        ) -> DynamicTool {
            let input = SchemaProperty(
                name: "text", description: "UTF-8 text up to 64 KiB.", schema: .string(oneOf: []))
            return DynamicTool(
                name: name, description: description, arguments: selection == nil ? [input] : [], effect: .read,
                run: { args in
                    guard let text = selection ?? args.string("text"), text.utf8.count <= limit else {
                        throw ErgonError.generation("Expected up to 64 KiB of UTF-8 text.")
                    }
                    return analyze(text)
                })
        }

        let words = read("countWords", "Count words using CotEditor’s localized word boundaries.") {
            "Words: \($0.numberOfWords)"
        }
        let endings = read("inspectLineEndings", "Count each kind of line ending, including LF and CRLF.") { text in
            let groups = Dictionary(grouping: text.lineEndingRanges(), by: \.value)
            let counts = LineEnding.allCases.compactMap { kind in
                groups[kind].map { "\(kind.label): \($0.count)" }
            }
            return counts.isEmpty ? "No line endings" : counts.joined(separator: ", ")
        }
        return [Toolset(name: "editor", description: "CotEditor text analysis", dynamicTools: [words, endings])]
    }
}
