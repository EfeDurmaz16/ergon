// ergon:generated sha256:68a10cde0fe3407b72260f65e5f08a8577b3d727673de66b85f2a8362970837c. Do not edit; run `ergon generate`.
import ErgonMCP
#if canImport(AppKit)
import AppKit  // an AppDelegate's main() comes from AppKit
#endif

/// `Notebook mcp` relays to the running app, which shows each write for approval. When the app is
/// closed, it serves the reads itself and each write fails with a message to open the app. Any other launch starts the app as before.
@main
enum ErgonEntry {
    @MainActor static func main() {
        MCPServer.serveIfRequested(
            name: "Notebook", actions: ErgonActions.all, reads: ErgonActions.reads, writes: ErgonActions.writes,
            liveSocket: "Notebook", whenAppIsClosed: .readsOnly,
            prepare: { try await ErgonActions.prepare() })
        ErgonActions.serveLiveAfterLaunch()
        NotebookApp.main()
    }
}
