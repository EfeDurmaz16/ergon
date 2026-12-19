import Foundation

// The few lines of Swift that make a not-bindable candidate bindable, for the reasons a
// developer meets most: a private member, a type with no instance to call on, a mutating member.
//
// Each suggestion is built from the scanned signature alone. It adds code next to the
// developer's own and never changes theirs. `<#...#>` is an editor placeholder: the one spot
// only the developer can fill in.

enum Suggestions {
    /// Fills `suggestion` on the issues of `candidate` that have a paste-ready answer.
    static func attach(to candidate: inout Candidate) {
        guard candidate.binding.status == .notBindable, candidate.kind != .appIntent else { return }
        for index in candidate.binding.issues.indices {
            let issue = candidate.binding.issues[index]
            switch issue.code {
            case .privateAccess where issue.subject == "declaration": candidate.binding.issues[index].suggestion = door(candidate)
            case .needsReceiver where issue.message.hasPrefix("instance member needs a receiver"):
                candidate.binding.issues[index].suggestion = finder(candidate)
            case .mutatingMember: candidate.binding.issues[index].suggestion = copyingForm(candidate)
            default: break
            }
        }
    }

    /// The name a wrapper gets: `ergon` plus the member name, so it sorts apart from the app's own API.
    static func wrapperName(_ member: String) -> String {
        "ergon" + member.prefix(1).uppercased() + member.dropFirst()
    }

    // MARK: Patterns

    /// An internal member in the same file that calls the private one. Swift lets an extension
    /// in the same file reach `private` members, so nothing of the developer's changes.
    private static func door(_ candidate: Candidate) -> String? {
        let signature = candidate.signature
        guard signature.accessLevel == "private" || signature.accessLevel == "fileprivate" else { return nil }
        guard let shape = Shape(candidate) else { return nil }
        let name = wrapperName(signature.name)
        let body: String
        if candidate.kind == .computedProperty {
            guard !signature.isAsync, signature.throwsKind == .none, let type = signature.returnType else { return nil }
            body = "\(shape.modifiers)var \(name): \(type) { \(signature.name) }"
        } else {
            body = "\(shape.modifiers)func \(name)(\(shape.declared))\(shape.effects)\(shape.result) { \(shape.call(signature.name)) }"
        }
        let note = "// In \(candidate.file): an internal door to the private `\(signature.name)`."
        return wrap(body, in: shape.owner, note: note)
    }

    /// A static function that returns the instance tools act on. Scan then binds every instance
    /// member of the type through it.
    private static func finder(_ candidate: Candidate) -> String? {
        guard let owner = candidate.binding.receiver.type, !owner.isEmpty, candidate.signature.genericParameters.isEmpty else { return nil }
        let simple = owner.split(separator: ".").last.map(String.init) ?? owner
        let lines = [
            "/// The \(simple) that tools act on.",
            "static func current() -> \(owner) { <#the \(simple) your app already holds#> }",
        ]
        return wrap(lines.joined(separator: "\n"), in: owner, note: "// Anywhere in the app: tells Ergon which \(simple) to call.")
    }

    /// A non-mutating twin that changes a copy and returns it.
    private static func copyingForm(_ candidate: Candidate) -> String? {
        let signature = candidate.signature
        guard candidate.kind != .computedProperty, signature.returnType == nil || signature.returnType == "Void",
              let shape = Shape(candidate), let owner = shape.owner, !signature.isStatic else { return nil }
        let name = wrapperName(signature.name)
        let lines = [
            "func \(name)(\(shape.declared))\(shape.effects) -> \(owner) {",
            "    var copy = self",
            "    \(shape.call("copy." + signature.name, qualified: true))",
            "    return copy",
            "}",
        ]
        return wrap(lines.joined(separator: "\n"), in: owner, note: "// Anywhere in the app: the same change on a copy, returned as the result.")
    }

    private static func wrap(_ body: String, in owner: String?, note: String) -> String {
        guard let owner else { return note + "\n" + body }
        let indented = body.split(separator: "\n", omittingEmptySubsequences: false).map { "    " + $0 }.joined(separator: "\n")
        return "\(note)\nextension \(owner) {\n\(indented)\n}"
    }

    /// The parts of a signature a wrapper repeats.
    private struct Shape {
        /// The enclosing type path, nil for a top-level function.
        var owner: String?
        var modifiers = ""
        var declared: String
        var arguments: String
        var effects = ""
        var result = ""
        var prefix = ""

        init?(_ candidate: Candidate) {
            let signature = candidate.signature
            guard signature.genericParameters.isEmpty, signature.whereClause == nil, signature.throwsKind != .rethrows,
                  !signature.parameters.contains(where: { $0.isInout || $0.isVariadic }) else { return nil }
            let path = candidate.qualifiedName.split(separator: ".").map(String.init)
            owner = path.count > 1 ? path.dropLast().joined(separator: ".") : nil
            if signature.attributes.contains(where: { $0.hasPrefix("@MainActor") }) { modifiers += "@MainActor " }
            if signature.isStatic { modifiers += "static " }
            declared = signature.parameters.map { parameter in
                let label = parameter.label == parameter.name ? parameter.name : "\(parameter.label ?? "_") \(parameter.name)"
                let attributes = parameter.attributes.isEmpty ? "" : parameter.attributes.joined(separator: " ") + " "
                return "\(label): \(attributes)\(parameter.type)" + (parameter.defaultValue.map { " = \($0)" } ?? "")
            }.joined(separator: ", ")
            arguments = signature.parameters.map { ($0.label.map { "\($0): " } ?? "") + $0.name }.joined(separator: ", ")
            if signature.isAsync { effects += " async"; prefix = "await " }
            if signature.throwsKind != .none {
                effects += signature.thrownType.map { " throws(\($0))" } ?? " throws"
                prefix = "try " + prefix
            }
            if let type = signature.returnType, type != "Void", type != "()" { result = " -> \(type)" }
        }

        func call(_ name: String, qualified: Bool = false) -> String { "\(prefix)\(name)(\(arguments))" }
    }
}
