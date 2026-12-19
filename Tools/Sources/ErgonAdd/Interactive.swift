import ErgonScan
import ErgonVerify
import Foundation

/// `ergon add` with no candidate id: lists the bindable candidates of a scan, asks which to add,
/// whether each one reads or writes, and its tool name. A pure function of the scan, the actions
/// already in ergon.json, and the answers: it reads no stdin, touches no file, and never exits.
/// Nothing is written until the caller passes each `Choice.request` to `Workspace.add`.
///
/// Every name, type, and hint shown comes from scanned source, so it is printed only after
/// `strip` removes control and format characters. Doc comments are never printed.
public enum InteractiveAdd {
    public struct Choice: Sendable, Equatable {
        public var candidateID: String
        /// The default the developer accepted, or the name they typed.
        public var name: String
        public var effect: ErgonManifest.Action.Effect
        /// Compact JSON for `ergon call <name> --arguments '<json>'`, with an example value for
        /// each required input. nil when a required input has no simple example.
        public var suggestedArguments: String?

        /// What to pass to `Workspace.add`. Fields the picker does not ask about (`ergonPath`,
        /// `target`, `limits`, and the rest) are left for the caller to fill from its flags.
        /// A read chosen here was confirmed by typing `read` after its effect hints were shown.
        public var request: AddRequest {
            var request = AddRequest(candidateID: candidateID, name: name, effect: effect)
            request.acceptEffect = effect == .read
            return request
        }
    }

    public enum Outcome: Sendable, Equatable {
        case selected([Choice])
        /// One line to print. Nothing was chosen, so nothing may be written.
        case cancelled(String)
    }

    /// How many answers each question takes before the whole session is cancelled. It also ends
    /// a session fed by an endless stream such as `yes |`.
    static let maxAttempts = 3

    static let selectionPrompt = "Select (for example 1,3 or 2-4; empty cancels): "
    static let effectIntro = "A read runs without asking the app's user. A write asks Approve or Deny in the app every time."
    static let endOfInput = "Input ended before every question was answered. Nothing was added."

    /// Runs the picker.
    /// - Parameters:
    ///   - existing: the actions already in ergon.json. Their candidates are listed as selected
    ///     and cannot be picked; their names cannot be reused.
    ///   - readLine: shows `prompt` without a newline and returns the next line typed, or nil at
    ///     end of input.
    ///   - write: prints one line; the text has no trailing newline.
    public static func run(report: ScanReport, existing: [ErgonManifest.Action],
                           readLine: (_ prompt: String) -> String?, write: (_ line: String) -> Void) -> Outcome {
        let selectedIDs = Set(existing.map(\.id))
        let bindable = report.candidates.filter { $0.binding.status == .bindable }
        let pickable = bindable.filter { !selectedIDs.contains($0.id) }
        guard !pickable.isEmpty else {
            return .cancelled(nothingToPick(candidates: report.candidates.count, bindable: bindable.count))
        }
        for line in listing(bindable, selectedIDs: selectedIDs, notBindable: report.candidates.count - bindable.count) {
            write(line)
        }

        do throws(Stop) {
            let picked: [Candidate] = try ask(selectionPrompt, giveUp: "No valid selection after \(maxAttempts) tries. Nothing was added.",
                                              readLine: readLine, write: write) { (answer: String) throws(Stop) -> Reply<[Candidate]> in
                if answer.isEmpty { throw Stop(reason: "Nothing selected.") }
                switch parseSelection(answer, count: pickable.count) {
                case let .accept(numbers): return .accept(numbers.map { pickable[$0 - 1] })
                case let .retry(problem): return .retry(problem)
                }
            }

            // Tool name -> the rest of "<name> is already ...", for the collision message.
            var taken: [String: String] = [:]
            for action in existing { taken[action.name] = "the name of a tool in ergon.json (\(symbol(ofID: action.id)))" }
            var choices: [Choice] = []
            write(effectIntro)
            for candidate in picked {
                let symbol = symbol(ofID: candidate.id)
                let effect = try askEffect(candidate, symbol: symbol, readLine: readLine, write: write)
                let name = try askName(candidate, symbol: symbol, taken: taken, readLine: readLine, write: write)
                taken[name] = "the name you gave \(symbol)"
                choices.append(Choice(candidateID: candidate.id, name: name, effect: effect,
                                      suggestedArguments: suggestedArguments(for: candidate)))
            }
            write("Selected:")
            for choice in choices {
                write("  \(choice.name) (\(choice.effect == .read ? "read" : "write, asks in the app"))")
            }
            return .selected(choices)
        } catch {
            return .cancelled(error.reason)
        }
    }

    // MARK: Questions

    enum Reply<Value> {
        case accept(Value)
        /// Printed, then the question is asked again.
        case retry(String)
    }

    private struct Stop: Error {
        var reason: String
    }

    /// Asks `prompt` until `interpret` accepts the trimmed answer, at most `maxAttempts` times.
    /// End of input cancels the session; so does `interpret` throwing `Stop`.
    private static func ask<Value>(_ prompt: String, giveUp: String,
                                   readLine: (String) -> String?, write: (String) -> Void,
                                   interpret: (String) throws(Stop) -> Reply<Value>) throws(Stop) -> Value {
        for _ in 0..<maxAttempts {
            guard let line = readLine(prompt) else { throw Stop(reason: endOfInput) }
            switch try interpret(line.trimmingCharacters(in: .whitespacesAndNewlines)) {
            case let .accept(value): return value
            case let .retry(message): write(message)
            }
        }
        throw Stop(reason: giveUp)
    }

    /// Read or write. A read on a candidate with effect hints needs the word `read` typed after
    /// the hints are shown: an agent could otherwise change things with nobody asked.
    private static func askEffect(_ candidate: Candidate, symbol: String,
                                  readLine: (String) -> String?, write: (String) -> Void) throws(Stop) -> ErgonManifest.Action.Effect {
        try ask("\(symbol): read or write? [r/w] ",
                giveUp: "No read or write answer for \(symbol) after \(maxAttempts) tries. Nothing was added.",
                readLine: readLine, write: write) { (answer: String) throws(Stop) -> Reply<ErgonManifest.Action.Effect> in
            switch answer.lowercased() {
            case "w", "write":
                return .accept(.write)
            case "r", "read":
                // Every hint code is side-effect evidence (see HintScanner), so any hint asks.
                guard !candidate.effectHints.isEmpty else { return .accept(.read) }
                write("The scan found signs that \(symbol) changes something:")
                for hint in candidate.effectHints { write("  " + describe(hint)) }
                write("As a read, an agent can call it and nobody is asked.")
                guard let confirm = readLine("Type read to add it as a read anyway, w for a write, or Enter to choose again: ") else {
                    throw Stop(reason: endOfInput)
                }
                switch confirm.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                case "read": return .accept(.read)
                case "w", "write": return .accept(.write)
                default: return .retry("Not added as a read. Choose again.")
                }
            default:
                return .retry("Answer r for read or w for write.")
            }
        }
    }

    /// The tool name, with the default `Workspace.add` would use when it is valid and free.
    private static func askName(_ candidate: Candidate, symbol: String, taken: [String: String],
                                readLine: (String) -> String?, write: (String) -> Void) throws(Stop) -> String {
        var fallback: String? = defaultToolName(candidate)
        if let proposed = fallback, let problem = nameProblem(proposed, taken: taken) {
            write("No default name for \(symbol): \(problem)")
            fallback = nil
        }
        return try ask(fallback.map { "Tool name [\($0)]: " } ?? "Tool name: ",
                       giveUp: "No usable tool name for \(symbol) after \(maxAttempts) tries. Nothing was added.",
                       readLine: readLine, write: write) { answer in
            if answer.isEmpty {
                if let fallback { return .accept(fallback) }
                return .retry("Type a name.")
            }
            if let problem = nameProblem(answer, taken: taken) { return .retry(problem) }
            return .accept(answer)
        }
    }

    // MARK: Parsing and checks

    /// Numbers and ranges such as `1,3`, `2-4`, or `4, 1 - 2`, as sorted unique numbers.
    static func parseSelection(_ text: String, count: Int) -> Reply<[Int]> {
        let normalized = text.replacingOccurrences(of: #"\s*-\s*"#, with: "-", options: .regularExpression)
        let tokens = normalized.split { $0 == "," || $0.isWhitespace }
        guard !tokens.isEmpty else { return .retry("Type numbers from the list, such as 1,3 or 2-4.") }
        var chosen = Set<Int>()
        for token in tokens {
            let shown = strip(String(token), limit: 20)
            let parts = token.split(separator: "-", omittingEmptySubsequences: false)
            guard parts.count <= 2, let low = Int(parts[0]), let high = Int(parts[parts.count - 1]) else {
                return .retry("\(shown) is not a number or a range. Type numbers from the list, such as 1,3 or 2-4.")
            }
            guard low <= high else { return .retry("\(shown) runs backwards. Write it as \(high)-\(low).") }
            guard low >= 1, high <= count else {
                return .retry(count == 1 ? "\(shown) is not in the list. The only choice is 1." : "\(shown) is not in the list. Choose from 1 to \(count).")
            }
            chosen.formUnion(low...high)
        }
        return .accept(chosen.sorted())
    }

    /// Why `name` cannot be a tool name here, or nil.
    static func nameProblem(_ name: String, taken: [String: String]) -> String? {
        guard isValidToolName(name) else {
            return "\(strip(name, limit: 64)) is not a valid tool name. Start with a letter and use only letters, digits, and _ (at most 64)."
        }
        if let owner = taken[name] { return "\(name) is already \(owner)." }
        return nil
    }

    /// The rule `Workspace.add` checks with `^[A-Za-z][A-Za-z0-9_]{0,63}$`, written out so a
    /// trailing newline cannot slip past `$`.
    static func isValidToolName(_ name: String) -> Bool {
        let scalars = Array(name.unicodeScalars)
        guard let first = scalars.first, scalars.count <= 64, first.isASCII, first.properties.isAlphabetic else { return false }
        return scalars.allSatisfy { $0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0) || $0 == "_") }
    }

    /// The name `Workspace.add` gives a candidate when no --name is passed. Mirrors
    /// `Workspace.defaultName`, which is reached only through a `Workspace` and so a folder on
    /// disk. A test keeps the two equal.
    static func defaultToolName(_ candidate: Candidate) -> String {
        if candidate.kind == .appIntent {
            var name = candidate.signature.name
            if name.hasSuffix("Intent"), name.count > 6 { name = String(name.dropLast(6)) }
            return name.prefix(1).lowercased() + name.dropFirst()
        }
        return candidate.signature.name
    }

    // MARK: Example arguments

    /// Compact JSON with an example for each required input, or nil when one has no simple
    /// example. Optional inputs are left out: the call is valid without them.
    public static func suggestedArguments(for candidate: Candidate) -> String? {
        var fields: [String: JSON] = [:]
        for input in candidate.binding.inputs where input.required {
            // The name is printed inside the command; refuse names that strip would change.
            guard strip(input.name, limit: Int.max) == input.name, let value = example(input.type) else { return nil }
            fields[input.name] = value
        }
        return JSON.object(fields).compactText
    }

    /// String, Int, Double, Bool, a String enum's first case, or a one-element array of one of
    /// those. nil for anything else, including strings with a format such as a date.
    static func example(_ type: ErgonType, inArray: Bool = false) -> JSON? {
        switch type {
        case .string(_, format: nil): return .string("example")
        case .boolean: return .bool(true)
        case .integer: return .integer(1)
        case .number: return .double(1.5)
        case let .enumeration(_, "string", cases), let .enumeration(_, "case", cases): return cases.first.map { .string($0.rawValue) }
        case let .optional(wrapped): return example(wrapped, inArray: inArray)
        case let .array(element) where !inArray: return example(element, inArray: true).map { .array([$0]) }
        default: return nil
        }
    }

    // MARK: Text

    static func listing(_ bindable: [Candidate], selectedIDs: Set<String>, notBindable: Int) -> [String] {
        var count = 0
        let labels = bindable.map { candidate -> String in
            if selectedIDs.contains(candidate.id) { return "-" }
            count += 1
            return String(count)
        }
        let symbols = bindable.map { symbol(ofID: $0.id) }
        let numberWidth = String(count).count
        let symbolWidth = min(symbols.map(\.count).max() ?? 0, 48)
        var lines = ["Candidates that can become tools:"]
        for (index, candidate) in bindable.enumerated() {
            var line = "  " + String(repeating: " ", count: max(0, numberWidth - labels[index].count)) + labels[index]
                + "  " + pad(symbols[index], symbolWidth) + "  " + pad(kindLabel(candidate.kind), 13) + "  " + types(candidate)
            var codes: [String] = []
            for hint in candidate.effectHints where !codes.contains(hint.code.rawValue) { codes.append(hint.code.rawValue) }
            if !codes.isEmpty { line += "  hints: " + codes.joined(separator: ", ") }
            if selectedIDs.contains(candidate.id) { line += "  selected" }
            lines.append(line)
        }
        if notBindable > 0 {
            lines.append("\(notBindable) \(notBindable == 1 ? "candidate is" : "candidates are") not bindable; `ergon scan` shows why.")
        }
        return lines
    }

    static func nothingToPick(candidates: Int, bindable: Int) -> String {
        if candidates == 0 { return "The scan found no candidates. Run `ergon scan` to see what it read." }
        if bindable == 0 {
            return "\(candidates == 1 ? "The one candidate" : "None of the \(candidates) candidates") can become a tool yet. Run `ergon scan` to see why."
        }
        return "\(bindable == 1 ? "The one bindable candidate is" : "All \(bindable) bindable candidates are") already in ergon.json. "
            + "Run `ergon list` to see them, or `ergon scan` for the rest."
    }

    static func kindLabel(_ kind: Candidate.Kind) -> String {
        switch kind {
        case .appIntent: "App Intent"
        case .function: "function"
        case .method: "method"
        case .staticMethod: "static method"
        case .computedProperty: "property"
        }
    }

    /// Inputs and result as the tool sees them, in the form `ergon scan` prints.
    static func types(_ candidate: Candidate) -> String {
        let inputs = candidate.binding.inputs.map { "\($0.name): \($0.type.shortDescription)\($0.required ? "" : " (optional)")" }
        return strip("(\(inputs.joined(separator: ", "))) -> \(candidate.binding.output?.shortDescription ?? "?")", limit: 120)
    }

    static func describe(_ hint: EffectHint) -> String {
        "\(hint.code.rawValue): \(strip(hint.evidence, limit: 100))" + (hint.line.map { " (line \($0))" } ?? "")
    }

    /// The part of a candidate id after `#`, such as `Store.add(_:to:)`, ready to print.
    static func symbol(ofID id: String) -> String {
        strip(id.split(separator: "#", maxSplits: 1).last.map(String.init) ?? id, limit: 80)
    }

    /// `text` without control, format (bidi overrides, zero-width), separator, private-use, or
    /// unassigned characters, cut to `limit` characters. Scanned text passes through this before
    /// it is printed, so an escape sequence in a raw identifier cannot reach the terminal.
    static func strip(_ text: String, limit: Int) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .surrogate, .unassigned: continue
            default: scalars.append(scalar)
            }
        }
        let result = String(scalars)
        return result.count > limit ? String(result.prefix(max(0, limit - 3))) + "..." : result
    }

    private static func pad(_ text: String, _ width: Int) -> String {
        text + String(repeating: " ", count: max(0, width - text.count))
    }
}
