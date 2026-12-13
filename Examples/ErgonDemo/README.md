# ErgonDemo

An early-alpha SwiftUI demo for the Ergon runtime: natural language in, typed
actions out. On-device inference is the default; connecting your own Anthropic
key enables an optional remote model path.

## Try it without a phone

Generate the Xcode project below and select an iOS Simulator. Add one launch
argument in the Run scheme or run the two UI tests with Product > Test.

- `-previewCalendar` in Debug runs a reversible sample action. Add an event and
  tap Undo to restore the empty slot. The fixture never opens EventKit.
- `-previewScreen` renders a [sample answer](../../docs/ui.md). Tap a
  suggestion to edit the draft. Try a second suggestion to keep or replace it.

Both paths work without model inference, credentials or user permissions.
The normal app launch uses real services. The [Shortcuts example](../../docs/app-intents.md)
lists registered tools and runs the demo's local `text.countWords` read.
The app also includes [Search Books](ErgonDemo/ShelfIntents.swift), generated from the [Shelf example](../../docs/shelf.md).
In Shortcuts, pass `Swift` as the query and expect `Swift by Example`.
Run [check-intents.sh](check-intents.sh) on a Mac to test both intents directly.
To exercise local model calls with in-memory data, use the [Mac playground](../../docs/playground.md).

## Golden flow

Type (English) `book a dentist appointment tomorrow at 9, warn me about conflicts`
or (Turkish, needs iOS 26.1+) `yarin 9'a dis randevusu koy, cakisma varsa haber ver`.
Ergon checks the calendar with a read tool. If there is a conflict it replies
with alternatives. Calendar creation is declared reversible: it can create the event immediately
and offer undo. Irreversible actions such as deletion are staged for approval.
Use a test calendar while exploring the demo.

## Build

Requires the model on device (iOS 26.1+, Apple Intelligence on). Generate the
Xcode project with [xcodegen](https://github.com/yonaskolb/XcodeGen):

```sh
cd Examples/ErgonDemo
xcodegen generate
open ErgonDemo.xcodeproj
```

Run on a device or simulator that supports Apple Intelligence. On a device that
does not, the app shows the matching full-screen unavailable state.

## Files

- `ErgonDemoApp.swift` App entry, availability gating, error screens.
- `AppModel.swift` Engine ownership, transcript, run orchestration, resolution logging.
- `AskView.swift` The Ask screen: input, transcript, live reply, error banner.
- `ReceiptsView.swift` Receipt trail and resolution diagnostics.
