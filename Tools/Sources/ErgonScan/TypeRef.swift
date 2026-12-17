import SwiftSyntax

/// A small structural view of a Swift type, built from `TypeSyntax`. It never resolves
/// anything by compiling; resolution against scanned declarations happens in `TypeMapper`.
indirect enum TypeRef: Equatable, Sendable {
    /// Dotted path (`Foo.Bar`) with the generic arguments of the last component.
    case named([String], [TypeRef])
    case optional(TypeRef)
    case array(TypeRef)
    case dictionary(TypeRef, TypeRef)
    case function
    case tuple([TypeRef])
    /// `some P` or `any P`.
    case someOrAny(String, TypeRef)
    case composition([TypeRef])
    case metatype
    case other(String)

    static func from(_ type: TypeSyntax) -> TypeRef {
        if let t = type.as(IdentifierTypeSyntax.self) {
            return normalize(path: [strip(t.name.text)], args: arguments(t.genericArgumentClause))
        }
        if let t = type.as(MemberTypeSyntax.self) {
            if case let .named(path, _) = from(t.baseType) {
                return normalize(path: path + [strip(t.name.text)], args: arguments(t.genericArgumentClause))
            }
            return .other(t.trimmedDescription)
        }
        if let t = type.as(OptionalTypeSyntax.self) { return .optional(from(t.wrappedType)) }
        if let t = type.as(ImplicitlyUnwrappedOptionalTypeSyntax.self) { return .optional(from(t.wrappedType)) }
        if let t = type.as(ArrayTypeSyntax.self) { return .array(from(t.element)) }
        if let t = type.as(DictionaryTypeSyntax.self) { return .dictionary(from(t.key), from(t.value)) }
        if type.is(FunctionTypeSyntax.self) { return .function }
        if let t = type.as(AttributedTypeSyntax.self) { return from(t.baseType) }
        if let t = type.as(TupleTypeSyntax.self) {
            let elements = Array(t.elements)
            if elements.isEmpty { return .named(["Void"], []) }
            if elements.count == 1, elements[0].firstName == nil, elements[0].ellipsis == nil {
                return from(elements[0].type)
            }
            return .tuple(elements.map { from($0.type) })
        }
        if let t = type.as(SomeOrAnyTypeSyntax.self) {
            return .someOrAny(t.someOrAnySpecifier.text, from(t.constraint))
        }
        if let t = type.as(CompositionTypeSyntax.self) {
            return .composition(t.elements.map { from($0.type) })
        }
        if type.is(MetatypeTypeSyntax.self) { return .metatype }
        return .other(type.trimmedDescription)
    }

    private static func arguments(_ clause: GenericArgumentClauseSyntax?) -> [TypeRef] {
        guard let clause else { return [] }
        return clause.arguments.map { argument in
            if let type = Syntax(argument.argument).as(TypeSyntax.self) { return from(type) }
            return .other(Syntax(argument.argument).trimmedDescription)
        }
    }

    private static func strip(_ name: String) -> String {
        name.hasPrefix("`") && name.hasSuffix("`") && name.count > 1 ? String(name.dropFirst().dropLast()) : name
    }

    private static func normalize(path: [String], args: [TypeRef]) -> TypeRef {
        var path = path
        if path.count > 1, ["Swift", "Foundation"].contains(path[0]) { path.removeFirst() }
        if path.count == 1 {
            switch (path[0], args.count) {
            case ("Optional", 1): return .optional(args[0])
            case ("Array", 1), ("Set", 1), ("ContiguousArray", 1): return .array(args[0])
            case ("Dictionary", 2): return .dictionary(args[0], args[1])
            default: break
            }
        }
        return .named(path, args)
    }

    var isOptional: Bool {
        if case .optional = self { return true }
        return false
    }

    /// True when any part of the type is a function type.
    var containsFunction: Bool {
        switch self {
        case .function: return true
        case let .optional(t), let .array(t), let .someOrAny(_, t): return t.containsFunction
        case let .dictionary(k, v): return k.containsFunction || v.containsFunction
        case let .tuple(ts), let .composition(ts): return ts.contains { $0.containsFunction }
        case let .named(_, args): return args.contains { $0.containsFunction }
        default: return false
        }
    }
}
