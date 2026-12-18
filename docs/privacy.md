# What Ergon stores and what leaves the Mac

Short answer: Ergon has no server, no account, no telemetry, no crash reports and no update check. What goes into your app, and the `ergon` command line tool, contain no code that opens a network connection. A tool's result goes to the AI client the person connected, and that is the only place it goes.

This page lists every file Ergon writes and every case where data leaves the process. Each claim names the test that holds it, like [the threat model](security.md).

## The short table

| Part | Opens a network connection? | Checked by |
|---|---|---|
| The runtime, the MCP server, the settings pane, the client types (what ships inside your app) | Never | `PrivacyDocTests.whatShipsInsideAnAppHasNoNetworkCode` |
| The `ergon` command line tool and Ergon Bar | Never, except `ergon describe` (below) | `PrivacyDocTests.theCommandLineToolHasNoNetworkCodeOutsideDescribe` |
| The `Ergon` library's remote model backend and HTTP service tools | Only when your app's code creates them | `PrivacyDocTests.networkCodeLivesOnlyWhereThePageSaysItDoes` |

The first two rows are a scan of the source for every API and program that can open a connection. It fails the build the day one appears.

## Where a tool's result goes

A client (Claude, Codex, Cursor, another program) starts `<App> mcp` or `ergon catalog mcp` on the same Mac and talks to it over pipes. Your tool's result is written to that pipe. Ergon sends it nowhere else.

What the client does with the result is the client's business: a hosted AI client sends it to its model. That is why reads are worth thinking about before you expose them, and why the person can turn AI access off for the app or for one action.

| Claim | Test |
|---|---|
| The running app accepts only peers with the same user id. | `LiveSocketTests.peersFromAnotherUserAreDropped` |
| Access turned off in the app's settings hides every tool and runs nothing. | `AccessGateTests.turningAccessOffHidesEveryToolAndRunsNothingOnALiveServer` |
| A pause holds for every process of the app and across a restart. | `CallLimitTests.aPauseHoldsForAnotherProcessOfTheAppAndAcrossARestart` |
| Through the catalog, a new app is reachable by no client until the person allows it. | `StoreTests.newAppsAreDeniedUntilAllowed` |
| What your app prints goes to standard error, never into the protocol stream. | `EntryPathTests.whatTheAppPrintsStaysOutOfTheProtocolStream` |

## What Ergon writes to disk

Everything is under the user's home folder, or the app's container when the app is sandboxed. Nothing is written outside it.

| File | Where | Holds | Who can read it |
|---|---|---|---|
| `receipts.jsonl`, `receipts-*.jsonl` | `~/Library/Application Support/<App>/Ergon/` | One line per call: time, tool name, client name, decision, outcome, and keyed digests of the arguments and the result | The user (0600) |
| `<log>.key` | beside each log | The 32 byte key for those digests | The user (0600) |
| `<log>.head`, lock files | beside each log | A count and a hash; nothing | The user |
| `access.json` | same folder | AI access on or off, and the actions turned off | The user |
| `paused` | same folder | Empty. Its presence is the pause | The user |
| Catalog entries and `allowed.json` | `~/Library/Application Support/Ergon/Catalog/` | Each app's path and tool names; which client may use which tool | The user (folder 0700) |
| `export-key` | `~/Library/Application Support/Ergon/` | The private key `ergon log --export` signs with. Made on first export | The user (0600) |
| A file you name with `ergon log --export` | where you say | A full copy of the receipt lines, signed | The user (0600) until you send it |
| The live socket | `$TMPDIR/ergon-<uid>/` | Nothing at rest | The user (folder 0700) |
| A first-run flag | the app's own preferences | That the explainer was shown | The app |
| The AI client's config file and a backup beside it | wherever that client keeps it | The one entry `ergon connect` adds | As the file was |

| Claim | Test |
|---|---|
| By default a receipt holds digests, not the person's data. | `ReceiptContentTests.digestReceiptsNeverHoldTheUsersData` |
| The digests are keyed, so a guessed short value cannot be confirmed from the log. | `KeyedDigestTests.aGuessedShortValueDoesNotMatchAnythingInTheLog` |
| The key file is private. | `KeyedDigestTests.theKeyFileIsPrivateAndStableAcrossOpens` |
| The log and its head are readable only by the user, even in a folder others can list. | `ReceiptPermissionTests.theLogAndItsHeadAreReadableOnlyByTheUser` |
| One process writes one log; a second is refused. | `OneWriterTests.aSecondWriterOfTheSameFileIsRefused` |
| An export is readable only by the user. | `ExportTests.theExportIsReadableOnlyByTheUser` |
| A link left in the receipts folder does not pull another file into a report or an export. | `ExportTests.aLinkNamedLikeALogIsNotRead` |
| A damaged allowlist allows nothing. | `StoreTests.aDamagedAllowlistAllowsNothing` |
| `ergon connect` backs up the client's file and keeps its mode. | `ConnectorTests.backsUpTheOldFileAndKeepsItsMode` |
| The explainer is shown once per app. | `FirstRunTests.theExplainerIsDueOnceForEachApp` |

Two things to know:

- `receiptContent: .full` is a choice you can make for your app. The log then holds arguments and results in plain text (`ReceiptContentTests.fullReceiptsKeepPlainText`). The default for an app served over MCP is digests.
- Tool names, client names, decisions and times are always plain text. Someone who can read the log sees what was called and when, not with what.

Nothing is deleted on its own. To remove what Ergon stored for an app, delete its `Ergon` folder. `ergon remove --all` takes Ergon out of a project and `ergon connect <client> --remove` takes the entry out of a client.

## When something does leave the Mac

### Building

`swift build` and Xcode download the Ergon package and swift-syntax from GitHub, like any dependency. `ergon init`, `ergon build` and `ergon upgrade` run those builds. No source of yours is sent.

### `ergon verify`

`ergon verify` starts your app's MCP server and, for the client check, a copy of Codex in a throwaway home folder. That copy is configured with a model provider at `127.0.0.1:1`, which nothing listens on, and with updates, analytics, plugins and its shell turned off. No model is called and nothing leaves.

| Claim | Test |
|---|---|
| The Codex used for verification cannot reach a model or its host. | `ConfigTests.isolatesTheModelAndHost` |
| The server under test gets only the environment variables the caller names. | `ConfigTests.theServerGetsOnlyTheVariablesTheCallerNames` |

### `ergon describe`

`ergon describe` is the one command that calls a model: it sends a function's declaration and nearby source to draft a tool description. It runs only when you type it. Its module is the only part of the command line tool allowed to hold network code (the scan above). The details of what it sends and shows are in the command's own help.

### The `Ergon` library: a remote model and HTTP services

This is separate from MCP. If your app uses the `Ergon` library's `Router` to answer requests itself, the on-device model is the default and nothing leaves. Two things your code can add do reach the network:

**A remote model** (`AnthropicBackend`). When your app creates one, the person's request, your instructions and the tool list go to that model. What a tool returned does not, unless you say so: the default keeps every result on the device, `.ask` calls your consent step for each one, and `.always` is for an app whose user has agreed to it.

| Claim | Test |
|---|---|
| A tool result is not sent unless sharing is allowed. | `BackendTests.aToolResultIsNotSentToTheRemoteModelUnlessSharingIsAllowed` |
| The consent step sees the result and decides. | `BackendTests.theConsentStepSeesTheResultAndDecides` |
| An error, which can quote the data that caused it, passes the same step. | `BackendTests.aToolErrorIsNotSentRawEither` |

**HTTP services** (`ServiceDescriptor`). A service described in JSON becomes tools that call it. The arguments the model wrote go to that service. A stored secret goes only as a header, only over HTTPS, and only to the host you stored it for.

| Claim | Test |
|---|---|
| A descriptor over plain HTTP is refused. | `CredentialBindingTests.aDescriptorOverPlainHTTPIsRefused` |
| A descriptor read from JSON gets a secret only for the host it was stored for. | `CredentialBindingTests.aLoadedDescriptorGetsASecretOnlyForTheHostItWasStoredFor` |
| The Anthropic key goes only to Anthropic, whatever a descriptor or a store says. | `CredentialBindingTests.theAnthropicKeyGoesOnlyToAnthropicWhateverTheStoreSays` |
| A secret is a header and never part of the URL. | `RemoteTests.credentialsBecomeAHeaderAndNothingElse` |

API keys your app saves with `KeychainCredentials` are in the Keychain, not synced to iCloud. They are part of an encrypted backup of the Mac.

The sample tools in `ErgonTools` are examples, not part of an MCP integration. The weather tool sends the device's coordinates to open-meteo.com, the GitHub tool sends the search text to api.github.com, and the Maps tools use MapKit. They run only in an app that adds them.

## What Ergon cannot promise

- What an AI client does with a result after it receives it.
- That a program already running as the user cannot read the same files. The files are private to the user, not to one app, unless the app is sandboxed.
- That a tool you wrote does not reach the network itself. `ergon scan` flags the common calls, and the choice stays yours.
