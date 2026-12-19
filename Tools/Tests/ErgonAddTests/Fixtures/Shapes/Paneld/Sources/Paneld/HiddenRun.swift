#if DEBUG
import AppKit
import ErgonMCP
import PanelCore

/// `Paneld --hidden --panes <n> [--deny]`: the running app as an AI client meets it, with nothing on screen. It
/// serves the generated tools on the app's live socket, so `Paneld mcp` relays to this process. Each
/// approval is answered in code and printed, never shown as a sheet.
/// Debug builds only: it is an approval bypass, so a release build must not have it. See ../../README.md.
@MainActor enum HiddenRun {
    private static var live: LiveSocketServer?

    nonisolated static func start() -> Never {
        MainActor.assumeIsolated {
            setvbuf(stdout, nil, _IOLBF, 0)
            NSApplication.shared.setActivationPolicy(.accessory)
            let arguments = CommandLine.arguments
            // The command server for `panelctl` runs too, on the socket PANELD_SOCKET names.
            initPanelCore(panes: arguments.firstIndex(of: "--panes").flatMap { Int(arguments[$0 + 1]) } ?? 4)
            let approve = !CommandLine.arguments.contains("--deny")
            do {
                live = try MCPServer.serveOverSocket(
                    name: "Paneld", actions: ErgonActions.all, reads: ErgonActions.reads, writes: ErgonActions.writes,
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
