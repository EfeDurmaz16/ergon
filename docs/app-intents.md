# List registered actions in Shortcuts

The [demo App Intent](../Examples/ErgonDemo/ErgonDemo/CapabilityIntents.swift) returns a sorted list of `domain.toolName` strings. These names describe the built-in tools compiled into ErgonDemo. They do not imply that permissions have been granted or that a service is reachable. The intent reads the catalog without calling a tool or a model.

## Try it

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

## Adapt the intent

Add the Swift file to your app target. Replace `shortcutCatalog()` with a catalog containing only the toolsets whose names you intend to make visible to the system. The domain picker and the result use that same function. If your app already has an [AppShortcutsProvider](https://developer.apple.com/documentation/appintents/appshortcutsprovider), move the shortcut into it and remove the sample provider.

This example publishes one discovery action. It cannot invoke the listed tools or inspect other installed apps. Expose any executable operation as its own typed App Intent and preserve its authorization and approval requirements.
