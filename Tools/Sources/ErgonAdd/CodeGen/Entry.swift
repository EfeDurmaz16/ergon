import ErgonScan
import Foundation

/// The entry file and the live server lines it starts.
extension CodeGenerator {
    func entryFile(appType: String, live: Bool = false) -> String {
        guard live else {
            return stamped("""
            import ErgonMCP
            #if canImport(AppKit)
            import AppKit  // an AppDelegate's main() comes from AppKit
            #endif

            /// Starts the MCP server when launched as `\(shownName) mcp`, otherwise the app as before.
            @main
            enum ErgonEntry {
                @MainActor static func main() {
                    MCPServer.serveIfRequested(
                        name: \(literal(appName)), actions: ErgonActions.all, reads: ErgonActions.reads, writes: ErgonActions.writes,
                        prepare: { try await ErgonActions.prepare() }\(about.map { ", about: \(literal($0))" } ?? "")\(limitsArgument))
                    \(appType).main()
                }
            }

            """)
        }
        return stamped("""
        import ErgonMCP
        #if canImport(AppKit)
        import AppKit  // an AppDelegate's main() comes from AppKit
        #endif

        /// `\(shownName) mcp` relays to the running app, which shows each write for approval. When the app is
        /// closed, it serves the reads itself and each write fails with a message to open the app. Any other launch starts the app as before.
        @main
        enum ErgonEntry {
            @MainActor static func main() {
                MCPServer.serveIfRequested(
                    name: \(literal(appName)), actions: ErgonActions.all, reads: ErgonActions.reads, writes: ErgonActions.writes,
                    liveSocket: \(literal(appName)), whenAppIsClosed: .readsOnly,
                    prepare: { try await ErgonActions.prepare() }\(about.map { ", about: \(literal($0))" } ?? "")\(limitsArgument))
                ErgonActions.serveLiveAfterLaunch()
                \(appType).main()
            }
        }

        """)
    }

    /// Members of `ErgonActions` that serve the tools from the running app, for writes.
    func liveServer() -> [String] {
        [
            "",
            "    /// The live server, kept while the app runs.",
            "    @MainActor private static var live: LiveSocketServer?",
            "",
            "    /// Serves these tools to `\(shownName) mcp` from the running app once it has finished launching. Each",
            "    /// write waits for Approve or Deny in a sheet on the app's front window. Call it before the app starts.",
            "    /// Not main actor isolated, so top-level code in main.swift can call it in Swift 5 mode too.",
            "    static func serveLiveAfterLaunch() {",
            "        #if canImport(AppKit)",
            "        _ = NotificationCenter.default.addObserver(",
            "            forName: NSApplication.didFinishLaunchingNotification, object: nil, queue: .main",
            "        ) { _ in",
            "            MainActor.assumeIsolated { startLive() }",
            "        }",
            "        #endif",
            "    }",
            "",
            "    #if canImport(AppKit)",
            "    #if DEBUG",
            "    /// For this app's own tests: answers a write in place of the approval sheet. It exists only in a",
            "    /// debug build. A release build has no such member, and in no build can anything outside the",
            "    /// process (an environment variable, a launch argument, a file) set it.",
            "    @MainActor static var confirmWriteForTesting: (@MainActor @Sendable (Approval) async -> Bool)?",
            "",
            "    /// For this app's own tests: starts the live server now instead of when the app finishes launching.",
            "    @MainActor static func startLiveForTesting() { startLive() }",
            "    #endif",
            "",
            "    @MainActor private static func confirmWrite(_ approval: Approval) async -> Bool {",
            "        #if DEBUG",
            "        if let answer = confirmWriteForTesting { return await answer(approval) }",
            "        #endif",
            "        return await WriteAlert.confirm(approval, attachedTo: NSApp.keyWindow)",
            "    }",
            "",
            "    @MainActor private static func startLive() {",
            "        guard live == nil else { return }",
            "        do {",
            "            live = try MCPServer.serveOverSocket(",
            "                name: \(literal(appName)), actions: all, reads: reads, writes: writes,\(about.map { " about: \(literal($0))," } ?? "")\(limitsArgument.isEmpty ? "" : String(limitsArgument.dropFirst()) + ",")",
            "                confirmWrite: { await confirmWrite($0) })",
            "        } catch {",
            "            FileHandle.standardError.write(Data(\"ergon: the \(shownName) live server did not start. \\(error)\\n\".utf8))",
            "        }",
            "    }",
            "    #endif",
        ]
    }
}
