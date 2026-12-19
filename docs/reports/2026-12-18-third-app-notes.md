# Third app notes, 2026-12-18 (stopped early)

The third-app run was stopped before a verified call, by decision: it is premature while Ergon is a prototype. These are the notes up to that point. All data was synthetic; no client config was touched.

## App chosen

[LocalizationEditor](https://github.com/igorkulman/iOSLocalizationEditor) at `ea8af79` (MIT). Why: a windowed AppKit app (storyboard, not menu bar), a real write action (`updateLocalization(language:key:with:message:)` rewrites a `.strings` file), an Xcode project with no package dependencies, and a macOS 10.13 deployment target. It differs from Timesheet (SwiftPM, free function) and Maccy (App Intent, menu bar, macOS 14). The unmodified app builds with `xcodebuild` in 13 s with a distinct bundle id (`sk.kulman.LocalizationEditor.ergon-test`).

## Friction found

| # | Command | What happened | Status |
| --- | --- | --- | --- |
| 1 | `ergon add <id> --read --target LocalizationEditor` | `No @main type or main.swift found`. The app uses `@NSApplicationMain`, the Xcode AppKit template before Swift 5.10. | Fixed in `462a26e`, with tests |
| 2 | `ergon add 'LocalizationsDataSource.getKey(row:)' --read` | `the result is string?; this version returns String, Bool, ...`. Every lookup in the app returns an optional. | Fixed in `1e87b6c` (core) and `62a4755` (add), with tests |
| 3 | `ergon scan .` | The app's state lives in `ViewController.dataSource`, a private instance. Scan said so ("every call creates a new LocalizationsDataSource"). The fix needs 2 hand-written lines: `static let shared` and using it in the view controller. | Open: expected app work, not an Ergon bug |
| 4 | `ergon add <id> --read` (no `--target`) | `This is not a SwiftPM package. Pass --target <folder>`. Clear, but the quickstart covers SwiftPM only. | Open |
| 5 | After `add` on an Xcode project | The stranger must add the package in Xcode and also add the generated files to the target, because older projects list each file in the target. Neither can be done from the command line without editing `project.pbxproj`. | Open: decision doc item 4 (Xcode project editing) |
| 6 | Deployment target | ErgonMCP needs macOS 14; the app targets 10.13. Nothing warns before the Xcode build fails. | Open |
| 7 | Reads in `ergon verify` | `verify` sets `ERGON_LOCAL=1`, so reads run in a fresh `mcp` process with no folder open. A document-style app needs `ErgonSetup` to load something, and the quickstart does not mention `ErgonSetup`. | Open |
| 8 | Live write | `updateLocalization` changes the file and the data source but the table does not reload. An approved write from a client would not show in the window until reload. | Open: app-side finding |
