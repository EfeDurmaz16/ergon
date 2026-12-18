#if canImport(AppKit)
import AppKit
import ErgonCore
import Foundation
import Testing

private final class PaperDocument: NSDocument {}
private final class NoteDocument: NSDocument {}
private final class EditorView: NSTextView {}
private final class PaneController: NSViewController {}
private final class PaperWindowController: NSWindowController {}

private final class Canvas: NSView, ErgonContextProviding {
    var picked = 1
    func contextToken() -> ErgonContextToken? {
        ErgonContextToken(object: "canvas", document: "drawing", version: "7", selection: [.init(location: picked, length: 1)])
    }
}

/// Windows here are created and never ordered in, so nothing appears on screen.
@MainActor
struct ContextAppKitTests {
    /// A document window with two editors in a split, the second one focused.
    private func documentWindow(_ document: NSDocument, text: String = "one\ntwo\ntwo") -> (NSWindow, EditorView, EditorView) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let controller = PaperWindowController(window: window)
        document.addWindowController(controller)
        let pane = PaneController()
        pane.view = NSView(frame: window.contentLayoutRect)
        let first = EditorView(frame: NSRect(x: 0, y: 0, width: 150, height: 200))
        let second = EditorView(frame: NSRect(x: 150, y: 0, width: 150, height: 200))
        first.string = text
        second.string = text
        pane.view.addSubview(first)
        pane.view.addSubview(second)
        window.contentViewController = pane
        window.makeFirstResponder(second)
        return (window, first, second)
    }

    @Test func theFocusedEditorOfTheFrontWindowIsCurrent() {
        let paper = PaperDocument()
        let (front, _, focused) = documentWindow(paper)
        let (back, _, _) = documentWindow(NoteDocument())
        let found = ErgonLiveObject.current(EditorView.self, windows: [front, back], documents: [])
        #expect(found === focused)
        #expect(ErgonLiveObject.current(NSTextView.self, windows: [front, back], documents: []) === focused)
    }

    @Test func withoutFocusTheFirstEditorInTheWindowIsCurrent() {
        let (window, first, _) = documentWindow(PaperDocument())
        window.makeFirstResponder(nil)
        #expect(ErgonLiveObject.current(EditorView.self, windows: [window], documents: []) === first)
    }

    @Test func documentsWindowsAndControllersComeFromTheFrontWindow() {
        let paper = PaperDocument()
        let note = NoteDocument()
        let (front, _, _) = documentWindow(paper)
        let (back, _, _) = documentWindow(note)
        let windows = [front, back]
        #expect(ErgonLiveObject.current(NSDocument.self, windows: windows, documents: [note, paper]) === paper)
        #expect(ErgonLiveObject.current(NoteDocument.self, windows: windows, documents: [note, paper]) === note)
        #expect(ErgonLiveObject.current(NSWindow.self, windows: windows, documents: []) === front)
        #expect(ErgonLiveObject.current(PaperWindowController.self, windows: windows, documents: []) === front.windowController)
        #expect(ErgonLiveObject.current(PaneController.self, windows: windows, documents: []) === front.contentViewController)
    }

    @Test func withNothingOpenThereIsNoCurrentObject() {
        #expect(ErgonLiveObject.current(EditorView.self, windows: [], documents: []) == nil)
        #expect(ErgonLiveObject.current(PaperDocument.self, windows: [], documents: []) == nil)
        let (window, _, _) = documentWindow(NoteDocument())
        #expect(ErgonLiveObject.current(PaperDocument.self, windows: [window], documents: []) == nil)
    }

    @Test func aTextViewTokenChangesWithSelectionTextAndDocument() throws {
        let paper = PaperDocument()
        let (_, _, view) = documentWindow(paper)
        view.setSelectedRange(NSRange(location: 4, length: 7))
        let pinned = try #require(ErgonContextToken.selection(of: view))
        #expect(pinned.selection == [.init(location: 4, length: 7)])
        #expect(pinned == ErgonContextToken.selection(of: view))

        view.setSelectedRange(NSRange(location: 0, length: 3))
        #expect(ErgonContextChanged.between(pinned, and: ErgonContextToken.selection(of: view))?.cause == .selection)

        view.setSelectedRange(NSRange(location: 4, length: 7))
        view.string = "one\ntwo\nTWO"
        view.setSelectedRange(NSRange(location: 4, length: 7))
        #expect(ErgonContextChanged.between(pinned, and: ErgonContextToken.selection(of: view))?.cause == .content)

        let (_, _, other) = documentWindow(NoteDocument())
        other.setSelectedRange(NSRange(location: 4, length: 7))
        #expect(ErgonContextChanged.between(pinned, and: ErgonContextToken.selection(of: other))?.cause == .document)
    }

    @Test func aDocumentOrWindowTokenUsesItsFocusedEditor() throws {
        let paper = PaperDocument()
        let (window, first, focused) = documentWindow(paper)
        first.setSelectedRange(NSRange(location: 0, length: 1))
        focused.setSelectedRange(NSRange(location: 4, length: 3))
        let fromDocument = try #require(ErgonContextToken.selection(of: paper))
        #expect(fromDocument.selection == [.init(location: 4, length: 3)])
        #expect(ErgonContextToken.selection(of: window)?.selection == fromDocument.selection)
        #expect(ErgonContextToken.selection(of: window.contentViewController)?.selection == fromDocument.selection)
        // The same selection in the other pane is another object, so another context.
        #expect(ErgonContextToken.selection(of: first)?.object != ErgonContextToken.selection(of: focused)?.object)
    }

    @Test func anObjectThatKnowsItsContextAnswersForItself() {
        let canvas = Canvas()
        let pinned = ErgonContextToken.selection(of: canvas)
        #expect(pinned?.document == "drawing")
        canvas.picked = 2
        #expect(ErgonContextChanged.between(pinned!, and: ErgonContextToken.selection(of: canvas))?.cause == .selection)
        #expect(ErgonContextToken.selection(of: nil) == nil)
        #expect(ErgonContextToken.selection(of: NSView()) == nil)
    }

    @Test func thePlainPreviewShowsTheDocumentAndTheSelectedText() {
        let (_, _, view) = documentWindow(PaperDocument())
        view.setSelectedRange(NSRange(location: 4, length: 7))
        let preview = ActionPreview.selection("dedupe", of: view)
        #expect(preview.title == "dedupe")
        #expect(preview.detail.contains("7 characters on 2 lines selected") && preview.detail.hasSuffix("two\ntwo"))
        view.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(ActionPreview.selection("dedupe", of: view).detail.contains("nothing is selected"))
        view.string = String(repeating: "x", count: 3000)
        view.setSelectedRange(NSRange(location: 0, length: 3000))
        #expect(ActionPreview.selection("dedupe", of: view, limit: 100).detail.contains("[2900 more characters]"))
    }
}
#endif
