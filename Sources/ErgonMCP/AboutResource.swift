import ErgonCore
import Foundation

/// The text behind `ergon://<app>/about`: what the app is, in the developer's words, and what it
/// lets an agent do, taken from the same tool list `tools/list` serves.
///
/// It carries nothing a client cannot already list. It exists so a model can read one short
/// page before it picks a tool, instead of inferring the app from tool names.
enum AboutResource {
    static let mimeType = "text/markdown"
    /// The developer's summary is cut to this many characters.
    static let summaryLimit = 2000

    /// `ergon://<slug>/about`, where the slug is the app's name in lowercase ASCII letters,
    /// digits and hyphens.
    static func uri(app: String) -> String {
        var slug = ""
        for character in app.lowercased() {
            if character.isASCII, character.isLetter || character.isNumber {
                slug.append(character)
            } else if !slug.hasSuffix("-") {
                slug.append("-")
            }
        }
        slug = slug.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return "ergon://\(slug.isEmpty ? "app" : slug)/about"
    }

    /// One line of visible text: control and format characters dropped, whitespace runs joined.
    static func line(_ text: String, limit: Int) -> String {
        let kept = String(String.UnicodeScalarView(text.unicodeScalars.filter {
            $0 == "\n" || $0 == "\t" || PreviewText.visible(String($0)) == String($0)
        }))
        let words = kept.split(whereSeparator: \.isWhitespace)
        return String(words.joined(separator: " ").prefix(limit))
    }

    /// nil when the developer wrote nothing, which leaves resources off.
    static func summary(_ text: String?) -> String? {
        guard let text else { return nil }
        let cleaned = line(text, limit: summaryLimit)
        return cleaned.isEmpty ? nil : cleaned
    }

    static func text(
        app: String, summary: String, tools: [ActionRuntime.Action], access: AccessSettings, writesClosed: Bool
    ) -> String {
        var out = ["# \(line(app, limit: 80))", "", summary, ""]
        guard access.enabled else {
            out += ["AI access is turned off in \(app). No tool is listed until the user turns it on in \(app)'s settings.", ""]
            return out.joined(separator: "\n")
        }
        let allowed = tools.filter { access.allows($0.name) }
        let reads = allowed.filter { $0.effect == .read }
        let writes = allowed.filter { $0.effect != .read }
        out += ["## What an agent can do", ""]
        if !reads.isEmpty {
            out += ["Reads run at once, with nobody asked:", ""]
            out += reads.map { "- `\($0.name)`: \(line($0.description, limit: 300))" }
            out.append("")
        }
        if !writes.isEmpty {
            out += [
                writesClosed
                    ? "Writes change the user's data. \(app) is not open, so writes are refused until the user opens it:"
                    : "Writes change the user's data. Each call waits until the user presses Approve in \(app), and a denied call must not be retried:",
                "",
            ]
            out += writes.map { tool in
                var item = "- `\(tool.name)`: \(line(tool.description, limit: 300))"
                if tool.approval == .deviceOwner { item += " Also asks for Touch ID or the account password." }
                switch tool.duplicates {
                case .within(let seconds):
                    let minutes = Int((seconds / 60).rounded())
                    item += " The same call within \(minutes) \(minutes == 1 ? "minute" : "minutes") of a success is refused as a duplicate."
                case .exactlyOnce: item += " The same call never runs twice."
                case .repeatable: item += " Every approved call runs."
                }
                return item
            }
            out.append("")
        }
        out += ["Nothing else in \(app) can be reached.", ""]
        return out.joined(separator: "\n")
    }
}
