# Use an existing App Intent as an Ergon tool

Register an [App Intent](https://developer.apple.com/documentation/appintents/appintent) type linked into your app. The adapter creates a fresh instance per authorized call and runs its `perform()` in process. It does not discover installed apps, call Siri or resolve parameters through Shortcuts.

## Bind a read

For the [demo word counter](../Examples/ErgonDemo/ErgonDemo/CapabilityIntents.swift), add this to the same target. The host supplies a policy for the current user and caller.

```swift
import Ergon
import Foundation

func wordTool(canRead: @escaping @Sendable () async -> Bool) throws -> DynamicTool {
    try AppIntentAdapter.read(
        CountWordsIntent.self, name: "countWords", description: "Count words.", argument: "text",
        authorize: { (text: String) in
            guard text.utf8.count <= 65_536 else { return false }
            return await canRead()
        },
        bind: { $0.text = $1 })
}
```

Add the result to a host-selected `Toolset` as a dynamic tool. The typed input and the intent's `ReturnsValue` supply the [Swift action schemas](swift-actions.md). For zero-input reads, omit `argument` and `bind` and pass a no-argument authorization closure.

## Boundaries

- Only register self-contained intents with `.background` as their sole supported mode and `.alwaysAllowed` authentication. The adapter checks both at registration and execution. Direct Swift calls have no system authentication dialog, foreground transition, interactive resolution or donation.
- Use `bind` to set **all** required parameters. Keep it free of effects. The adapter cannot inspect the intent to catch a missing binding. UI-dependent or unresolved intents can fail at runtime.
- Use `AppIntentAdapter.approvalRequired` for a single-input local write. Pass a pure `preview` before `authorize`. Ergon stages the exact arguments for approval and checks host authorization at execution time. Writes require `ReturnsValue<String>`. A normal return without a message records a completion notice to block duplicate execution. A thrown error must guarantee no effect.
- Expose only safe arguments and results. The outer tool's plaintext receipts can include the full input, even when access is denied. This also applies when the original intent keeps its own receipts free of input text.
