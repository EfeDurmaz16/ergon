# Mac playground

Run from the package root on macOS 26 or later. The example app owns one synthetic meeting, one note slot and one reminder slot in memory. It never reads your calendar, sends notifications, or writes to your notes. Receipts use a temporary directory removed on normal exit. Use sample prompts because your shell may keep command history.

## Inspect and exercise the tools offline

```sh
swift run ErgonPlayground capabilities
swift run ErgonPlayground capabilities --json
swift run ErgonPlayground demo
```

The first two commands describe two separate catalogs. Built-in tools are listed for inspection only. Their availability is unknown because discovery never requests access. The JSON output also includes each input schema.

The scripted demo calls three sample tools through Ergon's execution gates without model inference. It reads **Design Review at 10:00**, saves that text in a note and stores a reminder for **09:30**. Then it uses Ergon's undo operations and checks that both slots are empty again.

## Try the on-device model

With Apple Intelligence enabled and the local model ready, try each command separately.

```sh
swift run ErgonPlayground ask "Find my next meeting, save it in a note and remind me 30 minutes before."
swift run ErgonPlayground ask "Bir sonraki toplantımı bul, notlarıma kaydet ve 30 dakika önce hatırlat."
swift run ErgonPlayground ask --note-only "Find my next meeting and save it in a note."
```

Use alternative phrasing for the same task. The default check expects a note and a reminder 30 minutes before the meeting. The `--note-only` check gives the model just the lookup and note tools. Neither command falls back to the script. A missing model, failed generation, unexpected state or failed undo exits with a nonzero status. A model reply by itself does not establish success.

## Adapt it to your app

1. [PlaygroundWorkspace](../Sources/ErgonPlaygroundKit/PlaygroundWorkspace.swift) registers three dynamic tools. Their closures enforce the dependency on a matching lookup, validate the reminder offset and reject overwrites.
2. [Playground](../Sources/ErgonPlayground/Playground.swift) selects those tools with `Ergon.localWorkflow`. The host chooses the allowed tools. This example does not automatically discover installed apps or plan over the full device catalog.
3. [PlaygroundTests](../Tests/ErgonPlaygroundTests/PlaygroundTests.swift) exercise the gates and inspect state without a model. Run `swift test --filter PlaygroundTests`.
