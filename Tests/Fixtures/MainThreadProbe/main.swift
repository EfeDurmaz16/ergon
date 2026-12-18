import ErgonMCP
import Foundation

// Test fixture for ServeMainThreadTests: an app that serves one read over `mcp`.
// The read says whether its body runs on the process main thread, where AppKit
// requires windows, panels and most app objects to be created.
MCPServer.serveIfRequested(
    name: "MainThreadProbe",
    actions: [
        DynamicTool.read(
            "onMainThread", description: "Whether the tool body runs on the process main thread.",
            inputs: [],
            run: { @MainActor (_: ActionInputs) async throws -> Bool in
                pthread_main_np() != 0
            }
        )
    ],
    reads: ["onMainThread"],
    registerInCatalog: false
)
