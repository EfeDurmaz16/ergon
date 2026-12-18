# CotEditor tools for Apple Intelligence and Codex

This optional macOS host registers [two read actions](Host/Actions.swift) once. Both use [CotEditor 7.2.1](https://github.com/coteditor/CotEditor/tree/02c5e06c431f2caeb10d6e0b951a31b5fe811fb3) code. The host can run as a CotEditor selection script or as a separate MCP process. It cannot enumerate documents or access the current selection over MCP.

## Build

Use Xcode with Swift 6.4 on macOS 26 or later. From this directory, supply a trusted local checkout containing the pinned commit.

```sh
git clone --depth 1 --branch 7.2.1 https://github.com/coteditor/CotEditor.git .build/upstream
./build.sh .build/upstream
```

The script extracts the original StringUtils, ValueRange and LineEnding targets into the ignored build directory. SwiftPM compiles those sources with the local Ergon package. The root package has no new dependency. The host uses no CotEditor image assets. Review the [upstream license](https://github.com/coteditor/CotEditor/blob/02c5e06c431f2caeb10d6e0b951a31b5fe811fb3/LICENSE) before distributing builds.

## Check the selection script

With the on-device model available, run the upstream script runner on synthetic text.

```sh
./build.sh .build/upstream --check-selection
```

[SelectionCheck.swift](SelectionCheck.swift) passes `Bir iki\r\nüç\ndört` to CotEditor's own `UserUnixTask`. The model receives a fixed request and two zero-argument tools. The selection stays in their closures. The script prints results from successful Ergon receipts and fails if either result is missing. Expect four words, one LF and one CRLF.

To try it in CotEditor, copy the contents of `.build/Scripts` including the hidden `.CotEditorTools` executable into a new folder in the app's scripts directory. Choose **Selection Report** from the Script menu with text selected. The script requests a new document for its output and ignores the file path. It accepts 1 to 65,536 bytes of UTF-8. The automated check runs outside the app and does not exercise the menu or window.

## Check Codex

```sh
python3 check_codex.py
```

The check uses Python 3.9+ and the installed Codex CLI (tested with 0.172.0). It starts a temporary app-server session, discovers both tools and calls each directly with the same synthetic text. It also checks missing and oversized input. No model turn or persistent Codex configuration is needed. The app-server methods are experimental.

For your own client, point its stdio command at the absolute path to `.build/Scripts/.CotEditorTools` with no arguments. Both tools require a `text` string of at most 64 KiB. Use non-sensitive input. The client may retain it. Ergon stores MCP arguments and results in a temporary plaintext log. This includes oversized text rejected inside the handler. The size check limits analysis, not receipt storage. Cleanup runs on normal exit and a crash can leave the log behind.

## Live: approve a write inside CotEditor

[Live](Live) patches a throwaway CotEditor 7.2.1 checkout so the running app serves two tools to its own `CotEditor mcp` relay over a Unix socket:

- `selectionInfo` reads the frontmost document's selection: line count, duplicate count and a token. An empty or multiple selection returns `refused` with the reason.
- `deleteDuplicateLines` takes that token. CotEditor shows a sheet with the selected lines before and after. Only a click on Approve runs CotEditor's own `deleteDuplicateLine(_:)`, so Edit > Undo Delete Duplicate Lines reverts it. A stale token or an empty selection is denied without asking. Upstream treats an empty selection as the whole document, so the tool refuses it.

```sh
git clone --branch 7.2.1 https://github.com/coteditor/CotEditor.git /tmp/cot
./Live/build.sh /tmp/cot /tmp/cot-derived /tmp/cot-receipts
open -n --env ERGON_RECEIPTS_DIR=/tmp/cot-receipts /tmp/cot-derived/Build/Products/Debug/CotEditor.app
```

The patch removes `@main` from `AppDelegate`, adds the Ergon package through `Packages/ErgonBridge`, and sets the bundle id to `dev.ergon.demo.CotEditor` with ad hoc signing. The app stays sandboxed. Its socket is in its container's `tmp`, and the receipts directory is added as a temporary sandbox exception. Point a client's stdio command at `/tmp/cot-derived/Build/Products/Debug/CotEditor.app/Contents/MacOS/CotEditor` with the argument `mcp`.

Debug builds launched with `ERGON_DEMO_HOOKS=1` also listen for distributed notifications that select text, press a sheet button by title, choose Undo and dump the text. They exist for unattended runs and are compiled out of Release builds.
