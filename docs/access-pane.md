# The AI access pane

`ErgonAccessView` is a SwiftUI settings pane for the person who uses your app. They never install the `ergon` CLI, so this is where they see what AI clients can reach in your app and where they turn it off.

It needs macOS 14 and no model; in an app that deploys to macOS 13, use `ErgonAccessPane` (next section), which makes that check for you. It is in the `ErgonAccess` library.

## An app that also runs on macOS 13

Ergon itself runs on macOS 13. The pane does not: `ErgonAccessView` is marked `@available(macOS 14, *)`, so an app with a macOS 13 deployment target cannot name it without a check. Use `ErgonAccessPane` with the same arguments:

```swift
Settings {
    ErgonAccessPane(
        name: "Timesheet", actions: ErgonActions.all, reads: ErgonActions.reads, writes: ErgonActions.writes)
}
```

| macOS | What `ErgonAccessPane` shows |
|---|---|
| 14 and later | `ErgonAccessView`: everything on this page |
| 13 | A short note (below): the switches and the history need macOS 14, an AI app can reach the app only if the user added it, a change still asks first, and removing the app from the AI app turns it off |

On macOS 13 there are no switches and no history in the app. Everything else is the same: reads answer, a write asks in the app, and receipts are written, so `ergon log` shows the history from Terminal. ![What the pane shows on macOS 13: a heading and three sentences](images/access-macos13.png)

The [first-run explainer](first-run.md) works on macOS 13 as it is.

The pictures on this page are drawn from the code by `scripts/render-doc-images.sh`, off screen. Run it after changing the pane.

![The pane in a settings window: one master switch, four AI apps with Add and Remove, two actions with a switch each, what the shared catalog serves, three recent calls, and the calls grouped by AI app](images/access-pane.png)

## Add it

Add the `ErgonAccess` product to your app target, next to `ErgonMCP`:

```swift
.executableTarget(
    name: "Timesheet",
    dependencies: [
        .product(name: "ErgonMCP", package: "ergon"),
        .product(name: "ErgonAccess", package: "ergon"),
    ])
```

Then one line in your Settings scene, with the same values you pass to `MCPServer.serveIfRequested`. With `ergon add`, those are the generated `ErgonActions` members:

```swift
import ErgonAccess

Settings {
    ErgonAccessView(
        name: "Timesheet", actions: ErgonActions.all, reads: ErgonActions.reads, writes: ErgonActions.writes)
}
```

If you pass `receiptsDirectory` to the server, pass the same folder to the view.

## What the user sees

| Section | What it shows | What they can do |
|---|---|---|
| Let AI apps use the app | One switch for everything | Turn all access off and on |
| AI Apps | Codex, Claude Desktop, Claude Code and Cursor, each as Added, Not added, or Not found on this Mac | Add or remove this app's own entry |
| What They Can Do | Every action you exposed, as "Reads only. Does not ask." or "Changes data. Asks you every time." | Turn one action off |
| Shared Catalog | Only when the app is in the [local catalog](local-catalog.md): what `ergon catalog mcp` serves of it, for every client and for each client with its own grant | Nothing. `ergon catalog allow` and `deny` change it |
| Recent Activity | The last calls: action, time, and Read, Approved, Denied, Expired, Not run, Failed or Interrupted | Nothing. Arguments and results are never shown |
| By AI App | One group for each name an AI app gave for itself: how many reads, changes and denials, when it was last active, and its last 20 calls | Open a group to see its calls |

![The pane with one group under By AI App open, showing that AI app's calls](images/access-history.png)

## When something is missing or wrong

The pane says what state it is in. It does not show an empty list and leave the user to guess.

| State | What the pane shows |
|---|---|
| No AI app has the app, the catalog does not serve it, and nothing was ever asked | Under AI Apps: "No AI app can reach Timesheet yet. Add it to one above, then restart that app." |
| The app was removed from an AI app | "Removed from Codex. If Codex is open, it can still reach Timesheet until you quit it. To stop it now, turn off the switch at the top." Removing the entry does not close a connection that is already open. |
| The receipt log cannot be opened | Under Recent Activity: the activity log cannot be opened, some activity is missing, and what AI apps can do is not affected. |
| Some lines of the receipt log are not receipts | How many entries cannot be read and are not shown. `ergon log` says where the log breaks. |
| The saved switches (`access.json`) cannot be read | At the top: everything is off, and turning the main switch on starts again with every action on. The servers already treat an unreadable file as off. |

## Keyboard and VoiceOver

Every control is a standard switch, button or disclosure, so Tab, Space and the arrow keys work as they do in System Settings when keyboard navigation is on.

For VoiceOver:

- The four buttons under AI Apps say which app they act on, such as "Add Timesheet to Claude Desktop".
- A call is read as one sentence, such as "Log Work, approved by you, asked by Codex", with the time as its value.
- A group under By AI App is read as the name, its counts, and when it was last active.
- Each action switch carries your description of the action as its hint.
- The message after a change, and any problem, is announced when it appears.

## The switches are enforced by the server

The pane writes `access.json` next to the receipt log, in `~/Library/Application Support/<name>/Ergon`. Every Ergon server for the app reads it on each request: the one in the running app, and the `<App> mcp` process a client starts.

- With everything off, `tools/list` is empty and every call fails before any of your code runs, with `AI access is turned off in <App>. Turn it on in <App>'s settings to use its tools.`
- With one action off, that action is not listed and a call to it fails with `<tool> is turned off in <App>'s settings.`
- A change applies to the next request, also for a client that is already connected. A client that cached the tool list keeps showing a tool until it asks again, but calling it fails.
- A missing file means the user never changed anything, so everything you exposed is on. A file that cannot be read turns everything off.

Turning access off does not remove the app from a client's config. Removing the entry in "AI Apps" does.

## The shared catalog section

The pane reads the catalog's two files and never writes them: the app's entry `apps/<id>.json` and the user's `allowed.json`. It repeats the catalog's rules. A grant counts while its command is the registered command, and a tool counts while its effect is the one that was allowed.

| The section shows | When |
|---|---|
| Nothing, the section is hidden | The app has no entry in the catalog. A sandboxed app is in this case, because it cannot see the shared catalog folder |
| "Not allowed" | Registered, no grant |
| "Allowed for another copy" | A grant exists for another executable, so the catalog serves nothing |
| One row per grant | "Every AI app" for the every-client grant, then one row per client key. A client's own grant replaces the every-client grant for that client. A grant made with `allow --launch` adds a line saying the catalog opens the app when a change is asked for while it is closed. The line shows only while the grant's bundle id, app path and socket are the registered ones, the catalog's own rule |
| "cannot be read" | The entry or `allowed.json` is damaged or has a format the pane does not know. The catalog serves nothing then either |

The switches in the pane also hold for the catalog, because the catalog calls the app's own `mcp` server.

## Adding the app to a client

"Add..." asks first, then writes one entry named after the app in kebab case (`Timesheet` becomes `timesheet`), with the path of the running executable and `mcp`:

| Client | File | How |
|---|---|---|
| Codex | `~/.codex/config.toml`, or `$CODEX_HOME/config.toml` | Appends a `[mcp_servers.<name>]` table |
| Claude Desktop | `~/Library/Application Support/Claude/claude_desktop_config.json` | Adds one member under `mcpServers` |
| Cursor | `~/.cursor/mcp.json` | Adds one member under `mcpServers` |
| Claude Code | `~/.claude.json` | Read only. The pane copies a `claude mcp add` command instead, because Claude Code rewrites that file while it runs |

Every write:

- copies the file first to `<file>.ergon-backup-<date>-<time>` in the same folder,
- edits the text in place, so key order, spacing and every other entry stay as they were,
- checks the result before saving: it must parse, and differ from the original only in this app's entry. If the check fails, nothing is written,
- follows a symlinked config to its target and keeps the file's permissions.

A file that is not valid JSON, or a `config.toml` that lists its servers as an inline table or dotted keys, is never edited. The pane says so and offers "Copy Setup".

The entry holds the path the app is running from. If the user moves the app, the row reads "Added, but it opens another copy" and "Update..." repoints it.

## Languages

The pane is in English and Turkish. It follows your app's language by default. See [languages](localization.md).

## Limits

- A sandboxed app cannot read or write the client configs. Every row then offers "Copy Setup" with the text to paste.
- "Added" means the client's config has the entry. It does not mean the client is running or connected right now.
- Activity shows "Asked by" with the name a client gave for itself, when it gave one. A client chooses that name, so it is a label, not proof.
- Activity reads the end of the receipt log and does not verify the hash chain. `ergon log` does.
- By AI App groups by the name as given. Two AI apps that give the same name are one group, and one that changes its name becomes two.
- The spoken labels are checked as text in tests. Nobody has run a full VoiceOver pass on the live pane yet.
- The pane refreshes every two seconds while it is open.
