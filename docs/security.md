# What Ergon protects, and what it does not

Read this before you expose a write. It says who can call your app's tools, what the approval prompt is worth, and what the receipt log holds. What Ergon stores and what leaves the Mac is on its own page: [privacy.md](privacy.md).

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
- The same tool and arguments within 10 minutes of a success is a `duplicate` and does not run again. `--exactly-once` makes that permanent; `--repeatable` turns it off. A write that takes no arguments ("move the window left") is repeatable from the start, because nothing in the call tells a retry from a new request; `--window` puts the rule back. Every call still asks for approval.
- If the app dies while a write is running, the log holds a pending entry with no ending. That call is then refused as `unresolved` instead of being run a second time. Ergon cannot know whether your code finished, so it fails closed.
- A write must either succeed or throw without having changed anything. Ergon cannot undo half a write.

## What the receipt log holds

Every call adds one line to a local JSON Lines file. Each line carries the hash of the line before it, so a removed or edited line in the middle is detected when the log is opened. An app can have several such files in its folder: `receipts.jsonl`, `receipts-<pid>.jsonl` for a process that started while another held the first, and `receipts-archive-<time>.jsonl` for a log set aside when it passed 4 MiB. The duplicate rules read all of them.

| Field | In the default log |
|---|---|
| Tool name, decision, outcome kind, time, duration | Plain text |
| Client name, as the client stated it | Plain text |
| Whether an approved write left an undo step, and the step's Edit menu name (one line, at most 80 characters) | Plain text |
| For an undo the person did: the id of the write taken back | Plain text |
| Arguments, result text, failure text | HMAC-SHA256 digest |
| Duplicate key | HMAC-SHA256 digest |

The HMAC key is 32 random bytes in `receipts.jsonl.key`, mode 0600, in the same folder. All of the app's logs use it. What this gives you:

- Someone with the log alone cannot test a guess of a short value such as an id or an amount.
- Someone with the log **and** the key file can. Both sit in the user's own folder, so this is the same boundary as the rest of the user's files.
- The chain detects edits. It does not stop someone who can write the file from truncating the end or replacing the whole log, and nothing is sent off the Mac. It is a local record, not proof for a third party.

`receiptContent: .full` stores arguments and results as text. Use it while developing, not for user data.

## Threat model, claim by claim

Who is assumed hostile: text a model reads (a page, a file, a message), a client that misbehaves or is broken, and another user of the Mac. Who is not defended against: a program that already runs as the user and sets out to attack the app. It can read the user's files, start your binary and write the receipt folder.

Each row is a claim and the test that holds it. `Suite.test` names a Swift Testing case under `Tests/` or `Tools/Tests/`; a test checks that every name on this page exists. Tests are headless: they inject the answer a person or the system would give, and say so below where that matters.

### The approval sheet

| Claim | Test |
|---|---|
| A write runs only after the app says yes. A client cannot approve its own call. | `MCPServerTests.writesRequireHostConsentAndRejectClientApproval` |
| Approve starts disabled, so a click or key already on its way cannot approve. | `PreviewTextTests.approveStartsDisabledSoAClickAlreadyInFlightCannotApprove` |
| Invisible and text-reordering characters in the preview are shown as escapes. | `PreviewTextTests.thePromptNeverRendersAReorderingCharacter` |
| The client's name is shown as its own claim and cannot pose as the prompt's text. | `PreviewTextTests.thePromptNamesTheClientAsAClaimAndCannotBeSpoofedByItsName` |
| Nobody answers: denied after the timeout, even if the app's own code never returns. | `WriteContractTests.aHostThatNeverAnswersIsDeniedAfterTheTimeout` |
| The client disconnects while the prompt is open: denied, never run. | `LiveSocketTests.droppedConnectionDuringApprovalDeniesAndNeverRuns` |
| One prompt at a time. A second write waits in line and is not shown until the first is decided, whoever sent it. | `WriteContractTests.aSecondWriteWhileOneWaitsIsNotShownUntilTheFirstIsDecided`, `PendingWritesTests.writesFromSeveralClientsWaitInLineAndAreAskedOneAtATimeInOrder` |
| Deny all denies the request on screen and every waiting one; none runs and each is receipted. | `PendingWritesTests.denyAllDeniesTheOneOnScreenAndEveryOneWaitingAndNoneRuns` |
| The line is bounded, and a client that leaves gives up its place without being shown. | `PendingWritesTests.theLineHasALimitAndARequestPastItIsToldToComeBack`, `PendingWritesTests.aClientThatLeavesWhileWaitingGivesUpItsPlaceAndIsNeverShown` |
| The same write waiting twice runs once. | `PendingWritesTests.theSameWriteWaitingTwiceRunsOnce` |
| A process with no app running (plain `<App> mcp`) denies every write. | `PreviewTextTests.withNoApplicationTheWriteIsDeniedWithoutTouchingNSApp` |
| A closed app serves reads and refuses writes with `app_not_running`. | `LiveSocketTests.closedAppServesReadsAndRefusesWritesWithAClearMessage` |

Not guaranteed: that the user read the sheet, that your preview text describes what your code does, or that the click came from a person. A program with Accessibility permission can press Approve. The on-screen sheet itself is covered only by `WriteAlertTests`, which run with `ERGON_UI_TESTS=1`, and by `scripts/live-write-check.sh`, which needs a person.

### Pinning a write to what the user saw

| Claim | Test |
|---|---|
| The selection moved after the request was shown: nothing is written. | `ContextPinningTests.aSelectionMovedAfterTheRequestWasShownWritesNothing` |
| The text was edited after the request was shown: nothing is written. | `ContextPinningTests.anEditAfterTheRequestWasShownWritesNothing` |
| The document was closed, or another document or window came to the front: nothing is written. | `ContextPinningTests.aClosedDocumentWritesNothing`, `ContextPinningTests.anotherDocumentInFrontWritesNothing`, `ContextPinningTests.anotherWindowInFrontWritesNothing` |
| A handler that forgets to verify is still refused. | `ContextPinningTests.aHandlerThatNeverVerifiesIsStillRefused` |
| A change between the last check and the write still writes nothing. | `ContextPinningTests.aChangeAfterTheLastRuntimeCheckStillWritesNothing` |
| The app's own check runs again after Approve; a failure then is `context_changed`. | `WriteContractTests.stateThatChangesWhileTheUserDecidesIsContextChanged` |

Not guaranteed: state your app does not put in the token. Pinning covers the document, the selection and the text version of the object the write acts on. Reads are not pinned (`ContextPinningTests.aReadIsNotPinned`).

### Strong writes (`--strong`)

| Claim | Test |
|---|---|
| A strong write runs only when the sheet and the device owner check both say yes. | `DeviceOwnerApprovalTests.aStrongWriteRunsOnlyWhenTheHostAndTheOwnerBothSayYes` |
| The owner is not asked when the sheet was denied, or for a tool that does not need it. | `DeviceOwnerApprovalTests.theOwnerIsNotAskedWhenTheHostDeniesOrTheToolDoesNotNeedIt` |
| A failed owner check has its own code, `strong_auth_failed`, and nothing runs. | `WriteContractTests.aDenialAndAFailedOwnerCheckHaveTheirOwnCodes` |

Not guaranteed: anything against someone who knows the account password. Not covered by an automated test: the system's Touch ID prompt itself. Tests inject its answer; the real prompt is part of the live check a person runs.

### Running once

| Claim | Test |
|---|---|
| The same call inside the window is a `duplicate`; after the window it can run again. | `DuplicateWindowTests.theSameWriteRunsAgainAfterTheWindow` |
| An `exactlyOnce` write never runs twice, and ignores a client key. | `DuplicateWindowTests.anExactlyOnceWriteNeverRunsTwice`, `WriteContractTests.anExactlyOnceToolIgnoresTheClientKey` |
| Two approvals of the same call that race run it once. | `DuplicateWindowTests.aRaceInsideTheWindowStillRunsOnce` |
| A client key makes one operation out of retries. | `WriteContractTests.aClientKeyMakesOneOperationOutOfRetriesAndTwoOutOfTwoKeys` |
| A finished write is not run again after the app restarts. | `MCPServerTests.completedWriteIsNotReplayedAfterReopeningTheLog` |
| The same holds when the app's receipts are split over several files, and for two processes open at once. | `SplitLogTests.aWriteDoneUnderAnotherLogFileIsStillADuplicateAfterARelaunch`, `SplitLogTests.twoProcessesOpenAtOnceSeeEachOthersWrites` |
| A write interrupted before its ending was recorded is refused as `unresolved`, not repeated. | `ActionRuntimeTests.anInterruptedWriteIsNotOfferedAgain` |
| A log the app cannot trust stops writes and leaves reads. | `SplitLogTests.aDamagedLogFileOfTheAppStopsWritesAndLeavesReads` |

Not guaranteed: anything once the receipt folder is deleted, because the folder is the memory. The same intent sent with different arguments is a different write. A handler that changes something and then throws has broken the contract; Ergon cannot undo it.

### Receipts

| Claim | Test |
|---|---|
| The default log holds no argument, result or failure text. | `ReceiptContentTests.digestReceiptsNeverHoldTheUsersData` |
| A guessed short value cannot be matched against the log without the key. | `KeyedDigestTests.aGuessedShortValueDoesNotMatchAnythingInTheLog` |
| The key, the log and its head are readable only by the user; a key file that is a link, or someone else's, is refused. | `KeyedDigestTests.theKeyFileIsPrivateAndStableAcrossOpens`, `KeyedDigestTests.aKeyFileThatIsNotAPrivateRegularFileIsRefused`, `ReceiptPermissionTests.theLogAndItsHeadAreReadableOnlyByTheUser` |
| An approved write that ran says whether it can be undone; a denied or failed one says nothing, and the fields are inside the hash. | `ReceiptUndoTests.anApprovedWriteThatRanSaysWhetherItCanBeUndone`, `ReceiptUndoTests.theUndoFieldsAreSealedIntoTheChain` |
| An undo the person does asks nobody, writes one line linked to the write, and does not free the same call to run again. | `ReceiptUndoTests.anUndoThePersonDoesIsOneLineLinkedToTheWriteAndAsksNobody` |
| Every receipt names the client that called, as the client stated it. | `WriteContractTests.everyReceiptNamesTheClientThatCalled`, `ProtocolVersionsTests.aModernClientIsNamedFromItsRequestInThePromptAndTheReceipt` |
| `ergon log` never prints arguments or results. | `ReceiptLogTests.outputNeverHoldsArgumentsOrResults` |
| A changed byte or a deleted line is reported at that line, and the lines before it are kept. | `ReceiptLogTests.aChangedByteOrDeletedLineBreaksTheChainThereAndKeepsTheLinesBefore` |
| Lines in another order, a repeated line and a line from another log are reported. | `TamperTests.linesInAnotherOrderAreCaughtAtTheFirstMovedLine`, `TamperTests.aRepeatedLineIsCaught`, `TamperTests.aLineFromAnotherLogIsCaught` |
| A removed ending is reported while the head file is there, also when the cut is inside the last line. | `TamperTests.removedEndingsAreCaughtWhileTheHeadIsThere` |
| A half line left by a crash is ignored, not called tampering. | `ReceiptLogTests.anUnfinishedLastLineIsIgnored` |
| A file that is not a log is reported, not a crash. | `TamperTests.aLogThatIsNotALogIsReportedNotThrown` |
| Damage in an archived log fails the report and names the file. | `TamperTests.damageInAnArchivedLogFailsTheWholeReportAndNamesTheFile` |
| A log over 4 MiB is set aside at the next start, nothing is deleted, and its writes still count. | `ReceiptRotationTests.aLargeLogIsSetAsideAtOpenAndItsWritesStillCount` |
| An export verifies from the file alone, and making it changes nothing in the receipt folder. | `ExportTests.anExportVerifiesOnItsOwnAndTheLogFolderIsOnlyRead` |
| A changed receipt in an export is caught, also when its digest is fixed. | `ExportTests.aChangedReceiptIsCaughtEvenWhenItsDigestIsFixed` |
| Removed receipts, a removed log, a removed or changed head, and changed labels are caught. | `ExportTests.removedReceiptsARemovedLogAndChangedLabelsAreCaught` |
| A log that was already broken exports as broken. | `ExportTests.aLogThatWasAlreadyBrokenIsExportedAndReportedBroken` |
| The signing key is made once, readable only by the user, never in the export, and never replaced when damaged. | `ExportTests.theKeyIsMadeOnceKeptPrivateAndNeverReplaced` |
| An export signed again with another key passes on its own and fails against the fingerprint. | `ExportTests.aFileSignedAgainByAnotherKeyIsCaughtOnlyWithTheFingerprint` |

#### Exporting receipts for someone else

```
ergon log Timesheet --export timesheet-receipts.json
ergon log verify timesheet-receipts.json --key "5978 643c c98c 3cb9 8ff9 5a79 b50f 9f94"
```

The export is one JSON file with every receipt line of every log of the app, byte for byte, and an Ed25519 signature. `verify` runs on any Mac with `ergon` and needs nothing but the file. It checks the signature, each log's digest, and every hash chain again, and exits 1 when anything fails.

What a passing check shows, and what it does not:

| Shown | Not shown |
|---|---|
| The file is what the holder of the key exported; no receipt was changed, removed or added afterwards. | Whose key it is. The file carries its own public key, so a changed file signed with a new key passes without `--key`. Send the fingerprint (`ergon log --export-key`) another way than with the file. |
| Each log in it is one whole chain that agrees with its head. | That the log was honest before the export. A person who can write the receipt folder can rebuild a chain, as `TamperTests.aPersonWhoRedoesTheHashesIsNotCaught` records. |

The key is a file readable only by the user, `~/Library/Application Support/Ergon/export-key` or `$ERGON_EXPORT_KEY`. It is not in the Keychain and not tied to a person or a device, so it is as safe as the user's account. The export holds the receipts as the app stored them: digests by default, the arguments and results themselves if the app set `receiptContent: .full`. An export is always the whole log; the filters of `ergon log` do not apply.

Not guaranteed, and tested as such in `TamperTests.aPersonWhoRedoesTheHashesIsNotCaught`: the chain is plain SHA-256 and its head sits next to the log. Someone who can write the folder can add a receipt with a correct hash, remove the ending together with the head, or write the whole log again. The log shows damage and careless edits. It is not evidence against the user, or against a program running as the user.

Size: a receipt is about 0.5 KB. Nothing is deleted automatically; `receipts-archive-<time>.jsonl` files are yours to keep or remove. Removing one forgets the writes in it, so an `exactlyOnce` write recorded there could run again.

### The access switches

| Claim | Test |
|---|---|
| With access off, every tool is hidden and nothing runs, also on a server that is already running. | `AccessGateTests.turningAccessOffHidesEveryToolAndRunsNothingOnALiveServer` |
| One tool turned off is hidden and refused; the others still run. | `AccessGateTests.oneActionTurnedOffIsHiddenAndRefusedWhileTheOthersStillRun` |
| Settings that cannot be read turn everything off. | `AccessGateTests.settingsThatCannotBeReadTurnEverythingOff` |
| The about resource follows the same switches. | `AboutResourceTests.theTextFollowsTheUsersSwitchesAndTheAppBeingClosed` |

| Paused, every call is refused with a reason, also by another process of the app, and nothing runs. | `CallLimitTests.pausingRefusesEveryCallWithAReasonUntilResumed`, `CallLimitTests.aPauseHoldsForAnotherProcessOfTheAppAndAcrossARestart` |

Not guaranteed: the switches and the pause are files in the user's own folder. They express what the user wants. A program running as the user can change them.

### The socket and the protocol

| Claim | Test |
|---|---|
| A peer with another user id is dropped. The test injects the peer's id; it does not log in a second user. | `LiveSocketTests.peersFromAnotherUserAreDropped` |
| The socket is named for the app's executable, so another copy of an app with the same name (a debug build, a scratch copy) does not answer for it, and its relay names the copy that is running. | `LiveSocketNameTests.theNameHoldsAKeyOfTheExecutable`, `LiveSocketNameTests.aRunningCopyIsFoundAndSaysWhereItIs`, `LiveFixtureBuildTests.aReadsOnlyAppAnswersFromTheRunningAppOrNotAtAll` |
| The socket folder must be the user's own, not a link, and closed to others; a name cannot leave it. | `SocketDirectoryTests.aSymlinkedDirectoryIsRefused`, `SocketDirectoryTests.aDirectoryOthersCanEnterIsRefused`, `SocketDirectoryTests.aNameCannotLeaveTheDirectory` |
| A tool marked as needing the running app never runs in the `mcp` process: not while the app is closed, not under `ERGON_LOCAL=1`, and not from an entry that has no live server. | `RunningAppOnlyTests.aReadThatNeedsTheAppIsRefusedWhileTheAppIsClosedAndNeverRuns`, `LiveFixtureBuildTests.anEntryWithoutALiveServerRefusesAToolThatNeedsTheApp` |
| Only the tools the developer selected exist, and a read is never a write. | `MCPServerTests.onlyExplicitReadsCanBePublished`, `ActionRuntimeTests.aRunningServerRefusesActionsItDidNotExpose` |
| The published schema is the enforced one; a rejected write is never shown for approval. | `InputPolicyTests.advertisedSchemaIsTheEnforcedSchema`, `InputPolicyTests.aRejectedWriteIsNeverOfferedAndARecheckStopsAnApprovedOne` |
| Ten thousand damaged requests never crash the server or run a write. | `MalformedInputTests.tenThousandDamagedRequestsNeverBreakTheServerOrRunAWrite` |
| A client that sends without reading is held back, not buffered without limit. | `LiveSocketRobustnessTests.aClientThatSendsWithoutReadingIsHeldBackNotBuffered` |
| A line that never ends is cut off and other clients are still served. | `LiveSocketRobustnessTests.aLineThatNeverEndsIsCutOffAndOthersAreServed` |
| A client that leaves at any point, also by resetting the connection, frees its slot and does not end the app. | `LiveSocketRobustnessTests.aClientThatLeavesMidRequestOrMidAnswerFreesItsSlot` |
| A line over 8 MiB on standard input is dropped as it arrives, refused once, and the next line is served. | `EntryPathTests.aLineOverTheLimitIsRefusedAndTheNextOneIsServed`, `BoundedLineReaderTests.aLongLineIsDroppedAsItArrivesAndReportedOnce` |
| Lines no honest client sends (wrong types in `_meta`, deep nesting, huge numbers, batches) get an answer and run nothing. | `HostileClientTests.linesNoHonestClientSendsGetAnAnswerAndRunNothing` |
| A flood of writes while a prompt is open leaves one prompt, a bounded queue and nothing stuck; a client that leaves with its write on screen frees the prompt. | `HostileClientTests.aFloodWhileAnApprovalIsOpenLeavesOnePromptAndNoneStuck`, `HostileClientTests.aPeerThatLeavesWithItsWriteOnScreenDoesNotLeaveThePromptOrTheLineStuck` |
| Clients past the limit are refused with a reason. | `LiveSocketRobustnessTests.clientsPastTheLimitAreRefusedAndASlotFreedIsUsable` |
| A burst of calls is cut off with `rate_limited` and a wait time; a refused call does not run. | `CallLimitTests.aBurstOfReadsIsCutOffAndRefillsWithTime` |
| A write over the limit never reaches the user, and denied writes count. | `CallLimitTests.writesHaveTheirOwnSmallerAllowanceAndARefusedOneNeverAsksTheUser` |
| A client that reconnects for a new allowance runs into the app's total. | `CallLimitTests.eachClientHasItsOwnAllowanceAndReconnectingDoesNotResetTheAppsTotal` |

Not guaranteed: more than a slowdown for a program running as the user. It can connect, fill the client slots and use the app's whole call allowance, which makes other clients wait; there is no idle timeout. The limits are counted per process, so a client's own `<App> mcp` process has its own.

`ERGON_SOCKET_DIR` moves the socket folder. It is for tests, so a test run cannot meet an app of the same name that is open on the machine. The folder checks above apply to it unchanged. The app and its `mcp` relay must both have it: with only one of them set, the relay finds no server, says on stderr which folder it looked in, and serves as if the app were closed.

### `ergon add`

| Claim | Test |
|---|---|
| A function whose own body shows a write is refused as a read until the developer accepts it. | `PolicyGeneratorTests.aReadThatWritesAFileIsRefusedUntilTheDeveloperAcceptsIt` |
| A new side effect in an accepted read is flagged and refused again. | `PolicyGeneratorTests.aNewSideEffectInAnAcceptedReadIsFlaggedAndRefusedAgain` |
| `ergon doctor` names such a read. | `DoctorTests.namesAReadWhoseFunctionChangesSomething` |

Not guaranteed: the scan reads one function body and follows no calls.

### Not yet shown by a person

The path with a real sheet, a real click and a real Touch ID prompt is scripted in `scripts/live-write-check.sh`. It needs someone at the Mac for about three minutes. Until it has been run, the rows above rest on tests that inject those answers.

## Review findings and their status

Each part of Ergon that takes input from a client, an app, a config file or a model was read by someone whose job was to break it. This is the record. "Fixed" means the named test fails without the fix. "Fixed on its branch" means the fix exists but is not in this tree yet, so no test here pins it. "Open" means not fixed. Last updated 2026-12-19.

### The server, the runtime and the receipt log

| Finding | Severity | Status | Test |
|---|---|---|---|
| Over stdio a main actor tool body ran off the main thread. | High | Fixed | `EntryPathTests.overStdioAMainActorBodyRunsOnTheMainThread` |
| What the app printed was mixed into the protocol stream. | High | Fixed | `EntryPathTests.whatTheAppPrintsStaysOutOfTheProtocolStream` |
| Two processes writing one log file overwrote each other. | High | Fixed | `OneWriterTests.aSecondWriterOfTheSameFileIsRefused` |
| `ergon log --export` wrote a copy any user of the Mac could read. | Medium | Fixed | `ExportTests.theExportIsReadableOnlyByTheUser` |
| A link named like a log file was read into `ergon log` and into an export. | Medium | Fixed | `ExportTests.aLinkNamedLikeALogIsNotRead` |
| A prompt that timed out was recorded like a denial by the person. | Low | Fixed | `WriteContractTests.aPromptWhoseOwnTimerEndsIsExpiredNotDenied` |
| One endless line on standard input grew the process without limit. | Low | Fixed | `EntryPathTests.aLineOverTheLimitIsRefusedAndTheNextOneIsServed` |
| Hostile or broken client: malformed JSON-RPC, deep nesting, wrong types, a flood during an approval. | n/a | No fault found | `HostileClientTests`, `MalformedInputTests` |

### The remote model path (`Ergon` library, only when the host app opts in)

| Finding | Severity | Status | Test |
|---|---|---|---|
| A service descriptor could use plain HTTP. | High | Fixed | `CredentialBindingTests.aDescriptorOverPlainHTTPIsRefused` |
| A loaded descriptor could send a stored secret to another host. | High | Fixed | `CredentialBindingTests.aLoadedDescriptorGetsASecretOnlyForTheHostItWasStoredFor`, `CredentialBindingTests.theAnthropicKeyGoesOnlyToAnthropicWhateverTheStoreSays` |
| Results of reads that ran with nobody asked were sent to the remote model with no consent step. | Medium | Fixed: withheld unless the host allows sharing | `BackendTests.aToolResultIsNotSentToTheRemoteModelUnlessSharingIsAllowed` |

### The catalog (`ergon catalog`)

| Finding | Severity | Status | Test |
|---|---|---|---|
| A paused or narrower grant for a client was skipped when a longer client name also matched. | High | Fixed | `CatalogReviewFindings.aPausedClientGrantHoldsWhenALongerKeyAlsoMatchesTheClient` |
| An allow list that could not be read was treated as empty and written over. | High | Fixed | `CatalogReviewFindings.anAllowlistThatCannotBeReadIsNotWrittenOver` |
| An app's tool description could add lines to the page the catalog writes in its own voice. | Medium | Fixed | `CatalogReviewFindings.anAppDescriptionCannotAddLinesToTheAboutPage` |
| Accepting an app's new command widened its grants to every read for every client. | Medium | Fixed | `CatalogReviewFindings.acceptingANewCommandKeepsEveryGrantsShape` |
| A printed entry was accepted without checking it runs the binary that printed it. | Medium | Fixed | `CatalogReviewFindings.aPrintedEntryMustRunTheBinaryThatPrintedIt` |
| The fix for a damaged entry could name another file. | Low | Fixed | `CatalogReviewFindings.aDamagedEntrysFixRemovesThatFileAndNoOther` |
| Client duplicate keys and the client's name did not reach the app through the catalog. | Medium | Fixed | `ServerTests.aClientKeyReachesTheAppAndNothingElseDoes` |
| A call is checked against the grants once, then forwarded after the app has started (up to 60 s); a pause in between is not seen. | Low | Open | none |

### Client config files (`ergon connect`, `ergon doctor`)

| Finding | Severity | Status | Test |
|---|---|---|---|
| Removing a Codex entry left its subtables behind. | High | Fixed | `ConnectReviewFindings.removingACodexEntryTakesItsSubtablesToo` |
| Updating a JSON entry dropped its other keys, such as `env`. | High | Fixed | `ConnectReviewFindings.updatingAJSONEntryKeepsItsOtherKeys` |
| An entry Ergon did not write could be replaced or removed. | High | Fixed | `ConnectReviewFindings.anEntryErgonDidNotWriteIsNeverReplacedOrRemoved` |
| The diff of a very long file used memory by the square of its length. | Low | Fixed | `ConnectReviewFindings.aDiffOfAVeryLongFileStaysSmall` |
| `doctor --fix --binary` with a relative path; `remove --all` not re-checking files changed while it waited for the answer. | Low | Open, not re-checked | none |

### Descriptions (`ergon scan`, `ergon describe`)

| Finding | Severity | Status | Test |
|---|---|---|---|
| Descriptions taken from doc comments kept invisible characters and went to every client. | Medium | Fixed | `ScanReviewFindings.aDescriptionFromADocCommentHasNoInvisibleCharacters`, `ScanReviewFindings.inputNotesAndProposalsHaveNoInvisibleCharacters` |
| A default argument that looks like a secret was published in the description. | Medium | Fixed | `ScanReviewFindings.aSecretLookingDefaultIsNotPublished` |
| `ergon describe --with` sends source text to a model the developer names. What is sent and what is held back is in [privacy.md](privacy.md). | n/a | By design, documented | see privacy.md |

### Facades (`ergon facade`)

| Finding | Severity | Status | Test |
|---|---|---|---|
| A facade that reaches its object through `let source = Holder.shared` hid the calls from the effect scan, so a function that deletes files could be added as a read. | High | Fixed on its branch | `FacadeReviewTests` there |
| `--read` over a link handler or a notification. | Medium | Fixed on its branch | `FacadeReviewTests` there |
| A model-written facade added in one step. | Medium | Fixed on its branch: a draft is never added by the same command | `DescribeTests` there |
| Hand-written forms the scan still does not follow: a typed local (`let source: Library = .shared`), a helper that returns the object, a tuple pattern, a variable assigned later, a ternary. | Medium | Open | none |

### Live verification (`ergon verify --live`)

| Finding | Severity | Status | Test |
|---|---|---|---|
| It cannot approve or trigger a write, and passes only an allow list of environment variables to the client. | n/a | No fault found | n/a |
| A read with an open effect finding was still run in the open app; the finding was only a warning. | Medium | Fixed on its branch | there |
| Smaller: no check that the answering process is the app's binary, control characters in printed errors, receipts of live reads not kept apart. | Low | Fixed on its branch, except tagging calls made through Codex | there |

### Xcode build arguments (`ergon.json` `target.xcodebuildArguments`)

| Finding | Severity | Status | Test |
|---|---|---|---|
| The check that an argument is one bare word counted characters, so a combining character followed by `;` passed and the argument reached `/bin/sh -c`. A cloned repository's `ergon.json` could run a command at build time. | Medium | Open, with its owner | none |
| Committed `-skipPackagePluginValidation` and `-skipMacroValidation` are passed on without a word, turning off Xcode's own trust prompts. | Medium | Open, with its owner | none |
| No allow list of arguments, unchecked `configuration` and `product` in the path of the binary that is run, leftover stub files. | Low | Open, with its owner | none |

Until the Xcode rows are fixed: read `ergon.json` before running `ergon` in a repository you did not write, as you would read its build scripts.

## What Ergon does not do

- No network listener. Transport is stdio and a per-user Unix socket.
- No approval bypass for tests. `ergon verify --writes` checks the contract without running a write; `--live` needs a person at the prompt.
- No sandboxing of your handlers. A read can still do anything your code does. Review each one. `ergon add --read` refuses a function whose own body shows a write until you pass `--accept-effect`, but it follows no calls, so a write inside a helper is not seen.
