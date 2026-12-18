import AppKit
import ErgonMCP
import SwiftData
import SwiftUI

/// `Pantry --self-test`: calls every generated tool the way a client does, approves each write,
/// and changes the list while the approval is open. The window sits far off screen and is
/// invisible, the store is in memory, the app has no Dock icon, and the process exits with the
/// number of failed checks.
@MainActor
enum SelfTest {
    private static var failures = 0
    /// What "the user" does while the approval prompt is up.
    private static var whileAsking: @MainActor () async -> Void = {}
    private static var server: MCPServer!
    private static var nextID = 1
    /// The text of the last approval prompt, and how many there were.
    private static var asked = ""
    private static var prompts = 0

    nonisolated static func start() -> Never {
        MainActor.assumeIsolated {
            // Line by line, so a run that is cut short still says how far it got.
            setvbuf(stdout, nil, _IOLBF, 0)
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            Task { @MainActor in
                await run()
                print(failures == 0 ? "self-test passed" : "self-test failed: \(failures)")
                exit(failures == 0 ? 0 : 1)
            }
            app.run()
        }
        exit(2)
    }

    private static func check(_ name: String, _ passed: Bool, _ detail: @autoclosure () -> String = "") {
        print((passed ? "ok   " : "FAIL ") + name + (passed ? "" : "  " + detail().replacingOccurrences(of: "\n", with: "\\n")))
        if !passed { failures += 1 }
    }

    /// One `tools/call`. Returns the text and the error code, if any.
    private static func call(_ tool: String, arguments: String = "{}") async -> (text: String, code: String?) {
        nextID += 1
        let line = await server.handle(#"{"jsonrpc":"2.0","id":\#(nextID),"method":"tools/call","params":{"name":"\#(tool)","arguments":\#(arguments)}}"#)
        guard case .object(let response)? = line.flatMap(JSONValue.init(jsonString:)), case .object(let result)? = response["result"],
            case .array(let content)? = result["content"], case .object(let first)? = content.first
        else { return (line ?? "", "no_result") }
        var code: String?
        if case .object(let meta)? = result["_meta"], case .object(let error)? = meta["dev.ergon/error"] { code = error["code"]?.stringValue }
        return (first["text"]?.stringValue ?? "", code)
    }

    /// A write that is approved, after `change` happened while the prompt was open.
    private static func write(_ tool: String, arguments: String = "{}", whileAsking change: @escaping @MainActor () async -> Void = {}) async -> (text: String, code: String?) {
        whileAsking = change
        defer { whileAsking = {} }
        return await call(tool, arguments: arguments)
    }

    private static func field(_ name: String, of result: (text: String, code: String?)) -> String? {
        guard case .object(let fields)? = JSONValue(jsonString: result.text) else { return nil }
        return fields[name]?.stringValue
    }

    /// Lets the run loop finish its pass, so the undo group of the last write is closed.
    private static func settle() async {
        try? await Task.sleep(for: .milliseconds(30))
    }

    /// Edit > Undo, as the user would after a write. About one time in fifty SwiftData splits one
    /// change over two undo groups, the named one on top and the change below it, so the user
    /// needs Undo twice. That is the store's doing and the same for the user's own edits, so a
    /// second Undo is allowed here and nowhere else.
    private static func undoWrite(_ undo: UndoManager?, done: () -> Bool) {
        undo?.undo()
        if !done() { undo?.undo() }
    }

    private static func run() async {
        do {
            server = try MCPServer(
                name: "Pantry", actions: ErgonActions.all, exposing: ErgonActions.reads, allowingWrites: ErgonActions.writes,
                receiptsURL: URL.temporaryDirectory.appending(path: "pantry-self-test-\(UUID()).jsonl")
            ) { approval in
                asked = approval.preview.detail
                prompts += 1
                await whileAsking()
                return true
            }
        } catch {
            return check("server starts", false, "\(error)")
        }
        _ = await server.handle(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"self-test","version":"1"}}}"#)
        _ = await server.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)

        var result = await call("selectedItemNames")
        check("nothing open: a read says so", result.code != nil && result.text.contains("Open one first"), result.text)
        result = await write("markBought")
        check("nothing open: a write on a record is refused before anyone is asked", result.code != nil && prompts == 0, result.text)

        // The store, in memory, and the window that shows it.
        let container: ModelContainer
        do {
            container = try ModelContainer(for: Item.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        } catch {
            return check("the store opens", false, "\(error)")
        }
        let context = container.mainContext
        for name in ["Apples", "Bread", "Coffee", "Dates"] { context.insert(Item(name: name)) }
        try? context.save()
        let shopping = Shopping(context: context)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.contentView = NSHostingView(rootView: ShoppingView(shopping: shopping))
        window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        window.orderFrontRegardless()
        window.contentView?.layoutSubtreeIfNeeded()
        defer { window.orderOut(nil) }
        // What the view does in onAppear, done here too: a window this far away may never appear.
        context.undoManager = window.undoManager
        let undo = window.undoManager
        func item(_ name: String) -> Item? { shopping.items.first { $0.name == name } }
        func select(_ names: String...) { shopping.selection = Set(shopping.items.filter { names.contains($0.name) }.map(\.persistentModelID)) }
        func names() -> [String] { shopping.items.map(\.name) }

        // The list: reads and writes on the selected rows.
        select("Bread", "Dates")
        result = await call("selectedItemNames")
        check("list: read of the selected rows", result.text.contains("Bread") && result.text.contains("Dates") && !result.text.contains("Apples"), result.text)

        select("Dates")
        result = await write("deleteSelectedItems")
        check("list: approved delete removes the stored row", result.code == nil && names() == ["Apples", "Bread", "Coffee"], result.text + " / \(names())")
        await settle()
        check("undo: the stored delete is a named step", undo?.undoMenuItemTitle == "Undo Delete Selected Items", undo?.undoMenuItemTitle ?? "none")
        undoWrite(undo) { names().count == 4 }
        check("undo: Undo brings the stored row back", names() == ["Apples", "Bread", "Coffee", "Dates"], "\(names())")

        select("Coffee")
        result = await write("deleteSelectedItems") { select("Apples") }
        check("list: another row selected while asking", result.code == "context_changed" && names().count == 4, result.text)
        check("undo: after a run that left a step the prompt says it can be undone", asked.hasSuffix("Can be undone: Edit > Undo Delete Selected Items."), asked)

        select("Coffee")
        result = await write("deleteSelectedItems") { item("Apples")?.bought = true }
        check("list: a stored value changed while asking", result.code == "context_changed" && names().count == 4, result.text)
        item("Apples")?.bought = false

        select("Coffee")
        result = await write("deleteSelectedItems") { context.insert(Item(name: "Eggs")) }
        check("list: a row added to the store while asking", result.code == "context_changed" && names().contains("Coffee"), result.text)

        // Read, then write to exactly what was read.
        select("Eggs")
        let read = await call("deleteSelectedItemsContext")
        check("read context: the read returns the selected row and a reference", field("context", of: read)?.isEmpty == false, read.text)
        context.insert(Item(name: "Flour"))
        prompts = 0
        result = await write("deleteSelectedItems", arguments: #"{"context":"\#(field("context", of: read) ?? "")"}"#)
        check("read context: the store changed since the read", result.code == "context_changed" && prompts == 0 && names().contains("Eggs"), result.text)

        // One stored record: the selected row. The app's hook says which one.
        // The inserts and edits above are this test's own changes to the store, and the undo group
        // SwiftData opened for them can stay open for seconds in an app that gets no events. A
        // write that starts inside an open group joins that step, and Ergon can neither count nor
        // name it (docs/live-context.md, "Undo"). Start the next scenario from an empty undo
        // stack, which is where a write finds an app whose earlier changes are closed.
        context.processPendingChanges()
        undo?.removeAllActions()
        select("Bread")
        result = await write("markBought")
        check("record: approved write on the selected record", result.code == nil && item("Bread")?.bought == true && item("Apples")?.bought == false, result.text)
        await settle()
        check("undo: the change of a stored value is a named step", undo?.undoMenuItemTitle == "Undo Mark Bought", undo?.undoMenuItemTitle ?? "none")
        undoWrite(undo) { item("Bread")?.bought == false }
        check("undo: Undo takes the stored value back", item("Bread")?.bought == false, "\(String(describing: item("Bread")?.bought))")

        select("Coffee")
        result = await write("markBought") { select("Apples") }
        check("record: another row selected while asking", result.code == "context_changed" && result.text.contains("something else") && item("Coffee")?.bought == false && item("Apples")?.bought == false, result.text)

        select("Coffee")
        result = await write("markBought") { select() }
        check("record: nothing selected at approval", result.code == "context_changed" && item("Coffee")?.bought == false, result.text)

        select("Coffee", "Apples")
        prompts = 0
        result = await write("markBought")
        check("record: two rows selected is refused before anyone is asked", result.code != nil && prompts == 0 && item("Coffee")?.bought == false, result.text)

        select("Coffee")
        result = await write("markBought") {
            select("Apples")
            select("Coffee")
        }
        check("record: looked at another row and came back", result.code == nil && item("Coffee")?.bought == true, result.text)
    }
}
