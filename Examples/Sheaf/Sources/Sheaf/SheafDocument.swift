import AppKit

/// A plain text document. Its window shows one `SheafTextView`.
final class SheafDocument: NSDocument {
    static let plainText = "public.plain-text"

    let textView: SheafTextView = {
        let view = SheafTextView(frame: NSRect(x: 0, y: 0, width: 560, height: 420))
        view.isRichText = false
        view.allowsUndo = true
        view.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        view.textContainerInset = NSSize(width: 12, height: 12)
        view.autoresizingMask = [.width]
        view.isVerticallyResizable = true
        return view
    }()

    // @ErgonAction(.read, receiver: .current)
    /// The number of words in the front document.
    var wordCount: Int {
        textView.string.split(whereSeparator: \.isWhitespace).count
    }

    override class var readableTypes: [String] { [plainText] }
    override class var writableTypes: [String] { [plainText] }
    override class func isNativeType(_ type: String) -> Bool { true }
    override class var autosavesInPlace: Bool { false }

    override func makeWindowControllers() {
        let scroll = NSScrollView(frame: textView.frame)
        scroll.hasVerticalScroller = true
        scroll.documentView = textView
        let window = NSWindow(
            contentRect: scroll.frame, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        window.contentView = scroll
        window.initialFirstResponder = textView
        window.center()
        addWindowController(NSWindowController(window: window))
    }

    override func data(ofType typeName: String) throws -> Data { Data(textView.string.utf8) }

    override func read(from data: Data, ofType typeName: String) throws {
        textView.string = String(decoding: data, as: UTF8.self)
    }
}

/// Sheaf runs as a bare executable, with no Info.plist to list its document types, so the
/// controller says them here. An app with a bundle does not need this class.
final class SheafDocumentController: NSDocumentController {
    override var defaultType: String? { SheafDocument.plainText }
    override var documentClassNames: [String] { ["SheafDocument"] }
    override func documentClass(forType typeName: String) -> AnyClass? { SheafDocument.self }
    override func typeForContents(of url: URL) throws -> String { SheafDocument.plainText }
}
