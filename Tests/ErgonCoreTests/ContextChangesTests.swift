#if canImport(AppKit) && canImport(SwiftUI)
import AppKit
import ErgonMCP
import Foundation
import SwiftUI
import Testing

// What the approval prompt says a write would change. Windows are never ordered in.

/// A text view with one action that edits the way AppKit expects and one that does not.
private final class Editor: NSTextView {
    func uppercaseSelection() {
        let range = selectedRange()
        insertText((string as NSString).substring(with: range).uppercased(), replacementRange: range)
    }

    func deleteDuplicateLines() {
        var seen = Set<String>()
        var ranges: [NSValue] = []
        let text = string as NSString
        text.enumerateSubstrings(in: selectedRange(), options: [.byLines, .substringNotRequired]) { _, _, enclosing, _ in
            if !seen.insert(text.substring(with: enclosing).trimmingCharacters(in: .newlines)).inserted { ranges.append(NSValue(range: enclosing)) }
        }
        guard !ranges.isEmpty, shouldChangeText(inRanges: ranges, replacementStrings: ranges.map { _ in "" }) else { return }
        for range in ranges.reversed() { textStorage?.replaceCharacters(in: range.rangeValue, with: "") }
        didChangeText()
    }

    func wipeWithoutAsking() {
        textStorage?.replaceCharacters(in: NSRange(location: 0, length: (string as NSString).length), with: "")
    }
}

private final class Watcher: NSObject, NSTextViewDelegate {
    var changes = 0
    func textDidChange(_ notification: Notification) { changes += 1 }
}

private struct Memo: Hashable {
    var title = "Memo"
    var text = "one\ntwo\nthree"
    var tags = ["a", "b"]
    var pinned = false
}

@MainActor
struct ContextChangesTests {
    private func editor(_ text: String) -> (Editor, NSWindow, UndoManager) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.title = "Notes.txt"
        let editor = Editor(frame: window.contentLayoutRect)
        editor.allowsUndo = true
        editor.string = text
        window.contentView = editor
        return (editor, window, editor.undoManager ?? UndoManager())
    }

    // MARK: Line by line

    @Test func removedAndAddedLinesAreMarkedAndCounted() {
        let changes = TextChanges(before: "a\nb\nc\nd\ne\nf", after: "a\nB\nc\nd\nf")
        #expect(changes.removed == 2 && changes.added == 1 && changes.firstLine == 2)
        #expect(changes.text() == "2 lines removed, 1 added, from line 2.\n\n- b\n+ B\n  c\n  d\n- e")
    }

    @Test func unchangedStretchesAreFoldedAndLongListsCut() {
        let before = (1...30).map { "line \($0)" }
        var after = before
        after[2] = "x"
        after[27] = "y"
        let text = TextChanges(before: before.joined(separator: "\n"), after: after.joined(separator: "\n")).text()
        #expect(text.contains("- line 3\n+ x\n  line 4\n  ...\n  line 27\n- line 28\n+ y"))
        let long = TextChanges(before: before.joined(separator: "\n"), after: "").text(limit: 5)
        #expect(long.hasSuffix("- line 5\n[25 more]"))
        #expect(TextChanges(before: "same", after: "same").text() == "This would change nothing.")
    }

    // MARK: Trying an action on a text view

    @Test func aTriedActionShowsItsChangeAndChangesNothing() {
        let (editor, _, undo) = editor("keep\ndup\ndup\nother\ndup\nbelow\ndup")
        let watcher = Watcher()
        editor.delegate = watcher
        editor.setSelectedRange(NSRange(location: 5, length: 18))
        let preview = ActionPreview.changes("Delete Duplicate Lines", in: editor) { editor.deleteDuplicateLines() }
        #expect(preview.detail == "Notes.txt: 2 lines removed, from line 3.\n\n- dup\n  other\n- dup")
        #expect(editor.string == "keep\ndup\ndup\nother\ndup\nbelow\ndup")
        #expect(editor.selectedRange() == NSRange(location: 5, length: 18))
        #expect(!undo.canUndo && watcher.changes == 0)
        #expect(editor.delegate === watcher)

        // The real run after it does what was shown.
        editor.deleteDuplicateLines()
        #expect(editor.string == "keep\ndup\nother\nbelow\ndup")
    }

    @Test func insertTextIsSeenToo() {
        let (editor, _, _) = editor("hello world")
        editor.setSelectedRange(NSRange(location: 0, length: 5))
        let preview = ActionPreview.changes("Uppercase", in: editor) { editor.uppercaseSelection() }
        #expect(preview.detail == "Notes.txt: 1 line removed, 1 added, from line 1.\n\n- hello world\n+ HELLO world")
        #expect(editor.string == "hello world")
    }

    @Test func anActionThatWouldChangeNothingSaysSo() {
        let (editor, _, _) = editor("a\nb")
        editor.setSelectedRange(NSRange(location: 0, length: 3))
        #expect(ActionPreview.changes("Delete Duplicate Lines", in: editor) { editor.deleteDuplicateLines() }.detail == "Notes.txt: This would change nothing.")
    }

    @Test func anActionThatWritesWithoutAskingIsPutBackAndNamed() {
        let (editor, _, _) = editor("precious")
        editor.setSelectedRange(NSRange(location: 2, length: 3))
        let preview = ActionPreview.changes("Wipe", in: editor) { editor.wipeWithoutAsking() }
        #expect(preview.detail.contains("cannot be shown") && preview.detail.contains("put back"))
        #expect(editor.string == "precious")
        #expect(editor.selectedRange() == NSRange(location: 2, length: 3))
    }

    @Test func anActionThatThrowsFallsBackToTheSelection() {
        let (editor, _, _) = editor("hello world")
        editor.setSelectedRange(NSRange(location: 0, length: 5))
        let preview = ActionPreview.changes("Uppercase", in: editor) { throw InputRejected("no") }
        #expect(preview == ActionPreview.selection("Uppercase", of: editor))
    }

    // MARK: Values

    @Test func aChangedValueIsShownPropertyByProperty() {
        var after = Memo()
        after.text = "one\nthree"
        after.tags.append("c")
        after.pinned = true
        let detail = ActionPreview.changes("Tidy", from: Memo(), to: after, name: "Memo.txt").detail
        #expect(detail == "Memo.txt: text: 1 line removed, from line 2.\n\n- two\n\ntags: 1 item added.\n\n+ c\n\npinned: false -> true")
        #expect(ActionPreview.changes("Tidy", from: Memo(), to: Memo()).detail == "This would change nothing.")
    }

    private struct MemoView: View {
        @State var memo = Memo()
        var body: some View {
            TextEditor(text: $memo.text).frame(width: 300, height: 200).ergonLive($memo)
        }
    }

    @Test func aValueBehindABindingIsFoundReadWrittenAndPinned() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: MemoView())
        window.contentView = host
        host.layoutSubtreeIfNeeded()

        let box = try #require(ErgonLiveObject.current(ErgonLiveValue<Memo>.self, windows: [window], documents: []))
        #expect(box.value.text == "one\ntwo\nthree")
        let pinned = try #require(ErgonContextToken.selection(of: box))
        #expect(ErgonContextChanged.between(pinned, and: ErgonContextToken.selection(of: box)) == nil)

        // A property no view shows still counts: the value itself is part of the version.
        box.value.pinned = true
        #expect(box.value.pinned)
        #expect(ErgonContextChanged.between(pinned, and: ErgonContextToken.selection(of: box))?.cause == .content)
        #expect(ErgonLiveObject.current(ErgonLiveValue<String>.self, windows: [window], documents: []) == nil)
    }
}
#endif
