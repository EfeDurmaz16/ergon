// ergon:generated sha256:69bed2bf312490c6acfa1db49bd2b160cb8a50ffdc43f8c7f512088af11943ee. Do not edit; run `ergon generate`.
import ErgonMCP
#if canImport(AppKit)
import AppKit  // an AppDelegate's main() comes from AppKit
#endif

/// `Sheaf mcp` relays to the running app, which shows each write for approval. When the app is
/// closed, it serves the reads itself and each write fails with a message to open the app. Any other launch starts the app as before.
@main
enum ErgonEntry {
    @MainActor static func main() {
        MCPServer.serveIfRequested(
            name: "Sheaf", actions: ErgonActions.all, reads: ErgonActions.reads, writes: ErgonActions.writes,
            liveSocket: "Sheaf", whenAppIsClosed: .readsOnly,
            prepare: { try await ErgonActions.prepare() })
        ErgonActions.serveLiveAfterLaunch()
        SheafApp.main()
    }
}
