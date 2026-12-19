# Give an AI client access to an app you already ship

`ergon init` works well when your app has a plain function that already does the job. Many shipped
apps do not. Their state lives in long-lived objects, behind a notification, a socket or a callback.
This guide is for those apps.

The answer is the same each time: one small `enum` of static functions, called a facade, that reaches
the objects your running app already keeps. `ergon facade` finds those objects and writes most of the
facade. You finish the marked spots, then add its functions as tools.

## Start with `ergon facade`

```bash
ergon facade
```

It reads the source and runs nothing. It lists two things:

- what already answers from outside: URL handlers, command lists, your own command server, notifications
  the app posts to itself or listens for;
- the objects the app keeps: shared instances, file-scope objects, the app delegate.

Then write one function over one of them:

```bash
ergon facade new moveFrontWindow --over commands:Placement --write --paired-read frontWindow
```

It writes `<App>Answers.swift` next to the object, prints what it could not decide, and prints the
`ergon add` line for each function. Spots it leaves to you look like `<#this#>`, so the file does not
compile until you have read them. `--dry-run` shows the text and writes nothing.

| You have | Command | What it writes |
|---|---|---|
| An enum of named commands | `--over commands:<Enum> --write` | The whole function, the name list, and the limit for `ergon add` |
| The same, one fixed command | `--over commands:<Enum> --command <name> --write` | The whole function |
| Your own command server | `--over commands:<Protocol>/<command>` | One function per command over a shared `runCommand` helper. The helper body is yours, once |
| A notification the app posts to itself | `--over notification:<name> --write` | The post, with typed parameters from the user info keys |
| A member of a kept object that scan could not bind | `--from '<candidate id>'` | The call through the kept object, a continuation for a callback, a `Summary` struct for a record |
| A shared store or a global | `--over shared:<Type>` or `--over global:<name>` | The signature and `let source = ...`. The read itself is yours |

It refuses to write a command or a posted notification as `--read` unless the command's own code can be
seen to change nothing. A write always asks for approval.

## What can go wrong first

| Problem | What you see | What to do |
|---|---|---|
| The tool answers from a second process | Empty lists, default values, "not found" for things on screen | Add the read with `--needs-app`. It then answers only from the open app, and says so when the app is closed. |
| A write has no result | The client says "done" and cannot know | Pair every such write with a read that shows what changed |
| The client invents an argument value | The user approves a value your app then refuses | Give closed sets a limit, so a wrong value is refused before anyone is asked |
| The error text is lost | The client gets "Write failed." | Throw a `LocalizedError`. Its `errorDescription` is the text the client reads |
| A set or another collection type as a parameter | The generated code does not compile | Take an array in the facade and convert inside |
| The argument has the wrong name | "Missing argument" | Use one name per parameter. `func place(placement: String)`, not `func place(placement name: String)` |

## What the facade looks like

This is the shape `ergon facade new` writes. You can also write it by hand.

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
  goes in that module and is `public` (`--target <app target>` does this).
- The generated `NotReady` and `UnknownName` errors print their text only in logs today. Change them to
  `LocalizedError` if the client should read the sentence.

Add each function, then build:

```bash
ergon add 'Sources/MyApp/MyAppAnswers.swift#MyAppAnswers.things(limit:)' --read --needs-app
```

```bash
ergon add 'Sources/MyApp/MyAppAnswers.swift#MyAppAnswers.change(id:)' --write
```

```bash
ergon build
```

Each shape below has a small working app under
[`Tools/Tests/ErgonAddTests/Fixtures/Shapes`](../../Tools/Tests/ErgonAddTests/Fixtures/Shapes). Its facade
was written by `ergon facade new`, and every line changed by hand is marked `Hand edit` in the file. A
test launches each app and calls the tools in it.

## Shape 1: objects in a global, values in a shared store

The shape of a menu bar system monitor. Modules live in a file-scope array. Readers are private. Each
reader writes its last value to a shared store under a key, and the widgets read from the store.

Fixture: `Gauges`.

```bash
ergon facade new setModule --over notification:toggleModule --write --paired-read moduleStates --file Gauges/GaugesApp.swift
```

```bash
ergon facade new usageNow --over shared:Store --read --file Gauges/GaugesApp.swift
```

The switch comes out whole:

```swift
@MainActor static func setModule(module: String, state: Bool) -> String {
    NotificationCenter.default.post(name: .toggleModule, object: nil, userInfo: ["module": module, "state": state])
    return "Asked Gauges to handle toggleModule."
}
```

The reads come out as a signature and `let source = Store.shared`. By hand: the result types, the keys
and the error for a value that is not there yet.

```swift
@MainActor static func usageNow() throws -> Usage {
    let source = Store.shared
    guard let load = source.findOne(LoadValue.self, key: "Load@LoadReader"),
          let memory = source.findOne(MemoryValue.self, key: "Memory@UsageReader") else { throw NoValueYet() }
    return Usage(loadPercent: load.total * 100, memoryPercent: memory.usage * 100)
}
```

- Also by hand: a guard in `setModule` for a module name the app does not have. The observer ignores it
  silently, so without the guard the client hears "asked" for nothing.
- Paired read: `moduleStates()` shows the switch moved; `usageNow()` starts to answer once the module is on.
- A value that does not exist yet is an error with a sentence, not a zero.
- Classic Xcode project (no synchronized folders): a new file needs a project edit. Put an empty
  `enum GaugesAnswers {}` at the end of a file the target already compiles and pass that file with `--file`.
- Private members cannot be reached from a facade. Read the value where the app publishes it (the
  store), or widen one member on purpose.

## Shape 2: a URL handler and a notification

The shape of a window manager. A URL such as `myapp://run?name=leftHalf` becomes a notification, and
one object of the running app acts on it. Nothing comes back.

Fixture: `Tiler`.

```bash
ergon facade new placeFrontWindow --over commands:Placement --write --paired-read frontWindow
```

```bash
ergon facade new placements --over commands:Placement --read
```

Both come out whole, with the limit for `ergon add`:

```swift
@MainActor static func placeFrontWindow(_ name: String) throws -> String {
    guard let command = Placement(rawValue: name) else { throw UnknownName(name: name) }
    command.post()
    return "Asked Tiler to run \(name)."
}
```

By hand: the paired read `frontWindow()`, which is written as a marked stub. Only you know which state
shows that the command happened.

- Paired read: `frontWindow()`. The write only says "asked". The read is the proof.
- Limit: `--limit name='leftHalf|rightHalf|fill|restore'`, printed for you. Without it, the user is asked
  to approve a name the app then refuses.
- These writes repeat by nature. Add them with `--repeatable`, or the second "left half" in ten minutes
  is treated as a duplicate.

## Shape 3: your own command server and CLI

The shape of a tiling window manager with a command line client. The app listens on a socket, parses
a command and runs it. The parser and the commands are internal to a library module.

Fixture: `Paneld`.

```bash
ergon facade new listPanes --over commands:Command --read --target Paneld
```

```bash
ergon facade new focusPane --over commands:Command/focus --write --params 'paneId: Int' --target Paneld
```

```swift
public enum PaneldAnswers {
    @MainActor public static func listPanes() async throws -> String {
        try await runCommand(["list-panes"])
    }

    @MainActor public static func focusPane(paneId: Int) async throws -> String {
        try await runCommand(["focus", "--pane-id", String(describing: paneId)])
    }

    @MainActor private static func runCommand(_ words: [String]) async throws -> String { <#...#> }
}
```

By hand, once: the body of `runCommand` (parse the words with your parser, run the command, return what
it printed, throw its error text).

A parameter is passed as `--name value` unless you say how the command takes it. Write the words after
the command, with `<name>` for a parameter:

```bash
ergon facade new focusWorkspace --over 'commands:Command/workspace <name>' --write --params 'name: String' --target Paneld
```

```bash
ergon facade new listPanes --over 'commands:Command/list-panes --json' --read --target Paneld
```

- One tool per command, with typed arguments. Do not expose one tool that takes a raw command line:
  the user cannot judge an approval for free text.
- `list-panes` may be a read because its code only reads. `focus` is refused as `--read`.
- The facade is `public` and lives in the library. Add it with `--target <the app target>`.
- Paired read: `focused()` after a focus command.
- A non-zero exit becomes a thrown `LocalizedError` with the command's own error text.

## Shape 4: a main-actor manager with callbacks

The shape of a feed reader. A singleton on the main actor owns accounts. Records are found by id.
Some APIs answer through a completion handler.

Fixture: `Feeds`. Start from the members `ergon scan --all` lists as not bound.

```bash
ergon facade new addFeed --from 'Sources/Feeds/Library.swift#Account.subscribe(address:completion:)' --write
```

```swift
@MainActor static func addFeed(accountID: String, address: String) async throws -> Subscription {
    guard let source = Library.shared.existingAccount(accountID: accountID) else { throw NotReady() }
    return try await withCheckedThrowingContinuation { continuation in
        source.subscribe(address: address, completion: { continuation.resume(with: $0) })
    }
}
```

The path to the account and the continuation are written for you. By hand in the fixture:

- the result of each function: a sentence for the writes, a small `Codable` line for the read
  (`Subscription` is not `Encodable`, and the read returned bare ids);
- `entryIDs` as an array, not a set;
- `NotReady` as a `LocalizedError` with a sentence about the account.

- Paired read: `unreadEntries` after `markAsRead`. The article is gone from the list.
- The read returns every id the write needs. The description of the write says which read they come from.
- The singleton in a second process is a second copy of the database. Add every read of this shape
  with `--needs-app`.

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

   A refusal can be checked the same way:

   ```bash
   ergon verify --live --tool usageNow --expected-error 'has not measured this yet'
   ```

4. Check each write by hand once: call it from your client, approve it in the app, then call its paired
   read. Deny it once too, and see that the read does not change.

In your own tests, do not answer approvals with a launch argument or an environment variable that a
release build honours. A release build that honours one has no approval. Generated code has a hook for
this that exists only in debug builds: set `ErgonActions.confirmWriteForTesting` from your test code and
call `ErgonActions.startLiveForTesting()`. Set `ERGON_SOCKET_DIR` to a folder of your own so a test run
never meets the app you have open.
