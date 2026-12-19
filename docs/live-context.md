# Live context: which object a call lands on

A call from an AI client arrives while the user is working. Between the call and the click on Approve they can switch documents, type, or close a window. This page says what Ergon binds a call to, when it refuses, and what it cannot see.

[Live writes](live-writes.md) is the how-to. This page is the reference for the same flags.

## The pieces

| Piece | Where | What it does |
|---|---|---|
| `--receiver current` | `ergon add` | The generated code finds the object in the running app on every call. |
| `--receiver hook` | `ergon add` | Your code finds it. Use it when the front window is not the right answer. |
| `--receiver menu` | `ergon add`, writes | The action runs as the menu command it already is. Refused while the menu item is disabled. |
| `ergon add "menu:File > Export"` | `ergon add`, writes | A command named by its place in the menu, from a storyboard, a xib or SwiftUI `Commands`. `ergon menus` lists them. |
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

## SwiftUI windows

In a SwiftUI app the model of a window lives in a view: `@State private var board = Board()` for an `@Observable` class, `@StateObject` for an `ObservableObject`, or the document of a `DocumentGroup`. Every window of a `WindowGroup` has its own, and nothing outside the view can ask SwiftUI for it. `.ergonLive(model)` on the view is how the window says which one it shows. The model is held weakly and nothing the user sees changes.

You rarely write it yourself:

| Your view | What `ergon add --receiver current` does |
|---|---|
| Publishes the model for menu commands: `.focusedSceneValue(\.board, board)`, `.focusedValue`, `.focusedSceneObject(log)`, `.focusedObject` | Puts `.ergonLive(board) /* ergon:live */` right after it, on the same line, and `import ErgonMCP // ergon:live` in the file. `ergon remove` takes both out again when no tool needs the model. |
| Already has `.ergonLive(board)` | Nothing |
| Holds the model and publishes nothing | Nothing, and says where to add the line: "Add `.ergonLive(board)` to the body of BoardView, which holds it at Sources/Panes/PanesApp.swift:13" |

Why not read the focused value itself: SwiftUI gives `@FocusedValue` to the active app only. A call from an AI client arrives while that client is in front, and your app's focused values are all empty then. The line where a view publishes one is still the line where each window names its model, so that is where Ergon attaches.

With several windows open, a call gets the model of the front window, and a write is approved for that window: another window in front by the time the user clicks Approve means `context_changed` and nothing is written.

The Panes fixture (`Tools/Tests/ErgonAddTests/Fixtures/Live/Panes`) is a SwiftUI app that never mentions Ergon. Its test adds five tools, builds it, and runs it with its real app lifecycle, two windows and nothing on screen.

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
| Another stored record | It would now run on something else than what it was approved for. |
| Not what the client read | The document, its content or the selection is not what was read. |

The right move for a client is the last sentence: read again, then ask again. The user is asked again too, which is the point.

In your own handler or hook, `ErgonPinnedContext.verify()` throws the same refusal. Generated bindings call it. Call it yourself only in a handwritten tool, on the main actor, with no `await` between it and the change.

## Read, then write to what was read

A client that reads the selection and then asks for a write has the same problem the prompt has: the user can move on in between. `--read-context` on a write with `--context selection` generates a read next to it:

```bash
ergon add 'Sources/Desk/PaperTextView.swift#PaperTextView.uppercaseSelection(_:)' --write --receiver current --context selection --read-context
```

| Tool | What it does |
|---|---|
| `uppercaseSelectionContext` | A read. Returns `document` (its name), `excerpt` (the selected text or rows, at most 2,000 characters), `truncated`, and `context`, a short opaque value. |
| `uppercaseSelection` | Takes `context` as an optional argument. When the document, its content or the selection is no longer what that read saw, it refuses with `context_changed` before anyone is asked. |

`ergon add` refuses when another tool already has the name `<tool>Context`, and when a new tool asks for the name of a generated read.

The value is only good in the launch that gave it out and only for the same object. A client that passes no `context` gets the behavior it had before. Every write with `--context selection` accepts the argument, also without the generated read; `DynamicTool.liveContext(_:description:limit:of:)` is the read for handwritten tools.

## Undo

Ergon does not register undo. Your action does, the same way it does when the user picks it from a menu, and Ergon watches the undo manager while the action runs:

| What the action left | What Ergon does |
|---|---|
| An undo step without a name | Names it when its group opens, after the action: `deleteSelectedNotes` becomes Edit > Undo Delete Selected Notes. |
| An undo step with a name | Leaves the name alone. The next prompt uses that name. |
| Nothing | Remembers it. The next prompt for this tool says so. |

The approval prompt ends with one of these lines:

| Line | When |
|---|---|
| `Can be undone: Edit > Undo <name>.` | The last run of this tool left an undo step, or the receiver is a text view with undo on. |
| `This cannot be undone.` | No undo manager: no window shows the object, a text view with `allowsUndo` off, or a store context without one. |
| `This cannot be undone. The last time it ran, it left nothing to undo.` | There is an undo manager, and the last run registered nothing with it. |
| `It may not be possible to undo this.` | First run in this launch on anything but a text view. Ergon has not seen the action run yet. |

Where the undo manager comes from: an `NSDocument`'s own, a text view's when `allowsUndo` is on, any other view's or view controller's through the responder chain, the window of a model attached with `.ergonLive`, and for a stored record the undo manager of its context. `NSTextView.allowsUndo` is off unless you turn it on, and so is undo in a Core Data or SwiftData context: `context.undoManager = undoManager`.

Handwritten tools get the same with `.registersUndo(as:on:)` before the pin.

## Records in a store

The common Mac app that is not document based has one store, a list and a selection. Two kinds of members come out of it:

| Member of | Receiver | Pinned to |
|---|---|---|
| The window's model, which holds the selection (`Shopping.deleteSelectedItems()`) | `--receiver current` and `.ergonLive(model)`, as for any model | With `--context selection`: what `contextToken()` returns. Hash the stored values a write depends on into `content`, and an edit to them while the prompt is up refuses the write. |
| A stored record, a SwiftData `@Model` class or an `NSManagedObject` subclass (`Item.markBought()`) | `--receiver hook`. No window shows one record, and a new instance would be a row nobody asked for, so `ergon scan` offers no other way in. | The record your hook returned when the prompt appeared. Another row selected at approval refuses the write. |

```swift
extension ErgonActions: ErgonReceiverItem {
    @MainActor static func receiverItem() -> Item? {
        guard let shopping = ErgonLiveObject.current(Shopping.self), shopping.selectedItems.count == 1 else { return nil }
        return shopping.selectedItems.first
    }
}
```

Return nil when there is not exactly one, and the call fails with `No Item is selected in Pantry. Select one first.` before anyone is asked. The pin is the object, so an edit to the same record while the prompt is up does not refuse the write; put the action on the model with `--context selection` when it should.

## Menu commands

A mature app already has its features in the menu bar, each with a name the user knows and a rule for when it is available. A menu command becomes a tool without any new code in the app.

```bash
ergon menus                                   # what a storyboard, a xib or SwiftUI Commands declare
ergon add "menu:Text > Lines > Sort" --write  # by its titles
ergon add 'Sources/Desk/PaperTextView.swift#PaperTextView.reverseLines(_:)' --write --receiver menu   # by its action
```

| | By titles (`menu:...`) | By action (`--receiver menu`) |
|---|---|---|
| Names | The item's titles from the menu bar down | An `@IBAction` or `@objc` method that takes nothing or one sender |
| Found in the running app by | Title, ignoring case and a trailing ellipsis | The selector the item sends, so a translated menu still works |
| Use for | SwiftUI `Commands`, items of a storyboard, several items that share one action and differ by tag | A menu built in code, or an action you want to keep when the menu is renamed |

What a call does:

1. The item is found and validated the way AppKit does before it draws the menu: the item's own target, or the responder chain of the front window (first responder, window, its delegate and controller, the document, the app and its delegate).
2. A disabled or missing item refuses the call with `command_unavailable`, and nobody is asked.
3. The user is asked. The approval is for the window that was in front.
4. After Approve the item is validated again and the action is sent with the menu item as the sender, so code that reads `sender.tag` gets the real one. Another window in front by then means `context_changed`.
5. An undo step the command leaves keeps the app's own name, or gets the item's title.

| `command_unavailable` because | Sentence |
|---|---|
| The item is disabled | Text > Lines > Sort is disabled in the menu right now, so it was not run. |
| No such item | The menu has no command Text > Lines > Sort. |
| Several items send the action | Several menu items run Sort Lines, so it is not clear which one is meant. Add it by its titles instead. |
| A SwiftUI command that needs focus, app in the background | It is turned off while the app is not the one in front. |

The last row is a property of SwiftUI: a `Button` in `Commands` that reads `@FocusedValue` is disabled whenever the app is not active, and an AI client calls while its own app is in front. For such a command, expose the method the button calls on your model with `--receiver current` instead. A command that needs no focus works in the background.

An action bound to its object with `--receiver current` or `--receiver hook` follows the same rule when a menu item can send it: the object's `validateUserInterfaceItem` or `validateMenuItem` is asked before the prompt.

A menu command takes no inputs and returns nothing. `--context`, `--show-changes`, `--check` and `--preview` do not apply: Ergon does not hold the object the command runs on. Use `--receiver current` when you need them.

## The app's own objects

The app delegate lives as long as the app, so a member of it runs on `NSApp.delegate`, never on a new one:

```bash
ergon add 'Sources/Desk/DeskDelegate.swift#DeskDelegate.openedFileCount' --read --receiver current
```

With SwiftUI's `@NSApplicationDelegateAdaptor`, `NSApp.delegate` is SwiftUI's own object. Use `--receiver hook` there and return the adaptor's delegate.

### Tools that need the running app

`<App> mcp` is a second process. While the app is closed it serves reads by itself, and a read of something the app holds only in memory (a global, `Player.shared`, a manager the delegate owns) would be answered from a fresh copy that knows nothing, and nothing would look wrong.

`ergon add` marks such a read by itself when scan can see the state it reads, and says so:

```
sessionNotes is served by the running Desk app only. While Desk is closed the call fails with app_not_running and nothing runs.
  Marked because it reads deskSessionNotes, which only the running app has. If the answer is the same in any process, add it again with --no-needs-app.
```

Your choice stays: a `--needs-app` or `--no-needs-app` you gave, or the value already in `ergon.json`, is never changed by a later plain `ergon add`. Where scan cannot see it (the state is behind a function in another module, say), mark the tool yourself:

```bash
ergon add 'Sources/Desk/DeskStatus.swift#DeskStatus.sessionNotes()' --read --needs-app
```

| | Without the mark | With `--needs-app` |
|---|---|---|
| App running | `<App> mcp` relays to the app only if the project has a write | Always relays to the app, also in a project with reads only |
| App closed | The read runs in the `mcp` process on its own copy | `app_not_running`, and none of the tool's code runs |
| `ergon.json` | | `"needsApp": true` on the action |
| Generated code | | `.runningAppOnly()` on the tool |
| `tools/list` | | `"_meta": { "dev.ergon/needsApp": true }` |

A tool with `--receiver current`, `hook` or `menu` needs the app without the flag. `ergon add` says so in one line. The app serves its tools from the moment it has finished launching; the generated entry point sets that up, and no code of yours changes.

`ergon call` and `ergon verify` run tools in a process of their own and do not reach your open app, so a tool marked this way answers `app_not_running` there. With the app open, `ergon call --live <tool>` and `ergon verify --live` read it from the running app; see [connect.md](connect.md).

### Two copies of one app

The app and its `mcp` relay find each other through a socket named for the app and for its executable: `ergon-<uid>/Desk-1a2b3c4d.sock`, where the eight digits are the start of the SHA-256 of the executable's path. So a debug build, the installed app and a scratch copy each have their own, and none answers for another.

| What is open | What `Desk mcp` of the installed app says |
|---|---|
| The installed Desk | Relays to it |
| Only a debug build of Desk | `app_not_running`: "A different copy of Desk is running at /…/Debug/Desk. This entry belongs to /Applications/Desk.app/Contents/MacOS/Desk, which is not open. Open that one, or point the client at the copy that is running." |
| Desk opened from a download without moving it (macOS runs it from a random read-only folder) | Relays to it when the path ends the same way and the executable has the same size, and says on stderr to move the app to Applications. Checked with made-up paths in a test, not against Gatekeeper itself. |

Beside the socket the app writes `Desk-1a2b3c4d.copy` (mode 0600): `{"executable":"/…/Desk","size":183920}`. That is how a relay, or the catalog, can say where the running copy is.

The socket file is removed when the app quits, and on SIGTERM and SIGINT unless the app handles those signals itself. A crash leaves the file behind; the next launch finds nobody answering and replaces it.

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
| A write that starts while an undo group is open | It joins that undo step. Ergon cannot tell whether it registered anything, and does not name the step. AppKit closes the group at the end of the event that opened it. A Core Data or SwiftData context in an app that gets no events can keep one open for seconds. | Nothing in the app. The prompt line falls back to what the last run left. |
| An action that registers undo after it returns | Ergon looked too early and says nothing was left to undo. | Register inside the action. |
| A `context` value from before a relaunch | Refused as changed. | Read again. |
| A menu built in code | `ergon menus` does not list it. | `ergon scan` lists its `@objc` actions. Add one with `--receiver menu`. |
| A SwiftUI `Button` whose title is not a string literal, or one in the app menu | `ergon menus` does not list it. | `ergon add "menu:<titles>"` still works: the running app is what is searched. |
| A menu title in another language than the one added | The item is not found by its titles. | Add it by its action, or add the titles of the language you ship. |
| A `DocumentGroup` window under the real app lifecycle | Covered by the Desk fixture with windows built in code, not by a launched document app: a Swift package has no document types to launch one with. | Check it once in your own app. |
| A model a view holds in a local variable or gets from a function | `ergon add` cannot name the view. | Add `.ergonLive(model)` yourself. |
| A hook that returns a struct | The object pin can only check that there is one, not which. | Return a class instance when identity matters. |

## The types, if you write a tool by hand

`ergon add` writes all of this for you. The types are public because the generated code lives in your app's module, and so that a tool written by hand can do the same. You never have to name them otherwise.

| Type | What it is | You meet it when |
|---|---|---|
| `ErgonContextToken` | What a write was approved for: the object, its document and window, a version of the content, the selection | You pin a hand-written write with `.pinned { ... }`, or your type conforms to `ErgonContextProviding` to say what its content and selection are |
| `ErgonContextChanged` | The refusal behind `context_changed`, with a `cause` and one sentence | A write of yours throws it, or a test of your binding expects it. `ErgonContextChanged.between(_:and:)` compares two tokens. |
| `ErgonLiveContext` | The result of the `<name>Context` read: `document`, `excerpt`, `truncated`, and the `context` value the write takes back | You add the read by hand with `DynamicTool.liveContext(_:description:of:)` |
| `ErgonUndoStep` | One write, watched for what it leaves on the undo stack. `finish()` names the step and says whether one was registered. | Only if you run a write outside `DynamicTool`. On a tool, `.registersUndo(as:on:)` does it. |

A hand-written write on a live object, with the same guarantees as a generated one:

```swift
DynamicTool(
    name: "sortLines", description: "Sort the lines of the front document.", arguments: [], effect: .irreversible,
    run: { _ in
        try await MainActor.run { try currentDocument().sortLines() }
        return "Sorted."
    }
)
.registersUndo(as: "Sort Lines") { try currentDocument() }   // Edit > Undo Sort Lines
.pinnedToReceiver { try currentDocument() }                  // another document in front: context_changed
.runningAppOnly()                                            // never in the `mcp` process
```

## Testing your own bindings

An Ergon app registers itself in the user's catalog on a plain launch and writes receipts under Application Support. A test that launches your app should send both somewhere else:

```bash
ERGON_CATALOG_DIR="$TMPDIR/catalog" ERGON_RECEIPTS_DIR="$TMPDIR/receipts" .build/debug/Desk --self-test
```

The Desk fixture's self-test runs every case on this page against windows that are never visible. `Tools/Tests/ErgonAddTests/LiveFixtureTests.swift` builds and runs it in CI.
