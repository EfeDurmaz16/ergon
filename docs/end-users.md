# For the person using the app

This page is for someone who uses a Mac app that was built with Ergon. It says what an AI app can do in your app, what you see, and what you control. App developers can link to it or copy from it.

## The short version

- An AI app such as Codex, Claude Desktop, Claude Code or Cursor can use your app only after the app was added to it on this Mac.
- It can only use the actions the developer chose to share. It cannot click around your app or read anything else.
- An action that only reads runs without asking. An action that changes your data asks you first, in your app, every time.
- You can turn everything off, or one action off, in the app's settings. It takes effect at once.
- Everything stays on your Mac. Ergon sends nothing to a server of its own. What the AI app does with an answer is up to that AI app.

## The first time

An app may show a short note the first time you open it after it gained this feature. It says that AI apps can work with the app, that nothing is connected until you add the app to an AI app, and that anything that changes your data asks you first. It appears once. Everything it mentions can be changed later in the app's settings.

## On macOS 13

The settings pane described below needs macOS 14. On macOS 13 the app shows a short note in its place. AI apps can still reach the app only if you added it to them, a change still asks you first, and you turn it off by removing the app from the AI app.

## Where to look

Open your app's settings and find the AI access pane.

![The AI access pane](images/access-pane.png)

| Part of the pane | What it tells you | What you can do |
|---|---|---|
| Let AI apps use the app | Whether any AI app can use the app at all | Turn all access off or on |
| AI Apps | Which AI apps on this Mac have your app added | Add your app to one, or remove it |
| What They Can Do | Each shared action, and whether it only reads or changes data | Turn one action off |
| Shared Catalog | Shown only if your Mac uses the Ergon catalog: which actions it passes on, and to which AI apps | Nothing here. See below |
| Recent Activity | The last things AI apps did: the action, the time and how it ended | Nothing. It is a record |
| By AI App | The same record, one group for each AI app: how much it read, how much it changed, how often you said no | Open a group to see what that app did |

## Reads and changes

| The pane says | What happens when an AI app uses it |
|---|---|
| Reads only. Does not ask. | The app answers. Nothing in your data changes. |
| Changes data. Asks you every time. | Your app shows a prompt with what is about to change. Nothing happens until you approve. If you say no, close the prompt, or do not answer in time, nothing changes. |

Some changes also ask for Touch ID or your password after you approve. The developer decides which.

A change can only run while your app is open, because the prompt appears in the app. If the app is closed, the AI app is told to open it.

## Turning things off

| You want to | Do this | What the AI app sees |
|---|---|---|
| Stop everything now | Turn off "Let AI apps use the app" | No actions. Any call fails and says access is off. |
| Stop one action | Turn off its switch under "What They Can Do" | That action is gone. A call to it fails. |
| Disconnect one AI app | Press Remove next to it under "AI Apps", then restart that AI app | It no longer knows your app. |

A switch works at once, also for an AI app that is already connected. The AI app may still show an action in its own list for a while. Using it fails.

Turning a switch off does not remove your app from the AI app's settings. Remove does.

## Adding your app to an AI app

Press Add next to the AI app. Your app asks first, then adds one entry for itself to that AI app's settings file. It copies the file before changing it, and changes nothing else in it. Restart the AI app afterwards.

For Claude Code, and in apps from the Mac App Store, the pane cannot change the file. It gives you "Copy Setup" instead: the text to paste yourself.

"Added" means the entry is in the AI app's settings. It does not mean that AI app is running right now.

## When an AI app asks to change something

![The approval prompt: who asks, what will change line by line, and Approve and Deny](images/approval-changes.png)

The prompt appears in the app itself, on the window the change is for. It names the AI app as that app named itself, shows what will change when the app can tell, and does nothing until you choose. Approve is not available for the first moment, so a key you were already pressing cannot approve by accident.

## Recent Activity

| Word | Meaning |
|---|---|
| Read | A read ran. |
| Approved | You approved a change and it ran. |
| Denied | You said no, or nobody answered. Nothing changed. |
| Expired | A change was asked for and nobody answered in time. Nothing ran. It is shown apart from Denied because you did not say no. |
| Not run | The request was refused before it started, for example because the input was wrong. |
| Failed | The action started and reported an error. |
| Interrupted | A change started and the app stopped before recording how it ended. Check the app. |

The list shows the action and the time, and "Asked by" with the name the AI app gave for itself, if it gave one. An AI app chooses that name, so treat it as a label. The list never shows what was asked or what was answered.

Under By AI App the same calls are grouped by that name, with the last 20 calls of each. If two AI apps give the same name they share a group.

If the record cannot be read, the pane says so under Recent Activity. That affects only what you can see here. It does not change what AI apps can do.

## Removing your app from an AI app

Remove takes your app out of that AI app's settings. If the AI app is open, it keeps the connection it already has until you quit it. To stop it at once, turn off the switch at the top.

## The shared catalog

Some people set up one entry, the Ergon catalog, that lets an AI app reach several apps at once. If your Mac has it and your app is in it, the pane shows a "Shared Catalog" section:

- "Every AI app" lists what any AI app gets through the catalog.
- A row with a name, such as "Codex", lists what that one AI app gets instead.
- "Not allowed" means the catalog passes nothing on for your app.
- "Opens the app when a change is asked for while it is closed" means the catalog may start your app so that it can show you the approval prompt. The change still waits for your answer. Without this line, a change asked for while the app is closed is refused and the AI app is told to open it.

The catalog is changed in Terminal, with `ergon catalog allow`, `deny`, `pause` and `resume`, or from the Ergon Bar menu bar app. Your switches in the pane still apply: an action you turned off is off through the catalog too.

An AI app tells the catalog its own name. A per-app row is a way to keep lists short, not a lock.

## What Ergon does not do

- It does not decide what an AI app does with what it read. Do not share an action you would not want that AI app to see the answer of.
- It does not stop other software on your Mac that already has access to your files.
- It does not need a model, an account or the network.
