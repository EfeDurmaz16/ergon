import ErgonScan
import Foundation

/// The `try` and `await` a generated call needs.
extension CodeGenerator {
    /// The keywords in front of a member call: those of the member itself, of the way its
    /// receiver is made, and of an actor's isolation. Always `try` before `await`.
    func callPrefix(_ candidate: Candidate) -> String {
        let signature = candidate.signature
        let receiver = candidate.binding.receiver
        var needsTry = signature.throwsKind != .none
        var needsAwait = signature.isAsync
        if receiver.kind == .instance {
            switch receiver.strategies.first {
            case .staticFactory?:
                needsTry = needsTry || receiver.factory?.isThrowing == true
                needsAwait = needsAwait || receiver.factory?.isAsync == true
            case .defaultInit?:
                needsTry = needsTry || receiver.initializer?.isThrowing == true
                needsAwait = needsAwait || receiver.initializer?.isAsync == true
            default: break
            }
            // An actor's own members are reached from outside with `await`, unless marked nonisolated.
            if receiver.isActor == true, !signature.text.split(separator: " ").contains("nonisolated") { needsAwait = true }
        }
        return (needsTry ? "try " : "") + (needsAwait ? "await " : "")
    }

    // MARK: Descriptions

    /// Carries what the source says about an input into its plan.
    func describe(_ plan: inout InputPlan, input: BoundInput, notes: [String: String]) {
        plan.note = notes[input.name]
        plan.textSearch = input.textSearch == true
    }

    // MARK: Paging

    /// Whether the tool hands out its result one page at a time: a read whose result is an
    /// array, unless the function already has an input named `limit` or `offset`.
    func pages(_ action: ErgonManifest.Action, output: ErgonType?, taken: [String]) -> Bool {
        guard action.effect == .read, case .array? = output else { return false }
        return !taken.contains("limit") && !taken.contains("offset")
    }

    /// The two inputs of a paged read, as they appear in the published schema. The numbers are
    /// `ResultPage.defaultLimit` and `ResultPage.maxLimit` in ErgonCore.
    static let pageSchema = [
        ".input(\"limit\", Int.self, description: \"limit: most items to return, 50 unless given\", optional: true, limits: InputLimits(minimum: 1, maximum: 200))",
        ".input(\"offset\", Int.self, description: \"offset: items to skip, to get the next page\", optional: true, limits: InputLimits(minimum: 0))",
    ]

    static let pageDecoding = [
        "let pageLimit: Int? = try inputs.optional(\"limit\")",
        "let pageOffset: Int? = try inputs.optional(\"offset\")",
    ]

    /// Wraps the statements that call the app's code, so an error it throws reaches the client
    /// as a sentence and a code where one is safe to give. See `ToolFailure.report`.
    func reportingFailures(_ statements: [String]) -> [String] {
        ["do {"] + statements.map { "    " + $0 } + ["} catch {", "    throw ToolFailure.report(error)", "}"]
    }
}
