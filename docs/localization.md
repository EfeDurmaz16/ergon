# Languages

The text Ergon itself shows a person is in English and Turkish: the approval prompt, the summary of what a write would change, the access pane, the activity history and the [first-run explainer](first-run.md).

All of it is in one String Catalog, [Localizable.xcstrings](../Sources/ErgonCore/Resources/Localizable.xcstrings). The key of each entry is the English text.

## How the catalog reaches your app

The catalog is a resource of the `ErgonCore` target, so it travels with the package. Xcode and SwiftPM's current build system compile it into `tr.lproj/Localizable.strings`. SwiftPM's older build system (`--build-system native`, still the default in some toolchains) copies `Localizable.xcstrings` as it is. Ergon reads either, so the language does not depend on how the app was built. The tests run under both.

## Which language is shown

| Setting | Language |
|---|---|
| Nothing set (the default) | The first language of your app's `Bundle.main.preferredLocalizations` that Ergon has, else English. |
| `ErgonLocalization.language = "tr"` | Turkish, whatever the app is localized into. `"en"` forces English. |

The default follows your app, as macOS does for system panels inside an app. An app that is not localized into Turkish shows an English prompt to a Turkish user, so the prompt matches the window it sits on. Set `ErgonLocalization.language` at launch if you want Ergon's text in the user's language even when your app is not.

A bare executable, such as the result of `swift run`, has no localizations of its own, so it shows English unless you set the language.

## What is not translated

| Text | Why |
|---|---|
| Tool names and descriptions, refusals and error codes | They are for the AI client. They are protocol text and stay English. |
| Action titles in the pane, such as "Log Work" | They are made from your tool names. |
| A preview from your own `--preview` hook, and your `--check` sentences | Your code writes them. Localize them in your app. |
| Names of AI apps, file names and paths | They are names. |

## If the catalog is missing

SwiftPM and Xcode compile the catalog into a resource bundle next to your binary or inside your app. If that bundle is not there, Ergon shows English and keeps working. `ErgonLocalization.isLoaded` says whether the translations were found.

## Adding a text or a language

1. Wrap the English text in `L("...")`, with the text on the same line as `L(`. Values go in as `%@` and `%lld`, with `%1$@` when there are several.
2. Add the key to the catalog with a translation for every language.
3. Run `swift test --filter LocalizationTests`.

The tests read the sources. They fail when a text a person reads is not wrapped in `L(...)`, when a key has no translation, when a translation takes other values than its key, and when the catalog holds a key that nothing uses.

For a new language, add its code to `ErgonLocalization.languages` and translate every key. Plural forms are separate keys (`%lld read`, `%lld reads`), so a language with more plural forms than English needs more keys there.

## Limits

- The Turkish text was written with this change and has not been read by a second Turkish speaker.
- Nobody has seen the Turkish approval sheet on screen. The pane was rendered off screen in Turkish, and the sheet's strings are checked as text.
