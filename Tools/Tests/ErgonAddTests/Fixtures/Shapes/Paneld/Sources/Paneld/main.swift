import PanelCore
import SwiftUI

struct PaneldApp: App {
    init() { initPanelCore() }

    var body: some Scene {
        MenuBarExtra("Paneld", systemImage: "rectangle.split.2x1") { Button("Quit") { NSApp.terminate(nil) } }
    }
}

#if DEBUG
// `Paneld --hidden [--deny]`: the running app as an AI client meets it, with nothing on screen, for tests.
// Each approval is answered in code through the generated debug-only seam and printed, never shown
// as a sheet. Debug builds only: a release build has neither this block nor the seam. See ../../README.md.
if CommandLine.arguments.contains("--hidden") {
    setvbuf(stdout, nil, _IOLBF, 0)
    NSApplication.shared.setActivationPolicy(.accessory)
    let arguments = CommandLine.arguments
    // The command server for `panelctl` runs too, on the socket PANELD_SOCKET names.
    initPanelCore(panes: arguments.firstIndex(of: "--panes").flatMap { Int(arguments[$0 + 1]) } ?? 4)
    let approve = !arguments.contains("--deny")
    ErgonActions.confirmWriteForTesting = { approval in
        print("asked \(approval.toolName) \(approval.argumentsJSON) answered \(approve ? "approve" : "deny")")
        return approve
    }
    // The app never finishes launching here, so the live server is started by hand.
    ErgonActions.startLiveForTesting()
    print("ready")
    RunLoop.main.run()
    exit(2)
}
#endif
PaneldApp.main()
