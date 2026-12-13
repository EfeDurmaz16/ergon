# Books and Assistant on iOS

Two React Native applications use separate bundle IDs and credentials. Books owns an in-memory shelf. Assistant discovers its allowed tools, searches by title and requests a bookmark for the returned title. This is a fixed two-call workflow without model inference. Books checks the title against its own shelf and asks through a native iOS alert.

## Build

Run from `Connect` on a Mac with Xcode, an iOS 26.1+ simulator runtime, CocoaPods, Node 22.23+ and npm. The script downloads the React Native 0.89.0 community template and dependencies into a new temporary directory. It typechecks both entry points and builds two simulator release bundles with embedded JavaScript. No Metro development server is required.

```sh
./examples/react-native/build.sh
```

## Run

Use a disposable simulator. Set `OUT` to the directory printed after the build and `SIM` to its booted simulator identifier. Start the [gateway](../../README.md#run-separate-processes) on its default port, stopping before the provider command. Keep using that terminal with its temporary keys.

```sh
xcrun simctl list devices booted
xcrun simctl install "$SIM" "$OUT/Books.app"
xcrun simctl install "$SIM" "$OUT/Assistant.app"
SIMCTL_CHILD_ERGON_PROVIDER_TOKEN="$provider_key" \
  xcrun simctl launch --terminate-running-process "$SIM" org.ergon.demo.Books
```

Wait for **Available to Assistant**. To try a different consumer, run the [Codex check](../../../Examples/CotEditor/check_codex.py) while Books is in the foreground.

```sh
ERGON_CLIENT_TOKEN="$reader_key" python3 ../Examples/CotEditor/check_codex.py --connect http
SIMCTL_CHILD_ERGON_CLIENT_TOKEN="$assistant_key" \
  xcrun simctl launch --terminate-running-process "$SIM" org.ergon.demo.Assistant
```

1. Within eight seconds, tap **Find and bookmark** with the default keyword Swift. Switch straight back to Books so it can process the request. If Assistant was suspended during the search, briefly return to it to send the second call.
2. Choose **Deny**. Check that Books still says **No bookmarks yet** and Assistant says **Bookmark declined**.
3. Open Books again, return to Assistant and repeat. Choose **Approve** within 30 seconds. Verify **Swift by Example** in Books and **Bookmarked Swift by Example** in Assistant.

For easier manual testing, keep each app in the foreground on a separate simulator. An idle Books session drops out of discovery after eight seconds. Bring it to the foreground to resume polling. After 30 seconds, dismiss the expired alert to resume polling. A late approval is treated as denial. Check the shelf before retrying an interrupted write.

## Repeat the flow with XCTest

With both apps installed on one disposable simulator and the gateway still running, run the following from `Connect`. Requires XcodeGen. This restarts both apps, denies the first request, taps approve after the second request expires, then approves a fresh request. It checks the shelf and the reply after every decision. Screenshots are attached to the printed test result.

```sh
SIM="$SIM" ERGON_PROVIDER_TOKEN="$provider_key" ERGON_CLIENT_TOKEN="$assistant_key" \
  ./examples/react-native/check.sh
```

## Boundaries

[SceneDelegate](SceneDelegate.swift) passes the role-specific simulator launch credential and the loopback origin to React Native through initial properties. Set `SIMCTL_CHILD_ERGON_PORT` for each app if using a different gateway port. Use only a trusted, non-redirecting local gateway and synthetic data. Native fetch implementations can follow redirects and buffer entire replies. Launch credentials are visible to the local development environment.

No background execution or installed-app scanning is required. The sample uses system typography and native controls, with no extra fonts or animation packages. Remove the disposable simulator and temporary build directory after testing.
