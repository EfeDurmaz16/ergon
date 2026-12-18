# What Ergon protects, and what it does not

Read this before you expose a write. It says who can call your app's tools, what the approval prompt is worth, and what the receipt log holds.

## Short version

| Threat | Protected? | By what |
|---|---|---|
| A model talked into a write by text it read (a web page, a file, an email) | Yes | The write waits for Approve or Deny in your app. Deny is the default. |
| The same write sent twice by a retrying client | Yes | Duplicate rules: a 10 minute window, `exactlyOnce`, or a client key. |
| Another user on the same Mac | Yes | Socket and log folders are mode 0700 and owned by the user; the peer's user id is checked on both ends. |
| Someone who reads only the receipt log | Mostly | Arguments and results are keyed digests. Tool names, decisions, times and client names are plain text. |
| A program already running as the user that calls reads | No | By design. See below. |
| A program with Accessibility permission that presses Approve | No, unless the write is `--strong` | Touch ID or the password cannot be pressed through Accessibility. |
| A client that lies about its name | No | The name in the prompt and the log is the client's own claim. |

## Who can call your tools

`<App> mcp` is a normal program. Anything that runs as the user can start it, and anything that runs as the user can connect to the running app's socket. Ergon checks that the peer has the same user id. It does not check which program the peer is, because that check adds little: any local program can launch your app's own binary as `mcp`.

So treat every exposed **read** as readable by every program the user runs, with no prompt. Expose a read only if that is acceptable for its data. The user can turn AI access, or single tools, off in the app's settings; a call then fails with the code `access_off`.

## What the approval prompt is worth

The prompt answers one question: did a person at this Mac agree to this exact call? It shows the tool, your preview text and the client's stated name. Its buttons stay disabled for a moment after it appears, so a keystroke already on its way cannot approve it.

It stops a model that was fooled by injected text, because the model cannot press the button. It does not stop code that controls the Mac. A program with Accessibility permission, such as an agent with computer use, can press Approve. That program may be the same agent that asked for the write.

For writes where that matters, add strong approval:

```bash
ergon add '<id>' --write --strong
```

After Approve, the system asks for Touch ID or the account password. Accessibility cannot answer that. It is off by default because it is slower for the user; turn it on for anything you would not want an automated click to do: deleting data, sending something, spending money.

## What "runs once" means

- A write runs once per approved call. A prompt nobody answers for 300 seconds is denied. A client that disconnects while the prompt is open gets a denial.
- The same tool and arguments within 10 minutes of a success is a `duplicate` and does not run again. `--exactly-once` makes that permanent; `--repeatable` turns it off.
- If the app dies while a write is running, the log holds a pending entry with no ending. That call is then refused as `unresolved` instead of being run a second time. Ergon cannot know whether your code finished, so it fails closed.
- A write must either succeed or throw without having changed anything. Ergon cannot undo half a write.

## What the receipt log holds

Every call adds one line to a local JSON Lines file. Each line carries the hash of the line before it, so a removed or edited line in the middle is detected when the log is opened.

| Field | In the default log |
|---|---|
| Tool name, decision, outcome kind, time, duration | Plain text |
| Client name, as the client stated it | Plain text |
| Arguments, result text, failure text | HMAC-SHA256 digest |
| Duplicate key | HMAC-SHA256 digest |

The HMAC key is 32 random bytes in `<log>.key`, mode 0600, next to the log. What this gives you:

- Someone with the log alone cannot test a guess of a short value such as an id or an amount.
- Someone with the log **and** the key file can. Both sit in the user's own folder, so this is the same boundary as the rest of the user's files.
- The chain detects edits. It does not stop someone who can write the file from truncating the end or replacing the whole log, and nothing is sent off the Mac. It is a local record, not proof for a third party.

`receiptContent: .full` stores arguments and results as text. Use it while developing, not for user data.

## What Ergon does not do

- No network listener. Transport is stdio and a per-user Unix socket.
- No approval bypass for tests. `ergon verify --writes` checks the contract without running a write; `--live` needs a person at the prompt.
- No sandboxing of your handlers. A read can still do anything your code does. Review each one. `ergon add --read` refuses a function whose own body shows a write until you pass `--accept-effect`, but it follows no calls, so a write inside a helper is not seen.
