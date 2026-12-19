import ErgonVerify
import Foundation

/// The about page the catalog serves for an app, built for one client.
///
/// An app's own about page names every action the app exposes. Through the catalog a client sees
/// only what it was granted, so the catalog does not pass that page on. It writes its own: the
/// app's one-line summary, then the granted actions from the app's own `tools/list`, with their
/// descriptions and write rules. Free text cannot be filtered safely, so the summary, and any
/// action description, that names an action this client was not granted is left out, not edited.
///
/// To go back to passing the app's page through, serve the app's `contents` unchanged in
/// `CatalogServer.readResource`; nothing else depends on this type.
public enum CatalogAbout {
    /// The summary of an app's own about page: the third line when the page has the shape an
    /// Ergon app writes (`# <name>`, a blank line, the summary). Anything else has no summary.
    public static func summary(fromAppPage page: String?) -> String? {
        guard let page else { return nil }
        let lines = page.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count >= 3, lines[0].hasPrefix("# "), lines[1].isEmpty else { return nil }
        let summary = lines[2].trimmingCharacters(in: .whitespaces)
        return summary.isEmpty || summary.hasPrefix("#") ? nil : summary
    }

    /// Whether `text` contains `name` as a whole identifier, case-sensitive, so `save` matches
    /// `save` and `fake__save` but not `saved` or `Save`.
    static func names(_ text: String, _ name: String) -> Bool {
        guard !name.isEmpty else { return false }
        func isIdentifier(_ character: Character) -> Bool { character.isLetter || character.isNumber || character == "_" }
        var searchStart = text.startIndex
        while let range = text.range(of: name, range: searchStart..<text.endIndex) {
            let before = range.lowerBound == text.startIndex ? nil : text[text.index(before: range.lowerBound)]
            let after = range.upperBound == text.endIndex ? nil : text[range.upperBound]
            // `_` before counts as a boundary only as part of the catalog's `__` separator.
            let startsWord = before.map { !isIdentifier($0) || text[..<range.lowerBound].hasSuffix("__") } ?? true
            if startsWord, after.map({ !isIdentifier($0) }) ?? true { return true }
            searchStart = range.upperBound
        }
        return false
    }

    /// App text made safe for one line of a page the catalog writes in its own voice: every line
    /// break and control character becomes a space, runs of spaces become one, and the markdown
    /// markers that start a heading, list item, quote or numbered item are escaped, so the text
    /// can neither start a line of its own nor make one look like the catalog's.
    static func inline(_ text: String) -> String {
        var folded = ""
        var space = false
        for scalar in text.unicodeScalars {
            let breaks = CharacterSet.newlines.contains(scalar) || CharacterSet.controlCharacters.contains(scalar)
                || CharacterSet.whitespaces.contains(scalar)
            if breaks {
                space = !folded.isEmpty
                continue
            }
            if space { folded.append(" ") }
            space = false
            folded.unicodeScalars.append(scalar)
        }
        var out = ""
        for character in folded {
            if "\\#".contains(character) { out.append("\\") }
            out.append(character)
        }
        // A leading quote, list or numbered-item marker: `> `, `- `, `* `, `+ `, `1. `.
        if let first = out.first, ">-*+".contains(first) { out = "\\" + out }
        if let dot = out.firstIndex(of: "."), dot != out.startIndex, out[..<dot].allSatisfy(\.isNumber) {
            out.insert("\\", at: dot)
        }
        return out
    }

    /// The page for one client.
    /// - Parameters:
    ///   - descriptors: the app's own `tools/list`, by tool name.
    ///   - granted: the tools this client may use, with the effect it was allowed.
    ///   - writesWhenClosed: as in `ergon_apps`.
    public static func text(
        appID: String, appName: String, appPage: String?, descriptors: [String: JSON], granted: [String: Effect],
        writesWhenClosed: String
    ) -> String {
        let served = granted.filter { name, effect in
            descriptors[name].map { CatalogServer.effect(of: $0) == effect } ?? false
        }
        let hidden = Set(descriptors.keys).subtracting(served.keys)
        func mentionsHidden(_ text: String) -> Bool { hidden.contains { names(text, $0) } }

        // Every piece of app text goes through `inline`, so only the catalog starts a line.
        let appName = inline(appName)
        var out = ["# \(appName)", ""]
        if let summary = summary(fromAppPage: appPage), !mentionsHidden(summary) {
            out += [inline(summary), ""]
        }
        out += ["## What this client can do through the Ergon catalog", ""]
        func item(_ name: String) -> String {
            let exposed = CatalogName.compose(app: appID, tool: name) ?? name
            let description = descriptors[name]?["description"]?.stringValue ?? ""
            let shown = description.isEmpty || mentionsHidden(description) ? "" : ": " + inline(description)
            return "- `\(exposed)`\(shown)"
        }
        let reads = served.filter { $0.value == .read }.keys.sorted()
        let writes = served.filter { $0.value == .write }.keys.sorted()
        if !reads.isEmpty {
            out += ["Reads run at once, with nobody asked:", ""] + reads.map(item) + [""]
        }
        if !writes.isEmpty {
            let lead =
                switch writesWhenClosed {
                case "fail": "Writes change the user's data and wait until the user presses Approve in \(appName). While \(appName) is closed they are refused:"
                case "open": "Writes change the user's data and wait until the user presses Approve in \(appName). A write opens \(appName) first:"
                default: "Writes change the user's data and wait until the user approves them in \(appName):"
                }
            out += [lead, ""]
            out += writes.map { name in
                var line = item(name)
                let rules = descriptors[name]?["_meta"]?["dev.ergon/write"]
                if rules?["approval"]?.stringValue == "deviceOwner" { line += " Also asks for Touch ID or the account password." }
                switch rules?["duplicates"]?.stringValue {
                case "window":
                    let seconds: Double =
                        switch rules?["windowSeconds"] {
                        case .integer(let value)?: Double(value)
                        case .double(let value)?: value
                        default: 0
                        }
                    let minutes = Int((seconds / 60).rounded())
                    line += " The same call within \(minutes) \(minutes == 1 ? "minute" : "minutes") of a success is refused as a duplicate."
                case "exactlyOnce": line += " The same call never runs twice."
                case "repeatable": line += " Every approved call runs."
                default: break
                }
                return line
            }
            out.append("")
        }
        if served.isEmpty { out += ["Nothing in \(appName) is allowed for this client.", ""] }
        out += ["Nothing else in \(appName) can be reached by this client.", ""]
        return out.joined(separator: "\n")
    }
}
