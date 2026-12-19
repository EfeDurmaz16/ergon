# Give an AI client access to an app you already ship

`ergon init` works well when your app has a plain function that already does the job. Many shipped
apps do not. Their state lives in long-lived objects, behind a notification, a socket or a callback.
This guide is for those apps.

The answer is the same each time: write one small `enum` of static functions, called a facade, that
reaches the objects your running app already keeps. Then add its functions as tools.

## What can go wrong first

| Problem | What you see | What to do |
|---|---|---|
| The tool answers from a second process | Empty lists, default values, "not found" for things on screen | Make the tool run in the running app. Today that means the app has at least one write tool, which makes `<App> mcp` relay to the open app |
| A write has no result | The client says "done" and cannot know | Pair every such write with a read that shows what changed |
| The client invents an argument value | The user approves a value your app then refuses | Give closed sets a limit, so a wrong value is refused before anyone is asked |
| The error text is lost | The client gets "Write failed." | Throw a `LocalizedError`. Its `errorDescription` is the text the client reads |
| The argument has the wrong name | "Missing argument" | Use one name per parameter. `func place(placement: String)`, not `func place(placement name: String)` |

## The facade, in general

```swift
@MainActor enum MyAppAnswers {
    struct Line: Codable { var id: String; var title: String }      // what a read returns
    struct NotFound: LocalizedError { var errorDescription: String? } // what the client reads on failure

    /// One sentence. The client reads this to decide when to call it.
    static func things(limit: Int) -> [Line] { ... }

    /// One sentence that says what changes and which read shows it.
    static func change(id: String) throws -> String { ... }
}
```

- Static functions need no receiver, so `ergon add` takes them as they are.
- Return `Codable` values from reads and a short sentence from writes.
- Take ids, not objects. Every id a write takes must come back from some read.
- Keep the facade next to the objects it reaches. If they are internal to a library module, the facade
  goes in that module and is `public`.

Add each function, then build:

```bash
ergon add 'Sources/MyApp/MyAppAnswers.swift#MyAppAnswers.things(limit:)' --read
```

```bash
ergon add 'Sources/MyApp/MyAppAnswers.swift#MyAppAnswers.change(id:)' --write
```

```bash
ergon build
```

Each shape below has a small working app under
[`Tools/Tests/ErgonAddTests/Fixtures/Shapes`](../../Tools/Tests/ErgonAddTests/Fixtures/Shapes).

## Shape 1: objects in a global, values in a shared store

The shape of a menu bar system monitor. Modules live in a file-scope array. Readers are private. Each
reader writes its last value to a shared store under a key, and the widgets read from the store.

Fixture: `Gauges`. Smallest facade: read from the store, not from the readers.

```swift
enum GaugesAnswers {
    struct NoValueYet: LocalizedError {
        var errorDescription: String? { "Gauges has not measured this yet. Turn the module on and ask again." }
    }

    /// Processor load and memory use right now, in percent, as the menu bar shows them.
    static func usageNow() throws -> Usage {
        guard let load = Store.shared.findOne(LoadValue.self, key: "Load@LoadReader"),
              let memory = Store.shared.findOne(MemoryValue.self, key: "Memory@UsageReader") else { throw NoValueYet() }
        return Usage(loadPercent: load.total * 100, memoryPercent: memory.usage * 100)
    }

    /// Turns one module on or off, the same way the switch in Settings does.
    static func setModule(name: String, enabled: Bool) throws -> ModuleState { ... }   // posts the same notification
}
```

- Paired read: `moduleStates()` shows the switch moved; `usageNow()` starts to answer once the module is on.
- Limit: the module names are a closed set. `--limit name='Load|Memory'`.
- A value that does not exist yet is an error with a sentence, not a zero.
- Classic Xcode project (no synchronized folders): a new file needs a project edit. The simplest path is
  to put the facade at the end of a file the target already compiles.
- Private members cannot be reached from a facade. Read the value where the app publishes it (the
  store), or widen one member on purpose.

## Shape 2: a URL handler and a notification

The shape of a window manager. A URL such as `myapp://run?name=leftHalf` becomes a notification, and
one object of the running app acts on it. Nothing comes back.

Fixture: `Tiler`. Smallest facade: post what the URL handler posts.

```swift
@MainActor enum TilerAnswers {
    /// Every placement Tiler can run, with the name to pass to placeFrontWindow.
    static func placements() -> [PlacementInfo] { ... }

    /// Where the front window is now and what Tiler last did to it. Read it after a placement to see that it happened.
    static func frontWindow() -> FrontWindow { ... }

    /// Moves or resizes the front window with one of Tiler's placements, such as leftHalf or fill.
    static func placeFrontWindow(placement: String) throws -> String {
        guard let chosen = Placement.allCases.first(where: { $0.rawValue == placement }) else { throw UnknownPlacement() }
        chosen.post()
        return "Asked Tiler to run \(chosen.rawValue) on the front window."
    }
}
```

- Paired read: `frontWindow()`. The write only says "asked". The read is the proof.
- Limit: `--limit placement='leftHalf|rightHalf|fill'`. Without it, the user is asked to approve a name
  the app then refuses.
- Say "asked" in the result, not "done". The sentence must be true even when the app ignores the request.
- These writes repeat by nature. Add them with `--repeatable`, or the second "left half" in ten minutes
  is treated as a duplicate.

## Shape 3: your own command server and CLI

The shape of a tiling window manager with a command line client. The app listens on a socket, parses
a command and runs it. The parser and the commands are internal to a library module.

Fixture: `Paneld`. Smallest facade: call the same parser, in the app, without the socket.

```swift
public enum PanelAnswers {
    /// Every pane Paneld manages, as the JSON that `panelctl list-panes --json` prints.
    public static func listPanes() async throws -> String { try await run(["list-panes", "--json"]) }

    /// Focuses one pane by the id that listPanes returned, like `panelctl focus --pane-id <id>`.
    public static func focusPane(id: Int) async throws -> String { try await run(["focus", "--pane-id", String(id)]) }

    @MainActor private static func run(_ args: [String]) async throws -> String { ... }   // parse, run, throw stderr
}
```

- One tool per command, with typed arguments. Do not expose one tool that takes a raw command line:
  the user cannot judge an approval for free text.
- The facade is `public` and lives in the library. Add it with `--target <the app target>`.
- Paired read: `focused()` after a focus command.
- Limit: closed sets such as layout names. Ids come from the list read, so they need none.
- A non-zero exit becomes a thrown `LocalizedError` with the command's own error text.
- The output is your CLI's text. If the CLI has a JSON flag, use it.

## Shape 4: a main-actor manager with callbacks

The shape of a feed reader. A singleton on the main actor owns accounts. Records are found by id.
Some APIs answer through a completion handler.

Fixture: `Feeds`. Smallest facade: wrap the callback, pass ids through.

```swift
@MainActor enum FeedsAnswers {
    /// The newest unread articles across all accounts, newest first.
    static func unreadEntries(limit: Int) async -> [EntryLine] { ... }   // EntryLine has entryID and accountID

    /// Marks one article as read. Pass the entryID and accountID that unreadEntries returned.
    static func markAsRead(entryID: String, accountID: String) async throws -> String { ... }

    /// Subscribes to a feed in the default account. Feeds looks the address up first and refuses one that is not a feed.
    static func addFeed(address: String) async throws -> String {
        let subscription: Subscription = try await withCheckedThrowingContinuation { continuation in
            Library.shared.defaultAccount.subscribe(address: address) { continuation.resume(with: $0) }
        }
        return "Added \(subscription.name)."
    }
}
```

- Paired read: `unreadEntries` after `markAsRead`. The article is gone from the list.
- The read returns every id the write needs. The description of the write says which read they come from.
- Cap list sizes in the facade (`min(limit, 200)`), whatever the client asks for.
- Limit: none for ids and addresses. Let the app refuse, with a sentence.
- The singleton in a second process is a second copy of the database. This shape must run in the open app.

## Check it against the running app

1. Build, then list the tools without starting anything:

   ```bash
   .build/debug/MyApp mcp --check
   ```

2. Open your app. Give it state you can recognise: a named item, a setting changed from its default.

3. Ask for that state through a real client:

   ```bash
   ergon verify --live --tool things --arguments '{"limit":1}' --expected '[{"id":"42","title":"The one I just made"}]'
   ```

   With the app closed this stops with `app_not_running` and calls nothing. A pass means the answer came
   from the open app, because only the open app has that item.

4. Check each write by hand once: call it from your client, approve it in the app, then call its paired
   read. Deny it once too, and see that the read does not change.

In your own tests, do not answer approvals with a launch argument or an environment variable. A
release build that honours one has no approval. Generated code has a debug-only test hook for this.
