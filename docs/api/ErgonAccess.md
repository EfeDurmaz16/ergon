# ErgonAccess API

The AI access pane and the first-run explainer, for the person using the app.

This page is written by `scripts/render-api-docs.sh` from the doc comments in `Sources/ErgonAccess`. Edit those, not this file.

## ErgonAccessPane

```swift
@MainActor struct ErgonAccessPane
```

The AI access pane for an app that also runs on macOS 13.

    Settings {
        ErgonAccessPane(
            name: "Timesheet", actions: ErgonActions.all, reads: ErgonActions.reads, writes: ErgonActions.writes)
    }

On macOS 14 and later it is `ErgonAccessView`, with the same arguments. On macOS 13 it is a
short note: the pane, its switches and the history are not there, and it says what the user
can still do. Nothing else about Ergon changes on macOS 13: reads answer, and a change still
asks in the app before anything is written.

- `@MainActor init(name: String, actions: [DynamicTool], reads: Set<String>, writes: Set<String> = [], receiptsDirectory: URL? = nil)`  
  The same arguments as `ErgonAccessView.init`.

## ErgonAccessView

```swift
@MainActor struct ErgonAccessView
```

A settings pane that shows the person using your app what AI clients can reach in it, and
lets them turn it off.

Add it to your app's settings with one line, passing what you pass to `serveIfRequested`:

    Settings {
        ErgonAccessView(
            name: "Timesheet", actions: ErgonActions.all, reads: ErgonActions.reads, writes: ErgonActions.writes)
    }

The pane shows which AI clients have the app in their config (Codex, Claude Desktop, Claude
Code, Cursor) and can add or remove the app's own entry, the actions you exposed with a switch
for each, and what was called lately, without arguments or results. The switches are kept
next to the receipt log and every Ergon server for the app checks them on each request, so
turning something off also stops a client that is already connected.

It needs macOS 14 and no model. In an app that also runs on macOS 13, use `ErgonAccessPane`,
which shows this view on macOS 14 and a short note below it. A sandboxed app cannot read or edit the client configs; the
pane then offers the setup text to copy instead.

- `@MainActor init(name: String, actions: [DynamicTool], reads: Set<String>, writes: Set<String> = [], receiptsDirectory: URL? = nil)`

## ErgonFirstRun

```swift
enum ErgonFirstRun
```

Whether the person using the app has been told, once, that AI apps can work with it.

- `static func markSeen(name: String, defaults: UserDefaults = .standard)`  
  Records that the explainer was shown and closed, so it is not due again.
- `static func points(name: String, reads: Int, writes: Int) -> [(title: String, detail: String)]`  
  What the explainer says: three short points, each a heading and one or two sentences. Kept apart from the view so it can be read and tested as text.
- `static func reset(name: String, defaults: UserDefaults = .standard)`  
  Shows the explainer again next time, for a "Show this again" item in your Help menu.
- `static func shouldShow(name: String, defaults: UserDefaults = .standard) -> Bool`  
  True until `markSeen` was called for this app name.

## ErgonFirstRunView

```swift
@MainActor struct ErgonFirstRunView
```

A short explainer to show once: what AI access means in this app, what happens only with
the user's approval, and where to change it.

    ContentView()
        .ergonFirstRun(name: "Timesheet", reads: ErgonActions.reads, writes: ErgonActions.writes)

Or place `ErgonFirstRunView` yourself, for example in an AppKit sheet, and call
`ErgonFirstRun.markSeen` when it closes.

- `@MainActor init(name: String, reads: Set<String>, writes: Set<String> = [], openSettings: (() -> Void)? = nil, done: @escaping () -> Void)`

## Added to other types

- On `View` (SwiftUICore): `@MainActor func ergonFirstRun(name: String, reads: Set<String>, writes: Set<String> = [], defaults: UserDefaults = .standard, openSettings: (() -> Void)? = nil) -> some View`  
  Shows `ErgonFirstRunView` in a sheet the first time this view appears for the app name, and never again once it was closed.
