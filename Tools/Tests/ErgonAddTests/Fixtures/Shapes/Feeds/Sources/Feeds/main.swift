import AppKit
import SwiftUI

struct FeedsApp: App {
    init() { Library.shared.load(unread: 3) }

    var body: some Scene {
        WindowGroup { Text("Feeds") }
    }
}

#if DEBUG
// `Feeds --hidden [--deny]`: the running app as an AI client meets it, with nothing on screen, for tests.
// Each approval is answered in code through the generated debug-only seam and printed, never shown
// as a sheet. Debug builds only: a release build has neither this block nor the seam. See ../../README.md.
if CommandLine.arguments.contains("--hidden") {
    setvbuf(stdout, nil, _IOLBF, 0)
    NSApplication.shared.setActivationPolicy(.accessory)
    let arguments = CommandLine.arguments
    Library.shared.load(unread: arguments.firstIndex(of: "--unread").flatMap { Int(arguments[$0 + 1]) } ?? 3)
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
FeedsApp.main()
