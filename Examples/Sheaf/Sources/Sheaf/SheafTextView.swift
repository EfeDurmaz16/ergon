import AppKit

/// The text view of a document window. Its three commands are in the Text menu.
///
/// Each one edits through `insertText(_:replacementRange:)`, the way typing does. That puts the
/// change on the undo stack, and it is also what lets Ergon try the command without letting it
/// write, so the approval prompt can show the lines that go and the lines that come.
final class SheafTextView: NSTextView {
    // @ErgonAction(.read, receiver: .current)
    /// The text selected in the front document. Empty when nothing is selected.
    var selectedText: String {
        (string as NSString).substring(with: selectedRange())
    }

    // @ErgonAction(.write, receiver: .current, context: .selection, showChanges: true)
    /// Make the selected text of the front document uppercase.
    @IBAction func uppercaseSelection(_ sender: Any?) {
        let range = selectedRange()
        guard range.length > 0 else { return }
        insertText((string as NSString).substring(with: range).uppercased(), replacementRange: range)
    }

    // @ErgonAction(.write, receiver: .current, context: .selection, showChanges: true)
    /// Sort the selected lines of the front document from A to Z.
    @IBAction func sortSelectedLines(_ sender: Any?) {
        replaceSelectedLines { $0.sorted { $0.localizedStandardCompare($1) == .orderedAscending } }
    }

    // @ErgonAction(.write, receiver: .current, context: .selection, showChanges: true)
    /// Remove repeated lines from the selected lines of the front document. The first of each stays.
    @IBAction func removeDuplicateLines(_ sender: Any?) {
        replaceSelectedLines { lines in
            var seen = Set<String>()
            return lines.filter { seen.insert($0).inserted }
        }
    }

    /// Replaces the lines the selection touches with what `change` makes of them.
    private func replaceSelectedLines(_ change: ([String]) -> [String]) {
        let text = string as NSString
        guard selectedRange().length > 0 else { return }
        let range = text.lineRange(for: selectedRange())
        var block = text.substring(with: range)
        let endsWithNewline = block.hasSuffix("\n")
        if endsWithNewline { block.removeLast() }
        let lines = block.components(separatedBy: "\n")
        let changed = change(lines)
        guard changed != lines else { return }
        insertText(changed.joined(separator: "\n") + (endsWithNewline ? "\n" : ""), replacementRange: range)
    }
}
