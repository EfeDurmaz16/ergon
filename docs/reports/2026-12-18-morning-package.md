# Morning package, 2026-12-18

Branch `claude/project-thread-298zrc`. Everything below was run on one Mac with Codex CLI 0.172.0, Xcode 27.3 and macOS 27.2.1. All data is synthetic. Every app here was built or patched by us, so none of it is adoption.

## Results against the brief

| Step | Result | Evidence |
| --- | --- | --- |
| 1. Clean project, real Swift function, Codex-verified typed result | Green. Timesheet and Pantry, 0 hand-written Swift lines | [quickstart](../quickstart.md), [clean-room replay](2026-12-18-clean-room-quickstart.md) |
| 2. Second app on the same client | Green. Client code unchanged, one config entry added | [client diff](../../Connect/examples/clients/evidence-swift/client-diff.patch), [call records](../../Connect/examples/clients/evidence-swift/) |
| 3a. App with an existing App Intent | Green. Maccy `Get` from source, by hand and through `ergon add` | [Maccy results](../../Examples/Maccy/results.md) |
| 3b. App with no intents, from a function | Green. Same as step 1 | [quickstart](../quickstart.md) |
| 4a. Claude Desktop | Not run. Launching it on this Mac attached to the real profile, so it is left to Efe by hand | [clients README](../../Connect/examples/clients/README.md) |
| 4b. Live CotEditor write with in-app approval and native Undo | Green over raw JSON-RPC. Approve clicked in the app's own sheet through macOS accessibility, Undo from the Edit menu; text byte-identical after Undo ([run](../../Examples/CotEditor/Live/evidence/12-ui-approve.txt)) | [CotEditor live evidence](../../Examples/CotEditor/Live/evidence/) |

## Compiled component or live connection

| App | What the client talks to |
| --- | --- |
| Timesheet, Pantry | The app binary in `mcp` mode. Compiled from the app's own code, no running app |
| Maccy | Same, all 119 Swift files of its app target |
| CotEditor, read tools (older example) | A separate host compiled from three EditorCore targets |
| CotEditor, live | `CotEditor mcp` relays bytes over a Unix socket to the running app, which holds the server, the approval sheet and the receipts |

## Live CotEditor write

```
selectionInfo                -> {"document":"dupes.txt","duplicateLines":3,"selectedLines":6,"token":"e7706b8b..."}
deleteDuplicateLines(token)  -> sheet in CotEditor, Deny is default -> Approve
                             -> "Deleted 3 duplicate lines. Undo with Edit > Undo Delete Duplicate Lines."
undo                         -> text byte-identical to the original
deny / empty selection / stale token / dropped connection -> text unchanged, receipt "denied"
```

![Approval sheet](../../Examples/CotEditor/Live/evidence/approval-sheet.png)

The final run used no demo hooks: the selection was made by a mouse drag, Approve was pressed in the sheet (accessibility press on the button) and Undo was "Edit > Undo Delete Duplicate Lines" from the menu bar, all driven by Claude with Efe's go-ahead. A person clicking by hand has not been recorded.

Found in that run, then fixed: launching with `open` looked like "not running". Cause: `open` passed the shell's `ERGON_RECEIPTS_DIR`, which the sandbox cannot write, so the app's live server never started and only a stale socket file was left. The error went to the app's log only. A double-click launch (clean environment) always worked. The relay now says when a socket exists but nothing listens, a refusing relay no longer needs a receipt log, and a client that closes its input after sending still gets answers to its reads (no write starts after that).

## Install the CLI locally

```sh
swift build -c release --package-path Tools
cp "$(swift build -c release --package-path Tools --show-bin-path)/ergon" ~/.local/bin/
```

The release binary links only system frameworks. A prebuilt archive for arm64 was produced from this branch; it is not published anywhere.

## Developer effort

| App | Hand-written Swift | Files Ergon edited |
| --- | --- | --- |
| Timesheet | 0 | `Package.swift` +4/-1, one `@main` line |
| Maccy via `ergon add` | 0 for the binding, plus an optional `ErgonSetup` file to load history | same, plus the target folder |
| CotEditor live | 236 lines of bridge code (including DEBUG-only demo hooks) and an 11-line patch | `AppDelegate` `@main`, project settings |

The CotEditor write is still hand-written: `ergon add --write` does not yet generate selection tokens or previews.

## Open items

See the [decision doc](../decisions/2026-12-18-third-app.md). In short: input policy next to the binding, generated in-app approval for writes, effect hints enforced by `add`, Xcode project editing, and a tagged release.
