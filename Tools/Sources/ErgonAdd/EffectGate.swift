import ErgonScan
import Foundation

/// A read runs with nobody asked, so a function that changes something must not become a read
/// by accident. The scanner's effect hints are the evidence: `ergon add --read` refuses while a
/// hint is not accepted, and `--accept-effect` records the codes the developer saw.
///
/// Hints are evidence, not proof. A function with no hint can still change data, and one with a
/// hint can be harmless. The gate makes the developer look; it does not decide for them.
public enum EffectGate {
    /// One read whose function shows side-effect evidence the developer has not accepted.
    public struct Finding: Sendable, Equatable {
        public var tool: String
        public var id: String
        public var hints: [EffectHint]

        /// One line for `ergon verify` and `ergon doctor`.
        public var summary: String {
            let codes = EffectGate.codes(hints).joined(separator: ", ")
            return "\(tool) is a read, but its function shows signs of changing something (\(codes)). "
                + "Reads run with nobody asked. Make it a write with `ergon add \(ReportRenderer.shellQuoted(id)) --write`, "
                + "or accept what you saw with `--read --accept-effect`."
        }
    }

    static func codes(_ hints: [EffectHint]) -> [String] {
        Array(Set(hints.map(\.code.rawValue))).sorted()
    }

    /// The codes to record for this action, or an error when a read has a hint nobody accepted.
    /// Earlier acceptance carries over only from a read: a write turned into a read is new.
    static func accepted(
        _ candidate: Candidate, effect: ErgonManifest.Action.Effect, existing: ErgonManifest.Action?, acceptNow: Bool, name: String
    ) throws -> [String]? {
        guard effect == .read else { return nil }
        let present = codes(candidate.effectHints)
        guard !present.isEmpty else { return nil }
        let before = existing?.effect == .read ? Set(existing?.acceptedEffects ?? []) : []
        let missing = candidate.effectHints.filter { !acceptNow && !before.contains($0.code.rawValue) }
        guard missing.isEmpty else {
            throw AddError(
                (["\(name) was not added as a read. The scan found signs that it changes something:"]
                    + missing.map { "  " + InteractiveAdd.describe($0) }
                    + [
                        "A read runs with nobody asked. If it changes anything, add it with --write, and the app asks Approve or Deny.",
                        "If you read the code and it is safe as a read, pass --read --accept-effect, or put acceptEffect: true in its // @ErgonAction mark. ergon.json records what you accepted.",
                    ]).joined(separator: "\n"))
        }
        return present
    }

    /// Reads in `manifest` whose current source shows a hint that is not in their accepted list.
    public static func findings(_ manifest: ErgonManifest, report: ScanReport) -> [Finding] {
        manifest.actions.compactMap { action in
            guard action.effect == .read, let candidate = report.candidates.first(where: { $0.id == action.id }) else { return nil }
            let accepted = Set(action.acceptedEffects ?? [])
            let open = candidate.effectHints.filter { !accepted.contains($0.code.rawValue) }
            return open.isEmpty ? nil : Finding(tool: action.name, id: action.id, hints: open)
        }
    }
}
