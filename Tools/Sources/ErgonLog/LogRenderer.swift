import Foundation

public enum LogRenderer {
    /// Plain text: a header, one line per call (local time, tool, read or write, result, latency,
    /// and the client's own name when any shown call has one),
    /// then the folder, counts by result and one chain line per file. `limit` keeps the most
    /// recent calls; the counts still cover the whole log. No color codes.
    ///
    /// With a filter, `report.entries` holds the matching calls and `filteredFrom` is how many
    /// the log holds in all. The first line then sums up the matching calls.
    public static func table(_ report: LogReport, limit: Int?, timeZone: TimeZone, filteredFrom: Int? = nil) -> String {
        let shown = limited(report.entries, limit)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"

        var lines: [String] = []
        if let summary = summary(report.entries, formatter: formatter) { lines += [summary, ""] }
        if shown.isEmpty {
            lines.append(filteredFrom == nil ? "No calls recorded yet." : "No call matches.")
        } else {
            // Logs written before clients were recorded keep the table they always had.
            let named = shown.contains { $0.client != nil }
            // Likewise the turn column appears only when a shown call carries a correlation id.
            let correlated = shown.contains { $0.correlation != nil }
            // And the undo column only when a shown write says whether it can be undone.
            let undoable = shown.contains { $0.undo != nil }
            let rows = shown.map { entry in
                [formatter.string(from: entry.time), printable(entry.tool)] + (named ? [entry.client.map(printable) ?? "-"] : [])
                    + (correlated ? [entry.correlation.map(printable) ?? "-"] : [])
                    + [entry.kind.rawValue, entry.result.label]
                    + (undoable ? [entry.undo == "registered" ? printable(entry.undoName ?? "yes") : entry.undo == "nothing" ? "no" : "-"] : [])
                    + [latency(entry)]
            }
            let header = ["TIME", "TOOL"] + (named ? ["CLIENT"] : []) + (correlated ? ["TURN"] : []) + ["KIND", "RESULT"] + (undoable ? ["UNDO"] : []) + ["LATENCY"]
            let widths = header.indices.map { column in
                ([header] + rows).map { $0[column].count }.max() ?? 0
            }
            for row in [header] + rows {
                let left = row.dropLast().enumerated().map { column, text in
                    text.padding(toLength: widths[column], withPad: " ", startingAt: 0)
                }
                let last = row[row.count - 1]
                let right = String(repeating: " ", count: widths[row.count - 1] - last.count) + last
                lines.append((left + [right]).joined(separator: "  "))
            }
        }

        lines.append("")
        lines.append("Folder: \(report.directory)")
        lines.append(counts(report.entries))
        if let filteredFrom { lines.append("Matching \(report.entries.count) of \(filteredFrom) call\(filteredFrom == 1 ? "" : "s") in the log.") }
        if shown.count < report.entries.count {
            lines.append("Showing the last \(shown.count).")
        }
        if report.entries.contains(where: { $0.result == .interrupted }) {
            lines.append("interrupted: approved, but the process stopped before it recorded an outcome. "
                + "Ergon will not run that exact call again.")
        }
        for file in report.files {
            var line = "\(printable(file.name)): \(file.receipts) receipt\(file.receipts == 1 ? "" : "s"), "
                + file.chain.summary
            if file.ignoredTornLine { line += ", unfinished last line ignored" }
            lines.append(line + ".")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// The report as pretty-printed JSON with sorted keys and ISO 8601 times, with `entries`
    /// cut to the most recent `limit`. It holds the same summary as the table, nothing more.
    public static func json(_ report: LogReport, limit: Int?) throws -> String {
        var shown = report
        shown.entries = limited(report.entries, limit)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return String(decoding: try encoder.encode(shown), as: UTF8.self) + "\n"
    }

    /// One sentence a person can read without the table: how much, by whom, what changed, and
    /// when it was last used. nil when there is nothing to sum up.
    static func summary(_ entries: [LogEntry], formatter: DateFormatter) -> String? {
        guard let last = entries.last else { return nil }
        func count(_ n: Int, _ one: String, _ many: String) -> String { "\(n) \(n == 1 ? one : many)" }
        let names = Set(entries.compactMap { $0.client?.lowercased() })
        var who = names.isEmpty ? "" : " by " + count(names.count, "client", "clients")
        if !names.isEmpty, entries.contains(where: { $0.client == nil }) { who += " and unnamed callers" }
        let changed = entries.filter { $0.kind == .write && ($0.result == .approved || $0.result == .ran) }.count
        let denied = entries.filter { $0.result == .denied }.count
        var parts = [count(entries.count, "call", "calls") + who]
        parts.append(changed == 0 ? "nothing changed" : count(changed, "change made", "changes made"))
        if denied > 0 { parts.append("\(denied) denied") }
        let expired = entries.filter { $0.result == .expired }.count
        if expired > 0 { parts.append("\(expired) expired unanswered") }
        return parts.joined(separator: ", ") + ". Last call " + formatter.string(from: last.time) + "."
    }

    private static func limited(_ entries: [LogEntry], _ limit: Int?) -> [LogEntry] {
        guard let limit else { return entries }
        return Array(entries.suffix(max(0, limit)))
    }

    /// Nothing ran for a denied, refused or interrupted call, so a latency would mislead.
    private static func latency(_ entry: LogEntry) -> String {
        switch entry.result {
        case .denied, .expired, .notRun, .interrupted: "-"
        case .ran, .approved, .failed, .undone: "\(entry.latencyMS) ms"
        }
    }

    private static func counts(_ entries: [LogEntry]) -> String {
        let parts = LogEntry.Result.allCases.compactMap { result -> String? in
            let count = entries.filter { $0.result == result }.count
            return count == 0 ? nil : "\(count) \(result.label)"
        }
        let total = "\(entries.count) call\(entries.count == 1 ? "" : "s")"
        return parts.isEmpty ? total + "." : total + ": " + parts.joined(separator: ", ") + "."
    }

    /// The log is a file anyone with the user's access can edit, so a tool name could carry
    /// terminal escape sequences or bidirectional overrides. Show those as `?`.
    static func printable(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
            let bidi = (0x202A...0x202E).contains(scalar.value) || (0x2066...0x2069).contains(scalar.value)
            return scalar.properties.generalCategory == .control || bidi ? "?" : scalar
        }))
    }
}
