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
    @TaskLocal package static var scoped: String?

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
        let format = tables[language]?[key] ?? key
        guard !arguments.isEmpty else { return format }
        return String(format: format, locale: Locale(identifier: language), arguments: arguments)
    }

    /// The texts of each language other than English, by English key, read once.
    ///
    /// The catalog reaches the built product in one of two shapes. Xcode and SwiftPM's current
    /// build system compile it to `tr.lproj/Localizable.strings`. SwiftPM's older "native" build
    /// system copies `Localizable.xcstrings` as it is. Both are read, so the language does not
    /// depend on how the app was built.
    private static let tables: [String: [String: String]] = {
        guard let folder = resources?.resourceURL else { return [:] }
        var tables: [String: [String: String]] = [:]
        for language in languages.dropFirst() {
            let compiled = folder.appending(path: language + ".lproj/Localizable.strings")
            if let table = NSDictionary(contentsOf: compiled) as? [String: String] { tables[language] = table }
        }
        if tables.isEmpty, let data = try? Data(contentsOf: folder.appending(path: "Localizable.xcstrings")) {
            tables = catalogTables(data)
        }
        return tables
    }()

    /// The translated texts in a String Catalog file, by language and then by key.
    package static func catalogTables(_ data: Data) -> [String: [String: String]] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let strings = root["strings"] as? [String: Any]
        else { return [:] }
        var tables: [String: [String: String]] = [:]
        for (key, entry) in strings {
            guard let localizations = (entry as? [String: Any])?["localizations"] as? [String: Any] else { continue }
            for (language, value) in localizations {
                guard let unit = (value as? [String: Any])?["stringUnit"] as? [String: Any], let text = unit["value"] as? String
                else { continue }
                tables[language, default: [:]][key] = text
            }
        }
        return tables
    }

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
