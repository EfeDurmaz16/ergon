# Notebook: every part of Ergon in one small app

Notebook is a SwiftUI notes app of about 150 lines. It is already wired to Ergon, so you can build it, run it and call it from an AI client in a minute. It is also the shortest place to read how each part looks in real code.

| Part | Where it is in Notebook |
|---|---|
| A read | `noteTitles` and `search(for:)`. They answer at once and never ask. |
| A write with approval | `addNote(title:body:)`. The app asks Approve or Deny in a sheet. |
| A write pinned to the selection | `archiveSelectedNotes()`. If the selection changes while the sheet is open, nothing is written. |
| A strong write | `deleteArchivedNotes()`. After Approve it also asks for Touch ID or the password. |
| Actions on the open window | All five run on the notebook the front window shows, found again on every call. |
| Marked actions | Five `// @ErgonAction` comments in [Notebook.swift](Sources/Notebook/Notebook.swift) are the whole selection. |
| The access panel | Notebook > Settings shows what AI apps can reach, switches for each action, and recent activity. |

## Run it

You need Xcode 26 or later. From this folder:

```sh
swift run
```

A window with three notes opens. Open Notebook > Settings to see the access panel.

## Call it

Install the `ergon` command first ([quickstart, step 1](../../docs/quickstart.md#1-install-the-ergon-command)). Then, with Notebook open:

```sh
ergon build
ergon call noteTitles
ergon call search --arguments '{"text":"launch"}'
```

`ergon call` speaks MCP to the app the way a client does and prints the result. It runs reads only. To see the writes, add Notebook to a client. This prints the change first and writes nothing:

```sh
ergon connect codex --per-app --dry-run
```

Run it again without `--dry-run`, then ask the client to archive the notes you selected. The sheet below opens on the Notebook window. Deny is the default button.

![The approval sheet: Archive 2 notes, asked by a client that calls itself Codex, with the two note titles](../../docs/images/notebook-approval.png)

Three things to try while the sheet is open:

| You do | The client gets |
|---|---|
| Click Approve | The result. The two notes are archived. |
| Click Deny | `Write denied by host.` with the code `denied`. |
| Select another note, then click Approve | The code `context_changed`. Nothing is written. |

Close Notebook and ask again: a write is refused with `app_not_running`, and a read says that no notebook window is open.

## The access panel

The person using the app decides what AI apps can reach. One switch turns everything off, each action has its own switch, and Recent Activity shows what was asked and by whom.

![Notebook Settings: the main switch, the four AI apps, a switch for each action, the shared catalog and recent activity](../../docs/images/notebook-settings.png)

It is one view in the app's `Settings` scene, in [NotebookApp.swift](Sources/Notebook/NotebookApp.swift):

```swift
Settings {
    ErgonAccessView(
        name: "Notebook", actions: ErgonActions.all, reads: ErgonActions.reads, writes: ErgonActions.writes)
}
```

## How it was built

Notebook started as a plain app: a model class, a view, no Ergon code. These are all the steps after that.

1. Mark the actions. One comment on the line above each declaration, in [Notebook.swift](Sources/Notebook/Notebook.swift):

   ```swift
   // @ErgonAction(.read, receiver: .current)
   var noteTitles: [String] { visibleNotes.map(\.title) }

   // @ErgonAction(.write, receiver: .current, context: .selection)
   func archiveSelectedNotes() -> Int { ... }

   // @ErgonAction(.write, strong: true, receiver: .current, context: .selection)
   func deleteArchivedNotes() -> Int { ... }
   ```

2. Add them. This writes `ergon.json`, the two generated files, and the package dependency:

   ```sh
   ergon add --marked --ergon-path ../..
   ```

3. Tell Ergon which notebook is on screen. One modifier on the window's view:

   ```swift
   NotebookView(notebook: notebook)
       .ergonLive(notebook)
   ```

4. Say what a pinned write is pinned to. The model owns the selection, so it answers:

   ```swift
   extension Notebook: ErgonContextProviding {
       func contextToken() -> ErgonContextToken? {
           .selection(in: self, selected: selection, content: notes)
       }
   }
   ```

5. Write the two approval sheets that remove something, in [Approvals.swift](Sources/Notebook/Approvals.swift). A mark has no place for this, so it is one command per write:

   ```sh
   ergon add 'Sources/Notebook/Notebook.swift#Notebook.archiveSelectedNotes()' --write --preview
   ```

6. Add the Settings scene shown above.

The marks are described in [action-marker.md](../../docs/action-marker.md), live objects and pinned writes in [live-writes.md](../../docs/live-writes.md), and the panel in [access-pane.md](../../docs/access-pane.md).

## Check it

```sh
./check.sh
```

It builds the app and checks that the generated files, the tool list and the write rules still match the sources. It opens no window and changes no data. CI runs it on every pull request.

`ergon doctor` warns that `addNote` is not pinned. That is on purpose: adding a note does not depend on what is selected.

## What it leaves out

- Notes live in memory. Quit and they are back to the sample.
- There is no Undo. Ergon runs your method; undo is the app's own.
- The screenshots are drawn off screen from the running app, in the light appearance. The alert's icon is not part of them.
