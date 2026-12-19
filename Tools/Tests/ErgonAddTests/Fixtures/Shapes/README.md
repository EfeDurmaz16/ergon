# Shapes: four app patterns, each with a facade

Each folder is a small invented app that keeps its state the way one large open source Mac app does.
The findings they come from are in `docs/reports/recipes/README.md`. No code is copied from those apps.

| Fixture | Pattern | Project | Facade |
|---|---|---|---|
| Gauges | Long-lived objects in a file-scope global, values mirrored in a shared store under `<Module>@<Reader>`, private readers, a switch that is a notification | Classic Xcode project, no synchronized groups | `GaugesAnswers`, at the end of `GaugesApp.swift` because a new file would need a project edit |
| Tiler | A notification bus behind a URL handler. Writes are posted and nothing comes back | SwiftPM | `TilerAnswers`, with a read that shows what the last write did |
| Paneld | Its own command server and command line client, logic in a library module with internal members | SwiftPM: `PanelCore`, `Paneld`, `panelctl` | `PaneldAnswers`, public, in `PanelCore`; one tool per command |
| Feeds | A main-actor singleton, a callback API, records found by id | SwiftPM | `FeedsAnswers`, with the callback wrapped in a continuation |

Every facade is an `enum <App>Answers` of static functions that reach objects the app already keeps.
Errors are `LocalizedError`, because that is the text a client gets.

`Tools/Tests/ErgonAddTests/ShapeFixtureTests.swift` adds each facade with `ergon add`, builds the app against
this checkout, launches it with nothing on screen and calls the tools through `<App> mcp`. The launch
arguments set state that only the launched process has, so a right answer can only come from the running app.
Run it with `ERGON_SHAPE_TESTS=1 swift test --package-path Tools --filter ShapeFixtureTests`.

## The hidden run is not a pattern for an app

`<App> --hidden` exists so a test can run without a window, a menu bar item or a person. It answers every
approval in code. That is an approval bypass, so:

- It is compiled only in debug builds (`#if DEBUG`). A release build has no `--hidden` and no `HiddenRun`.
- It never calls the generated live server. It starts its own with `MCPServer.serveOverSocket` and its own
  `confirmWrite`, and the app never finishes launching, so the generated server, which asks in a real sheet,
  does not start.
- Do not copy it into an app. A real app tests its tools in its own test target. Generated code is getting a
  debug-only test hook for approvals; when it lands these fixtures move to it and `HiddenRun` goes away.

Until a tool can be marked as needing the running app, each fixture has at least one write, because a write
is what makes the generated entry relay to the running app.
