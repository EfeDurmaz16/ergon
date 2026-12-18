# Sheaf: a document app whose menu commands AI clients can ask for

Sheaf is a plain text editor in AppKit of about 200 lines: `NSDocument`, an `NSTextView` subclass and a Text menu with three commands. It is already wired to Ergon. Read it when your app has documents and a selection, and its actions are the methods behind menu items.

[Notebook](../Notebook) is the SwiftUI showcase with a model class. Sheaf shows what differs in a document app.

| Part | Where it is in Sheaf |
|---|---|
| A read on the front document | `wordCount` in [SheafDocument.swift](Sources/Sheaf/SheafDocument.swift) and `selectedText` in [SheafTextView.swift](Sources/Sheaf/SheafTextView.swift). |
| A write that is a menu command | `uppercaseSelection(_:)`, `sortSelectedLines(_:)` and `removeDuplicateLines(_:)`. Each is an `@IBAction` in the Text menu and a tool, with the same code. |
| A write pinned to the selection | All three. If the selection or the text changes while the prompt is open, nothing is written. |
| A prompt that shows the change | All three have `showChanges: true`. You write no preview code. |
| Undo | An approved write is on the undo stack like typing, because it edits through `insertText(_:replacementRange:)`. |
| Marked actions | Five `// @ErgonAction` comments are the whole selection. |
| The access panel in AppKit | Sheaf > Settings hosts `ErgonAccessView` in an `NSHostingController`. See [SheafApp.swift](Sources/Sheaf/SheafApp.swift). |
| A test with no person | `Sheaf --self-test` in [SelfTest.swift](Sources/Sheaf/SelfTest.swift) answers each prompt in code against a window that is never on screen. Run it through `check.sh`, which keeps it out of your real catalog. |

![The Sheaf window with four lines selected](../../docs/images/sheaf.png)

## What the user sees before approving

Select four lines where `apple` appears twice and ask an AI client to remove the duplicates. The prompt on the document window says what will change, not only where:

```text
Untitled: 1 line removed, from line 4.

- apple
```

Sorting shows the lines that go with `-` and the lines that come with `+`. Deny is the default button. After Approve, Edit > Undo puts the text back.

This works because each command edits the way AppKit expects, through `insertText(_:replacementRange:)`. Before the prompt, Ergon runs the command on the real text view with a stand-in delegate that records the change and refuses it. A command that changes `textStorage` directly cannot be shown this way, and the prompt then says so. [Live writes](../../docs/live-writes.md#show-what-will-change) has the details.

## Run it

You need Xcode 26 or later. From this folder:

```sh
swift run
```

An empty document opens. Type or paste a few lines. The Text menu has the three commands. Sheaf > Settings opens the access panel.

Starting Sheaf adds it to the Ergon catalog on this Mac, as every Ergon app does. To try it without that, set `ERGON_CATALOG_DIR` and `ERGON_RECEIPTS_DIR` to a scratch folder first.

## Call it

Install the `ergon` command first ([quickstart, step 1](../../docs/quickstart.md#1-install-the-ergon-command)). Then, with Sheaf open and a document in front:

```sh
ergon build
ergon call wordCount
ergon call selectedText
```

`ergon call` runs reads only. To see the writes, add Sheaf to a client. This prints the change first and writes nothing:

```sh
ergon connect codex --per-app --dry-run
```

Run it again without `--dry-run`, select some lines, and ask the client to sort them.

| You do while the prompt is open | The client gets |
|---|---|
| Click Approve | The lines are sorted. |
| Click Deny | `Write denied by host.` with the code `denied`. |
| Select other text, or type, then click Approve | The code `context_changed`. Nothing is written. |
| Close every document first | `No document is open in Sheaf. Open one first.` Nobody is asked. |

## How it was wired

The marks are comments above the members:

```swift
// @ErgonAction(.write, receiver: .current, context: .selection, showChanges: true)
/// Sort the selected lines of the front document from A to Z.
@IBAction func sortSelectedLines(_ sender: Any?) {
```

`receiver: .current` means the command runs on the text view of the front document, found again on every call. Then one command wrote `ergon.json` and the two generated files:

```sh
ergon add --marked --ergon-path ../..
```

## Check it

```sh
./check.sh
```

It checks that the generated files match the marks, that the app lists two reads and three writes, that every write is refused while the app is closed, and then runs the self-test: 13 checks on approved, denied and changed-while-asking writes and on what the prompt showed. It uses a scratch catalog and receipts folder, shows nothing on screen and leaves no process running. CI runs it on every pull request.

## What Sheaf leaves out

- It runs as a bare executable, so `SheafDocumentController` names the document type in code. An app with a bundle lists it in Info.plist and does not need that class.
- No strong write and no check hook. Notebook and the [Timesheet example](../Timesheet) show those.
- The self-test answers the prompt in code. Nobody clicked the real sheet for this example.
