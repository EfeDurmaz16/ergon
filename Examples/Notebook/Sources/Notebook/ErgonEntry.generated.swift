// ergon:generated sha256:f573091920654213a3ce9df2178a084697591d62814e839c23fff1d2293d12f7. Do not edit; run `ergon generate`.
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
            prepare: ErgonActions.prepare)
        ErgonActions.serveLiveAfterLaunch()
        NotebookApp.main()
    }
}
