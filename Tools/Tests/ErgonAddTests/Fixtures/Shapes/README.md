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

- It is compiled only in debug builds (`#if DEBUG`). A release build has no `--hidden`.
- It uses the seam generated code has for tests: it sets `ErgonActions.confirmWriteForTesting` and calls
  `ErgonActions.startLiveForTesting()`. Both exist only in a debug build, and nothing outside the process
  can set them.
- A test checks that a release build of each SwiftPM fixture contains none of it.
- Do not copy the `--hidden` block into an app. A real app sets the seam from its own test target.

## The facades are generated

Each `<App>Answers` was written by `ergon facade new`. Every line changed by hand afterwards carries a
`Hand edit` comment that says what was changed and why. Reads are added with `--needs-app`, so they
answer only from the running app.
