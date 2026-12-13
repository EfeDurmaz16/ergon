# Flutter Books and the Dart client

Use Dart on a native host. [The adapter](lib/ergon.dart) uses only Dart core libraries. The iOS example uses Flutter widgets for local approval and a [Swift channel](AppDelegate.swift) to search two synthetic titles. Bookmarks live in memory. Use disposable, distinct credentials for the demo.

## Try both roles

Start the [gateway](../../README.md) without an existing Books host. In this directory, run the following commands with the matching environment. The smoke test registers its own provider, replacing any previous Books session on that gateway. It checks discovery, a read, a scripted denial and a separately approved write.

```sh
dart test/smoke.dart
flutter pub get
dart analyze lib bin test
flutter test
```

The [Dart client](bin/client.dart) also works with a running Books host on another platform. Set `ERGON_CLIENT_TOKEN` and optionally `ERGON_URL`. Use `dart bin/client.dart` for a read or add `--bookmark` to request approval. The default gateway is `http://127.0.0.1:4783`. Keep credentials separate outside the test harness.

## Run the iOS provider

Use Flutter 3.50.3, Xcode and a booted iOS simulator. Set `UDID` to its identifier. In this directory, generate the iOS runner outside the repository.

```sh
demo="$(mktemp -d)/books"
flutter create --platforms=ios --empty --no-pub --project-name ergon_books --org dev.ergon "$demo"
cp analysis_options.yaml pubspec.yaml "$demo"
cp lib/*.dart "$demo/lib/"
cp AppDelegate.swift "$demo/ios/Runner/"
(cd "$demo" && flutter pub get && flutter build ios --simulator --debug --dart-define="ERGON_URL=${ERGON_URL:-http://127.0.0.1:4783}")
xcrun simctl install "$UDID" "$demo/build/ios/iphonesimulator/Runner.app"
SIMCTL_CHILD_ERGON_PROVIDER_TOKEN="$ERGON_PROVIDER_TOKEN" xcrun simctl launch "$UDID" dev.ergon.ergonBooks
```

Keep Books in the foreground. Use the client to find **Swift by Example**. Deny a bookmark request, then save a new request for the same book. Only the `assistant` caller can ask to save a known title. A prompt expires after 35 seconds or when Books leaves the foreground. The provider claims the job after consent and before mutation. A network failure after a claim may leave the outcome unknown. Inspect the local state before trying again. Relaunch on disconnection.

The simulator launch environment is a test fixture. Use secure host provisioning in a real app. The sample has no background service, web build or Android channel.
