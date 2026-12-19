import Foundation

/// `ergon doctor --report`: the findings as text a developer can paste into an issue.
/// Nothing in it says who they are or where their files live.
public enum DoctorReport {
    /// The places that would identify the developer, longest first, and what stands in for each.
    public struct Places: Sendable {
        public var project: String
        public var homes: [String]
        public var temporary: [String]
        public var user: String?

        public init(project: String, homes: [String], temporary: [String], user: String?) {
            self.project = project
            self.homes = homes
            self.temporary = temporary
            self.user = user
        }
    }

    /// `text` with the project folder, the home folders, the temporary folders and the account
    /// name replaced. A folder is replaced in both of its spellings, with and without /private.
    public static func redact(_ text: String, _ places: Places) -> String {
        func spellings(_ path: String) -> [String] {
            let trimmed = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
            guard trimmed.count > 1 else { return [] }
            let other = trimmed.hasPrefix("/private/") ? String(trimmed.dropFirst("/private".count)) : "/private" + trimmed
            return [trimmed, other]
        }
        var swaps: [(String, String)] = spellings(places.project).map { ($0, "<project>") }
        swaps += places.temporary.flatMap(spellings).map { ($0, "<tmp>") }
        swaps += places.homes.flatMap(spellings).map { ($0, "~") }
        var out = text
        // Longest first, so a project inside the home folder is not left as ~/half/a/path.
        for (path, name) in swaps.sorted(by: { $0.0.count > $1.0.count }) { out = out.replacingOccurrences(of: path, with: name) }
        if let user = places.user, user.count > 2 {
            // What is left of the name: /Users/<name> under another root, or a bundle id built from it.
            out = out.replacingOccurrences(of: "/Users/\(user)", with: "~")
            // As a word of its own only: an account called `efe` must not eat the middle of "reference".
            let word = "(?<![A-Za-z0-9])" + NSRegularExpression.escapedPattern(for: user) + "(?![A-Za-z0-9])"
            out = out.replacingOccurrences(of: word, with: "<user>", options: .regularExpression)
        }
        return out
    }

    /// Markdown: versions, the shape of the project, then every state that is not ok.
    public static func render(_ findings: [Finding], system: String, places: Places) -> String {
        func clean(_ text: String) -> String { redact(text, places).replacingOccurrences(of: "\n", with: " ") }
        func first(_ id: String) -> String? { findings.first { $0.id == id }.map { clean($0.detail) } }
        var lines = ["### ergon doctor", ""]
        lines.append("- ergon: \(first("ergon") ?? first("ergon_in_build_folder") ?? "unknown")")
        lines.append("- system: \(clean(system))")
        if let swift = first("swift") { lines.append("- swift: \(swift)") }
        if let project = first("project") { lines.append("- project: \(project)") }
        if let manifest = first("manifest") { lines.append("- ergon.json: \(manifest)") }
        let counts = Dictionary(grouping: findings, by: \.status).mapValues(\.count)
        lines.append("- checks: \(counts[.ok] ?? 0) ok, \(counts[.warning] ?? 0) warning, \(counts[.failure] ?? 0) failure, \(counts[.skipped] ?? 0) skipped")
        let open = findings.filter { $0.status == .failure || $0.status == .warning }
        lines.append("")
        if open.isEmpty {
            lines.append("Nothing failed and nothing warned.")
        } else {
            lines.append("| state | status | check | detail |")
            lines.append("|---|---|---|---|")
            for finding in open {
                let detail = clean(finding.detail).replacingOccurrences(of: "|", with: "\\|")
                lines.append("| `\(finding.id)` | \(finding.status == .failure ? "FAIL" : "warn") | \(clean(finding.subject)) | \(detail) |")
            }
        }
        let skipped = findings.filter { $0.status == .skipped }
        if !skipped.isEmpty {
            lines.append("")
            lines.append("Not checked: " + skipped.map { "\(clean($0.subject)) (`\($0.id)`)" }.joined(separator: ", "))
        }
        return lines.joined(separator: "\n")
    }
}
