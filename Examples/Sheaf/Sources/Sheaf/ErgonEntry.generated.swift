// ergon:generated sha256:439a0e220c017618198119fa3b2d47b8b926d291a4b1bed22a9b4977c6053a2e. Do not edit; run `ergon generate`.
// swiftlint:disable all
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
