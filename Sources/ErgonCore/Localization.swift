import Foundation
import os

/// The language of the text Ergon itself shows a person: the approval prompt, the access pane
/// and the activity history. English and Turkish ship in `Resources/Localizable.xcstrings`.
///
/// Text for the AI client (tool descriptions, refusals, error codes) is protocol text and stays
/// English. Text your app passes in, such as a preview from your own hook, is shown as given.
public enum ErgonLocalization {
    /// The languages Ergon has text for. The first is the one the keys are written in.
    public static let languages = ["en", "tr"]

    private static let chosen = OSAllocatedUnfairLock<String?>(initialState: nil)

    /// Set to `"en"` or `"tr"` to choose the language yourself. nil, the default, follows your
    /// app: the first language of `Bundle.main.preferredLocalizations` that Ergon has, else
    /// English. So an app that is not localized into Turkish does not get a Turkish prompt.
    public static var language: String? {
        get { chosen.withLock { $0 } }
        set { chosen.withLock { $0 = newValue } }
    }

    /// The language for the current task, above `language`. For tests and snapshots that render
    /// more than one language in one process.
    @TaskLocal public static var scoped: String?

    /// The language in use now.
    public static var current: String {
        for candidate in [scoped, language].compactMap({ $0 }) + Bundle.main.preferredLocalizations {
            let code = String(candidate.prefix(2)).lowercased()
            if languages.contains(code) { return code }
        }
        return languages[0]
    }

    /// The text for `key` in the language in use, with `arguments` put in. The key is the English
    /// text, so a build that left the catalog out still shows English and never fails.
    package static func text(_ key: String, _ arguments: [CVarArg]) -> String {
        let language = current
        let format = tables[language]?.localizedString(forKey: key, value: key, table: nil) ?? key
        guard !arguments.isEmpty else { return format }
        return String(format: format, locale: Locale(identifier: language), arguments: arguments)
    }

    /// One bundle per language, found once.
    private static let tables: [String: Bundle] = {
        guard let resources else { return [:] }
        var tables: [String: Bundle] = [:]
        // English is the keys themselves, so the catalog compiles to no table for it.
        for language in languages.dropFirst() {
            guard let folder = resources.resourceURL?.appending(path: language + ".lproj"),
                FileManager.default.fileExists(atPath: folder.path), let bundle = Bundle(url: folder)
            else { continue }
            tables[language] = bundle
        }
        return tables
    }()

    /// The bundle SwiftPM or Xcode made from this target's resources. Looked for by hand, next
    /// to the executable and inside every loaded bundle: SwiftPM's own `Bundle.module` stops the
    /// process when the bundle is missing, and a missing translation must never do that.
    private static let resources: Bundle? = {
        var folders = [Bundle.main.resourceURL, Bundle.main.bundleURL, Bundle.main.executableURL?.deletingLastPathComponent()]
        // The bundle of the binary this code was linked into: an app, a framework or a test bundle.
        for bundle in [Bundle(for: Anchor.self)] + Bundle.allBundles + Bundle.allFrameworks {
            folders += [bundle.resourceURL, bundle.bundleURL, bundle.bundleURL.deletingLastPathComponent()]
        }
        for folder in folders.compactMap({ $0 }) {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            if let name = names.first(where: { $0.hasSuffix("_ErgonCore.bundle") }), let bundle = Bundle(url: folder.appending(path: name)) {
                return bundle
            }
        }
        return nil
    }()

    /// Whether the translations were found. False means every text is English.
    public static var isLoaded: Bool { tables.count == languages.count - 1 }
}

private final class Anchor {}

/// The text for an English key, in the language in use. Every text Ergon shows a person goes
/// through this; `LocalizationTests` fails for one that does not.
package func L(_ key: String, _ arguments: CVarArg...) -> String {
    ErgonLocalization.text(key, arguments)
}
