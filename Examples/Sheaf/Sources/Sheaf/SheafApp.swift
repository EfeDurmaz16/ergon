import AppKit
import ErgonAccess
import SwiftUI

/// A plain text editor in AppKit: documents, a text view, and a Text menu with three commands.
///
/// The five `// @ErgonAction` comments in SheafDocument.swift and SheafTextView.swift are the
/// whole selection of what AI clients can reach. `ergon add --marked` turns them into MCP tools.
enum SheafApp {
    @MainActor static func main() {
        // `Sheaf --self-test` checks every tool against a window that is never on screen.
        if CommandLine.arguments.contains("--self-test") { SelfTest.start() }
        let app = NSApplication.shared
        // The first document controller made becomes the shared one.
        _ = SheafDocumentController()
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.mainMenu = AppDelegate.menu()
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var settings: NSWindow?

    /// Settings shows who can reach Sheaf, what they can do, and what they did.
    @objc func showSettings(_ sender: Any?) {
        if settings == nil {
            let pane = ErgonAccessView(name: "Sheaf", actions: ErgonActions.all, reads: ErgonActions.reads, writes: ErgonActions.writes)
            let window = NSWindow(contentViewController: NSHostingController(rootView: pane.frame(width: 520, height: 640)))
            window.title = "Settings"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            settings = window
        }
        settings?.makeKeyAndOrderFront(nil)
    }

    static func menu() -> NSMenu {
        func item(_ title: String, _ action: Selector?, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            return item
        }
        func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
            let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            top.submenu = NSMenu(title: title)
            items.forEach { top.submenu?.addItem($0) }
            return top
        }
        let main = NSMenu()
        main.addItem(menu("Sheaf", [
            item("Settings…", #selector(AppDelegate.showSettings(_:)), ","), .separator(),
            item("Quit Sheaf", #selector(NSApplication.terminate(_:)), "q"),
        ]))
        main.addItem(menu("File", [
            item("New", #selector(NSDocumentController.newDocument(_:)), "n"),
            item("Open…", #selector(NSDocumentController.openDocument(_:)), "o"), .separator(),
            item("Close", #selector(NSWindow.performClose(_:)), "w"),
            item("Save…", #selector(NSDocument.save(_:)), "s"),
        ]))
        main.addItem(menu("Edit", [
            item("Undo", Selector(("undo:")), "z"), item("Redo", Selector(("redo:")), "z", [.command, .shift]), .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"), item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"), item("Select All", #selector(NSText.selectAll(_:)), "a"),
        ]))
        // The same three commands AI clients can ask for. A person runs them from here.
        main.addItem(menu("Text", [
            item("Make Uppercase", #selector(SheafTextView.uppercaseSelection(_:)), "u", [.command, .shift]),
            item("Sort Lines", #selector(SheafTextView.sortSelectedLines(_:)), "l", [.command, .shift]),
            item("Remove Duplicate Lines", #selector(SheafTextView.removeDuplicateLines(_:)), "d", [.command, .shift]),
        ]))
        return main
    }
}
