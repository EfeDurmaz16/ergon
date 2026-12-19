import Foundation

/// Which calls `ergon log` shows. Every part that is set must match.
public struct LogFilter: Sendable, Equatable {
    /// The client's own name, compared without case. `-` means calls that gave no name.
    public var client: String?
    /// A correlation id, exact.
    public var correlation: String?
    /// Tool names, exact. Empty means every tool.
    public var tools: Set<String>
    /// Empty means every result.
    public var results: Set<LogEntry.Result>
    public var kind: LogEntry.Kind?
    /// At or after this moment.
    public var since: Date?
    /// Before this moment.
    public var until: Date?

    public init(
        client: String? = nil, tools: Set<String> = [], results: Set<LogEntry.Result> = [], kind: LogEntry.Kind? = nil,
        since: Date? = nil, until: Date? = nil, correlation: String? = nil
    ) {
        self.client = client
        self.correlation = correlation
        self.tools = tools
        self.results = results
        self.kind = kind
        self.since = since
        self.until = until
    }

    public var isEmpty: Bool { self == LogFilter() }

    public func matches(_ entry: LogEntry) -> Bool {
        if let client {
            if client == "-" {
                if entry.client != nil { return false }
            } else if entry.client?.caseInsensitiveCompare(client) != .orderedSame {
                return false
            }
        }
        if let correlation, entry.correlation != correlation { return false }
        if !tools.isEmpty, !tools.contains(entry.tool) { return false }
        if !results.isEmpty, !results.contains(entry.result) { return false }
        if let kind, entry.kind != kind { return false }
        if let since, entry.time < since { return false }
        if let until, entry.time >= until { return false }
        return true
    }

    /// A result as typed on the command line: the table's word, with `not-run` for "not run".
    public static func result(_ text: String) -> LogEntry.Result? {
        LogEntry.Result.allCases.first { $0.rawValue.lowercased() == text.lowercased() || $0.label.replacingOccurrences(of: " ", with: "-") == text.lowercased() }
    }

    /// A moment as typed on the command line: `30m`, `2h` or `7d` before `now`, or a local
    /// `2026-12-18`, `2026-12-18 09:30` or `2026-12-18T09:30`. nil when it is none of them.
    public static func moment(_ text: String, now: Date = Date(), timeZone: TimeZone = .current) -> Date? {
        if let unit = text.last, let amount = Int(text.dropLast()), amount > 0 {
            switch unit {
            case "m": return now.addingTimeInterval(-Double(amount) * 60)
            case "h": return now.addingTimeInterval(-Double(amount) * 3600)
            case "d": return now.addingTimeInterval(-Double(amount) * 86400)
            default: return nil
            }
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.isLenient = false
        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }
}
