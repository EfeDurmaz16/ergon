# Tell the user once

The first time someone opens your app after you add Ergon, they have not been told that AI apps can now work with it. `ErgonFirstRunView` is a short explainer for that moment. It is in the `ErgonAccess` product, next to the [access pane](access-pane.md).

![The explainer: a title and three short points, with Open Settings and OK](images/first-run.png)

It says three things, in the user's words:

| Point | What it says |
|---|---|
| What this means | AI apps on this Mac can ask your app to do things. Nothing is connected until the user adds the app to one. |
| What they can do | How many actions are shared. If any of them changes data: reading does not ask, a change asks first in your app, and nothing changes without approval. If none does: they only read. |
| Where to change it | Settings shows which AI apps have the app and what they asked for, and one switch turns it all off. |

## Add it

In SwiftUI, one modifier on your main view. It shows the explainer in a sheet once and never again after it was closed:

```swift
ContentView()
    .ergonFirstRun(name: "Timesheet", reads: ErgonActions.reads, writes: ErgonActions.writes)
```

To add an "Open Settings…" button, pass what opens your settings:

```swift
@Environment(\.openSettings) private var openSettings

ContentView()
    .ergonFirstRun(name: "Timesheet", reads: ErgonActions.reads, writes: ErgonActions.writes) { openSettings() }
```

In AppKit, or to place it yourself, use the view and the three functions:

```swift
guard ErgonFirstRun.shouldShow(name: "Sheaf") else { return }
let view = ErgonFirstRunView(name: "Sheaf", reads: ErgonActions.reads, writes: ErgonActions.writes) {
    ErgonFirstRun.markSeen(name: "Sheaf")
    window.endSheet(sheet)
}
```

`ErgonFirstRun.reset(name:)` makes it due again, for a "Show this again" item in your Help menu.

## What to know

- It runs on macOS 13 and later, with no availability check. Its third point sends the user to Settings; on macOS 13 that is the short note `ErgonAccessPane` shows there, see [the pane on macOS 13](access-pane.md#an-app-that-also-runs-on-macos-13).

- "Seen" is one key in `UserDefaults.standard`, `dev.ergon.firstRunSeen.<name>`. Pass `defaults:` to keep it elsewhere.
- The text is in English and Turkish and follows the same rule as the rest of Ergon's text. See [languages](localization.md).
- The explainer does not turn anything on or off. Access is decided by the user adding the app to an AI app and by the switches in the pane.
- Show it only in your app's own window. A process started as `<App> mcp` has no window and must not show it; the modifier is on a view, so it cannot.
- An approval prompt for a write uses a sheet on the same window. If a write is asked for while the explainer is open, the prompt waits until the explainer is closed.

## Limits

- The last point above follows from how AppKit queues sheets. It was not tried on screen.
- The explainer was drawn off screen and its text is tested. Nobody has clicked through it in a running app.
