# Run two existing App Intents

[Check.swift](Check.swift) registers the unmodified Boolean and Generate UUID intents from Sindre Sorhus's [Actions 2.10.0](https://github.com/sindresorhus/Actions/tree/8e46b68fce79988bb078a48b68f3660043010596). This historical revision carries an [MIT license](https://github.com/sindresorhus/Actions/blob/8e46b68fce79988bb078a48b68f3660043010596/license). Ergon bundles no upstream code.

From the Ergon root on a Mac with Xcode 27.2, fetch the pinned revision once into a temporary directory.

```sh
actions=$(mktemp -d)
git -C "$actions" init -q
git -C "$actions" fetch --depth 1 https://github.com/sindresorhus/Actions.git 8e46b68fce79988bb078a48b68f3660043010596
Examples/ExistingIntent/check.sh "$actions"
```

The [check](check.sh) runs offline with a trusted local repository. It verifies both source hashes and compiles the files in a temporary Swift package. It passes both Boolean values through Ergon, checks the resulting UUID and requires three automatic read receipts. It calls the intents directly in the test process, without launching Actions, Shortcuts or a model.

The sample permits these two self-contained operations explicitly. Review the [adapter's limits](../../docs/intent-adapter.md) before registering other intents.
