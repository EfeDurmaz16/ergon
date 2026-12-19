import Foundation

#if canImport(AppKit)
import AppKit

/// Finds the live object the user is working in: the front document, its window, or the text view
/// that has focus. `ergon add --receiver current` generates calls to it.
///
/// A fresh `MyDocument()` is not the document on screen. An action on a live object has to run on
/// the one the user sees, and which one that is changes with every click.
@MainActor
public enum ErgonLiveObject {
    /// The current object of type `T`, or nil when there is none, for example when no document
    /// is open or the process is not the running app.
    ///
    /// The search starts at the front window and depends on what `T` is:
    /// - a document: the front window's document, then the other open documents, front to back
    /// - a window or window controller: the front one, then the others, front to back
    /// - a view controller, view or other responder: the first responder and its chain in the
    ///   front window, so a split editor gives the pane with focus, then the window's view tree
    /// - `NSApplication` and `NSDocumentController`: the shared instance
    /// - the app delegate's class: `NSApp.delegate`, the one object that lives as long as the app
    /// - a model object that is not an AppKit class, such as an `@Observable` class a SwiftUI
    ///   window shows: the one attached to the front window with ``attach(_:to:)``, then the ones
    ///   attached to the windows behind it
    public static func current<T>(_ type: T.Type = T.self) -> T? {
        guard let app = NSApp else { return nil }
        return current(type, windows: frontToBack, documents: app.orderedDocuments, application: app)
    }

    /// The app's visible windows, front to back. A sheet stands in for the window it is attached to.
    package static var frontToBack: [NSWindow] {
        guard let app = NSApp else { return [] }
        var windows: [NSWindow] = []
        for window in ([app.mainWindow, app.keyWindow].compactMap { $0 } + app.orderedWindows) {
            let host = window.sheetParent ?? window
            if host.isVisible, !windows.contains(where: { $0 === host }) { windows.append(host) }
        }
        return windows
    }

    /// The same search over given windows and documents, front to back.
    package static func current<T>(
        _ type: T.Type, windows: [NSWindow], documents: [NSDocument], application: NSApplication? = nil
    ) -> T? {
        if type is NSApplication.Type { return application as? T }
        if type is NSDocumentController.Type { return NSDocumentController.shared as? T }
        if let delegate = application?.delegate as? T { return delegate }
        if type is NSDocument.Type {
            for window in windows { if let match = window.windowController?.document as? T { return match } }
            return documents.lazy.compactMap { $0 as? T }.first
        }
        if type is NSWindow.Type { return windows.lazy.compactMap { $0 as? T }.first }
        if type is NSWindowController.Type { return windows.lazy.compactMap { $0.windowController as? T }.first }
        for window in windows {
            if let match: T = inResponderChain(of: window) ?? inTree(of: window) { return match }
        }
        // Not an AppKit class: a model attached to a window, or a protocol the document adopts.
        for window in windows {
            if let match = attachments.objects(in: window).lazy.compactMap({ $0 as? T }).first { return match }
            if let match = window.windowController as? T ?? window.windowController?.document as? T { return match }
        }
        return documents.lazy.compactMap { $0 as? T }.first
    }

    // MARK: Model objects

    /// Says that `window` shows `object`, so `current` can find a model that no AppKit object
    /// leads to. Both are held weakly. In SwiftUI, `.ergonLive(model)` on a view does this.
    ///
    /// A window can show several objects, and attaching the same pair twice changes nothing.
    public static func attach(_ object: AnyObject, to window: NSWindow) {
        attachments.add(object, window)
    }

    /// Undoes ``attach(_:to:)`` for every window, or for one.
    package static func detach(_ object: AnyObject, from window: NSWindow? = nil) {
        attachments.remove(object, window)
    }

    /// The window `object` was attached to.
    static func window(showing object: AnyObject) -> NSWindow? {
        attachments.window(of: object)
    }

    private static var attachments = Attachments()

    private struct Attachments {
        private struct Pair {
            weak var object: AnyObject?
            weak var window: NSWindow?
        }
        private var pairs: [Pair] = []

        mutating func add(_ object: AnyObject, _ window: NSWindow) {
            pairs.removeAll { $0.object == nil || $0.window == nil }
            if !pairs.contains(where: { $0.object === object && $0.window === window }) {
                pairs.append(Pair(object: object, window: window))
            }
        }

        mutating func remove(_ object: AnyObject, _ window: NSWindow?) {
            pairs.removeAll { $0.object == nil || $0.window == nil || ($0.object === object && (window == nil || $0.window === window)) }
        }

        func objects(in window: NSWindow) -> [AnyObject] {
            pairs.filter { $0.window === window }.compactMap(\.object)
        }

        func window(of object: AnyObject) -> NSWindow? {
            pairs.first { $0.object === object && $0.window != nil }?.window
        }
    }

    private static func inResponderChain<T>(of window: NSWindow) -> T? {
        var responder = window.firstResponder
        while let next = responder {
            if let match = next as? T { return match }
            responder = next.nextResponder
        }
        return nil
    }

    private static func inTree<T>(of window: NSWindow) -> T? {
        if let controller = window.contentViewController, let match: T = inControllers(controller) { return match }
        return window.contentView.flatMap { inViews($0) }
    }

    private static func inControllers<T>(_ controller: NSViewController) -> T? {
        if let match = controller as? T { return match }
        return controller.children.lazy.compactMap { inControllers($0) as T? }.first
    }

    static func inViews<T>(_ view: NSView) -> T? {
        if let match = view as? T { return match }
        return view.subviews.lazy.compactMap { inViews($0) as T? }.first
    }

    /// The view that holds the selection of `object`: a text view or a table.
    enum SelectionSource {
        case text(NSTextView)
        case table(NSTableView)
    }

    /// The text view whose selection stands for `object`: the object itself, or the focused text
    /// view of its window, or the first one in its views. Field editors do not count. A SwiftUI
    /// `TextEditor` is a text view underneath, so a model attached to its window finds it.
    public static func textView(for object: Any) -> NSTextView? {
        if case .text(let view)? = selectionSource(for: object, tables: false) { return view }
        return nil
    }

    /// The table whose selected rows stand for `object`, found the same way. An outline view is a
    /// table, and so is a SwiftUI `List` or `Table` underneath.
    public static func tableView(for object: Any) -> NSTableView? {
        if case .table(let view)? = selectionSource(for: object, texts: false) { return view }
        return nil
    }

    /// Where the selection of `object` is. The view with focus wins: in a window with a list and
    /// an editor, the selection the user sees highlighted is the one in the view they clicked
    /// last. Without focus on either, the first text view, then the first table.
    static func selectionSource(for object: Any, texts: Bool = true, tables: Bool = true) -> SelectionSource? {
        if let view = object as? NSTextView { return texts ? .text(view) : nil }
        if let view = object as? NSTableView { return tables ? .table(view) : nil }
        let window: NSWindow?
        var root: NSView?
        switch object {
        case let document as NSDocument: window = document.windowControllers.lazy.compactMap(\.window).first
        case let controller as NSWindowController: window = controller.window
        case let found as NSWindow: window = found
        case let controller as NSViewController:
            root = controller.isViewLoaded ? controller.view : nil
            window = root?.window
        case let view as NSView:
            root = view
            window = view.window
        default:
            // A model object: the window it was attached to.
            guard let shown = Self.window(showing: object as AnyObject) else { return nil }
            window = shown
        }
        var responder = window?.firstResponder
        while let next = responder {
            if let view = next as? NSView, root.map(view.isDescendant(of:)) ?? true {
                if texts, let text = view as? NSTextView, !text.isFieldEditor { return .text(text) }
                if tables, let table = view as? NSTableView { return .table(table) }
            }
            responder = next.nextResponder
        }
        guard let top = root ?? window?.contentView else { return nil }
        if texts, let text = first(in: top, where: { (view: NSTextView) in !view.isFieldEditor }) { return .text(text) }
        if tables, let table: NSTableView = first(in: top, where: { _ in true }) { return .table(table) }
        return nil
    }

    private static func first<V: NSView>(in view: NSView, where accept: (V) -> Bool) -> V? {
        if let match = view as? V, accept(match) { return match }
        for subview in view.subviews { if let match: V = first(in: subview, where: accept) { return match } }
        return nil
    }

    /// The text a row shows, cell by cell. The row's views are made when they are not loaded:
    /// right after `reloadData` or for a row out of sight. A token that only read loaded views
    /// would change by itself when the table caught up, and refuse a write nobody touched.
    static func text(ofRow row: Int, in table: NSTableView) -> [String] {
        guard row >= 0, row < table.numberOfRows else { return [] }
        return (0..<max(table.numberOfColumns, 1)).flatMap { column -> [String] in
            guard let cell = table.view(atColumn: column, row: row, makeIfNecessary: true) else { return [] }
            return labels(in: cell)
        }
    }

    private static func labels(in view: NSView) -> [String] {
        if let field = view as? NSTextField { return field.stringValue.isEmpty ? [] : [field.stringValue] }
        return view.subviews.flatMap { labels(in: $0) }
    }

    static func identity(_ object: AnyObject) -> String {
        ErgonObjectIdentity.of(object)
    }
}

extension ErgonContextToken {
    /// The selection context of a live object, for `--context selection`.
    ///
    /// An object that adopts ``ErgonContextProviding`` answers for itself. Otherwise the token
    /// comes from the view that holds its selection: `object` if it is a text view or a table,
    /// else the one with focus in its document, window or view, or in the window a model object
    /// is attached to.
    ///
    /// - Text: the version is a digest of the whole text, so any edit changes it, an undo included.
    /// - Table, outline, SwiftUI `List`: the selection is the selected rows and the text they
    ///   show, and the version is the number of rows. So selecting other rows, renaming a selected
    ///   one, and adding or removing a row all change the token. An edit that changes none of
    ///   these is not seen: adopt ``ErgonContextProviding`` when that matters.
    ///
    /// Nil when there is no object, or nothing to read a selection from.
    @MainActor
    public static func selection(of object: Any?) -> ErgonContextToken? {
        guard let object else { return nil }
        if let provider = object as? ErgonContextProviding {
            guard var token = provider.contextToken() else { return nil }
            // A model does not know its window. With it, another window in front is named as such.
            if token.window == nil, let window = ErgonLiveObject.window(showing: object as AnyObject) {
                token.window = ErgonLiveObject.identity(window)
            }
            return token
        }
        // A value a window edits: what it holds is part of the version, whatever view shows it.
        let held = (object as? ErgonAnyLiveValue).flatMap { $0.anyValue as? AnyHashable }.map { ":value:\($0.hashValue)" } ?? ""
        guard let source = ErgonLiveObject.selectionSource(for: object) else {
            guard !held.isEmpty else { return nil }
            let window = ErgonLiveObject.window(showing: object as AnyObject)
            return ErgonContextToken(
                object: ErgonLiveObject.identity(object as AnyObject), document: ErgonLiveObject.identity(object as AnyObject),
                window: window.map { ErgonLiveObject.identity($0) }, version: held, selection: [])
        }
        let view: NSView
        var version: String
        let selection: [Selection]
        var items: [String] = []
        switch source {
        case .text(let text):
            view = text
            version = Self.version(ofText: text.string)
            selection = text.selectedRanges.map { Selection(location: $0.rangeValue.location, length: $0.rangeValue.length) }
        case .table(let table):
            view = table
            let rows = table.selectedRowIndexes
            version = "rows:\(table.numberOfRows)"
            selection = rows.rangeView.map { Selection(location: $0.lowerBound, length: $0.count) }
            // What the selected rows show is part of what was approved, so a rename counts.
            items = rows.map { "\($0):" + ErgonLiveObject.text(ofRow: $0, in: table).joined(separator: "\u{1F}") }
        }
        // The value is what the write changes. A view that shows it can lag behind it for a moment.
        if !held.isEmpty { version = held }
        let document: AnyObject = view.window?.windowController?.document as AnyObject?
            ?? (view as? NSTextView)?.textStorage ?? (object as AnyObject)
        return ErgonContextToken(
            object: ErgonLiveObject.identity(object as AnyObject),
            document: ErgonLiveObject.identity(document),
            window: view.window.map { ErgonLiveObject.identity($0) },
            version: version, selection: selection, items: items)
    }
}

extension ActionPreview {
    /// The plain approval text for a write on the current selection: the document's name, how
    /// much is selected, and the selected text. Used when the app wrote no preview of its own.
    @MainActor
    public static func selection(_ title: String, of object: Any?, limit: Int = 2000) -> ActionPreview {
        guard let object, let source = ErgonLiveObject.selectionSource(for: object) else {
            return ActionPreview(title: title, detail: "Runs on the current selection.")
        }
        let view: NSTextView
        switch source {
        case .text(let text): view = text
        case .table(let table):
            let name = (table.window?.windowController?.document as? NSDocument)?.displayName ?? table.window?.title ?? "Untitled"
            let rows = Array(table.selectedRowIndexes)
            guard !rows.isEmpty else { return ActionPreview(title: title, detail: "\(name): nothing is selected.") }
            var lines = rows.prefix(50).map { row -> String in
                let text = ErgonLiveObject.text(ofRow: row, in: table).joined(separator: "  ")
                return text.isEmpty ? "Row \(row + 1)" : text
            }
            if rows.count > 50 { lines.append("[\(rows.count - 50) more rows]") }
            return ActionPreview(
                title: title,
                detail: "\(name): \(rows.count) \(rows.count == 1 ? "row" : "rows") selected.\n\n" + lines.joined(separator: "\n"))
        }
        let text = view.string as NSString
        let ranges = view.selectedRanges.map(\.rangeValue).filter { NSMaxRange($0) <= text.length }
        let selected = ranges.map { text.substring(with: $0) }.joined(separator: "\n")
        let name = (view.window?.windowController?.document as? NSDocument)?.displayName ?? view.window?.title ?? "Untitled"
        guard !selected.isEmpty else {
            return ActionPreview(title: title, detail: "\(name): nothing is selected.")
        }
        var lines = 0
        selected.enumerateLines { _, _ in lines += 1 }
        let shown = selected.count > limit ? String(selected.prefix(limit)) + "\n[\(selected.count - limit) more characters]" : selected
        return ActionPreview(
            title: title,
            detail: "\(name): \(selected.count) characters on \(lines) \(lines == 1 ? "line" : "lines") selected.\n\n\(shown)")
    }
}

// MARK: - What a write would change

extension ErgonLiveObject {
    /// The name of what `object` is shown in: its document's name, or its window's title.
    public static func name(of object: Any?) -> String? {
        guard let object else { return nil }
        let window: NSWindow?
        switch object {
        case let document as NSDocument: return document.displayName
        case let found as NSWindow: window = found
        case let controller as NSWindowController: window = controller.window
        case let controller as NSViewController: window = controller.isViewLoaded ? controller.view.window : nil
        case let view as NSView: window = view.window
        default: window = Self.window(showing: object as AnyObject)
        }
        return (window?.windowController?.document as? NSDocument)?.displayName ?? window?.title
    }

    /// Changes text from code the way AppKit expects: ask the text view, change the storage, tell
    /// it. The change is on the undo stack, `--show-changes` can show it before it happens, and
    /// the text stays exactly as written. Returns false when the view refused.
    ///
    /// `insertText(_:replacementRange:)` is not the same thing. It is typing: the user's automatic
    /// substitutions apply a moment later, so `--` can become a dash and straight quotes curly
    /// ones, after the approval prompt showed something else.
    @discardableResult
    public static func replace(_ range: NSRange, in textView: NSTextView, with string: String, actionName: String? = nil) -> Bool {
        guard textView.shouldChangeText(in: range, replacementString: string), let storage = textView.textStorage else { return false }
        storage.replaceCharacters(in: range, with: string)
        textView.didChangeText()
        if let actionName { textView.undoManager?.setActionName(actionName) }
        return true
    }

    /// Runs `action` on the text view of `object` without letting it change anything, and
    /// returns the edits it asked for, each as a range of the text now and the replacement.
    ///
    /// The text view asks its delegate before every change (`shouldChangeText`). For the length
    /// of the run a stand-in delegate records the request and answers no, and undo registration
    /// is off. So an action that edits the way AppKit expects, through `insertText` or with
    /// `shouldChangeText` and `didChangeText`, leaves the text, the selection and the undo stack
    /// as they were.
    ///
    /// Nil when `object` has no text view, when `action` throws, or when the text was different
    /// afterwards. The last case is an action that changes the text storage without asking: the
    /// text and the selection are put back, and `wroteDirectly` is true.
    static func dryRun(on object: Any, _ action: () throws -> Void) -> (text: NSTextView, edits: [[(NSRange, String)]], wroteDirectly: Bool)? {
        guard let text = textView(for: object) else { return nil }
        let before = text.string
        let selection = text.selectedRanges
        let recorder = EditRecorder(standingInFor: text.delegate)
        let original = text.delegate
        let undo = text.undoManager
        text.delegate = recorder
        undo?.disableUndoRegistration()
        var failed = false
        do { try action() } catch { failed = true }
        undo?.enableUndoRegistration()
        text.delegate = original
        var wroteDirectly = false
        if text.string != before {
            wroteDirectly = true
            text.textStorage?.replaceCharacters(in: NSRange(location: 0, length: (text.string as NSString).length), with: before)
            text.didChangeText()
        }
        if text.selectedRanges != selection { text.selectedRanges = selection }
        if failed && !wroteDirectly { return nil }
        return (text, recorder.edits, wroteDirectly)
    }
}

/// Stands in for a text view's delegate: records every requested change and refuses it.
/// Everything else goes to the real delegate.
private final class EditRecorder: NSObject, NSTextViewDelegate {
    private nonisolated(unsafe) weak var original: (any NSTextViewDelegate)?
    @MainActor var edits: [[(NSRange, String)]] = []

    init(standingInFor original: (any NSTextViewDelegate)?) {
        self.original = original
    }

    @MainActor
    func textView(_ textView: NSTextView, shouldChangeTextInRanges affectedRanges: [NSValue], replacementStrings: [String]?) -> Bool {
        // No strings means only attributes would change, which is not a change to the text.
        if let replacementStrings { edits.append(Array(zip(affectedRanges.map(\.rangeValue), replacementStrings))) }
        return false
    }

    override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || (original?.responds(to: selector) ?? false)
    }

    override func forwardingTarget(for selector: Selector!) -> Any? {
        original
    }
}

extension ActionPreview {
    /// The approval text for a write on a live object, made by trying `action` without letting
    /// it change anything: the lines it would remove and add. See ``ErgonLiveObject/dryRun(on:_:)``
    /// for how, and what an action has to do for it to work.
    ///
    /// Falls back to ``selection(_:of:limit:)`` when `object` has no text view or `action` throws.
    @MainActor
    public static func changes(_ title: String, in object: Any?, limit: Int = 60, by action: () throws -> Void) -> ActionPreview {
        guard let object, let run = ErgonLiveObject.dryRun(on: object, action) else { return selection(title, of: object) }
        let name = ErgonLiveObject.name(of: run.text) ?? "Untitled"
        if run.wroteDirectly {
            return ActionPreview(title: title, detail: "\(name): this action changes the text without asking the text view first, "
                + "so what it would change cannot be shown. The text was put back as it was.")
        }
        let before = run.text.string
        let after = NSMutableString(string: before)
        for batch in run.edits {
            // The ranges of one request all refer to the same text, so the last one goes first.
            for (range, string) in batch.sorted(by: { $0.0.location > $1.0.location }) where NSMaxRange(range) <= after.length {
                after.replaceCharacters(in: range, with: string)
            }
        }
        return changes(title, from: before, to: after as String, name: name, limit: limit)
    }
}

#else

/// Without AppKit there is no built-in search. Use `--receiver hook` and find the object yourself.
@MainActor
public enum ErgonLiveObject {
    public static func current<T>(_ type: T.Type = T.self) -> T? { nil }
    public static func name(of object: Any?) -> String? { nil }
}

extension ErgonContextToken {
    /// Without AppKit only an ``ErgonContextProviding`` object has a context.
    @MainActor
    public static func selection(of object: Any?) -> ErgonContextToken? {
        (object as? ErgonContextProviding)?.contextToken()
    }
}

extension ActionPreview {
    @MainActor
    public static func selection(_ title: String, of object: Any?, limit: Int = 2000) -> ActionPreview {
        ActionPreview(title: title, detail: "Runs on the current selection.")
    }

    /// Without AppKit there is no text view to try the action on.
    @MainActor
    public static func changes(_ title: String, in object: Any?, limit: Int = 60, by action: () throws -> Void) -> ActionPreview {
        selection(title, of: object)
    }
}

#endif
