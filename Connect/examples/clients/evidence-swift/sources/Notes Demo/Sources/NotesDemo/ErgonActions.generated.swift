// ergon:generated sha256:03be7c46397e0ee1b745c2f96a0da52e8255b6c9a4110145aca21786631ed45c. Do not edit; run `ergon generate`.
import ErgonMCP
import Foundation

/// Actions selected in ergon.json, exposed by `NotesDemo mcp`.
enum ErgonActions {
    static var all: [DynamicTool] {
        var tools: [DynamicTool] = []
        tools.append(
            DynamicTool.read(
                "countNotes", description: "Count notes whose title contains the query.",
                inputs: [
                    .input("query", String.self),
                ],
                run: { @MainActor (inputs: ActionInputs) async throws -> Int in
                    let query: String = try inputs.required("query")
                    return NoteStore().countNotes(matching: query)
                }
            )
        )
        return tools
    }

    static let reads: Set<String> = ["countNotes"]
    static let writes: Set<String> = []
}
