import AppKit

final class PaperTextView: NSTextView {
    /// Make the selected text uppercase.
    @IBAction func uppercaseSelection(_ sender: Any?) {
        let range = selectedRange()
        guard range.length > 0 else { return }
        // Through insertText, so the change is on the undo stack like typing.
        insertText((string as NSString).substring(with: range).uppercased(), replacementRange: range)
    }
}
