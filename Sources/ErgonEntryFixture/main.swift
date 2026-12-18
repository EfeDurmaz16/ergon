// A stand-in for an app that was not written with Ergon in mind: it prints to standard output
// as it starts and inside a tool, and its tool body asks which thread the main actor runs on.
// EntryPathTests starts it. It is not a product.
import ErgonCore
import ErgonMCP
import Foundation

print("EntryFixture is starting")

MCPServer.serveIfRequested(
    name: "EntryFixture",
    actions: [
        DynamicTool.read("mainThread", description: "Says whether a main actor body runs on the main thread.") {
            print("EntryFixture is inside a tool")
            return await MainActor.run { Thread.isMainThread ? "main" : "not main" }
        }
    ],
    reads: ["mainThread"],
    registerInCatalog: false)
