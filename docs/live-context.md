# Live context: which object a call lands on

A call from an AI client arrives while the user is working. Between the call and the click on Approve they can switch documents, type, or close a window. This page says what Ergon binds a call to, when it refuses, and what it cannot see.

[Live writes](live-writes.md) is the how-to. This page is the reference for the same flags.

## The pieces

| Piece | Where | What it does |
|---|---|---|
| `--receiver current` | `ergon add` | The generated code finds the object in the running app on every call. |
| `--receiver hook` | `ergon add` | Your code finds it. Use it when the front window is not the right answer. |
| `.ergonLive(...)` | Your SwiftUI view | Tells Ergon which model object or value document a window shows. AppKit classes need nothing. |
| `--context selection` | `ergon add`, writes | Pins the write to the object, its content and its selection. |
| `--show-changes` | `ergon add`, writes | The prompt lists the lines the write would remove and add. |

Copyable commands, from the Desk fixture in `Tools/Tests/ErgonAddTests/Fixtures/Live/Desk`:

```bash
ergon add 'Sources/Desk/PaperDocument.swift#PaperDocument.wordCount' --read --receiver current
```

```bash
ergon add 'Sources/Desk/PaperDocument.swift#PaperDocument.appendSignature()' --write --receiver current
```

```bash
ergon add 'Sources/Desk/PaperTextView.swift#PaperTextView.uppercaseSelection(_:)' --write --receiver current --context selection --show-changes
```

```bash
ergon add 'Sources/Desk/MemoFile.swift#MemoFile.removeEmptyLines()' --write --receiver current --context selection --show-changes
```

And the two SwiftUI attachments:

```swift
// A model class
NotesView(library: library).ergonLive(library)

// A value type document
TextEditor(text: $document.text).ergonLive($document)
```

## What "current" means

The search starts at the front window. Front means the main window, then the key window, then the order on screen.

| The action is a member of | Ergon gives it |
|---|---|
| An `NSDocument` subclass | The front window's document, then the other open documents, front to back |
| A window or window controller | The front one |
| A view controller, a view, any responder | The one with focus in the front window, then that window's view tree |
| A model class | The one attached to the front window with `.ergonLive(model)` |
| A `FileDocument` struct | The value behind the binding attached to the front window with `.ergonLive($document)` |

When there is none, the call is refused before anyone is asked: "Desk has no open PaperDocument to act on. Open a document or window first."

## What a call is bound to

| Call | Bound to | Looked up |
|---|---|---|
| Read | Nothing. It answers for whatever is in front when it runs. | Once |
| Write, `--receiver` only | The object | When the prompt appears, and again after Approve |
| Write, `--context selection` | The object, its window, its content, its selection | When the prompt appears, and again after Approve |

"Again after Approve" is two checks: one in the runtime, and one on the main actor inside the generated handler, in the same synchronous stretch as the call to your method.

## Two documents open

A and B are open. The client calls a write while A is in front.

| While the prompt is up, the user | Write with `--receiver` only | Write with `--context selection` |
|---|---|---|
| Does nothing, approves | Runs on A | Runs on A |
| Brings B to the front, approves | Refused. Neither document changes. | Refused. Neither document changes. |
| Looks at B, comes back to A, approves | Runs on A | Runs on A, if A's text and selection are as they were |
| Types in A, approves | Runs on A | Refused: content |
| Moves the selection in A, approves | Runs on A | Refused: selection |
| Closes A, approves | Refused | Refused |
| Opens a new document C, approves | Refused, C is in front | Refused |

A write never moves to another document. The prompt named A, so the only outcomes are A or nothing.

Two more facts for more than one document:

- The same call with the same arguments on B, right after it ran on A, is a new write. On A again within ten minutes it is a duplicate and is refused before anyone is asked. A write with `--context selection` runs again on A, because having run changes what it was pinned to.
- The approval sheet is attached to the key window at the moment it appears. That is your app's front window, so it sits on the document it is about.

## The refusal

The client gets a tool error with the code `context_changed`, and nothing was written:

```json
{"result": {
  "_meta": {"dev.ergon/error": {"code": "context_changed"}},
  "content": [{"type": "text", "text": "Approved, but not run: The selection changed after the request was shown. Nothing was written. Read the current state and ask again."}],
  "isError": true}}
```

| Cause | Sentence |
|---|---|
| Object gone | The document or window it was approved for is closed. |
| Another object | Another document is in front than the one it was approved for. |
| Another window of the same document | Another window is in front than the one it was approved for. |
| Text or data edited | The content was edited after the request was shown. |
| Selection moved | The selection changed after the request was shown. |

The right move for a client is the last sentence: read again, then ask again. The user is asked again too, which is the point.

In your own handler or hook, `ErgonPinnedContext.verify()` throws the same refusal. Generated bindings call it. Call it yourself only in a handwritten tool, on the main actor, with no `await` between it and the change.

## Change text from code

An action that changes a text view from code should ask the view, change the storage, and tell the view:

```swift
ErgonLiveObject.replace(range, in: textView, with: text, actionName: "Append Signature")
```

That is `shouldChangeText`, `replaceCharacters`, `didChangeText`. The change is on the undo stack, `--show-changes` can show it before it happens, and the text stays as written.

Do not use `insertText(_:replacementRange:)` for this. It is the typing entry point, so the user's automatic substitutions apply to it:

| Call | Text right after | Text 0.3 seconds later, dash substitution on |
|---|---|---|
| `insertText("\n-- Sent from Desk", ...)` | `-- Sent from Desk` | One long dash (U+2014), then ` Sent from Desk` |
| `ErgonLiveObject.replace(..., with: "\n-- Sent from Desk")` | `-- Sent from Desk` | `-- Sent from Desk` |

The first row was measured 40 times out of 40 on one Mac running macOS 27, with the text settings a new `NSTextView` gets there. It matters for three reasons. The approval prompt showed text that is not what ends up in the document. A second pinned write right after it is refused with "content was edited", because it was. And a test that checks the text passes or fails depending on how long it waits and on the settings of the machine it runs on.

Quotes behave the same way with smart quotes on.

## What Ergon cannot see

| Limit | What happens | What to do |
|---|---|---|
| An action changes `textStorage` without `shouldChangeText` | `--show-changes` cannot stop it during the try. Ergon sees the text differ, puts it back, and the prompt says the change cannot be shown. The text was changed and restored for a moment. | Use `ErgonLiveObject.replace`. Until then, leave the flag off and write a `--preview` hook. |
| `async` actions | Cannot be tried in place. `ergon add` refuses `--show-changes` for them. | A `--preview` hook. |
| A write without `--context selection` | Edits and selection changes while the prompt is up do not refuse it. | Add `--context selection` when the result depends on them. |
| Tables | The pin covers the selected rows and the row count, not an edit to an unselected row. | `ErgonContextProviding` on your model. |
| Two windows on one document | With `--receiver` only, either window is the same document, so the write runs. With `--context selection`, the other window in front refuses it. | Nothing. |
| A file changed on disk by another program | Not seen. The check is about the app's state. | Your document's own file coordination. |
| A value type that is not `FileDocument` | Not found by `--receiver current`. | `--receiver hook`, or make the action a member of the model class that owns the value. |
| A hook that returns a struct | The object pin can only check that there is one, not which. | Return a class instance when identity matters. |

## Testing your own bindings

An Ergon app registers itself in the user's catalog on a plain launch and writes receipts under Application Support. A test that launches your app should send both somewhere else:

```bash
ERGON_CATALOG_DIR="$TMPDIR/catalog" ERGON_RECEIPTS_DIR="$TMPDIR/receipts" .build/debug/Desk --self-test
```

The Desk fixture's self-test runs every case on this page against windows that are never visible. `Tools/Tests/ErgonAddTests/LiveFixtureTests.swift` builds and runs it in CI.
