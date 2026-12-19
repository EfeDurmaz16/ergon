#if DEBUG
import AppKit
import ErgonMCP

/// `Gauges --hidden --load <percent> [--deny]`: the running app as an AI client meets it, with
/// nothing on screen. It serves the generated tools on the app's live socket, so `Gauges mcp` relays
/// to this process. Each approval is answered in code and printed, never shown as a sheet.
/// Debug builds only: it is an approval bypass, so a release build must not have it. See ../README.md.
@MainActor enum HiddenRun {
    private static var live: LiveSocketServer?
    private static let delegate = AppDelegate()

    nonisolated static func start() -> Never {
        MainActor.assumeIsolated {
            setvbuf(stdout, nil, _IOLBF, 0)
            NSApplication.shared.setActivationPolicy(.accessory)
            let arguments = CommandLine.arguments
            Sampler.loadPercent = arguments.firstIndex(of: "--load").flatMap { Double(arguments[$0 + 1]) } ?? 12
            delegate.start(showStatusItem: false)
            let approve = !arguments.contains("--deny")
            do {
                live = try MCPServer.serveOverSocket(
                    name: "Gauges", actions: ErgonActions.all, reads: ErgonActions.reads, writes: ErgonActions.writes,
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
