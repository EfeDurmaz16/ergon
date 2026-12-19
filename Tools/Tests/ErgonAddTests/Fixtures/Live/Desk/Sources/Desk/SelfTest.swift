import AppKit
import ErgonMCP
import SwiftUI

/// `Desk --self-test`: calls every generated tool the way a client does, approves each write, and
/// changes the app while the approval is open. The windows sit far off screen and are invisible,
/// the app has no Dock icon, and the process exits with the number of failed checks.
@MainActor
enum SelfTest {
    private static var failures = 0
    /// What "the user" does while the approval prompt is up.
    private static var whileAsking: @MainActor () async -> Void = {}
    private static var server: MCPServer!
    private static var nextID = 1
    /// The text of the last approval prompt.
    private static var asked = ""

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

    private static func window(_ content: NSView? = nil, controller: NSViewController? = nil) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: 400, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        if let controller { window.contentViewController = controller }
        if let content { window.contentView = content }
        window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        window.orderFrontRegardless()
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    /// Brings `window` to the front and waits until the app's window order has said so for a
    /// while. This process is never active, so it has no main or key window and "front" is the
    /// order the window server reports. A report about an earlier reorder can arrive after a
    /// later one and put the old window back on top for a moment. A real app is not exposed to
    /// that: its main window is known to AppKit at once and is looked at first.
    private static func front(_ window: NSWindow) async {
        var steady = 0
        for _ in 0..<600 {
            if NSApp.orderedWindows.first === window {
                steady += 1
                if steady == 16 { return }
            } else {
                steady = 0
                window.orderFrontRegardless()
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
        print("note: the window order never settled on \(window.title). " + order())
    }

    /// The windows as `ErgonLiveObject.current` sees them, for a failed check.
    private static func order() -> String {
        func name(_ window: NSWindow?) -> String { window.map { ($0.windowController?.document as? PaperDocument)?.textView.string.prefix(8).description ?? $0.title } ?? "none" }
        return "main \(name(NSApp.mainWindow)), key \(name(NSApp.keyWindow)), order \(NSApp.orderedWindows.prefix(4).map { name($0) })"
    }

    /// Lets the run loop finish its pass, so the undo group of the last write is closed.
    private static func settle() async {
        try? await Task.sleep(for: .milliseconds(30))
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

    /// One string field of a read's JSON result.
    private static func field(_ name: String, of result: (text: String, code: String?)) -> String? {
        guard case .object(let fields)? = JSONValue(jsonString: result.text) else { return nil }
        return fields[name]?.stringValue
    }

    private static func run() async {
        do {
            server = try MCPServer(
                name: "Desk", actions: ErgonActions.all, exposing: ErgonActions.reads, allowingWrites: ErgonActions.writes,
                receiptsURL: URL.temporaryDirectory.appending(path: "desk-self-test-\(UUID()).jsonl")
            ) { approval in
                asked = approval.preview.detail
                await whileAsking()
                return true
            }
        } catch {
            return check("server starts", false, "\(error)")
        }
        // The scenarios call faster than any client would. The call limit has its own tests.
        server.limits.reads = nil
        server.limits.writes = nil
        _ = await server.handle(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"self-test","version":"1"}}}"#)
        _ = await server.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)

        // With no window at all, nothing runs and nobody is asked.
        var result = await call("wordCount")
        check("nothing open: a read says so", result.code != nil && result.text.contains("Open one first"), result.text)
        result = await write("completeSelectedTasks")
        check("nothing open: a write says so", result.code != nil && result.text.contains("Open"), result.text)

        await delegate()
        await document()
        await tasks()
        await library()
        await draft()
        await memo()
    }

    // The app delegate: the app's own object, not one made for the call.
    private static func delegate() async {
        // A facade over a global, marked --needs-app: inside the running app it is served.
        deskSessionNotes = ["one"]
        let notes = await call("sessionNotes")
        check("needs the app: served inside the running app", notes.code == nil && notes.text.contains("one"), notes.text)
        deskSessionNotes = []
        var result = await call("openedFileCount")
        check("app delegate: without one a read says so", result.code != nil && result.text.contains("as its app delegate"), result.text)
        let own = DeskDelegate()
        own.openedFiles = ["a.txt", "b.txt"]
        NSApp.delegate = own
        defer { NSApp.delegate = nil }
        result = await call("openedFileCount")
        check("app delegate: a read sees the app's own state", result.text == "2", result.text)
        result = await write("clearOpenedFiles") { NSApp.delegate = DeskDelegate() }
        check("app delegate: replaced while asking, nothing is written", result.code == "context_changed" && own.openedFiles.count == 2, result.text)
        NSApp.delegate = own
        result = await write("clearOpenedFiles")
        check("app delegate: an approved write changes the app's own object", result.code == nil && own.openedFiles.isEmpty, result.text)
    }

    // An NSDocument and the NSTextView subclass in its window.
    private static func document() async {
        let paper = PaperDocument()
        paper.textView.string = "hello world from desk"
        let window = window(paper.textView)
        paper.addWindowController(NSWindowController(window: window))
        window.makeFirstResponder(paper.textView)
        defer { window.orderOut(nil) }

        var result = await call("wordCount")
        check("NSDocument: read on the open document", result.text == "4", result.text)
        result = await write("appendSignature")
        check("NSDocument: approved write", result.code == nil && paper.textView.string.hasSuffix("-- Sent from Desk"), result.text + " / " + paper.textView.string.debugDescription)

        await twoDocuments()
        await menuCommands()
        window.orderFrontRegardless()

        paper.textView.string = "hello world"
        // Setting the string goes around undo, so the steps registered for the old text are no
        // longer valid. Undoing one would raise, and AppKit would swallow that and end this task.
        paper.textView.undoManager?.removeAllActions()
        paper.textView.setSelectedRange(NSRange(location: 0, length: 5))
        result = await write("uppercaseSelection")
        check("NSTextView: approved write on the selection", result.code == nil && paper.textView.string == "HELLO world", result.text)
        check("NSTextView: the prompt showed the change", asked.contains("1 line removed, 1 added, from line 1.\n\n- hello world\n+ HELLO world"), asked)
        // A text view with undo on: known to be undoable before the first run. The step keeps the
        // name the app gave it, and the next prompt says that name.
        let undo = paper.textView.undoManager
        await settle()
        check("undo: the prompt of a text write says it can be undone", asked.hasSuffix("Can be undone: Edit > Undo Uppercase Selection."), asked)
        check("undo: the text write is one step with the app's name", undo?.undoMenuItemTitle == "Undo Uppercase", undo?.undoMenuItemTitle ?? "none")
        undo?.undo()
        check("undo: Undo takes the text write back", paper.textView.string == "hello world", paper.textView.string)
        undo?.redo()

        paper.textView.setSelectedRange(NSRange(location: 6, length: 5))
        result = await write("uppercaseSelection") { paper.textView.setSelectedRange(NSRange(location: 0, length: 5)) }
        check("NSTextView: selection moved while asking", result.code == "context_changed" && paper.textView.string == "HELLO world", result.text)

        paper.textView.setSelectedRange(NSRange(location: 6, length: 5))
        result = await write("uppercaseSelection") { paper.textView.string = "HELLO there" }
        check("NSTextView: text edited while asking", result.code == "context_changed" && paper.textView.string == "HELLO there", result.text)

        // Read, then write to exactly what was read.
        paper.textView.string = "read then write"
        paper.textView.setSelectedRange(NSRange(location: 0, length: 4))
        let read = await call("uppercaseSelectionContext")
        let reference = field("context", of: read) ?? ""
        check("read context: the read returns the selection and a reference", field("excerpt", of: read)?.contains("read") == true && !reference.isEmpty && field("document", of: read) == paper.displayName, read.text)
        result = await write("uppercaseSelection", arguments: #"{"context":"\#(reference)"}"#)
        check("read context: a write with the reference of the current state runs", result.code == nil && paper.textView.string == "READ then write", result.text)
        // The write changed the text, so the same reference now stands for something that is gone.
        asked = ""
        result = await write("uppercaseSelection", arguments: #"{"context":"\#(reference)"}"#)
        check("read context: a stale reference is refused before anyone is asked", result.code == "context_changed" && asked.isEmpty && result.text.contains("not what was read") && paper.textView.string == "READ then write", result.text + " / " + asked)
    }

    // A menu command as a tool: `reverseLines` is bound with `--receiver menu`, so generated code
    // looks up no object. It goes where the Text menu would send it and follows its enabled state.
    private static func menuCommands() async {
        let before = NSApp.mainMenu
        let main = NSMenu()
        let text = NSMenu(title: "Text")
        text.addItem(withTitle: "Make Uppercase", action: #selector(PaperTextView.uppercaseSelection(_:)), keyEquivalent: "")
        text.addItem(withTitle: "Reverse Lines", action: #selector(PaperTextView.reverseLines(_:)), keyEquivalent: "")
        main.addItem(withTitle: "Text", action: nil, keyEquivalent: "").submenu = text
        NSApp.mainMenu = main
        defer { NSApp.mainMenu = before }

        // No window: nothing in the app handles the command, as the gray menu item says.
        // Windows the scenarios above left open would be a place for it to go.
        for window in NSApp.windows { window.orderOut(nil) }
        asked = ""
        var result = await write("reverseLines")
        check("menu: with no window the command is unavailable and nobody is asked", result.code == "command_unavailable" && asked.isEmpty, result.text)

        func open(_ text: String) -> (document: PaperDocument, window: NSWindow) {
            let document = PaperDocument()
            document.textView.string = text
            let window = self.window(document.textView)
            document.addWindowController(NSWindowController(window: window))
            window.makeFirstResponder(document.textView)
            return (document, window)
        }
        let (paper, window) = open("one\ntwo\nthree")
        defer {
            window.orderOut(nil)
            paper.close()
        }
        await front(window)

        result = await write("reverseLines")
        check("menu: an approved command runs on the front document", result.code == nil && paper.textView.string == "three\ntwo\none", result.text + " / " + paper.textView.string)
        check("menu: the prompt names the command", asked.contains("Runs the menu command Reverse Lines"), asked)
        await settle()
        let undo = paper.textView.undoManager
        check("menu: the command is a named undo step", undo?.undoMenuItemTitle == "Undo Reverse Lines", undo?.undoMenuItemTitle ?? "none")
        undo?.undo()
        check("menu: Undo puts the lines back", paper.textView.string == "one\ntwo\nthree", paper.textView.string)

        // The app's own rule: a document that cannot be edited has the command gray.
        paper.textView.isEditable = false
        asked = ""
        result = await write("reverseLines")
        check("menu: a disabled command is refused before anyone is asked", result.code == "command_unavailable" && asked.isEmpty && result.text.contains("disabled in the menu") && paper.textView.string == "one\ntwo\nthree", result.text + " / " + asked)
        // The same rule for an action bound with --receiver current that is also a menu command.
        paper.textView.setSelectedRange(NSRange(location: 0, length: 3))
        result = await write("uppercaseSelection")
        check("menu: a bound action follows its menu item's state", result.code == "command_unavailable" && asked.isEmpty && paper.textView.string == "one\ntwo\nthree", result.text + " / " + asked)
        paper.textView.isEditable = true

        result = await write("reverseLines") { paper.textView.isEditable = false }
        check("menu: a command disabled while asking does not run", result.code == "command_unavailable" && !asked.isEmpty && paper.textView.string == "one\ntwo\nthree", result.text)
        paper.textView.isEditable = true

        // A command found by its titles, as `ergon add "menu:Text > Make Uppercase"` names it.
        paper.textView.setSelectedRange(NSRange(location: 0, length: 3))
        result = await write("makeUppercase")
        check("menu: a command named by its titles runs", result.code == nil && paper.textView.string == "ONE\ntwo\nthree", result.text + " / " + paper.textView.string)
        paper.textView.undoManager?.undo()
        text.item(withTitle: "Make Uppercase")?.title = "Capitalize"
        asked = ""
        result = await write("makeUppercase")
        check("menu: a renamed menu item is reported, not guessed", result.code == "command_unavailable" && asked.isEmpty && result.text.contains("has no command"), result.text)
        text.item(withTitle: "Capitalize")?.title = "Make Uppercase"
        text.item(withTitle: "Make Uppercase")?.action = nil
        asked = ""
        result = await write("makeUppercase")
        check("menu: a command SwiftUI turned off in the background says the app must be in front", result.code == "command_unavailable" && asked.isEmpty && result.text.contains("not the one in front"), result.text)
        text.item(withTitle: "Make Uppercase")?.action = #selector(PaperTextView.uppercaseSelection(_:))

        // Another document in front at approval: the command would go there, so it does not run.
        var other: (document: PaperDocument, window: NSWindow)?
        result = await write("reverseLines") {
            let opened = open("a\nb")
            await front(opened.window)
            other = opened
        }
        check("menu: another document in front at approval", result.code == "context_changed" && paper.textView.string == "one\ntwo\nthree" && other?.document.textView.string == "a\nb", result.text + " / " + order())
        other?.window.orderOut(nil)
        other?.document.close()
    }

    // Two documents: a write lands on the one that was in front when the user was asked, or nowhere.
    private static func twoDocuments() async {
        func open(_ text: String) -> (document: PaperDocument, window: NSWindow) {
            let document = PaperDocument()
            document.textView.string = text
            let window = self.window(document.textView)
            document.addWindowController(NSWindowController(window: window))
            return (document, window)
        }

        // New documents: the one above already got its signature, so the same call on it within
        // 10 minutes would be refused as a duplicate before anyone is asked.
        let (first, firstWindow) = open("first")
        defer {
            firstWindow.orderOut(nil)
            first.close()
        }

        // Another document comes to the front while the prompt is up, and stays there.
        var other: (document: PaperDocument, window: NSWindow)?
        await front(firstWindow)
        var result = await write("appendSignature") {
            let opened = open("second")
            await front(opened.window)
            other = opened
        }
        guard let second = other else { return check("two documents: the second one opens", false, "nobody was asked: " + result.text + " / " + order()) }
        check("two documents: the other one in front at approval", result.code == "context_changed" && first.textView.string == "first" && second.document.textView.string == "second", result.text + " / " + first.textView.string + " / " + second.document.textView.string + " / " + order())

        // The user looks at the other document and comes back before approving.
        await front(firstWindow)
        result = await write("appendSignature") {
            await front(second.window)
            await front(firstWindow)
        }
        check("two documents: back on the first one at approval", result.code == nil && first.textView.string == "first\n-- Sent from Desk" && second.document.textView.string == "second", result.text + " / " + first.textView.string + " / " + order())
        result = await call("wordCount")
        check("two documents: a read follows the front document", result.text == "5", result.text)

        // The same call on the other document is another write. On the same one it is a duplicate.
        await front(second.window)
        result = await write("appendSignature")
        check("two documents: the same call on the other document runs", result.code == nil && second.document.textView.string == "second\n-- Sent from Desk", result.text + " / " + second.document.textView.string)
        result = await write("appendSignature")
        check("two documents: the same call on the same document is a duplicate", result.code == "duplicate" && second.document.textView.string == "second\n-- Sent from Desk", "\(result)")

        // The document the user was asked about is closed while the prompt is up.
        let third = open("third")
        await front(third.window)
        result = await write("appendSignature") {
            third.window.orderOut(nil)
            third.document.close()
        }
        check("two documents: the approved one closed while asking", result.code == "context_changed" && second.document.textView.string == "second\n-- Sent from Desk" && first.textView.string == "first\n-- Sent from Desk", result.text)
        second.window.orderOut(nil)
        second.document.close()
    }

    // A table in a view controller: the selected rows.
    private static func tasks() async {
        let controller = TasksViewController()
        let window = window(controller: controller)
        controller.table.reloadData()
        window.makeFirstResponder(controller.table)
        defer { window.orderOut(nil) }

        controller.table.selectRowIndexes([0, 2], byExtendingSelection: false)
        var result = await call("selectedTaskTitles")
        check("table: read of the selected rows", result.text.contains("Buy milk") && result.text.contains("Ship it") && !result.text.contains("Call Ada"), result.text)
        result = await write("completeSelectedTasks")
        check("table: approved write on the selected rows", result.code == nil && controller.tasks.map(\.done) == [true, false, true], result.text)
        // The action registers an undo without a name. Ergon names the step, and says so next time.
        check("undo: before the first run of a table write the prompt does not promise", asked.hasSuffix("It may not be possible to undo this."), asked)
        check("undo: a step without a name gets a readable one", controller.undoManager?.undoMenuItemTitle == "Undo Complete Selected Tasks", controller.undoManager?.undoMenuItemTitle ?? "none")
        await settle()
        controller.undoManager?.undo()
        check("undo: Undo takes the table write back", controller.tasks.map(\.done) == [false, false, false], "\(controller.tasks.map(\.done))")
        controller.undoManager?.redo()

        controller.table.selectRowIndexes([1], byExtendingSelection: false)
        result = await write("completeSelectedTasks") { controller.table.selectRowIndexes([0], byExtendingSelection: false) }
        check("table: another row selected while asking", result.code == "context_changed" && !controller.tasks[1].done, result.text)
        check("undo: after a run that left a step the prompt says it can be undone", asked.hasSuffix("Can be undone: Edit > Undo Complete Selected Tasks."), asked)

        controller.table.selectRowIndexes([1], byExtendingSelection: false)
        result = await write("completeSelectedTasks") {
            controller.tasks.append(TaskItem(title: "New"))
            controller.table.reloadData()
            controller.table.selectRowIndexes([1], byExtendingSelection: false)
        }
        check("table: a row added while asking", result.code == "context_changed" && !controller.tasks[1].done, result.text)

        controller.table.selectRowIndexes([1], byExtendingSelection: false)
        let read = await call("completeSelectedTasksContext")
        check("read context: a table read returns the selected rows", field("excerpt", of: read)?.contains("Call Ada") == true, read.text)
        controller.table.selectRowIndexes([0], byExtendingSelection: false)
        asked = ""
        result = await write("completeSelectedTasks", arguments: #"{"context":"\#(field("context", of: read) ?? "")"}"#)
        check("read context: another row selected since the read", result.code == "context_changed" && asked.isEmpty && !controller.tasks[1].done, result.text)
    }

    // A SwiftUI window whose model keeps the selection.
    private static func library() async {
        let library = Library()
        let window = window(NSHostingView(rootView: LibraryView(library: library)))
        defer { window.orderOut(nil) }

        var result = await call("noteTitles")
        check("SwiftUI model: read finds the window's model", result.text.contains("Groceries"), result.text)

        library.selection = ["n2"]
        result = await write("deleteSelectedNotes")
        check("SwiftUI model: approved write", result.code == nil && library.notes.map(\.id) == ["n1", "n3"], result.text)

        library.selection = ["n1"]
        result = await write("deleteSelectedNotes") { library.selection = ["n3"] }
        check("SwiftUI model: selection changed while asking", result.code == "context_changed" && library.notes.count == 2, result.text)
        // Library.deleteSelectedNotes registers no undo. The first run found that out.
        check("undo: a write that left nothing to undo says so in the next prompt", asked.hasSuffix("This cannot be undone. The last time it ran, it left nothing to undo."), asked)

        library.selection = ["n1"]
        let other = Library()
        var second: NSWindow?
        result = await write("deleteSelectedNotes") {
            other.selection = ["n1"]
            second = self.window(NSHostingView(rootView: LibraryView(library: other)))
        }
        check("SwiftUI model: another window in front while asking", result.code == "context_changed" && library.notes.count == 2 && other.notes.count == 3, result.text)
        second?.orderOut(nil)
    }

    // A SwiftUI TextEditor: the selection is in the text view under it.
    private static func draft() async {
        let draft = Draft()
        let window = window(NSHostingView(rootView: DraftView(draft: draft)))
        defer { window.orderOut(nil) }
        guard let editor = ErgonLiveObject.textView(for: draft) else {
            return check("SwiftUI TextEditor: its text view is found", false, "no text view under the TextEditor")
        }
        window.makeFirstResponder(editor)

        editor.setSelectedRange(NSRange(location: 6, length: 4))
        var result = await write("quoteSelection")
        check("SwiftUI TextEditor: approved write on the selection", result.code == nil && editor.string == "alpha \"beta\" gamma", result.text + " / " + editor.string)
        check("SwiftUI TextEditor: the prompt showed the change", asked.contains("- alpha beta gamma\n+ alpha \"beta\" gamma"), asked)

        editor.setSelectedRange(NSRange(location: 0, length: 5))
        result = await write("quoteSelection") { editor.setSelectedRange(NSRange(location: 13, length: 5)) }
        check("SwiftUI TextEditor: selection moved while asking", result.code == "context_changed" && editor.string == "alpha \"beta\" gamma", result.text)
    }

    private struct MemoHost: View {
        @State var memo = MemoFile(text: "first\n\nsecond\n\nthird")
        var body: some View { MemoView(document: $memo) }
    }

    // A value type document: found through the binding its view handed over.
    private static func memo() async {
        let window = window(NSHostingView(rootView: MemoHost()))
        defer { window.orderOut(nil) }
        guard let box = ErgonLiveObject.current(ErgonLiveValue<MemoFile>.self) else {
            return check("FileDocument value: its binding is found", false, "no live value in the front window")
        }

        var result = await call("lineCount")
        check("FileDocument value: read on the open memo", result.text == "5", result.text)

        result = await write("removeEmptyLines") { box.value.text += "\nlate" }
        check("FileDocument value: edited while asking", result.code == "context_changed" && box.value.text.hasSuffix("third\nlate"), result.text)

        box.value.text = "first\n\nsecond\n\nthird"
        // Let the TextEditor show the new text, as it has long done when a person asks.
        try? await Task.sleep(for: .milliseconds(200))
        result = await write("removeEmptyLines")
        check("FileDocument value: approved write goes back through the binding", result.code == nil && box.value.text == "first\nsecond\nthird", result.text + " / " + box.value.text)
        check("FileDocument value: the prompt showed the change", asked.contains("2 lines removed, from line 2.") && asked.contains("- \n  second\n- "), asked)
    }
}
