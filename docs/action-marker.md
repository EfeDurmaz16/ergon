# Marking actions in code

Put a comment on the line above a function, then run `ergon add --marked`. Nobody copies candidate ids.

```swift
struct Timesheet {
    // @ErgonAction(.read)
    func hoursLogged(on project: String) -> Double { ... }

    // @ErgonAction(.write, name: "logWork", description: "Log time on a project")
    func log(hours: Double, on project: String) throws { ... }
}
```

```
ergon add --marked
```

## The mark

| Part | Required | Meaning |
|---|---|---|
| `.read` or `.write` | Yes | Only you can say whether a function changes data. A write asks the user in the app before it runs. |
| `name: "..."` | No | The tool name. Default: the name `ergon add <id>` would choose. |
| `description: "..."` | No | The tool description. Default: the doc comment. |
| `strong: true` | No | A write also asks for Touch ID or the password after the prompt. As `--strong`. |
| `receiver: .current` or `.hook` | No | The member runs on the live object the user has open. As `--receiver`. See [live writes](live-writes.md). |
| `context: .selection` | No | A write is pinned to the selection the prompt showed. As `--context selection`. |
| `showChanges: true` | No | A live write shows in the prompt the lines it would remove and add. Needs `receiver:`. As `--show-changes`. See [live writes](live-writes.md). |
| `acceptEffect: true` | No | On a read only. `ergon add --marked` refuses a read in which the scan sees signs of a change, such as a file write or an assignment to state. This says you read the function and it is safe as a read. `ergon.json` records what you accepted. As `--accept-effect`. |

Rules:

- The mark is a `//` comment that starts with `@ErgonAction`. A doc comment (`///`) is not a mark.
- It belongs to the declaration right below it. Only attributes and other comments may sit in between, not a blank line.
- It works on what `ergon scan` lists: functions, methods, static methods, computed properties and App Intents.
- Strings are plain: `\"` and `\\` are the only escapes, and interpolation is refused.

## What `ergon add --marked` does

- Scans the project, the same scan as `ergon scan`, and joins the marks with the candidates.
- Adds each marked candidate through the same path as `ergon add <id>`, one at a time. A candidate the generator refuses is reported as "Not added" and the others still go in.
- A mark that is already added as written is skipped, so running it again changes nothing.
- A mark that cannot be used stops the run before anything is written: a typo, a mark with nothing below it, two marks on one declaration, or two marks that ask for the same name. Each is reported with its file and line.
- Removing a mark does not remove the tool. `ergon remove <tool>` does.
- `--dry-run`, `--project`, `--target` and the `--ergon-*` options work as with `ergon add`. Options for a single tool, such as `--name` or `--limit`, are refused: put the name in the mark, and add limits afterwards with `ergon add <id> --limit ...`.

`ergon.json` stays the record of what is exposed. The mark is a way to fill it.

## Why a comment and not a Swift macro

| | Comment mark | Real `@ErgonAction` macro |
|---|---|---|
| New dependency in the app | None | swift-syntax, through a macro target in the Ergon package |
| First build of an app that adds Ergon | Unchanged | Builds swift-syntax, or needs a prebuilt copy that matches the compiler |
| Works on macOS 14 with any Swift 5.9 or newer toolchain | Yes | Needs a swift-syntax release for each supported compiler |
| App compiles without Ergon | Yes | No, the attribute must resolve |
| Who reads it | `ergon add --marked`, which already parses the sources with swift-syntax in the CLI | The compiler, in every build |
| What it can do | Select a declaration | Also generate code in place |

The Ergon library has no swift-syntax dependency on purpose: the CLI carries it, the app does not. A macro would move that cost into every app's build to do what the CLI already does once, when the developer runs it. The [macro experiment](macro-feasibility.md) showed a peer macro can generate a tool for a narrow shape of function; the generator behind `ergon add` already covers more shapes.

The mark is spelled like an attribute so that moving to a real macro later means deleting two slashes.

## Limits

- `ergon scan` does not show which candidates are marked yet.
- A mark has no place for input limits, a check, a preview or a repeat rule. Add those with `ergon add <id>` after the first run. A later `ergon add --marked` keeps them.
- A file over 2 MB, a symlinked folder and hidden folders are not read, as in `ergon scan`.
