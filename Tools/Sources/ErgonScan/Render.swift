import Foundation

public enum ReportRenderer {
    /// Deterministic JSON: sorted keys, stable candidate order, no timestamps.
    public static func json(_ report: ScanReport) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(report), as: UTF8.self)
    }

    /// Human-readable table grouped by file. Doc comments are not printed: they are untrusted
    /// prose and are only carried in JSON.
    public static func table(_ report: ScanReport) -> String {
        var out: [String] = []
        out.append("Scanned \(report.summary.filesScanned) Swift files in \(report.root)")
        out.append("Nothing is selected. Review each candidate, then choose what to expose with `ergon add`.")
        out.append("Each bindable row prints an `add` line to paste. It says --write when a hint suggests a change; you decide, and --read is the other choice.")
        out.append("")
        var currentFile = ""
        for candidate in report.candidates {
            if candidate.file != currentFile {
                currentFile = candidate.file
                out.append(currentFile)
            }
            let position = "\(candidate.line):\(candidate.column)".padding(toLength: 9, withPad: " ", startingAt: 0)
            let kind = candidate.kind.rawValue.padding(toLength: 17, withPad: " ", startingAt: 0)
            let shortId = candidate.id.split(separator: "#", maxSplits: 1).last.map(String.init) ?? candidate.id
            out.append("  \(position)\(kind)\(shortId)")
            out.append("           \(candidate.signature.text)")
            let binding = candidate.binding
            switch binding.status {
            case .bindable:
                let inputs = binding.inputs.map { "\($0.name): \($0.type.shortDescription)\($0.required ? "" : " (optional)")" }
                let receiver = describe(binding.receiver)
                var line = "           bindable   (\(inputs.joined(separator: ", "))) -> \(binding.output?.shortDescription ?? "?")"
                if !receiver.isEmpty { line += "   receiver: \(receiver)" }
                out.append(line)
                out.append("           add        \(addCommand(candidate))")
                if let thin = candidate.thinDescription {
                    out.append("           describe   \(thin)")
                    if let proposed = candidate.proposedDescription {
                        out.append("                      ergon add would use: \(proposed)")
                    }
                    out.append("                      fix: \(Descriptions.fix)")
                }
                if let note = Descriptions.silentErrorNote(candidate) {
                    out.append("           errors     \(note)")
                }
                if let caveat = binding.receiver.caveat {
                    out.append("                      note: \(caveat)")
                }
                if !binding.omittedParameters.isEmpty {
                    out.append("                      uses Swift defaults for: \(binding.omittedParameters.joined(separator: ", "))")
                }
            case .notBindable:
                for issue in binding.issues {
                    out.append("           not bound  [\(issue.code.rawValue)] \(issue.subject): \(issue.message)")
                    out.append("                      fix: \(issue.fix)")
                    if let suggestion = issue.suggestion {
                        out.append("                      paste:")
                        out += suggestion.split(separator: "\n", omittingEmptySubsequences: false).map { "                        \($0)" }
                    }
                }
            }
            if !candidate.effectHints.isEmpty {
                let hints = candidate.effectHints.map { "\($0.code.rawValue)(\($0.evidence))" }
                out.append("           hints      \(hints.joined(separator: ", "))")
            }
        }
        out.append("")
        let s = report.summary
        out.append("\(s.candidates) candidates: \(s.bindable) bindable, \(s.notBindable) not bindable, \(s.appIntents) App Intents")
        if let line = moduleNote(s) { out.append(line) }
        if !s.byIssue.isEmpty {
            let issues = s.byIssue.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map { "\($0.key) \($0.value)" }
            out.append("not bindable by reason: \(issues.joined(separator: ", "))")
        }
        let limitSummary = Dictionary(grouping: report.limits, by: \.code.rawValue)
            .map { "\($0.key) \($0.value.reduce(0) { $0 + ($1.count ?? 1) })" }.sorted()
        if !limitSummary.isEmpty { out.append("skipped or capped: \(limitSummary.joined(separator: ", ")) (see --json `limits`)") }
        out.append("Effect hints are evidence only. You decide whether each tool reads or writes.")
        return out.joined(separator: "\n")
    }

    /// The flags `ergon add` needs to accept a bindable candidate as scanned: the effect, and
    /// `--receiver` when the member runs on a live app object. A hint is only evidence, so the
    /// effect is a suggestion: `--write` when there is any hint, because a write asks first.
    public static func addArguments(_ candidate: Candidate) -> [String] {
        var arguments = [candidate.effectHints.isEmpty ? "--read" : "--write"]
        let receiver = candidate.binding.receiver
        if receiver.strategies.first == .liveObject {
            // Ergon finds AppKit objects and attached models itself. Anything else needs the app's own hook.
            let findsItself = receiver.liveBase.map { !$0.hasPrefix("UI") } ?? false
            arguments += ["--receiver", findsItself ? "current" : "hook"]
        }
        return arguments
    }

    /// What the bindable count means when the sources hold more than one module.
    public static func moduleNote(_ summary: Summary) -> String? {
        if let target = summary.targetModule { return "counted for target \(target): members of other modules bind only when they are public" }
        guard let modules = summary.bindableByModule, !modules.isEmpty else { return nil }
        let parts = modules.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map { "\($0.key) \($0.value)" }
        return "bindable by module: \(parts.joined(separator: ", ")). Generated code goes into one target and reaches other modules only through public members; pass --target <module> to count for it."
    }

    /// One line to paste into a shell, with the id quoted.
    public static func addCommand(_ candidate: Candidate) -> String {
        (["ergon", "add", shellQuoted(candidate.id)] + addArguments(candidate)).joined(separator: " ")
    }

    /// Quotes `text` for a POSIX shell so it pastes as one argument. Ids contain `#`, `(` and
    /// `:`, which a shell would otherwise read as a comment or syntax.
    public static func shellQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func describe(_ receiver: Receiver) -> String {
        guard receiver.kind != .none, let first = receiver.strategies.first else { return "" }
        switch first {
        case .staticMember: return "static"
        case .intentInit: return "intent init()"
        case .valueInput: return "self as input"
        case .staticFactory:
            guard let factory = receiver.factory else { return "factory" }
            return "\(receiver.type ?? "").\(factory.name)\(factory.isFunction ? "()" : "")"
        case .defaultInit: return "\(receiver.type ?? "")()"
        case .sharedInstance: return "\(receiver.type ?? "").\(receiver.instanceName ?? "shared")"
        case .liveObject: return "current \(receiver.type ?? "")"
        }
    }
}
