// Ergon live demo for CotEditor, not part of upstream. All the hand-written code; `ergon add` generates the rest (see build.sh).
import AppKit
import ErgonBridge
import TextEditing

struct SelectionInfo: Codable {
    let document: String, selectedLines: Int, duplicateLines: Int
}

extension EditorTextView {
    var documentName: String { (self.window?.windowController?.document as? NSDocument)?.displayName ?? "Untitled" }
    /// The selected lines, and the same lines after CotEditor's own duplicate removal. Edits nothing.
    var duplicateLineOutcome: (before: [Substring], after: [Substring]) {
        let lineRange = (self.string as NSString).lineRange(for: self.selectedRange)
        let before = (self.string as NSString).substring(with: lineRange)
        let after = NSMutableString(string: before)
        for range in (self.string.deleteDuplicateLine(in: [self.selectedRange])?.ranges ?? []).sorted(by: { $0.location > $1.location }) {
            after.deleteCharacters(in: NSRange(location: range.location - lineRange.location, length: range.length))
        }
        return (before.split(whereSeparator: \.isNewline), (after as String).split(whereSeparator: \.isNewline))
    }

    /// Describe the selection in the frontmost CotEditor document: its name, the number of selected lines, and how many of them are duplicates.
    var selectionInfo: SelectionInfo {
        let (before, after) = self.duplicateLineOutcome
        return SelectionInfo(document: self.documentName, selectedLines: before.count, duplicateLines: before.count - after.count)
    }
}

extension ErgonActions: ErgonCheckDeleteDuplicateLines, ErgonPreviewDeleteDuplicateLines {
    static func checkDeleteDuplicateLines(receiver: EditorTextView) throws {
        guard receiver.selectedRanges.count == 1, receiver.selectedRange.length > 0 else { throw InputRejected("Select the lines to process first, as one range. With nothing selected CotEditor would process the whole document.") }
    }

    static func previewDeleteDuplicateLines(receiver: EditorTextView) -> ActionPreview {
        let (before, after) = receiver.duplicateLineOutcome
        return ActionPreview(title: "Delete Duplicate Lines", detail: "\(receiver.documentName): \(before.count) selected lines, \(before.count - after.count) duplicates to delete.\n\nBefore (\(before.count) lines):\n\(before.joined(separator: "\n"))\n\nAfter (\(after.count) lines):\n\(after.joined(separator: "\n"))")
    }
}
