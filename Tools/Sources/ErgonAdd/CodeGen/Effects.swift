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

    /// Wraps the statements that call the app's code, so an error it throws reaches the client
    /// as a sentence and a code where one is safe to give. See `ToolFailure.report`.
    func reportingFailures(_ statements: [String]) -> [String] {
        ["do {"] + statements.map { "    " + $0 } + ["} catch {", "    throw ToolFailure.report(error)", "}"]
    }
}
