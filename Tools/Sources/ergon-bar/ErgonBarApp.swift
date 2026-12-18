import AppKit
import ErgonBarKit
import ErgonBarUI
import SwiftUI

/// Ergon Bar: a menu bar window over the local catalog. It reads and writes the same files as
/// `ergon catalog`, so set `ERGON_CATALOG_DIR` to point it at another catalog.
@main
struct ErgonBarApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) private var delegate
    @State private var model: BarModel

    init() {
        let bar: Bar?
        do { bar = try Bar.standard() } catch { bar = nil }
        _model = State(initialValue: BarModel(bar: bar))
    }

    var body: some Scene {
        MenuBarExtra("Ergon", systemImage: "square.grid.2x2") {
            BarView(model: model) { NSApp.terminate(nil) }
                .task {
                    // Grants, registrations and receipts change outside this app, so re-read
                    // while the window is open.
                    while !Task.isCancelled {
                        model.refresh()
                        try? await Task.sleep(for: .seconds(2))
                    }
                }
        }
        .menuBarExtraStyle(.window)
    }
}

final class Delegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // A menu bar app: no Dock icon and no main window.
        NSApp.setActivationPolicy(.accessory)
    }
}
