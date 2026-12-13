# Electron Books and Assistant

[main.mjs](main.mjs) runs in two independent Electron main processes. Books registers its own in-memory tools and approves bookmarks through a native dialog. Assistant discovers the allowed tools and searches for Swift. The gateway connects them. Neither process needs a renderer, IPC or access to the other process's token.

## Run an isolated check

From `Connect`, set `ELECTRON` to the absolute path of a trusted Electron executable. The example uses Electron 45.7.0 on macOS arm64, whose embedded Node loads the SDK's TypeScript sources directly. For the official [release archive](https://github.com/electron/electron/releases/tag/v45.7.0), the executable is `Electron.app/Contents/MacOS/Electron`.

```sh
node --experimental-strip-types examples/electron/check.ts "$ELECTRON"
```

The check creates a loopback gateway, temporary profiles and separate random credentials. It runs both Electron processes, verifies the title and sends an unknown title that Books must reject before opening a dialog.

## Try the native approval

Start the [gateway](../../README.md) on its default port with the Books demo policy. Run each role in a separate terminal from `Connect`. Give Books only `ERGON_PROVIDER_TOKEN` and Assistant only `ERGON_CLIENT_TOKEN`, matching the gateway. For another gateway address, set `ERGON_URL` in each terminal. Use synthetic data.

Start Books and wait for `Books connected`.

```sh
"$ELECTRON" --user-data-dir="$(mktemp -d)" examples/electron/main.mjs books
```

In the Assistant terminal, run a read, then request a bookmark.

```sh
"$ELECTRON" --user-data-dir="$(mktemp -d)" examples/electron/main.mjs search
"$ELECTRON" --user-data-dir="$(mktemp -d)" examples/electron/main.mjs bookmark
```

Search prints `Swift by Example`. Cancel is the default for a bookmark. Try Cancel, then request a fresh bookmark and choose Bookmark. Only the approved call should print `Bookmarked Swift by Example`. Books rejects answers after 30 seconds even when macOS keeps the [dialog](https://www.electronjs.org/docs/latest/api/dialog) open. The SDK checks the pending grant again before saving. If delivery fails, reconcile the outcome before retrying. Quit Books to discard its state. Manual runs leave temporary Electron profiles.
