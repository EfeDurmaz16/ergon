#if canImport(AppKit) && canImport(SwiftUI)
import AppKit
import ErgonMCP
import Foundation
import SwiftUI
import Testing

// The receivers a document app has besides a text view: a document, a table, and a model object
// that only a SwiftUI view knows. Windows are created and never ordered in, so nothing appears.

private final class TasksDocument: NSDocument {}

/// A view-based table with one column of titles.
@MainActor
private final class TaskList: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    var titles: [String]
    let table = NSTableView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))

    init(_ titles: [String]) {
        self.titles = titles
        super.init()
        table.addTableColumn(NSTableColumn(identifier: .init("title")))
        table.dataSource = self
        table.delegate = self
        table.allowsMultipleSelection = true
        table.reloadData()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { titles.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = NSTableCellView()
        let field = NSTextField(labelWithString: titles[row])
        cell.addSubview(field)
        cell.textField = field
        return cell
    }
}

/// What a SwiftUI app keeps in `@State`: the notes, the selected ones and the text being edited.
@Observable
private final class Library {
    var notes = ["Groceries", "Ideas", "Travel"]
    var selection: Set<String> = []
    var text = "first line\nsecond line"
}

extension Library: ErgonContextProviding {
    @MainActor func contextToken() -> ErgonContextToken? {
        .selection(in: self, selected: selection, content: notes)
    }
}

/// The same model without a token of its own, so Ergon reads the views.
@Observable
private final class Draft {
    var text = "alpha\nbeta"
    var rows = ["one", "two", "three"]
    var picked: Set<String> = []
}

@MainActor
struct LiveReceiverShapesTests {
    private func window(_ content: NSView? = nil, document: NSDocument? = nil) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        if let document { document.addWindowController(NSWindowController(window: window)) }
        if let content {
            content.frame = window.contentLayoutRect
            window.contentView = content
            content.layoutSubtreeIfNeeded()
        }
        return window
    }

    private func tableWindow(_ list: TaskList, document: NSDocument? = nil) -> NSWindow {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 320, height: 240))
        scroll.documentView = list.table
        let window = window(scroll, document: document)
        list.table.layoutSubtreeIfNeeded()
        return window
    }

    // MARK: A table

    @Test func aDocumentWithATableIsPinnedToItsSelectedRows() throws {
        let document = TasksDocument()
        let list = TaskList(["Buy milk", "Call Ada", "Ship it"])
        let window = tableWindow(list, document: document)
        window.makeFirstResponder(list.table)
        list.table.selectRowIndexes([0, 1], byExtendingSelection: false)

        #expect(ErgonLiveObject.current(TasksDocument.self, windows: [window], documents: []) === document)
        #expect(ErgonLiveObject.tableView(for: document) === list.table)
        let pinned = try #require(ErgonContextToken.selection(of: document))
        #expect(pinned.selection == [.init(location: 0, length: 2)])
        #expect(ErgonContextChanged.between(pinned, and: ErgonContextToken.selection(of: document)) == nil)

        list.table.selectRowIndexes([2], byExtendingSelection: false)
        #expect(ErgonContextChanged.between(pinned, and: ErgonContextToken.selection(of: document))?.cause == .selection)
    }

    @Test func renamingOrAddingARowChangesTheVersion() throws {
        let list = TaskList(["Buy milk", "Call Ada"])
        _ = tableWindow(list)
        list.table.selectRowIndexes([1], byExtendingSelection: false)
        let pinned = try #require(ErgonContextToken.selection(of: list.table))

        list.titles[1] = "Call Grace"
        list.table.reloadData()
        list.table.selectRowIndexes([1], byExtendingSelection: false)
        list.table.layoutSubtreeIfNeeded()
        #expect(ErgonContextChanged.between(pinned, and: ErgonContextToken.selection(of: list.table))?.cause == .selection)

        list.titles[1] = "Call Ada"
        list.titles.append("Ship it")
        list.table.reloadData()
        list.table.selectRowIndexes([1], byExtendingSelection: false)
        #expect(ErgonContextChanged.between(pinned, and: ErgonContextToken.selection(of: list.table))?.cause == .content)
    }

    @Test func aSelectedRowIsShownByItsTextInThePrompt() {
        let list = TaskList(["Buy milk", "Call Ada", "Ship it"])
        _ = tableWindow(list)
        list.table.selectRowIndexes([0, 2], byExtendingSelection: false)
        let preview = ActionPreview.selection("Complete", of: list.table)
        #expect(preview.detail.contains("2 rows selected"))
        #expect(preview.detail.contains("Buy milk") && preview.detail.contains("Ship it") && !preview.detail.contains("Call Ada"))
        list.table.deselectAll(nil)
        #expect(ActionPreview.selection("Complete", of: list.table).detail.contains("nothing is selected"))
    }

    @Test func theViewWithFocusHoldsTheSelection() throws {
        let list = TaskList(["Buy milk"])
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        editor.string = "notes"
        let content = NSView()
        content.addSubview(list.table)
        content.addSubview(editor)
        let window = window(content)
        window.makeFirstResponder(list.table)
        #expect(ErgonLiveObject.tableView(for: window) === list.table)
        #expect(try #require(ErgonContextToken.selection(of: window)).version != ErgonContextToken.version(ofText: "notes"))
        window.makeFirstResponder(editor)
        #expect(try #require(ErgonContextToken.selection(of: window)).version == ErgonContextToken.version(ofText: "notes"))
    }

    // MARK: A model object

    @Test func theModelOfTheFrontWindowIsCurrent() {
        let front = Library()
        let back = Library()
        let frontWindow = window()
        let backWindow = window()
        ErgonLiveObject.attach(front, to: frontWindow)
        ErgonLiveObject.attach(back, to: backWindow)
        #expect(ErgonLiveObject.current(Library.self, windows: [frontWindow, backWindow], documents: []) === front)
        #expect(ErgonLiveObject.current(Library.self, windows: [backWindow, frontWindow], documents: []) === back)
        ErgonLiveObject.detach(front)
        #expect(ErgonLiveObject.current(Library.self, windows: [frontWindow], documents: []) == nil)
        #expect(ErgonLiveObject.current(Draft.self, windows: [backWindow], documents: []) == nil)
    }

    @Test func aModelIsNotKeptAliveByItsWindow() {
        let window = window()
        weak var gone: Library?
        do {
            let model = Library()
            gone = model
            ErgonLiveObject.attach(model, to: window)
        }
        #expect(gone == nil)
        #expect(ErgonLiveObject.current(Library.self, windows: [window], documents: []) == nil)
    }

    @Test func aModelThatKeepsItsOwnSelectionAnswersForItself() throws {
        let library = Library()
        let window = window()
        ErgonLiveObject.attach(library, to: window)
        library.selection = ["Ideas", "Travel"]
        let pinned = try #require(ErgonContextToken.selection(of: library))
        #expect(pinned.items == ["Ideas", "Travel"])
        #expect(pinned.window != nil)

        library.selection = ["Travel", "Ideas"]
        #expect(ErgonContextChanged.between(pinned, and: ErgonContextToken.selection(of: library)) == nil)
        library.selection = ["Ideas"]
        #expect(ErgonContextChanged.between(pinned, and: ErgonContextToken.selection(of: library))?.cause == .selection)
        library.selection = ["Ideas", "Travel"]
        library.notes.append("Recipes")
        #expect(ErgonContextChanged.between(pinned, and: ErgonContextToken.selection(of: library))?.cause == .content)
        // Another window's model is another object, so it reads as another document in front.
        #expect(ErgonContextChanged.between(pinned, and: ErgonContextToken.selection(of: Library()))?.cause == .document)
    }

    // MARK: SwiftUI

    private struct DraftView: View {
        @Bindable var draft: Draft
        var body: some View {
            VStack {
                List(draft.rows, id: \.self, selection: $draft.picked) { Text($0) }
                TextEditor(text: $draft.text)
            }
            .frame(width: 320, height: 240)
            .ergonLive(draft)
        }
    }

    @Test func aSwiftUIWindowAttachesItsModelAndItsTextEditorIsReadable() throws {
        let draft = Draft()
        let window = window(NSHostingView(rootView: DraftView(draft: draft)))
        #expect(ErgonLiveObject.current(Draft.self, windows: [window], documents: []) === draft)

        let editor = try #require(ErgonLiveObject.textView(for: draft))
        #expect(editor.string == "alpha\nbeta")
        window.makeFirstResponder(editor)
        editor.setSelectedRange(NSRange(location: 0, length: 5))
        let pinned = try #require(ErgonContextToken.selection(of: draft))
        #expect(pinned.selection == [.init(location: 0, length: 5)])
        #expect(pinned.version == ErgonContextToken.version(ofText: "alpha\nbeta"))

        editor.setSelectedRange(NSRange(location: 6, length: 4))
        #expect(ErgonContextChanged.between(pinned, and: ErgonContextToken.selection(of: draft))?.cause == .selection)
    }

    @Test func aSwiftUIListIsATableUnderneath() throws {
        let draft = Draft()
        _ = window(NSHostingView(rootView: DraftView(draft: draft)))
        let table = try #require(ErgonLiveObject.tableView(for: draft))
        #expect(table.numberOfRows == 3)
    }

    @Test func aPinnedWriteOnAModelIsRefusedWhenItsSelectionMoves() async throws {
        let library = Library()
        let window = window()
        ErgonLiveObject.attach(library, to: window)
        library.selection = ["Ideas"]
        let tool = DynamicTool.approvalRequired(
            "deleteSelectedNotes", description: "Delete the selected notes", inputs: [],
            preview: { _ in ActionPreview(title: "Delete", detail: "") },
            run: { @MainActor _ -> String in
                guard let library = ErgonLiveObject.current(Library.self, windows: [window], documents: []) else { throw InputRejected("none") }
                try ErgonPinnedContext.verify()
                library.notes.removeAll(where: library.selection.contains)
                return "deleted"
            }
        ).pinned { ErgonContextToken.selection(of: ErgonLiveObject.current(Library.self, windows: [window], documents: [])) }
        let server = try MCPServer(
            actions: [tool], exposing: [], allowingWrites: ["deleteSelectedNotes"],
            receiptsURL: URL.temporaryDirectory.appending(path: "ergon-shapes-\(UUID()).jsonl")
        ) { _ in
            await MainActor.run { library.selection = ["Travel"] }
            return true
        }
        _ = await server.handle(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#)
        _ = await server.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        let line = try #require(await server.handle(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"deleteSelectedNotes","arguments":{}}}"#))
        #expect(line.contains("context_changed"))
        #expect(library.notes == ["Groceries", "Ideas", "Travel"])
    }
}
#endif
