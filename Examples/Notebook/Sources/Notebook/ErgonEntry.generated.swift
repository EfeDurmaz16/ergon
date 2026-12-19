// ergon:generated sha256:f42f7e242bde4a5bd13374d2af139a7ee709a0ddfcb13fe315f60ec3afc122b8. Do not edit; run `ergon generate`.
// swiftlint:disable all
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
