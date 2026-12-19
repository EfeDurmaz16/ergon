# Why `ergon scan` says "not bindable", counted on two real apps

Date: 2026-12-18. Sources: Maccy 4f63376 and CotEditor (the checkouts used by the examples), scanned read-only with `ergon scan <dir> --json`.

Every one of the 2,476 not-bindable candidates carries a reason and a `fix:` line. None is missing one.

## Totals

| App | Candidates | Not bindable before | Not bindable now |
|---|---|---|---|
| Maccy | 479 | 354 | 344 |
| CotEditor | 2,710 | 2,134 | 2,091 |

"Before" is the integration branch at 368828f. "Now" adds: untyped stored properties with a plain initial value, `Data` as a parameter and a result, `NSRange`, `CGPoint`, `CGSize` and `CGRect` as parameters and results, and enums without a raw value by case name. The tables below were counted before the enum change, which then freed 7 candidates on Maccy and 34 on CotEditor.

The small drop is the finding. Type coverage is no longer what holds candidates back.

## Candidates held back by exactly one reason

| Reason | Maccy | CotEditor | Who can remove it |
|---|---|---|---|
| unsupportedType: framework object (`NSEvent`, `NSView`, `Notification`) | 31 | 133 | Nobody. A client cannot send a view or an event. |
| unsupportedType: type from a framework or package, not in the sources | 28 | 181 | Mostly nobody. A few are worth adding: `LocalizedStringResource` results (6), `String.Encoding` (6), `IndexSet` (2+). |
| privateAccess | 43 | 279 | The developer, on purpose. Private stays private. |
| needsReceiver | 8 | 236 | `--receiver current` and `--receiver hook` (workstream D). |
| enumWithoutRawValue | 4 | 49 | Done: a plain enum with no associated values is sent by case name. Enums with associated values stay refused. |
| opaqueOrExistentialType (`some View`, `any P`) | 1 | 40 | Nobody. |
| protocolExtensionReceiver | 1 | 39 | The developer: call it from a concrete type. |
| notCodable | 0 | 35 | The developer: add `Codable`. The fix line says so. |
| genericReceiver, genericParameter | 23 | 20 | The developer: a non-generic wrapper. |
| customDecoding | 5 | 12 | Ergon could accept these as results only. Inputs stay refused, because the schema could not promise what the decoder takes. |
| mutatingMember, inoutParameter, closureParameter, tupleType, variadic | 8 | 17 | Tuples (2) could become objects. The rest need a wrapper. |
| dictionary with non-String keys | 0 | 5 | The developer. |

## What Ergon can still remove

| Change | Sole-reason candidates it frees |
|---|---|
| Plain enums by case name (done) | 53 counted, 41 freed |
| `LocalizedStringResource`, `String.Encoding`, `IndexSet` | about 14 |
| Custom-decoding types as results | up to 17 |
| Tuples as objects | 2 |

About 86 of 2,476, or 3.5 percent. The rest is private code, UI objects, and members that need the live object the user is working in.

## A second gap: bindable in scan, refused by add

On Maccy, 125 candidates scan as bindable. `ergon add --dry-run` accepted 81 of them before this change.

| Refused by add | Count | State |
|---|---|---|
| Receiver is a live app object and needs `--receiver current` | 41 | fixed: scan prints the whole `ergon add` line with the flag |
| `Data` result | 3 | fixed, returned as base64 |

A first-time developer reads "bindable" as "add will work". Now every bindable row prints its `ergon add` line, and a test plans the binding from that line for every bindable candidate of the Coverage and Live fixtures. On the Maccy sources, 135 of 135 printed lines are accepted.
