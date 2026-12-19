# Compatibility sweep: ten large open source Mac apps

Date: 2026-12-19. Ergon from the integration branch at `a84f53a` (CLI built at `edfd245`, which that tip contains).
Machine: macOS 27.2.1, Xcode 27.3, Swift 6.4.4, codex-cli 0.172.0.

## What was done

Each app was cloned at a pinned commit into a work folder under `/tmp`. Then, in order: `ergon scan --json`,
`ergon init` or `ergon add`, `ergon build`, `ergon verify` (through the local Codex login) and
`ergon verify --catalog`. Every run used a fake `HOME`, catalog and receipt folders under `/tmp`, and
`ERGON_CATALOG_REGISTER=0`.

Limits that shape the results:

- Nothing went upstream. All edits are in local copies.
- No candidate that moves windows, opens UI or asks for a permission was ever called. Only pure reads were verified.
- Nothing was downloaded beyond the git clones and Swift packages. So no Zig for Ghostty and no mpv libraries for IINA.
- One read per app was taken to a verified call. This measures "can a real app get to a first verified call", not
  "are the useful capabilities reachable". The capability table below covers the second question, from the scan only.

## Result in one table

| App | Stars | Shape | Deploys to | First verified call | Stopped by |
|---|---|---|---|---|---|
| Rectangle | 30.5k | Xcode project | 10.15 (project file) | Yes. 1 command, 93 s | nothing |
| AeroSpace | 24.1k | SwiftPM, 2 executables | 13 | Yes. 3 commands, 123 s | two wrong first picks (see F4) |
| Stats | 44.1k | Xcode, many targets and frameworks | 12 | Yes, after 3 hand edits. Last run 77 s | deployment floor, missing import, script sandbox |
| NetNewsWire | 10.6k | Xcode + 20 local packages | not recorded | Yes, with an explicit tool. Build 365 s on 2nd try | default verify timed out 3 times (F9) |
| Ghostty | 65.3k | Xcode + Zig core | 13 | No. Add worked, 12 App Intents found | build needs Zig (not installed, by rule) |
| IINA | 47.6k | Xcode + xcconfig | 12 (xcconfig) | No. Add worked in 2 s | deployment floor, then `library 'avutil.61' not found` (mpv libraries, not downloaded by rule) |
| AltTab | 16.7k | Xcode + xcconfig | 12 (xcconfig) | No | deployment floor; raising it trips the app's warnings-as-errors; one Ergon codegen bug (F12, fixed here) |
| CodeEdit | 23.2k | Xcode + SwiftLint plugin | 14 | No | plugin validation, lint of Ergon's build folder, then the app's own compile error on Xcode 27 |
| Ice | 30.3k | Xcode | 14 | No | a dependency (CompactSlider) does not compile on Xcode 27 |
| Cap | 26.8k | Rust 43.6 MB, TypeScript 21.5 MB, Swift 1.0 MB | iOS 26 / macOS 15 (CapKit) | Not applicable | the Mac app is Rust and Tauri; the Swift is the iOS app and small helpers |

Four of ten reached a Codex-verified read. Only Rectangle did it with no help. Two of the six stops are not
Ergon's (CodeEdit and Ice do not build on this Xcode with or without Ergon). Two were stopped by rules of this
run (Zig, mpv). Cap is not a Swift Mac app, so Ergon has nothing to attach to on the Mac side today.

Codex startup alone took 30 to 40 s on every app that night. The `ergon verify` limit is 65 s.

## Pinned commits

| App | Repository | Commit |
|---|---|---|
| Cap | CapSoftware/Cap | f44d9b6a3727ede2eb18af589c67edf3ab229fc4 |
| Ghostty | ghostty-org/ghostty | 2b913a8b7ff2c81b557519511e8b2549bc4b0092 |
| IINA | iina/iina | e1636b469a121baeb35435169602ea4b7504308e |
| NetNewsWire | Ranchero-Software/NetNewsWire | 7eb61fc883e4d8630b6135d049ae6d2aeed3eadc |
| CodeEdit | CodeEditApp/CodeEdit | fa2aebd86373211c78626074b53ab75010767575 |
| Rectangle | rxhanson/Rectangle | 1ddb1db4212e8b82cdb76584a38dcede0b9a0e7b |
| Stats | exelban/stats | 103b94ef7f92312ae9747a63620f910963f85148 |
| AeroSpace | nikitabobko/AeroSpace | 1bca9751bc9ba24da7b7e068231ef4a54f89965f |
| Ice | jordanbaird/Ice | 11edd39115f3f43a83ae114b5348df6a0e1741cf |
| AltTab | lwouis/alt-tab-macos | 88e404ca37221a95e5f673a865eed5a96dd0df40 |

## Scan counts

`ergon scan --json` finished with exit code 0 in under 2 s on every app.

| App | Files | Candidates | Bindable | Not bindable | App Intents | Top reasons for not bindable |
|---|---|---|---|---|---|---|
| Cap (whole repo) | 83 | 1070 | 316 | 754 | 0 | needsReceiver 455, privateAccess 360, unsupportedType 202 |
| Ghostty (macos) | 164 | 1398 | 304 | 1094 | 12 | unsupportedType 641, privateAccess 422, needsReceiver 366 |
| IINA | 210 | 2917 | 773 | 2144 | 0 | unsupportedType 1290, privateAccess 755, needsReceiver 475 |
| NetNewsWire | 638 | 5702 | 1147 | 4555 | 1 | unsupportedType 2235, needsReceiver 2068, privateAccess 1948 |
| CodeEdit | 632 | 1919 | 358 | 1561 | 0 | needsReceiver 834, unsupportedType 588, privateAccess 513 |
| Rectangle | 237 | 1774 | 376 | 1398 | 0 | unsupportedType 639, privateAccess 500, needsReceiver 356 |
| Stats | 118 | 2288 | 544 | 1744 | 0 | privateAccess 1181, unsupportedType 788, needsReceiver 542 |
| AeroSpace | 247 | 968 | 95 | 873 | 0 | needsReceiver 404, genericParameter 197, opaqueOrExistentialType 178 |
| Ice | 116 | 739 | 103 | 636 | 0 | privateAccess 350, needsReceiver 345, unsupportedType 282 |
| AltTab | 257 | 3328 | 922 | 2406 | 0 | privateAccess 1290, unsupportedType 1246, needsReceiver 387 |

Read "bindable" with care. It means "Ergon can generate code that compiles for this signature". It does not mean
"calling it from an MCP process does something sensible". Many bindable candidates reach their receiver through
`defaultInit` or `staticFactory`, which builds a fresh object in the `mcp` process (a new player, a new app
delegate), not the one in the running app. In IINA that is 311 of 773 bindable candidates.

## What a user would ask for, and what stands in the way

From the scan only. None of these were called.

| App | A user would ask an AI to | What stands between Ergon and it |
|---|---|---|
| Rectangle | snap this window to the left half | `WindowManager.execute` takes a framework type. `WindowAction.post()` binds, but only does anything inside the running app, and needs the accessibility permission |
| | undo the last move | lives on the running app's live object |
| | list my shortcuts | reads private members and user defaults; partly reachable as static reads |
| Stats | what is CPU and memory use now | values sit behind private members and callback readers, in framework targets Ergon does not import (F4) |
| | which process uses the most | same: callback reader on a live object |
| | is module X enabled | reachable. `Store.exist(key:)` was the verified read |
| AeroSpace | list windows and workspaces | `ListWindowsCommand.run` needs a receiver and uses opaque types; state lives in the running app |
| | focus window or workspace | `FocusCommand.run`, same. The app's own CLI already does this over a socket |
| | parse and run a command | `parseCommand` is generic |
| NetNewsWire | add this feed | `AddFeedAppIntent` binds, but it is in the iOS target. On the Mac it needs the account database of the running app |
| | list unread articles | account and article objects are live objects with private members |
| | mark as read | same |
| Ghostty | open a new terminal, run a command | App Intents bind (12 found, entity parameters work). They open UI and one asks for an intent permission, and need the Zig core |
| | get the text of a terminal | `GetTerminalDetailsIntent` binds and generates correctly; not built |
| | toggle the quick terminal | intent binds; it is UI, and scan suggested it as a read (F2) |
| IINA | pause, resume, seek | `PlayerCore.pause/resume/seek` bind through `staticFactory` plus `defaultInit`, which would create a new player in the `mcp` process. Needs the live player |
| | open this file or URL | `PlayerCore.openURL`, same |
| | what is playing | live player state |
| AltTab | list open windows | `Windows` static members bind; data needs the running app and the accessibility and screen recording permissions |
| | focus or close a window | `Window.focus/close` need a receiver (a live window object) |
| | cycle selection | `Windows.cycleSelectedWindowIndex` is static and binds; it is UI |
| CodeEdit | open this file or folder | `openDocument` needs a live document controller |
| | save the current file | `CodeFileDocument.save` needs the live document |
| | run a task, search the workspace | closure parameters and live workspace objects |
| Ice | hide or show menu bar items | `MenuBarManager` members are private or on a live object; needs accessibility and screen recording |
| | toggle a section | same |
| | change a setting | private members |
| Cap | start or stop a recording | Rust. Nothing for a Swift SDK to bind on the Mac |
| | export or share a recording | Rust and TypeScript |
| | list recordings | Rust; the iOS app has Swift for this, but that is not the Mac app |

The pattern is the same in nine of ten apps: what a user wants is state or an action of the running app. The path
`ergon init` sets up serves from a second process started as `<App> mcp`, and that is the path this sweep used.
Ergon does have a way into the running app (the live socket, see `docs/live-context.md`), but nothing in scan,
init or add led there for these apps. Pure helper reads, which is what was verified, are not what anyone would
ask for. Round two binds these capabilities through the live path on four apps: see [recipes](recipes/README.md).

## Ranked product gaps

Ranked by how many of these apps each one blocks from doing something a user would want.

| Rank | Gap | Apps hit | Evidence |
|---|---|---|---|
| 1 | The default path does not lead to the running app. `init` and a reads-only `add` serve from a separate `mcp` process, so live state is out of reach there, and `defaultInit` or `staticFactory` receivers silently build a second copy. The live socket exists but needs a hand-written facade and at least one write to switch on | 9 of 10 | capability table above |
| 2 | Deployment floor of macOS 14 | Stats, IINA, AltTab (12), Ghostty, AeroSpace (13) | build error "compiling for macOS 12, but module 'ErgonMCP' has a minimum deployment target of macOS 14.0". Raising the app's target is not a small edit: on AltTab it turned deprecations into errors. Lowering Ergon's floor to 13 still leaves the three apps on 12 |
| 3 | Read and write labels are unsafe on real apps. `init --yes` picked Rectangle's `MultiWindowManager.restoreStackedWindowsOnScreen` as a read. Scan suggested `--read` for Ghostty's `CommandPaletteIntent`, `QuickTerminalIntent` and `requestIntentPermission()` | Rectangle, Ghostty | F2. Not executed |
| 4 | Multi-target projects. Generated file lacks the import for a candidate in a framework target ("cannot find 'Store' in scope"); counts ignore which target a file is in; internal members of another module are offered and fail later as `crossModuleAccess` | Stats, AeroSpace, NetNewsWire | F4 |
| 5 | Deployment check only reads the project file. A target set in an xcconfig is missed, so `add` succeeds and the build fails later | IINA, AltTab | IINA `Configs/Deployment.xcconfig`, AltTab `config/base.xcconfig` |
| 6 | No pass-through for xcodebuild arguments, and Ergon's build folder sits inside the project. Package plugins need `-skipPackagePluginValidation`; SwiftLint then lints `.build/xcode/SourcePackages` (6,000+ errors) and the generated files | CodeEdit | F5, F6 |
| 7 | `ergon verify` default path timed out during Codex startup three times on NetNewsWire while `--direct` passed in 1 s and an explicit `--tool` passed in 30 to 36 s. Cause not found. A 65 s limit is tight when startup alone takes 30 to 40 s | NetNewsWire | F9 |
| 8 | Non-Swift cores. Ergon cannot help an app whose logic is Rust or Zig beyond the Swift shell | Cap, Ghostty | language sizes above |
| 9 | Message quality: the stderr tail hides the exception reason, `init` prints the whole xcodebuild log, descriptions cut near 300 characters, project file reformat touches two unrelated lines, test support folders are scanned | several | F10 |

Already fixed elsewhere or here:

- F1 and F8 (tools ran off the main thread, so AppKit refused to create a window in Stats; app log lines on stdout
  broke the MCP stream). Fixed on the write safety branch, commit `62d2aab`.
- F12 (new). A plain enum input with a case named `none` generated `return .none`, which Swift reads as
  `Optional.none` in a closure that returns the enum as an optional. Found on AltTab. Fixed in this branch with a
  fixture enum and three calls in the type coverage tests.

Environment only, not a product gap: Xcode's sandbox for script phases fails for projects under `/tmp` because
`/private/tmp` is rewritten to `/tmp` ("Operation not permitted"). Turned off in the local copies. A real user
whose project is in their home folder would not see it.

## Per-app notes

**Rectangle.** `ergon init --yes` in one command, 93 s, verified `urlName {"name":"Left Half"}` to `-left -half`
through Codex and the catalog. The project file says 10.15 and the build still passed; not explained.

**AeroSpace.** Needed `--target`. The first pick was an internal function of another module and failed as
`crossModuleAccess`. The public `getAvailableInterVars(for:)` in `Common` verified with `{"kind":"window"}`.

**Stats.** Three hand edits in the copy: deployment target 12 to 14, script sandboxing off, and
`@_exported import Kit` so the generated file could see `Store`. An in-target candidate (`AppDelegate.pauseState`)
crashed `Stats mcp` with "NSWindow should only be instantiated on the main thread" before F1 was fixed.

**NetNewsWire.** First build failed on its own generated `SecretKey` file (a race in its build), second passed.
Verified `isArticleContentJavascriptEnabled` to `false`. Catalog step not completed.

**Ghostty.** `ergon add` of `GetTerminalDetailsIntent` wrote a correct binding. Build stops at the Zig step.

**IINA.** `ergon add` of `AccessibilityPreferences.adjustedDuration(_:)` took 2 s and moved `@NSApplicationMain`
to the generated entry. Build failed on the deployment floor (target is in an xcconfig, so `add` did not warn).
With the target raised in the copy, every Swift file compiled and the link stopped at `library 'avutil.61' not found`.

**AltTab.** After raising the target in the xcconfig: the Ergon enum bug above, and AltTab's own
`characterDirection(forLanguage:)` deprecation, an error because the project treats warnings as errors.

**CodeEdit.** "Validate plug-in SwiftLint" stops `ergon build`. A manual xcodebuild with the skip flags then had
SwiftLint lint Ergon's package checkouts. With `.build` excluded, the app itself fails on Xcode 27:
`KeyValueTable.swift:40 variable 'self.keyColumnName' used before being initialized`.

**Ice.** CompactSlider fails on Xcode 27 with "ambiguous use of 'opacity'" before any Ergon code is compiled.

**Cap.** The Swift in the repo is the iOS app (Xcode project plus the CapKit package) and small helper files for
the desktop shell. Scan runs on it (961 candidates in the iOS project) but there is no Swift Mac app to serve from.

## What was not checked

- No write tool, no UI action and no permission-gated call was run on any app.
- The full Ergon test suite was not run for this branch; only the type coverage suite (2 tests, passed).
- Star counts were read from the GitHub API on 2026-12-19.
