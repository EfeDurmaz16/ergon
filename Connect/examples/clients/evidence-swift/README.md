# Two Swift apps, one Codex client

Record of a run on macOS 27.2.1 with Codex 0.172.0, Ergon SDK 0.1.0.

- **Apps.** Two small SwiftPM executables written for this check
  ([sources](sources/)), not existing third-party apps. Each was bound with one
  `ergon add <id> --read` call and wrapped in a minimal `.app` bundle whose
  path contains a space. No hand-written binding code: `ergon add` generated
  `ErgonActions.generated.swift`, two marked lines in `main.swift` and the
  `Package.swift` dependency.
- **Client.** Real Codex app-server loading the generated
  [codex.toml](two-apps/codex.toml) unchanged in an offline, throwaway home.
  No model turn. [run.json](run.json) has both servers connected and typed
  results: `countNotes` returned the integer `2`, `latestClip` the string
  `"swift test"`.
- **Client-side change for the second app.** [client-diff.patch](client-diff.patch):
  lines appended to `codex.toml` and `claude_desktop_config.json`, nothing
  edited. No client code changed.
- **Not covered.** Claude Desktop (untested), a live app with UI state, writes.

`$APPS` is the folder holding the bundles. `$ERGON` is the Ergon checkout.
Reproduce with `two-apps.ts <new dir> "Notes Demo.app" "Clips Demo.app" calls.json`.
