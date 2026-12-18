#if canImport(AppKit)
import AppKit
import ErgonMCP
import Foundation
import Testing

// A tool made from a menu command runs what the menu item runs, and refuses when it is disabled.

/// A view with one menu command, enabled only while it has a selection.
private final class Page: NSView, NSMenuItemValidation {
    var lines = ["pear", "apple"]
    var hasSelection = true
    override var acceptsFirstResponder: Bool { true }

    @objc func sortLines(_ sender: Any?) {
        lines.sort()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        menuItem.action == #selector(sortLines(_:)) ? hasSelection : true
    }
}

/// A target with no validation of its own, as a SwiftUI command's is.
private final class Exporter: NSObject {
    var exported = 0
    @objc func export(_ sender: Any?) {
        exported += 1
    }
}

@MainActor
@Suite(.serialized)
struct ContextMenuTests {
    private let exporter = Exporter()

    /// Text > Sort Lines (to the responder chain), File > Export... (own target), File > Recent (a submenu).
    private func menu() -> (main: NSMenu, export: NSMenuItem) {
        let main = NSMenu(title: "Main")
        let text = NSMenu(title: "Text")
        text.addItem(withTitle: "Sort Lines", action: #selector(Page.sortLines(_:)), keyEquivalent: "")
        let file = NSMenu(title: "File")
        file.autoenablesItems = false
        let export = file.addItem(withTitle: "Export\u{2026}", action: #selector(Exporter.export(_:)), keyEquivalent: "")
        export.target = exporter
        file.addItem(NSMenuItem.separator())
        let recent = file.addItem(withTitle: "Recent", action: nil, keyEquivalent: "")
        recent.submenu = NSMenu(title: "Recent")
        for submenu in [file, text] {
            let item = main.addItem(withTitle: submenu.title, action: nil, keyEquivalent: "")
            item.submenu = submenu
        }
        return (main, export)
    }

    /// A window that is never on screen, with `page` as its first responder.
    private func window(_ page: Page) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.contentView = page
        window.makeFirstResponder(page)
        return window
    }

    private func cause(_ body: () throws -> ErgonMenuCommand) -> ErgonMenuUnavailable.Cause? {
        do {
            _ = try body()
            return nil
        } catch {
            return (error as? ErgonMenuUnavailable)?.cause
        }
    }

    @Test func aCommandIsFoundByItsTitlesAsAPersonReadsThem() throws {
        let (main, _) = menu()
        #expect(try ErgonMenuCommand.find(["file", "Export..."], in: main, windows: []).item.title == "Export\u{2026}")
        #expect(cause { try ErgonMenuCommand.find(["File", "Print"], in: main, windows: []) } == .missing)
        #expect(cause { try ErgonMenuCommand.find(["File", "Recent"], in: main, windows: []) } == .notACommand)
        #expect(cause { try ErgonMenuCommand.find(["Text"], in: main, windows: []) } == .notACommand)
    }

    @Test func theTargetIsFoundFromTheFrontWindowWhileTheAppIsNotActive() throws {
        let (main, _) = menu()
        let page = Page()
        let window = window(page)
        // This test process is never the active app, which is the case that matters.
        #expect(NSApp?.keyWindow == nil)
        let command = try ErgonMenuCommand.find(["Text", "Sort Lines"], in: main, windows: [window])
        #expect(command.target === page && command.window === window && command.isEnabled)
        page.hasSelection = false
        #expect(try !ErgonMenuCommand.find(["Text", "Sort Lines"], in: main, windows: [window]).isEnabled)
        // With no window, nothing handles it.
        let alone = try ErgonMenuCommand.find(["Text", "Sort Lines"], in: main, windows: [])
        #expect(alone.target == nil && !alone.isEnabled)
    }

    @Test func anItemWithItsOwnTargetAndNoRuleGoesByItsOwnState() throws {
        let (main, export) = menu()
        #expect(try ErgonMenuCommand.find(["File", "Export"], in: main, windows: []).item === export)
        export.isEnabled = false
        #expect(try !ErgonMenuCommand.find(["File", "Export..."], in: main, windows: []).isEnabled)
        export.isEnabled = true
        let command = try ErgonMenuCommand.find(["File", "Export..."], in: main, windows: [])
        #expect(command.isEnabled)
        try command.perform()
        #expect(exporter.exported == 1)
    }

    @Test func aCommandIsFoundByItsActionWhateverTheMenuIsCalled() throws {
        let (main, _) = menu()
        let page = Page()
        let window = window(page)
        main.item(withTitle: "Text")?.submenu?.item(at: 0)?.title = "Zeilen sortieren"
        let command = try ErgonMenuCommand.find(action: "sortLines:", title: "Sort Lines", in: main, windows: [window])
        #expect(command.target === page && command.isEnabled && command.name == "Text > Zeilen sortieren")
        // An action no menu item sends is still asked of its target.
        page.hasSelection = false
        main.item(withTitle: "Text")?.submenu?.removeAllItems()
        let alone = try ErgonMenuCommand.find(action: "sortLines:", title: "Sort Lines", in: main, windows: [window])
        #expect(alone.target === page && !alone.isEnabled)
        // Two items with one action differ by something Ergon cannot see.
        for title in ["Ascending", "Descending"] {
            main.item(withTitle: "Text")?.submenu?.addItem(withTitle: title, action: #selector(Page.sortLines(_:)), keyEquivalent: "")
        }
        #expect(cause { try ErgonMenuCommand.find(action: "sortLines:", title: "Sort Lines", in: main, windows: [window]) } == .ambiguous)
    }

    @Test func aSystemHelperWindowInFrontDoesNotTakeTheCommand() throws {
        let (main, _) = menu()
        let page = Page()
        let window = window(page)
        // Borderless, so it can be neither main nor key: what macOS floats next to a selection.
        let helper = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 20, height: 20), styleMask: [.borderless], backing: .buffered, defer: true)
        helper.isReleasedWhenClosed = false
        let command = try ErgonMenuCommand.find(["Text", "Sort Lines"], in: main, windows: [helper, window])
        #expect(command.target === page && command.isEnabled)
    }

    @Test func aSwiftUICommandWithoutFocusSaysTheAppHasToBeInFront() throws {
        // What SwiftUI leaves in the menu for `Button("Tidy") { ... }.disabled(note == nil)`
        // while the app is in the background, as the test process is: an item with no action.
        let (main, _) = menu()
        main.item(withTitle: "Text")?.submenu?.addItem(withTitle: "Tidy", action: nil, keyEquivalent: "")
        let command = try ErgonMenuCommand.find(["Text", "Tidy"], in: main, windows: [])
        #expect(!command.isEnabled)
        #expect(cause { try command.perform(); return command } == .needsFocus)
    }

    // MARK: The tool

    private final class Asked: @unchecked Sendable {
        var count = 0
        var detail = ""
    }

    private func server(_ asked: Asked, whileAsking: @escaping @MainActor () -> Void = {}) throws -> MCPServer {
        let tool = DynamicTool.menuCommand("sortLines", description: "Sort the selected lines", path: ["Text", "Sort Lines"]).repeatable()
        return try MCPServer(
            actions: [tool], exposing: [], allowingWrites: ["sortLines"],
            receiptsURL: URL.temporaryDirectory.appending(path: "ergon-menu-\(UUID()).jsonl")
        ) { approval in
            asked.count += 1
            asked.detail = approval.preview.detail
            await MainActor.run { whileAsking() }
            return true
        }
    }

    private func call(_ server: MCPServer) async throws -> String {
        _ = await server.handle(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#)
        _ = await server.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        return try #require(await server.handle(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"sortLines","arguments":{}}}"#))
    }

    /// Installs the menu and shows `page` in an invisible window for the length of `body`.
    private func withApp(_ page: Page, _ body: (NSWindow) async throws -> Void) async throws {
        let app = NSApplication.shared
        let before = app.mainMenu
        app.mainMenu = menu().main
        let window = window(page)
        window.orderFrontRegardless()
        defer {
            window.orderOut(nil)
            app.mainMenu = before
        }
        try await body(window)
    }

    @Test func anEnabledCommandRunsAfterApprovalAndThePromptNamesIt() async throws {
        let page = Page()
        let asked = Asked()
        try await withApp(page) { _ in
            let line = try await call(try server(asked))
            #expect(line.contains("Ran Text > Sort Lines."))
            #expect(page.lines == ["apple", "pear"])
            #expect(asked.count == 1 && asked.detail.contains("Runs the menu command Text > Sort Lines"))
        }
    }

    @Test func aDisabledCommandIsRefusedBeforeAnyoneIsAsked() async throws {
        let page = Page()
        page.hasSelection = false
        let asked = Asked()
        try await withApp(page) { _ in
            let line = try await call(try server(asked))
            #expect(line.contains("command_unavailable") && line.contains("Text > Sort Lines is disabled in the menu right now"))
            #expect(asked.count == 0 && page.lines == ["pear", "apple"])
        }
    }

    @Test func aCommandDisabledWhileThePromptIsOpenDoesNotRun() async throws {
        let page = Page()
        let asked = Asked()
        try await withApp(page) { _ in
            let line = try await call(try server(asked) { page.hasSelection = false })
            #expect(line.contains("command_unavailable"))
            #expect(asked.count == 1 && page.lines == ["pear", "apple"])
        }
    }

    @Test func anotherWindowInFrontAtApprovalMeansNothingRuns() async throws {
        let (page, other) = (Page(), Page())
        let asked = Asked()
        try await withApp(page) { _ in
            let second = window(other)
            defer { second.orderOut(nil) }
            let line = try await call(try server(asked) { second.orderFrontRegardless() })
            #expect(line.contains("context_changed"))
            #expect(page.lines == ["pear", "apple"] && other.lines == ["pear", "apple"])
        }
    }

    @Test func aBoundActionCanFollowItsMenuItemsState() async throws {
        let page = Page()
        page.hasSelection = false
        let tool = DynamicTool.approvalRequired(
            "sort", description: "Sort", inputs: [],
            preview: { _ in ActionPreview(title: "Sort", detail: "") },
            run: { @MainActor _ -> String in
                page.sortLines(nil)
                return "sorted"
            }
        ).enabledLikeItsMenuItem("sortLines:", title: "Sort Lines") { page }.repeatable()
        let asked = Asked()
        let server = try MCPServer(
            actions: [tool], exposing: [], allowingWrites: ["sort"],
            receiptsURL: URL.temporaryDirectory.appending(path: "ergon-menu-\(UUID()).jsonl")
        ) { _ in
            asked.count += 1
            return true
        }
        _ = await server.handle(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#)
        _ = await server.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        var line = try #require(await server.handle(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"sort","arguments":{}}}"#))
        #expect(line.contains("command_unavailable") && asked.count == 0 && page.lines == ["pear", "apple"])
        page.hasSelection = true
        line = try #require(await server.handle(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"sort","arguments":{}}}"#))
        #expect(line.contains("sorted") && page.lines == ["apple", "pear"])
    }
}
#endif
