import ErgonScan
import ErgonVerify
import Foundation

/// The cases `ergon verify` runs for a manifest, and the actions it leaves out with the reason.
public struct VerifyPlan: Sendable, Equatable {
    public var cases: [VerifyCase]
    /// Writes that carry an example. Verify calls reads only: a write needs in-app approval,
    /// and the app denies it without one. Skipped, never failed.
    public var skippedWrites: [String]
    /// Reads with no example.
    public var missingExamples: [String]
    /// Every selected write with the rules `ergon.json` records, for `ergon verify --writes`.
    public var writes: [WriteExpectation]
    /// The names of every selected read.
    public var reads: Set<String>

    public init(_ manifest: ErgonManifest) {
        cases = []
        skippedWrites = []
        missingExamples = []
        writes = []
        reads = []
        for action in manifest.actions {
            if action.effect == .write {
                let repeats: WriteExpectation.Repeats =
                    switch action.repeats {
                    case .exactlyOnce: .exactlyOnce
                    case .repeatable: .repeatable
                    case nil: .window
                    }
                writes.append(
                    WriteExpectation(
                        tool: action.name, arguments: action.verify?.arguments ?? .object([:]), strong: action.strong ?? false,
                        repeats: repeats, expected: action.verify?.expected))
            } else {
                reads.insert(action.name)
            }
            switch (action.effect, action.verify) {
            case (.write, _?): skippedWrites.append(action.name)
            case (.write, nil): break
            case (.read, let example?):
                cases.append(VerifyCase(tool: action.name, arguments: example.arguments, expected: example.expected))
            case (.read, nil): missingExamples.append(action.name)
            }
        }
    }

    /// Lines to print before the results.
    public var notes: [String] {
        var lines: [String] = []
        if !skippedWrites.isEmpty {
            lines.append("Skipped write\(skippedWrites.count == 1 ? "" : "s"): \(skippedWrites.joined(separator: ", ")). "
                + "verify calls reads only, because a write needs in-app approval. `ergon verify --writes` checks what each write promises.")
        }
        if !missingExamples.isEmpty {
            lines.append("No example for: \(missingExamples.joined(separator: ", ")). "
                + "Run `ergon call <tool> --arguments '{...}'` to see the result, then record it with the command it prints.")
        }
        return lines
    }
}

/// The `ergon add` command that records `value` as the expected result of `action`, ready to
/// paste. Arguments and values are compact JSON in single quotes.
public func recordExampleCommand(_ action: ErgonManifest.Action, arguments: JSON, value: JSON) -> String {
    [
        "ergon add", ReportRenderer.shellQuoted(action.id), "--\(action.effect.rawValue)",
        "--example", ReportRenderer.shellQuoted(arguments.compactText),
        "--expect", ReportRenderer.shellQuoted(value.compactText),
    ].joined(separator: " ")
}
