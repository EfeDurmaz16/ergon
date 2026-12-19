# Does `ergon facade` work on apps it was not tuned on?

Date: 2026-12-19. Ergon at PR 46 with PR 44 head eee33d2 merged.

## Answer

Partly. On seven apps the tool had never seen, `ergon facade` ran clean on all seven (2 to 14 s each)
and found something useful in each. For the 21 tools a user would want:

| Outcome | Tools | Share |
|---|---|---|
| Already there as App Intents, added with plain `ergon add` | 7 | 33% |
| Whole as written | 2 | 10% |
| Small edit (one marked spot, a result sentence, or an id lookup) | 6 | 29% |
| Skeleton (signature and holder line only) | 1 | 5% |
| Not reached (facade does not see the object) | 5 | 24% |

The four apps it was tuned on now give 4 whole, 3 whole after one helper, 3 small edit, 3 skeleton of 13.
So the writing side carries over. The finding side does not yet: the most wanted read in four of the
seven apps sits in an object facade does not list.

## Method and limits

- Static only. `ergon facade`, `ergon facade --json`, `ergon scan --all` and `ergon facade new --dry-run`
  on untouched checkouts. Nothing was built, launched or written. No model call. Nothing sent upstream.
- For each app I picked the three tools a user of that app would most want from an AI client, before
  looking at what facade offered. That choice is mine and is a judgement.
- "Whole", "small edit" and so on describe the printed function text. None of these 21 was compiled.
- Cap is left out: its Mac app is Rust. Maccy and CotEditor are new here (git clone only).

| App | Repository | Commit |
|---|---|---|
| IINA | iina/iina | e1636b469a121baeb35435169602ea4b7504308e |
| AltTab | lwouis/alt-tab-macos | 88e404ca37221a95e5f673a865eed5a96dd0df40 |
| Ice | jordanbaird/Ice | 11edd39115f3f43a83ae114b5348df6a0e1741cf |
| CodeEdit | CodeEditApp/CodeEdit | fa2aebd86373211c78626074b53ab75010767575 |
| Ghostty | ghostty-org/ghostty | 2b913a8b7ff2c81b557519511e8b2549bc4b0092 |
| Maccy | p0deje/Maccy | 4f63376667ef8f104f3e211d615551b1983df0ef |
| CotEditor | coteditor/CotEditor | ef131a6b27199d5cdcec84677ded9cd130b83051 |

## What the listing found

| App | Surfaces | Holders |
|---|---|---|
| IINA | 1 URL handler, 1 self-posted notification | 32 |
| AltTab | 1 URL handler, 1 distributed notification | 36 |
| Ice | 1 command list (6 names), 1 distributed notification | 3 |
| CodeEdit | 4 URL handlers (3 are OAuth callbacks), 1 self-posted notification | 19 |
| Ghostty | 12 App Intents, 5 AppleScript command classes, 16 self-posted notifications, 1 distributed | 7 |
| Maccy | 4 App Intents | 6 |
| CotEditor | 1 App Intent, 1 AppleScript command class | 24 |

## The three tools per app

| App | Tool a user wants | What facade found for it | Result |
|---|---|---|---|
| IINA | What is playing, position, length | Nothing. The player is `PlayerCore.lastActive`, a computed static, and `info` is a stored property; neither is listed | Not reached |
| IINA | Pause or resume | `--from PlayerCore.togglePause(_:)`: the call is written, the player is a marked spot, no result | Small edit |
| IINA | Open a file or address | `--from PlayerCore.openURLString(_:)`: same. The URL handler facade is a skeleton | Small edit |
| AltTab | List open windows | Nothing. The windows are `Windows.list`, a static array on a type with no instance | Not reached |
| AltTab | Show the switcher | `--from App.showUi(_:)`: a static function, called directly, complete apart from a result | Small edit |
| AltTab | Focus a window | `--from App.focusSelectedWindow(_:)`: takes an id, the lookup of the `Window` is a marked spot | Small edit |
| Ice | List the actions it can run | `commands:HotkeyAction --read` | Whole |
| Ice | Show or hide the hidden section | `commands:HotkeyAction --command toggleHiddenSection`: the run line is a marked spot, because `perform(appState:)` needs the app's state object | Small edit |
| Ice | List menu bar items | `delegate:AppDelegate`: signature and holder line. The state object is a private weak property of the delegate | Skeleton |
| CodeEdit | Run an editor command by id | `--from CommandManager.executeCommand(_:)` over `CommandManager.shared`; `commands` gives a `CommandSummary` list | Whole |
| CodeEdit | Run the active task | `--from TaskManager.executeActiveTask()`: the task manager belongs to a workspace window, so it is a marked spot | Small edit |
| CodeEdit | List open workspaces and files | Nothing. They hang off `CodeEditDocumentController.shared`, inherited from `NSDocumentController` | Not reached |
| Ghostty | List terminals and read one | App Intent `GetTerminalDetailsIntent` | Already there |
| Ghostty | Type text into a terminal | App Intent `InputTextIntent` | Already there |
| Ghostty | Open a terminal | App Intents `NewTerminalIntent`, `QuickTerminalIntent`. Also `notification:ghosttyNewTab`, written whole | Already there |
| Maccy | Read clipboard history | App Intent `Get`. Facade over `History.shared.items` copies a generic collection type that cannot be a result | Already there |
| Maccy | Copy an item again | App Intent `Select` | Already there |
| Maccy | Delete or clear | App Intents `Delete`, `Clear` | Already there |
| CotEditor | New document with text | App Intent `CreateDocumentIntent` | Already there |
| CotEditor | List open documents and read one | Nothing. Documents hang off `NSDocumentController.shared`; the 24 holders listed are settings managers | Not reached |
| CotEditor | Find and replace in the front document | Nothing. It is in the scripting dictionary (`CotEditor.sdef`: find, replace, jump and 9 more), which facade does not read | Not reached |

## Shapes that are none of the four known ones

| Shape | Seen in | What facade does today |
|---|---|---|
| The current one of many: a class with several live instances and a static accessor for the active one (`PlayerCore.lastActive`), or one per window (`TaskManager`) | IINA, CodeEdit | Writes the call, leaves the object as a marked spot. `--through lastActive` does not help, since the type is not a listed holder |
| Static state on a type: `static var list` with no instance | AltTab | Not listed, and not a candidate for `--from` |
| Document app: state under `NSDocumentController.shared` or a subclass of it | CodeEdit, CotEditor | Not listed. The singleton is declared by AppKit, not by the app |
| A state object owned privately by the app delegate or passed through the SwiftUI environment | Ice | The delegate is listed, the object behind it is not reachable |
| A scripting dictionary (`.sdef`) whose commands are handled by document methods | CotEditor | Only `NSScriptCommand` subclasses are seen |
| App Intents with entity parameters | Ghostty, Maccy, CotEditor | Listed and sent to `ergon add`. This is the best case and needs no facade |

## New gaps, ranked by how many of the seven apps each blocks

| Rank | Gap | Apps | Blocks |
|---|---|---|---|
| 1 | Objects that are not a `static let shared`: a computed static accessor, a per-window or per-document object, AppKit's `NSDocumentController.shared` | IINA, CodeEdit, CotEditor, Ice | The main read in each |
| 2 | A void write gets no result sentence, so every such function needs an edit before a client can tell it worked | IINA, AltTab, CodeEdit, Maccy | Nothing outright; one edit per write |
| 3 | The URL handler facade is always a skeleton: scheme, host and the handler's arguments are all marked | IINA, AltTab, CodeEdit | The "open this" tool |
| 4 | Stored and static properties of a type that is not a holder are not `--from` candidates (`PlayerCore.info`, `Windows.list`) | IINA, AltTab | The main read |
| 5 | AppleScript: a scripting dictionary is not read, and a facade over a script command class prints a body that names an undefined `source` | CotEditor, Ghostty | Three tools in CotEditor |
| 6 | A command list whose runner needs an app object as an argument (`perform(appState:)`) leaves the run line marked | Ice | One line per function |
| 7 | A generic collection result is copied as is; no `Summary` is offered for its element | Maccy | One read (covered by an App Intent there) |
| 8 | Names: a folder with a space is shown as a module (`Setting Managers`); the enum is named after the target (`AltTabMacosAnswers`, `IinaAnswers`); sentences use the lower-case target name | CotEditor, AltTab, IINA, Ghostty | Nothing; looks wrong |

Gap 1 is the one that decides whether facade generalises. Fixing it means listing, as holders, static
accessors that return an instance of an app type (`static var active: PlayerCore`), static stored
collections of app types, and the app's `NSDocumentController` with its `documents` and
`currentDocument`.

## What held up

- No crash, no wrong surface, on about 340 thousand lines of Swift it had not seen.
- App Intents are found and routed to `ergon add` in all three apps that have them.
- The read refusal works off the fixtures: `notification:ghosttyNewTab --read` is refused on Ghostty.
- Id lookups for app objects (`Window`, `HistoryItemDecorator`) are turned into an id parameter with a
  marked lookup, which is the right shape.
