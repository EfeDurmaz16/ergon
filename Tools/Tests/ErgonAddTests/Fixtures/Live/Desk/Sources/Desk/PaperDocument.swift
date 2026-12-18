import AppKit
import ErgonMCP

/// A plain text document. Its window shows one `PaperTextView`.
final class PaperDocument: NSDocument {
    let textView = PaperTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))

    override init() {
        super.init()
        // A real editor has undo on. NSTextView's default is off.
        textView.allowsUndo = true
    }

    /// The number of words in the document.
    var wordCount: Int {
        textView.string.split(whereSeparator: \.isWhitespace).count
    }

    /// Add a signature line at the end of the document.
    func appendSignature() {
        // Not insertText: that is typing, and the user's dash substitution would turn "--" into a
        // dash a moment later.
        let end = NSRange(location: (textView.string as NSString).length, length: 0)
        ErgonLiveObject.replace(end, in: textView, with: "\n-- Sent from Desk", actionName: "Append Signature")
    }

    override func makeWindowControllers() {
        let window = NSWindow(contentRect: textView.frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
        window.contentView = textView
        addWindowController(NSWindowController(window: window))
    }

    override func data(ofType typeName: String) throws -> Data { Data(textView.string.utf8) }

    override func read(from data: Data, ofType typeName: String) throws {
        textView.string = String(decoding: data, as: UTF8.self)
    }
}
