import PanelCore
import SwiftUI

struct PaneldApp: App {
    init() { initPanelCore() }

    var body: some Scene {
        MenuBarExtra("Paneld", systemImage: "rectangle.split.2x1") { Button("Quit") { NSApp.terminate(nil) } }
    }
}

#if DEBUG
// `Paneld --hidden` is the app without a menu bar item or a Dock icon, for tests. See HiddenRun.swift.
if CommandLine.arguments.contains("--hidden") { HiddenRun.start() }
#endif
PaneldApp.main()
