# Discover and run Ergon actions in Shortcuts

The demo exposes three actions. **List Ergon Actions** lists the built-in tools and two app-defined reads. **Count Words** runs `text.countWords` and returns an integer. **Search Books** runs `books.searchBooks` on an in-memory shelf. All three work without model inference, account credentials or device permissions.

The [handwritten intents](../Examples/ErgonDemo/ErgonDemo/CapabilityIntents.swift) reference the [Shelf host](../Sources/ErgonShelf/Shelf.swift). The [generated intent](../Examples/ErgonDemo/ErgonDemo/ShelfIntents.swift) comes from the same tool definition as MCP. Run `swift run ErgonShelf --generate` to inspect the source. See [generation](intent-generation.md) for supported types and the [adapter](intent-adapter.md) for exposing existing intents to Ergon.

## Try discovery

1. [Build and install ErgonDemo](../Examples/ErgonDemo/README.md) after regenerating the Xcode project.
2. In Shortcuts, add **List Ergon Actions** and choose **notes** for **Domain**.
3. Pass the result to **Show Result** and run the shortcut. Expect four items.

```text
notes.deleteNote
notes.listNotes
notes.readNote
notes.writeNote
```

Leave **Domain** unset for all registered actions. An unknown domain returns an empty list. The English App Shortcut phrase is “List actions in Ergon”. The spoken response gives the count. Later shortcut steps can consume the list itself.

Discovery returns sorted names without checking permissions, contacting services or running tools. It cannot inspect other installed apps.

## Run a read

1. Add **Count Words** to a shortcut. The English phrase is “Count words with Ergon”.
2. Enter `Yarın yağmur var.` in **Text** and pass the output to **Show Result**. Expect `3`.
3. Try `re-use`. Expect `1`. Each run of non-whitespace characters counts as one word. The intent asks for new input above 64 KiB of UTF-8 text.

`CountWordsIntent` binds the supplied text in memory to a single read tool. It calls `invokeTool` on a local workflow that allows only `countWords`. A temporary plaintext receipt contains `{}` for arguments, the count and execution metadata. Ergon leaves the text out of this receipt. The intent attempts to remove its temporary directory on return. An interrupted process can leave files behind. Shortcuts handles its own inputs separately.

## Adapt the intents

Add the Swift file to your app target. Use `shortcutCatalog()` to choose the visible tools. The domain picker and list share that catalog. Give each executable operation its own typed intent, allowlist and authorization checks. Keep durable receipts for writes. If your app already has an [AppShortcutsProvider](https://developer.apple.com/documentation/appintents/appshortcutsprovider), move the shortcuts into it and remove the sample provider.

## Verify without a phone

Run the [Mac check](../Examples/ErgonDemo/check-intents.sh) from the repository root with Xcode 27.2.

```sh
Examples/ErgonDemo/check-intents.sh
```

The script builds in a temporary directory and checks the generated source and calls all three `perform()` methods directly. It checks discovery, Unicode, whitespace and the byte limit. Siri and Shortcuts discovery still need a separate system test.
