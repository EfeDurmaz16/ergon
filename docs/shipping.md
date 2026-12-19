# Shipping a Mac app with Ergon

What a real Mac app needs after `ergon add`, checked on this Mac (macOS 27.2, Xcode 27.3) on
2026-12-18 with signed builds of the XcodeGen fixtures in
`Tools/Tests/ErgonAddTests/Fixtures/Xcode` and a copy of LocalizationEditor. Every cell below comes
from a run. What could not be run is listed at the end.

## Short version

- Ergon adds no nested code. ErgonMCP links statically into the app executable, so the bundle has
  nothing extra to sign and no helper outside it.
- Hardened runtime needs no exception entitlement. Reads, the `mcp` relay and the live socket all
  ran under `--options runtime`.
- The App Sandbox needs no extra entitlement for Ergon. No network client or server entitlement and
  no app group: the live socket is a Unix socket in the app's own container, and the app's own
  binary, started as `<App> mcp`, runs in the same sandbox and reaches it.
- A signed, sandboxed app keeps its socket and its receipt log in its container,
  `~/Library/Containers/<bundle id>/Data`. Tools outside the sandbox find them there.
- A sandboxed app cannot register itself in the shared catalog. `ergon catalog register` does it.

## What works, by kind of app

Each build was Release, signed ad hoc with hardened runtime
(`codesign --force --options runtime --sign - --entitlements <file>`). "Socket" is the live socket
started by the running app. "Relay" is `<App> mcp` relaying a read to the running app. "Catalog" is
`ergon catalog register` then a read through `ergon catalog mcp`. "Receipts" is the receipt log and
`ergon log`. "Verify" is `codesign --verify --deep --strict`. "Notarization readiness" is what the
local tools can see; nothing was sent to Apple.

| App kind | Socket | Relay | Catalog | Receipts and `ergon log` | Verify | Notarization readiness |
|---|---|---|---|---|---|---|
| Unsandboxed, hardened (Developer ID style; Sandboxed fixture re-signed without entitlements) | Works, `$TMPDIR/ergon-501/Sandboxed-<key>.sock` | Works | Works (the app registers itself on launch) | `~/Library/Application Support/Sandboxed/Ergon`; `ergon log Sandboxed` finds it | Passes | Hardened runtime on, no nested code. Needs a Developer ID signature with a secure timestamp |
| Sandboxed, hardened (Sandboxed fixture, LocalizationEditor) | Works after the fix below. Before it the app logged "live server did not start. Socket path is longer than 103 bytes" | Works after the fix; before it `mcp` refused to start at all | Works after the fix; before it `ergon catalog register` failed with "permission to save the file apps" | In the container; `ergon log --dir "$HOME/Library/Containers/<id>/Data/Library/Application Support/<App>/Ergon"` verifies the chain | Passes | Same as above. The sandbox entitlement is allowed |
| Sandboxed with an app group (`com.apple.security.application-groups`) | Works, still in the app container | Works | Not run again; Ergon does not use the group container | In the app container | Passes | The group must carry your team prefix or a profile, which ad hoc signing cannot show |
| Mac App Store style (sandboxed, app group, nothing outside the bundle) | Works (run with the group) | Works (run with the group). Codex starting `mcp` was run on the sandboxed build without the group: `ergon verify` through `codex app-server` 0.172.0 verified it | As sandboxed: `ergon catalog register` (run without the group) | In the container | Passes | Not tested against App Review. See the limits |
| Menu bar app (`LSUIElement`, MenuBar fixture with one read and one write) | Works, `$TMPDIR/ergon-501/MenuBar-<key>.sock` | Works | Works (registers itself on launch) | Written to `~/Library/Application Support/MenuBar/Ergon`; `ergon log` not run | Passes | Same as unsandboxed |
| App with helpers (Helpers fixture: a share extension and a login item) | Not run (the fixture has reads only, so no socket) | Reads served by `mcp` | Not run | Not run | Passes; `Share.appex` and `Launcher.app` are each signed with hardened runtime | Nested helpers are your own and signed by Xcode; Ergon adds none |

`spctl --assess --type execute -vv` printed `rejected` (exit 3) for every ad hoc build, as expected:
Gatekeeper accepts only a Developer ID signature that Apple notarized, and an ad hoc signature has
no identity. It printed no `source=` line for these builds.

## Deployment targets and Swift language modes

The ergon package declares `platforms: [.iOS(.v17), .macOS(.v13)]`. ErgonAccess is marked
`@available(macOS 14, *)`. An app whose deployment
target is lower cannot link ErgonMCP: SwiftPM refuses the dependency, and Xcode refuses the
product. `ergon add` checks this before it writes anything, for an Xcode target
(`MACOSX_DEPLOYMENT_TARGET`) and for a SwiftPM package (`platforms` in Package.swift; none
declared means macOS 10.13), and prints the minimum.

What raises each module's floor, found by building every module with `platforms` set to macOS 13:

| Module | Lowest macOS that builds | What needs more |
|---|---|---|
| ErgonCore | 13 | nothing |
| ErgonMCP (what `ergon add` links) | 13 with one `#available` | `NSApp.activate()` in the approval panel is macOS 14; macOS 13 has `activate(ignoringOtherApps:)`, which does the same here |
| ErgonClient | 13 | nothing |
| ErgonAccess (the settings pane) | 14, marked `@available(macOS 14, *)` so the package builds for 13 | `@Observable` (Observation) is macOS 14 |
| Ergon, ErgonTools, ErgonUI | 13 for the core; everything that drives FoundationModels is already marked available from macOS 26 | FoundationModels |

What runs, checked by `scripts/deployment-check.sh` (in the Tools CI job, at macOS 13). Each run does
`ergon add` with a read and a write, builds with the real ErgonMCP, fails on any warning in a
generated file, and runs `ergon verify --direct` and `ergon verify --writes` on the binary. The
write is not approved: with the app closed it is refused, so no approval UI is shown.

| Deployment target | Shape | Swift 5 mode | Swift 6 mode, complete concurrency checking |
|---|---|---|---|
| macOS 14 | SwiftPM package | Builds, no warning, verified | Builds, no warning, verified |
| macOS 14 | Xcode project (XcodeGen) | Builds, no warning, verified | Builds, no warning, verified |
| macOS 13 | SwiftPM package | Builds, no warning, verified | Builds, no warning, verified |
| macOS 13 | Xcode project (XcodeGen) | Builds, no warning, verified | Builds, no warning, verified |
| macOS 12 | either | `ergon add` refuses: "declares macOS 12 ..., and ErgonMCP needs macOS 13.0" | same |

The Desk live fixture (every live receiver kind, `--show-changes`, pinned context) also builds in
both language modes with no warning in a generated file, and passes its self-test.

All runs were on macOS 27.2. A build for an older deployment target was not run on an older macOS.

In short, for an app that deploys to macOS 13:

- ErgonMCP, the live socket, approvals and receipts work.
- The access pane (ErgonAccess) needs macOS 14. Show it inside `if #available(macOS 14, *)`. `ergon add` says so when the app deploys below macOS 14.
- macOS 13 support was built and verified on macOS 27.2 only. It has not been run on a real macOS 13 machine.

## What was wrong and is fixed

- **Socket path longer than `sun_path`.** `sun_path` holds 104 bytes. A container path is longer:
  `/Users/<user>/Library/Containers/dev.ergon.fixture.Sandboxed.ergon-ship/Data/tmp/ergon-501/Sandboxed.sock`
  is 113 bytes, LocalizationEditor's is 123. The app now binds, and `mcp` and `ergon catalog`
  connect, by the socket's file name from inside its directory. Darwin has no public `bindat` or
  `connectat`, so the process working directory moves there for that one call, under a lock, and
  moves back. Only a path that does not fit takes this route.
- **`ergon catalog register` for a sandboxed app.** The app may not write the shared catalog, even
  when the caller sets `ERGON_CATALOG_DIR`: it reads the variable and is denied
  (`NSCocoaErrorDomain Code=513`). `register` now sets `ERGON_CATALOG_PRINT=1`; the app prints its
  entry and `ergon` writes it, byte for byte, once the entry's command starts that same binary
  (symlinks resolved); an entry for another program is refused and nothing is written. An app built with an older Ergon still writes its own.
- **Where a sandboxed app registers on its own.** On a normal launch it writes its entry inside its
  container, `~/Library/Containers/<id>/Data/Library/Application Support/Ergon/Catalog/apps`, which
  no client reads. Register it with `ergon catalog register` after each install.
- **`ergon verify` and `ergon call` on a signed sandboxed binary.** They gave the app a throwaway
  receipt folder in the temporary directory, which the sandbox forbids, so `mcp` exited before it
  answered (Codex: "handshaking with MCP server failed"). The folder now goes in the app's container
  when the signature turns the sandbox on, and is removed after the run.
- **`ergon add` said nothing true about the sandbox.** It now prints where the container is, the
  `ergon log --dir` line and the `ergon catalog register` step for a sandboxed target. `ergon
  remove` still restores the project file byte for byte.
- **`--launch` opens the copy that registered.** It ran `open -b <bundle id>`. LaunchServices
  resolves no bundle id for an app under `/tmp` (`open -b` failed with
  `LSCopyApplicationURLsForBundleIdentifier() failed`), and every `ergon build` copy of an app
  shares one `.ergon-test` id. It now runs `open <app path>` while that bundle is there.

## The check that keeps this working

`scripts/sandbox-check.sh <path to ergon>` runs in the Tools CI job, with ERGON_CATALOG_DIR,
ERGON_RECEIPTS_DIR and ERGON_CATALOG_REGISTER=0 set to temporary folders and
`scripts/check-real-folders.sh check` after it. On a copy of the Sandboxed fixture it runs
`ergon add` (a read and a write, so the entry serves the live socket), builds Release signed ad hoc
with hardened runtime and the sandbox entitlement, and checks:

- the socket path in the container is at least 104 bytes, and `mcp` starts and answers a read;
- the receipts are in the container, and `ergon log --dir` verifies their chain;
- `ergon catalog register` writes the entry, with the container socket, in the temporary catalog;
- `ergon verify --direct` and `ergon verify --writes` pass on the signed binary.

It never opens the app and calls no write, so nothing is shown on screen. `--gui` also opens the
app hidden (`open -g -j`), relays a read through the live socket and quits the app; that part runs
on a Mac with a logged in user only, not in CI. The bind and connect on a path longer than
sun_path are also unit tests (LiveSocketTests, LaunchTests).

## Test builds and the installed app

`ergon build` gives the app target a test bundle id, `<id>.ergon-test`, and xcodebuild registers
the built app with LaunchServices. `lsregister -dump` listed four Maccy builds, all
`org.p0deje.Maccy.ergon-test`, and none with `org.p0deje.Maccy`. LaunchServices matches the whole
identifier: `NSWorkspace.urlsForApplications(withBundleIdentifier: "org.p0deje.Maccy")` returned
nothing while those four were registered, so `open -b org.p0deje.Maccy` can never start a test
build. The real Maccy is not installed on this Mac, so a lookup with it present was not run. The
builds under `/tmp` do not resolve even by their own test id, which is why `--launch` now uses the
path.

## Signing notes for release

- `codesign --force --sign -` without `--entitlements` drops every entitlement, the sandbox
  included. Pass the entitlements file again, or let Xcode sign.
- Xcode's "Sign to Run Locally" adds `com.apple.security.get-task-allow`, also in Release. The
  notary service refuses it. An Archive exported for Developer ID removes it.
- A Developer ID build needs `--timestamp`; an ad hoc signature has none.

## Codex, Claude Code and nested sandboxes

`<App> mcp` from a sandboxed binary sets up its own sandbox when it starts. If the client that
starts it is itself inside a seatbelt sandbox, that set up crashes: under
`sandbox-exec -p '(version 1)(allow default)'` the binary stopped with SIGTRAP in
`_libsecinit_appsandbox` (exit 133). `codex app-server` 0.172.0 starts MCP servers outside its
sandbox: `ergon verify` through it verified the sandboxed fixture. Claude Code and Claude Desktop
were not run.

## What could not be tested

- Real notarization (`notarytool submit`) and Gatekeeper with a Developer ID signature. No
  identity was created or used.
- Mac App Store review. Apple may question an app that is started as a command line server; that
  is a review question, not something a local run can answer.
- An app group container that macOS accepts: ad hoc signing has no team, so macOS 15 and later may
  ask the user before a group container is used. Ergon never opens one.
- Write approval in any of these apps. That shows the approval sheet on screen, so no write was
  called.
- A menu bar app's approval sheet when it has no key window.
- Claude Code and Claude Desktop starting a sandboxed `mcp`.
