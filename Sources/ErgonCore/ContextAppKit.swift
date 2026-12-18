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
    public static func current<T>(_ type: T.Type = T.self) -> T? {
        guard let app = NSApp else { return nil }
        // Front to back. A sheet stands in for the window it is attached to.
        var windows: [NSWindow] = []
        for window in ([app.mainWindow, app.keyWindow].compactMap { $0 } + app.orderedWindows) {
            let host = window.sheetParent ?? window
            if host.isVisible, !windows.contains(where: { $0 === host }) { windows.append(host) }
        }
        return current(type, windows: windows, documents: app.orderedDocuments, application: app)
    }

    /// The same search over given windows and documents, front to back.
    package static func current<T>(
        _ type: T.Type, windows: [NSWindow], documents: [NSDocument], application: NSApplication? = nil
    ) -> T? {
        if type is NSApplication.Type { return application as? T }
        if type is NSDocumentController.Type { return NSDocumentController.shared as? T }
        if type is NSDocument.Type {
            for window in windows { if let match = window.windowController?.document as? T { return match } }
            return documents.lazy.compactMap { $0 as? T }.first
        }
        if type is NSWindow.Type { return windows.lazy.compactMap { $0 as? T }.first }
        if type is NSWindowController.Type { return windows.lazy.compactMap { $0.windowController as? T }.first }
        for window in windows {
            if let match: T = inResponderChain(of: window) ?? inTree(of: window) { return match }
        }
        // Not an AppKit class, such as a protocol the document adopts.
        for window in windows {
            if let match = window.windowController as? T ?? window.windowController?.document as? T { return match }
        }
        return documents.lazy.compactMap { $0 as? T }.first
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

    /// The text view whose selection stands for `object`: the object itself, or the focused text
    /// view of its window, or the first one in its views. Field editors do not count.
    static func textView(for object: Any) -> NSTextView? {
        if let view = object as? NSTextView { return view }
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
        default: return nil
        }
        var responder = window?.firstResponder
        while let next = responder {
            if let view = next as? NSTextView, !view.isFieldEditor, root.map(view.isDescendant(of:)) ?? true { return view }
            responder = next.nextResponder
        }
        guard let top = root ?? window?.contentView else { return nil }
        return firstEditor(in: top)
    }

    private static func firstEditor(in view: NSView) -> NSTextView? {
        if let text = view as? NSTextView, !text.isFieldEditor { return text }
        return view.subviews.lazy.compactMap { firstEditor(in: $0) }.first
    }

    static func identity(_ object: AnyObject) -> String {
        String(UInt(bitPattern: ObjectIdentifier(object).hashValue), radix: 16)
    }
}

extension ErgonContextToken {
    /// The selection context of a live object, for `--context selection`.
    ///
    /// An object that adopts ``ErgonContextProviding`` answers for itself. Otherwise the token
    /// comes from a text view: `object` if it is one, else the focused text view of its document,
    /// window or view. The version is a digest of the whole text, so any edit changes it, an
    /// undo included. Nil when there is no object or no text view to read.
    @MainActor
    public static func selection(of object: Any?) -> ErgonContextToken? {
        guard let object else { return nil }
        if let provider = object as? ErgonContextProviding { return provider.contextToken() }
        guard let view = ErgonLiveObject.textView(for: object) else { return nil }
        let document: AnyObject = view.window?.windowController?.document as AnyObject? ?? view.textStorage ?? view
        return ErgonContextToken(
            object: ErgonLiveObject.identity(object as AnyObject),
            document: ErgonLiveObject.identity(document),
            window: view.window.map { ErgonLiveObject.identity($0) },
            version: version(ofText: view.string),
            selection: view.selectedRanges.map {
                Selection(location: $0.rangeValue.location, length: $0.rangeValue.length)
            })
    }
}

extension ActionPreview {
    /// The plain approval text for a write on the current selection: the document's name, how
    /// much is selected, and the selected text. Used when the app wrote no preview of its own.
    @MainActor
    public static func selection(_ title: String, of object: Any?, limit: Int = 2000) -> ActionPreview {
        guard let object, let view = ErgonLiveObject.textView(for: object) else {
            return ActionPreview(title: title, detail: "Runs on the current selection.")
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

#else

/// Without AppKit there is no built-in search. Use `--receiver hook` and find the object yourself.
@MainActor
public enum ErgonLiveObject {
    public static func current<T>(_ type: T.Type = T.self) -> T? { nil }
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
}

#endif
