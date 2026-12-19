#if DEBUG
import AppKit
import ErgonMCP

/// `Tiler --hidden [--deny]`: the running app as an AI client meets it, with nothing on screen. It
/// serves the generated tools on the app's live socket, so `Tiler mcp` relays to this process. Each
/// approval is answered in code and printed, never shown as a sheet.
/// Debug builds only: it is an approval bypass, so a release build must not have it. See ../../README.md.
@MainActor enum HiddenRun {
    private static var live: LiveSocketServer?
    private static let delegate = AppDelegate()

    nonisolated static func start() -> Never {
        MainActor.assumeIsolated {
            setvbuf(stdout, nil, _IOLBF, 0)
            NSApplication.shared.setActivationPolicy(.accessory)
            delegate.start(showStatusItem: false)
            let approve = !CommandLine.arguments.contains("--deny")
            do {
                live = try MCPServer.serveOverSocket(
                    name: "Tiler", actions: ErgonActions.all, reads: ErgonActions.reads, writes: ErgonActions.writes,
                    confirmWrite: { approval in
                        print("asked \(approval.toolName) \(approval.argumentsJSON) answered \(approve ? "approve" : "deny")")
                        return approve
                    })
                print("ready")
            } catch {
                print("failed \(error)")
                exit(1)
            }
        }
        // Not `NSApplication.run()`: the app never finishes launching, so the generated live server,
        // which asks in a real sheet, does not start next to this one.
        RunLoop.main.run()
        exit(2)
    }
}
#endif
