import ErgonScan
import Foundation

/// How a member action reaches the object it runs on.
extension CodeGenerator {
    struct ReceiverExpression {
        var text: String
        /// Extra `try`/`await` needed by the receiver itself (an async or throwing factory).
        var prefixTry: String
        var isEmpty: Bool { text.isEmpty }
    }

    func receiverExpression(_ candidate: Candidate) throws -> ReceiverExpression {
        let receiver = candidate.binding.receiver
        guard receiver.kind != .none else { return ReceiverExpression(text: "", prefixTry: "") }
        let type = receiver.type ?? ""
        switch receiver.strategies.first {
        case .staticMember?: return ReceiverExpression(text: type, prefixTry: "")
        case .sharedInstance?: return ReceiverExpression(text: "\(type).\(receiver.instanceName ?? "shared")", prefixTry: "")
        case .staticFactory?:
            guard let factory = receiver.factory else { throw NotGeneratable(description: "factory missing") }
            var extra = ""
            if factory.isThrowing && candidate.signature.throwsKind == .none { extra += "try " }
            if factory.isAsync && !candidate.signature.isAsync { extra += "await " }
            return ReceiverExpression(text: "\(type).\(factory.name)\(factory.isFunction ? "()" : "")", prefixTry: extra)
        case .valueInput?: return ReceiverExpression(text: "receiver", prefixTry: "")
        case .defaultInit?: return ReceiverExpression(text: "\(type)()", prefixTry: "")
        default: throw NotGeneratable(description: "no receiver strategy")
        }
    }
}
