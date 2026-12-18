# Live writes: actions on what the user has open

A document app's actions are methods of live objects: the open document, a text view, a table, the model a SwiftUI window shows. This guide covers how to bind them with `ergon add`, when to pin a write to the selection, and what the person using your app sees.

It assumes you have done the [quickstart](quickstart.md) up to [Writes](quickstart.md#writes).

## Three questions to answer

| Question | Flag | Answer |
|---|---|---|
| Which object does the action run on? | `--receiver` | `current`: Ergon finds the one the user is working in. `hook`: your code finds it. |
| Does the write depend on what is selected or shown right now? | `--context selection` | Yes: pin it. If the selection, the text or the front document changes after the prompt appears, nothing is written. |
| Can the user see what it will change before approving? | `--show-changes` | Yes for text: the prompt lists the lines that go and the lines that come. |

A read needs only the first one. A read has no approval, so there is nothing for a context to outlive.

## When you need `--receiver`

`ergon scan` tells you. A candidate whose receiver line says `current <Type>` cannot be bound without it, because a new instance would not be the one on screen. The `add` line it prints already carries the flag:

```text
5:20     method           PaperTextView.uppercaseSelection(_:)
         bindable   () -> void   receiver: current PaperTextView
         add        ergon add 'Sources/Desk/PaperTextView.swift#PaperTextView.uppercaseSelection(_:)' --write --receiver current
```

A SwiftUI model class (`@Observable`, `ObservableObject`, `ReferenceFileDocument`) that has an `init()` binds without the flag, and then every call runs on a new, empty instance. The scan note says so. Pass `--receiver current` to run on the one a window shows.

`--receiver current` looks for the object again on every call, starting at the front window:

| Your receiver is | What Ergon finds | What you write |
|---|---|---|
| An `NSDocument` subclass | The front window's document | Nothing |
| An `NSWindow` or `NSWindowController` subclass | The front one | Nothing |
| An `NSTextView`, another view, or a view controller | The one with focus in the front window, else the first in that window | Nothing |
| A model class shown by a SwiftUI view | The model the front window attached | `.ergonLive(model)` on the view |
| A model class shown by an AppKit window | The model the front window attached | `ErgonLiveObject.attach(model, to: window)` |
| A `FileDocument` struct | The value the front window edits | `.ergonLive($document)` on the view |
| Anything else, or a UIKit object | Nothing: use `--receiver hook` | An `ErgonReceiver<Type>` conformance |

With several windows, each window attaches its own model and the front one wins:

```swift
WindowGroup {
    LibraryView(library: library)
        .ergonLive(library)
}
```

A `FileDocument` struct is a value, so there is no object to find. The view hands over its binding instead, and a `mutating` member becomes bindable: the generated code reads the value, runs the member, and writes the result back through the binding. In a `DocumentGroup` that puts the change on the undo stack.

```swift
DocumentGroup(newDocument: MemoFile()) { file in
    TextEditor(text: file.$document.text)
        .ergonLive(file.$document)
}
```

`--receiver hook` generates a protocol instead. Conform `ErgonActions` to it and return the object, or nil when there is none:

```swift
extension ErgonActions: ErgonReceiverCanvas {
    static func receiverCanvas() -> Canvas? { AppState.shared.frontCanvas }
}
```

`<App> mcp --check` warns when the conformance is missing.

When no object is found, the call fails with a sentence such as `No document is open in Desk. Open one first.` The user is not asked anything.

## When you need `--context selection`

Use it when the user would say "do it to *this*": the selected text, the selected rows, the notes picked in a list. Between the moment the prompt appears and the click on Approve, the user can click elsewhere, type, or bring another window forward. Without pinning, the write then runs on something other than what the prompt showed.

Skip it for a write that does not depend on a selection, such as "add a signature at the end" or "create a new note". Such a write is still tied to its document: with two documents open it runs on the one that was in front when the prompt appeared, or not at all. [Live context](live-context.md) has the cases.

What is recorded when the write is staged, and compared again after Approve:

| The selection is in | Recorded | You write |
|---|---|---|
| An `NSTextView`, or a SwiftUI `TextEditor` | The document, the window, a hash of the whole text, the selected ranges | Nothing |
| An `NSTableView`, `NSOutlineView`, or a SwiftUI `List` or `Table` | The selected rows, the text those rows show, the number of rows | Nothing |
| Your model, such as `selection: Set<Note.ID>` | What you return | An `ErgonContextProviding` conformance |
| A `FileDocument` struct | A hash of the whole value, and the selection of the view that shows it | `Hashable` on the struct |

In a window with both a list and an editor, the one with focus counts, because that is the selection the user sees highlighted.

A model that keeps its own selection answers for itself:

```swift
extension Library: ErgonContextProviding {
    func contextToken() -> ErgonContextToken? {
        .selection(in: self, selected: selection, content: notes)
    }
}
```

`selected` holds the ids of the selected items. `content` is any `Hashable` value that changes when the data the action touches changes.

The comparison runs twice after Approve: once in the runtime, and once more on the main actor inside the generated handler, in the same synchronous stretch as the call to your method. Nothing can change in between.

Limits to know:

- A table's token covers the selected rows and the row count. An edit to a row that is not selected, with no row added or removed, is not seen. Adopt `ErgonContextProviding` when that matters.
- The text of a selected row is read from its cell views, which are made when they are not loaded. A selection of thousands of rows makes thousands of cell views when the write is staged.
- A SwiftUI `List` and `TextEditor` are read through the AppKit views under them. SwiftUI does not promise that, and the fixture's self-test in CI is what checks it. If your model owns the selection, the conformance above does not depend on it.
- The check is about the app's own state. It does not know about a file changed on disk by another program.

## Show what will change

By default the prompt of a pinned write shows the document name and what is selected. That says where the write lands, not what it does. `--show-changes` makes the prompt show the result:

```text
dupes.txt: 3 lines removed, from line 3.

- apple
  plum
- pear
- apple
```

You write no preview code. Before the prompt appears, the generated code tries your action without letting it write:

| Receiver | How the action is tried | What can go wrong |
|---|---|---|
| A text view, or anything whose window has one | On the real view, with a stand-in delegate that records every change the view is asked for and refuses it. Undo registration is off for that moment. | An action that changes `textStorage` without asking first is not stopped. See below. |
| A `FileDocument` struct | On a copy of the value | Nothing reaches the document. A member with side effects outside the value still has them. |

The text view route depends on your action editing the way AppKit expects: ask the view, change the storage, tell the view. `ErgonLiveObject.replace` is those three calls:

```swift
ErgonLiveObject.replace(range, in: textView, with: new, actionName: "Uppercase")

// The same thing by hand:
guard textView.shouldChangeText(in: range, replacementString: new) else { return }
textView.textStorage?.replaceCharacters(in: range, with: new)
textView.didChangeText()
```

`insertText(_:replacementRange:)` also asks first, but it is typing: the user's automatic substitutions rewrite the text a moment later. [Live context](live-context.md#change-text-from-code) shows what that does to an approved write.

Undo depends on the same asking, so an action behind a menu item almost always does it. If yours does not, the try really changes the text. Ergon notices that the text is different afterwards, puts it back, and the prompt says the change cannot be shown. Do not use `--show-changes` for such an action: write a `--preview` hook instead.

After Approve the write is still pinned, so what runs is what was shown: if anything changed in between, nothing is written.

Not covered: an `async` action cannot be tried in place, and `ergon add` says so. A write on a table or on a model class shows the selected rows, not a before and after, because there is no general way to try it without doing it. Use a `--preview` hook there.

## What the person using your app sees

1. They ask their AI client for something, for example to delete the duplicate lines they selected.
2. A sheet opens on your app's front window. It names the client, the tool and what it will act on. With `--show-changes` that is the lines that go and the lines that come. Otherwise, for a pinned write, it is the document name and the selected text or rows. Deny is the default button.
3. On Approve, your method runs once, on the same object a menu command would use. If it registers with the undo manager, Edit > Undo reverses it.
4. If they changed the selection, edited the text, or switched documents while the sheet was open, Approve writes nothing. The client is told why and can ask again.

What the client gets in each case:

| Case | Result | Code in `_meta["dev.ergon/error"]` |
|---|---|---|
| Approved, nothing changed | Your method's result | none |
| Denied | `Write denied by host.` | `denied` |
| No document or window | `No document is open in <App>. Open one first.` | `input_rejected` |
| Your `--check` hook refused | Your sentence | `input_rejected` |
| Selection, text, document or window changed after the prompt | The reason, and that nothing was written | `context_changed` |
| App closed | `<App> is not running. Open <App> to approve this write.` | `app_not_running` |

The same call on another selection is a new write, and so is the same call after an undo. This means the 10 minute duplicate window does not apply to a pinned write: a client that retries one that already ran gets a new prompt, never a silent second run.

A write the user can undo says so on the last line of the prompt, `Can be undone: Edit > Undo Delete Duplicate Lines.`, and one that cannot says `This cannot be undone.` Ergon reads that from your app's undo manager. It does not register undo itself. See [Undo](live-context.md#undo).

## Let the client read what the write will act on

Add `--read-context` to a write with `--context selection`. The client gets a read named `<tool>Context` that returns an excerpt of the selection and a `context` value, and the write refuses with `context_changed`, before anyone is asked, when that value is stale. See [Read, then write to what was read](live-context.md#read-then-write-to-what-was-read).

## Hooks get the object

`--check` and `--preview` hooks of a live action take the object first:

```swift
extension ErgonActions: ErgonCheckDeleteDuplicateLines, ErgonPreviewDeleteDuplicateLines {
    static func checkDeleteDuplicateLines(receiver: EditorTextView) throws {
        guard receiver.selectedRange.length > 0 else { throw InputRejected("Select the lines to process first.") }
    }

    static func previewDeleteDuplicateLines(receiver: EditorTextView) -> ActionPreview {
        ActionPreview(title: "Delete Duplicate Lines", detail: "...")
    }
}
```

Use the check for a selection your action must not run on. An `@IBAction` that treats an empty selection as the whole document is the usual case.

## Examples in this repository

| Where | What it shows |
|---|---|
| [Examples/CotEditor/Live](../Examples/CotEditor/Live) | A real editor: two `ergon add` commands and 34 hand-written lines bind CotEditor's own Delete Duplicate Lines, with native Undo and a generated list of the lines it will delete |
| [Tools/Tests/ErgonAddTests/Fixtures/Live/Pantry](../Tools/Tests/ErgonAddTests/Fixtures/Live/Pantry) | An app with a SwiftData store instead of documents: a list, a selection, a write on the selected rows and a write on the one selected record. `Pantry --self-test` runs 19 scenarios on an in-memory store |
| [Tools/Tests/ErgonAddTests/Fixtures/Live/Desk](../Tools/Tests/ErgonAddTests/Fixtures/Live/Desk) | One file per receiver: `NSDocument`, `NSTextView`, a table in a view controller, a SwiftUI model with its own selection, a SwiftUI `TextEditor`, a `FileDocument` struct. `Desk --self-test` calls each generated tool and changes the app while the approval is open |
