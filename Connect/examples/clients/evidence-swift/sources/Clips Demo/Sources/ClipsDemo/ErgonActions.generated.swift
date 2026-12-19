// ergon:generated sha256:1c8eebfc544038529224061828e0f66b6ef4a7692cb3f1ef7db7597d054309fa. Do not edit; run `ergon generate`.
import ErgonMCP
import Foundation

/// Actions selected in ergon.json, exposed by `ClipsDemo mcp`.
enum ErgonActions {
    static var all: [DynamicTool] {
        var tools: [DynamicTool] = []
        tools.append(
            DynamicTool.read(
                "latestClip", description: "Return the newest clip that contains the text.",
                inputs: [
                    .input("text", String.self),
                ],
                run: { @MainActor (inputs: ActionInputs) async throws -> String in
                    let text: String = try inputs.required("text")
                    return ClipHistory().latestClip(containing: text)
                }
            )
        )
        return tools
    }

    static let reads: Set<String> = ["latestClip"]
    static let writes: Set<String> = []
}
