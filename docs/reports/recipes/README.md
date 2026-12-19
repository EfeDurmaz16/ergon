# Live-path recipes on four apps

Round two of the [compatibility sweep](../2026-12-19-compatibility-sweep.md). Round one used the path
`ergon init` sets up, where `<App> mcp` answers from its own process. This round takes the capabilities a user
would ask for and binds them through the running app (the live socket), with a small hand-written facade.

Each app was reset to its pinned commit first. Each run stopped at a successful build and
`<App> mcp --check` listing the tools. No app was launched and no tool was called, so none of these facades
has been seen to work at run time. The window and focus tools would also need the accessibility permission.

| App | Tools (`mcp --check`) | Hand-written | Edits to app files | Build |
|---|---|---|---|---|
| Stats | usageNow, topProcesses, moduleStates (reads), setModule (write) | 53 lines appended to `Stats/AppDelegate.swift` | that one file, plus target 12 to 14 and script sandbox off in the project | 91 s |
| Rectangle | windowActions (read), moveFrontWindow, restoreFrontWindow (writes) | 35 lines, new `Rectangle/RectangleAnswers.swift` | none | 31 s |
| AeroSpace | listWindows (read), focusWorkspace, focusWindow (writes) | 44 lines, new `Sources/AppBundle/AeroSpaceAnswers.swift` | none | 16 s |
| NetNewsWire | unreadArticles (read), markAsRead, addFeed (writes) | 50 lines, new `Mac/NetNewsWireAnswers.swift` | none | 94 s |

The patches hold the hand-written code only, as diffs against the pinned commits in the sweep report. The rest
(generated files, the moved `@main`, the package link) comes from the `ergon add` commands below, each with
`--ergon-path <checkout>` on the first call.

```text
Stats        add 'Stats/AppDelegate.swift#StatsAnswers.usageNow()' --read --target Stats
             add 'Stats/AppDelegate.swift#StatsAnswers.topProcesses()' --read --target Stats
             add 'Stats/AppDelegate.swift#StatsAnswers.moduleStates()' --read --target Stats
             add 'Stats/AppDelegate.swift#StatsAnswers.setModule(name:enabled:)' --write --target Stats
Rectangle    add 'Rectangle/RectangleAnswers.swift#RectangleAnswers.windowActions()' --read
             add 'Rectangle/RectangleAnswers.swift#RectangleAnswers.moveFrontWindow(action:)' --write
             add 'Rectangle/RectangleAnswers.swift#RectangleAnswers.restoreFrontWindow()' --write --repeatable
AeroSpace    add 'Sources/AppBundle/AeroSpaceAnswers.swift#AeroSpaceAnswers.listWindows()' --read --target AeroSpaceApp
             add 'Sources/AppBundle/AeroSpaceAnswers.swift#AeroSpaceAnswers.focusWorkspace(name:)' --write --repeatable --target AeroSpaceApp
             add 'Sources/AppBundle/AeroSpaceAnswers.swift#AeroSpaceAnswers.focusWindow(id:)' --write --repeatable --target AeroSpaceApp
NetNewsWire  add 'Mac/NetNewsWireAnswers.swift#NetNewsWireAnswers.unreadArticles(limit:)' --read --target NetNewsWire
             add 'Mac/NetNewsWireAnswers.swift#NetNewsWireAnswers.markAsRead(articleID:accountID:)' --write --target NetNewsWire
             add 'Mac/NetNewsWireAnswers.swift#NetNewsWireAnswers.addFeed(url:)' --write --exactly-once --target NetNewsWire
```

## The shape that worked every time

An `enum <App>Answers` with static functions. Each function reaches an object the app already keeps and
returns a small `Codable` struct or a string. No `--receiver` flag was used on any of the 13 tools.

| App | What the facade holds on to | Where that was found |
|---|---|---|
| Stats | the file-scope `modules` array and `DB.shared`, where every reader mirrors its last value under `<Module>@<ReaderClass>` | `Stats/AppDelegate.swift`, `Kit/module/reader.swift` |
| Rectangle | the app's notification bus: `WindowAction.postUrl()`, the same call its `rectangle://` URL handler makes | `Rectangle/AppDelegate.swift`, URL handler |
| AeroSpace | the command path of its own socket server: `parseCommand`, `runLightSession`, `command.run` | `Sources/AppBundle/server.swift` |
| NetNewsWire | `AccountManager.shared` | `Modules/Account` |

Three of four apps already had an outside command surface (a URL scheme, a CLI socket, a shared store). The
smallest facade copies that surface. None of the round-one blockers (private members, framework types, generic
or opaque signatures) had to be solved; the facade goes around them.

## Where the tooling fought

| # | What happened | Apps |
|---|---|---|
| 1 | A reads-only integration never goes live. The entry file gets the live socket only when the manifest has a write, so three live reads alone would answer from a second process. There is no flag to say a read needs the running app | Stats (seen), all four (same rule) |
| 2 | With the live entry and the app closed, `mcp` still serves reads from its own process, against a second copy of the app's state. A facade read needs a per-tool "running app only" | all four |
| 3 | Static facade functions scan as plain static members. Nothing marks them as touching live state, and `--receiver hook` is refused for them | all four |
| 4 | Module placement is unwritten. The facade must sit in the module that owns the objects and be `public` when the generated code lands in another target | AeroSpace |
| 5 | A classic Xcode project needs a project file edit for a new file. `ergon add` does that for its generated files but not for a facade file, so the code went into an existing file | Stats |
| 6 | The duplicate rule (same write refused for ten minutes) is the wrong default for UI commands such as focus, move and restore. `--repeatable` had to be passed by hand | Rectangle, AeroSpace |
| 7 | A fire-and-forget write (a posted notification) returns before anything happened and cannot report failure | Rectangle, Stats `setModule` |
| 8 | Results that are the app's own JSON text have no output schema; a typed result means redeclaring the fields | AeroSpace |
| 9 | Still needed from round one: the macOS 14 floor and the script sandbox edit | Stats |

## Proven at run time, on stand-ins

The four real apps were never launched. `Tools/Tests/ErgonAddTests/Fixtures/Shapes` has four small invented
apps, one per pattern above, with the same facade shape. `ShapeFixtureTests` builds each, launches it with
nothing on screen and calls every tool through `<App> mcp`. That run found three more things:

| # | What happened |
|---|---|
| 10 | `ergon verify` cannot check a tool against a running app. It gives the server `ERGON_LOCAL=1` and its own `TMPDIR` on purpose, so through Codex a live read answers from a second process. The fixtures are driven by a plain MCP client until verify has a mode for live tools |
| 11 | A thrown error that is only `CustomStringConvertible` reaches the client as "Write failed." and its text is lost. `LocalizedError` comes through. The four patches here use `CustomStringConvertible` and should not be copied as they are; the fixtures use `LocalizedError` |
| 12 | The argument a client sends is named after the inner parameter name, not the label. `moveFrontWindow(action name: String)` in the Rectangle patch takes `{"name": ...}`, not `{"action": ...}`. The patch is left as it was built and checked; write a facade function with one name per parameter, as the Tiler fixture does (`placeFrontWindow(placement:)`) |

Also seen: a write with a free-text name asks the user to approve a value the app then refuses. With
`--limit placement='leftHalf|rightHalf|fill'` the call is refused from the schema and nobody is asked.

## What a guided facade command would need to know

- Which long-lived object answers the question, and how to reach it without opening private members: a
  file-scope global, a `shared` singleton, a notification, the app's own command parser.
- Whether the app already has an outside command surface (URL scheme, CLI, AppleScript, App Intents). If so,
  one tool per existing command is the recipe.
- Which module owns those objects, which imports the facade needs, and whether it must be `public`.
- For each function: read or write, whether repeating it is fine, and how a caller can tell it worked.
- The allowed values of a name argument (Rectangle has about sixty action names in `WindowAction.active`;
  Stats has ten module names). Today they are only in the description.
- Whether the answer exists when the app is closed.
