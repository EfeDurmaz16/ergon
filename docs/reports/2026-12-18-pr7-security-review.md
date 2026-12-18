# PR 7 security review

Date: 2026-12-18. Base: `main`. Reviewed head: `e292412`. Fixes on branch `claude/project-thread-8w3z08-review`.

No critical or high finding. Five issues fixed, each with a test that failed before the fix. Five need a design decision.

## Findings

| ID | Severity | Area | Status | Evidence |
|----|----------|------|--------|----------|
| F1 | Medium | Approval prompt | Fixed `10d1ecb` | `WriteAlertTextTests`: a U+202E in title or detail rendered raw before the fix |
| F2 | Medium | Approval prompt | Fixed `01c950e` | `WriteAlertArmTests`: Approve was enabled the moment the sheet existed |
| F3 | Medium | Approval, socket | Opt-in fix `57d4e0c`, rest documented | By construction: AX id `ergon.approve`, same-uid peer check only |
| F4 | Medium | Receipts | Fixed `9bbfc47` | `ReceiptContent.digest` and `IdempotencyKey.derive` are unsalted SHA-256 |
| F5 | Medium | Write correctness | Fixed `1c123e9`, `9bbfc47` | `ActionRuntime.stage`: key is (empty intent, tool, args), success is kept forever |
| F6 | Low | Receipts | Fixed `ae911be` | `ReceiptPermissionTests`: log and head were 0644 |
| F7 | Low | Receipts | Fixed `b19ca1a` | `DefaultReceiptContentTests`: `MCPServer(...)` as in docs/mcp.md wrote the argument in plain text |
| F8 | Low | `ergon add` codegen | Fixed `afa2bf0` | `appNameCannotBreakOutOfGeneratedCode`: a name with a quote and newline became a code line |
| F9 | Low | Fallback | Fixed `69bf40f` | `Entry.swift`: `.refuse` opens `$TMPDIR/ergon-refuse-<pid>.jsonl` and `.head` on every run and never removes them |
| F10 | Low | Socket | Fixed `c404a6f`, `a74f15c` | `LiveSocketServer.acceptPending`: a second AI client gets "Another client is connected." with `id: null` |
| F11 | Info | Examples | Warning added | `Examples/CotEditor/Live/ErgonEditor.swift` `DemoHooks`: DEBUG plus `ERGON_DEMO_HOOKS=1` lets any local process press Approve by distributed notification |

### F1. Invisible and bidi characters could make the prompt say something other than what runs

The client picks the arguments. The default preview shows the arguments JSON. A right-to-left override, or a zero-width space inside a number or an address, made the sheet read differently from the call. Exploit: a prompt-injected model sends `{"to":"\u202Emoc.live@bob"}` and the user reads a familiar address. Fix: `PreviewText.visible` shows every control, format and default-ignorable scalar as a `\u{...}` escape. WriteAlert applies it to the title and the detail. Hebrew, Arabic, CJK and combining marks stay as they are.

### F2. Approve could take a click that was already on its way

The sheet slides in over a window the user may be clicking in. Approve sits where a click aimed at the window may land. Fix: Approve is disabled for 0.7 s after the prompt appears (`Prompt.armDelay`). Deny, Return and Escape work at once. Note: unattended runs that press Approve through a hook must wait for that delay.

### F6, F7. Plain text on disk

The log was created with the default mode (0644). It was private only because the default folder is 0700. A folder named by `receiptsDirectory` or `ERGON_RECEIPTS_DIR` exposed it to other local users. Also, `MCPServer` built directly defaulted to `.full`, unlike `serveIfRequested` and `serveOverSocket`. Fixes: log and head are 0600, also for logs that already exist. `MCPServer` defaults to `.digests`.

### F8. App name in generated Swift

The app name comes from a SwiftPM target or Xcode folder name. It went raw into generated doc comments and one string literal. A quote, backslash or newline broke the file or became code. The developer owns this input, so the risk is low; a cloned project already runs its own code. Fix: every place that is not already `literal(appName)` uses the escaped form.

## Follow-up, 2026-12-18 evening

The design decisions below were taken and built. The sections are kept as written for the record.

- F3: `DynamicTool.requiringDeviceOwner()` asks for Touch ID or the password after the app's prompt (`DeviceOwnerApprovalTests`). It is opt-in per write. The rest is by design and documented: any process of the same user can call reads. The trust model is written down for developers in `docs/security.md`.
- F4: digests and idempotency keys of a `.digests` log are HMAC-SHA256 under a random key in `<log>.key`, mode 0600 (`KeyedDigestTests`: the plain SHA-256 of a guessed value was in the log before the fix). Whoever reads the key file as well can still test guesses, so the folder stays 0700.
- F5: a 10 minute duplicate window by default, `exactlyOnce()` and `repeatable()` per tool, and a client key in `_meta["dev.ergon/idempotencyKey"]` (`DuplicateWindowTests`, `WriteContractTests`).
- F9: the refusing stand-in removes its files (`RefusingStandInTests`).
- F10: several clients are served at once, each with its own handshake, with one write lock (`LiveSocketTests`: four tests fail with the limit set back to one).
- F11: installing the CotEditor demo hooks logs a fault and prints a warning to stderr.
- New: a failed call carries a stable code in `_meta["dev.ergon/error"].code`, and a prompt nobody answers is denied by the server after 300 s even when the host's own UI never returns.

## Design decisions needed

### F3. Any process running as the user can drive the app

What holds: other users are refused. The socket directory must be a real 0700 directory owned by the user. `lstat` refuses a symlink, and `getpeereid` is checked on both ends. What does not hold, by design: any process of the same user can connect and run reads without a prompt. It can also run `<app> mcp` itself. A process with Accessibility permission (an agent with computer use, a script using System Events) can press `ergon.approve`. That process may be the same agent that asked for the write. The arm delay does not stop it.

Options:
1. Document it. The prompt protects against a model fooled by injected text. It does not protect against code already running as the user.
2. Offer an opt-in strong approval for chosen writes through LocalAuthentication (Touch ID or password). Accessibility cannot press it.
3. Check the peer code signature through the audit token. This adds little, because any local process can start the app's own binary as `mcp`.

Recommendation: do 1 before release. Add 2 as an opt-in per write. Skip 3.

### F4. Digests are unsalted

`.digests` stores `sha256(arguments)` and `sha256(result)`. The idempotency key is also an unsalted hash of tool and arguments. Low-entropy values can be recovered by guessing: an item id, a yes or no, a short note, an amount. So the promise that the log never holds the user's data is too strong.

Options:
1. Use HMAC-SHA256 with a random 32-byte key. Store it in a 0600 file next to the log, created on first open. Both the app and a fallback `mcp` process can read it, so idempotency still works across them.
2. Same, with the key in the Keychain. Stronger, but sandbox and fallback access get harder.
3. Keep plain digests and change the docs to say that digests of short values can be guessed.

Recommendation: 1, and change the docs now.

### F5. A write with the same arguments runs only once, ever

On the MCP path the intent is empty. The key depends only on tool and arguments, and a success is kept for the life of the log. So a write with no arguments, like "delete duplicate lines" or "clear history", runs once and is then refused as a duplicate forever, even after the user approves again. The quickstart says this, but app developers will not expect it.

Options:
1. Scope the key to the connection, or to a time window such as 10 minutes. Retries are still caught, and later real repeats run.
2. Let a tool opt out (`repeatable: true`), or take a client-supplied idempotency key when one is sent.
3. Keep it and tell developers to add an argument that changes between calls, such as a document revision.

Recommendation: 1 with a short window, plus 2 for tools that need strict exactly-once.

### F10. One client at a time

When a second client (Claude Desktop and Codex both set up) connects to a running app, it gets one error line with `id: null` and is closed. Options: serve several connections, each with its own handshake and one shared write lock. Or say it plainly in the error text and in the docs. Recommendation: improve the message and the docs now, and add multi-client support later.

### F9 and F11 (small)

F9: let a refusing stand-in run with no receipt store, or delete its file when it exits. F11: keep the demo hooks, but log a loud warning when they are installed. Never copy them into generated code; today `ergon add` does not generate them.

## Checked and found sound

- Socket: path `<TMPDIR>/ergon-<uid>/<name>.sock`. The name is filtered to `[A-Za-z0-9._-]`, max 40 characters (a test pins that `../` cannot leave the directory). Directory created 0700 and checked with `lstat` for type, owner and mode (new `SocketDirectoryTests`). Socket chmod 0600 after bind. A stale socket is probed with connect; it is replaced only when nothing answers. A running copy is never stolen.
- Framing: one JSON-RPC message per line. A line over 8 MiB drops the connection. JSONSerialization refuses very deep nesting: a 200 000-level array returned a Parse error and did not crash (probe run, not kept). Invalid UTF-8 is replaced, not trusted.
- Approval: arguments are frozen at stage time, and approve goes by id. The token is consumed before any await, so two approvals of one id cannot both run. Calls on one connection run one at a time, and `writing` guards re-entry. Cancel or disconnect denies, also for a late click (existing test). The check runs again after approval. Deny is the default button, and Approve has no key equivalent.
- `ERGON_LOCAL=1` only takes capability away (no relay, no writes). No DEBUG approval hook is in the SDK or in generated code. The only ones are in Examples, behind `#if DEBUG` plus an env var (F11).
- Input validation: only keywords the checker enforces can be published. Integers are bounded to 2^53. Non-finite numbers are refused. No crash found.
- `scripts/install.sh`: no sudo, and it refuses to run as root. It installs to `~/.local/bin` or a prefix with `install -m 0755`. No `curl | sh`, no PATH edits, only a hint.
- `ergon add` edits: Package.swift and `@main` edits go through swift-syntax with `literal()` for every string. A marked insertion is idempotent (existing tests). A hand-edited generated file is refused.

## Not reproduced, not counted

If a developer passes `WriteAlert.confirm` to `serveIfRequested` without `liveSocket`, the `mcp` process has no `NSApp`. WriteAlert reads `NSApp.orderedWindows` and would likely trap. Generated code never does this, and I did not build a repro. It is worth a guard (`NSApp == nil` returns deny).

## Merge note

F1 and F2 edit `Sources/ErgonMCP/WriteAlert.swift`. The main checkout has uncommitted work on the same file (standalone panel, `refusesFirstResponder`). Expect a small conflict. The new `arm()` should also enable Approve in the standalone panel path. The sanitizer lives in its own file, `PreviewText.swift`.
