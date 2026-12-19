import AppKit
import SwiftUI

struct FeedsApp: App {
    init() { Library.shared.load(unread: 3) }

    var body: some Scene {
        WindowGroup { Text("Feeds") }
    }
}

#if DEBUG
// `Feeds --hidden` is the app without a window or a Dock icon, for tests. See HiddenRun.swift.
if CommandLine.arguments.contains("--hidden") { HiddenRun.start() }
#endif
FeedsApp.main()
