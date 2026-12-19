#if canImport(AppKit)
import AppKit
import ErgonMCP
import Foundation
import Testing

// A live write is a named step on the app's undo stack, and the prompt says when it is not.

private final class Counter: NSResponder {
    var value = 0
    let manager = UndoManager()
    override var undoManager: UndoManager? { manager }

    func add(named name: String? = nil) {
        manager.registerUndo(withTarget: self) { $0.value -= 1 }
        if let name { manager.setActionName(name) }
        value += 1
    }
}

private final class Rows: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    var titles = ["one", "two", "three"]
    func numberOfRows(in tableView: NSTableView) -> Int { titles.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = NSTableCellView()
        let field = NSTextField(labelWithString: titles[row])
        cell.addSubview(field)
        cell.textField = field
        return cell
    }
}

@MainActor
@Suite(.serialized)
struct ContextUndoTests {
    private final class Asked: @unchecked Sendable {
        var prompts: [String] = []
    }

    private func server(_ name: String, on object: AnyObject?, asked: Asked, run: @escaping @MainActor () -> Void) throws -> MCPServer {
        let holder = Holder(object)
        let tool = DynamicTool.approvalRequired(
            name, description: "Change it", inputs: [],
            preview: { _ in ActionPreview(title: name, detail: "") },
            run: { @MainActor _ -> String in
                run()
                return "done"
            }
        )
        .registersUndo(as: "Add One") { holder.object }
        .repeatable()
        return try MCPServer(
            actions: [tool], exposing: [], allowingWrites: [name],
            receiptsURL: URL.temporaryDirectory.appending(path: "ergon-undo-\(UUID()).jsonl")
        ) { approval in
            asked.prompts.append(approval.preview.detail)
            return true
        }
    }

    private final class Holder: @unchecked Sendable {
        weak var object: AnyObject?
        init(_ object: AnyObject?) { self.object = object }
    }

    private func call(_ server: MCPServer, _ name: String, id: Int) async {
        if id == 2 {
            _ = await server.handle(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#)
            _ = await server.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        }
        _ = await server.handle(#"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{"name":"\#(name)","arguments":{}}}"#)
    }

    @Test func aStepWithoutANameGetsOneAndTheNextPromptSaysIt() async throws {
        let counter = Counter()
        let asked = Asked()
        let server = try server("addUnnamed", on: counter, asked: asked) { counter.add() }
        await call(server, "addUnnamed", id: 2)
        #expect(asked.prompts == ["It may not be possible to undo this."])
        #expect(counter.manager.undoMenuItemTitle == "Undo Add One")
        await call(server, "addUnnamed", id: 3)
        #expect(asked.prompts.last == "Can be undone: Edit > Undo Add One.")
    }

    @Test func aGroupClosedBeforeTheWriteReturnsStillCarriesTheNameAndIsOneStep() async throws {
        // What the run loop does between the passes of an async write: the group is closed by
        // the time Ergon looks again.
        let counter = Counter()
        counter.manager.groupsByEvent = false
        let asked = Asked()
        let server = try server("addClosed", on: counter, asked: asked) {
            counter.manager.beginUndoGrouping()
            counter.add()
            counter.manager.endUndoGrouping()
        }
        await call(server, "addClosed", id: 2)
        #expect(counter.manager.groupingLevel == 0)
        #expect(counter.manager.undoMenuItemTitle == "Undo Add One")
        counter.manager.undo()
        #expect(counter.value == 0)
        #expect(!counter.manager.canUndo)
    }

    @Test func theAppsOwnNameIsKeptAndShown() async throws {
        let counter = Counter()
        let asked = Asked()
        let server = try server("addNamed", on: counter, asked: asked) { counter.add(named: "Increment") }
        await call(server, "addNamed", id: 2)
        #expect(counter.manager.undoMenuItemTitle == "Undo Increment")
        await call(server, "addNamed", id: 3)
        #expect(asked.prompts.last == "Can be undone: Edit > Undo Increment.")
    }

    @Test func aWriteThatLeftNothingSaysSoNextTime() async throws {
        let counter = Counter()
        let asked = Asked()
        let server = try server("addSilently", on: counter, asked: asked) { counter.value += 1 }
        await call(server, "addSilently", id: 2)
        #expect(!counter.manager.canUndo)
        await call(server, "addSilently", id: 3)
        #expect(asked.prompts.last == "This cannot be undone. The last time it ran, it left nothing to undo.")
    }

    @Test func withNoUndoManagerThePromptSaysItCannotBeUndone() async throws {
        let asked = Asked()
        let plain = NSObject()
        let server = try server("addNowhere", on: plain, asked: asked) {}
        await call(server, "addNowhere", id: 2)
        #expect(asked.prompts == ["This cannot be undone."])
    }

    @Test func aTextViewWithUndoOnIsKnownBeforeTheFirstRun() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let text = NSTextView(frame: window.contentLayoutRect)
        window.contentView = text
        text.allowsUndo = true
        #expect(ErgonUndoStep.note(for: text, tool: "neverRan", actionName: "Sort Lines") == "Can be undone: Edit > Undo Sort Lines.")
        text.allowsUndo = false
        #expect(ErgonUndoStep.note(for: text, tool: "neverRan", actionName: "Sort Lines") == "This cannot be undone.")
    }

    @Test func aTableTokenDoesNotChangeWhenTheTableCatchesUpAfterAReload() async throws {
        let rows = Rows()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let table = NSTableView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("title")))
        table.dataSource = rows
        table.delegate = rows
        let scroll = NSScrollView(frame: table.frame)
        scroll.documentView = table
        window.contentView = scroll
        window.makeFirstResponder(table)

        // As after an undo that restores the rows: reload, select, and ask at once.
        table.reloadData()
        table.selectRowIndexes([1], byExtendingSelection: false)
        try #require(table.selectedRowIndexes == [1])
        let rightAfter = ErgonContextToken.selection(of: table)
        scroll.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        #expect(rightAfter != nil && rightAfter == ErgonContextToken.selection(of: table))
        #expect(rightAfter?.items == ["1:two"], "\(String(describing: rightAfter))")
    }
}
#endif
