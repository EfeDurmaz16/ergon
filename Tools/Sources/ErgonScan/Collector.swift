import SwiftParser
import SwiftSyntax

// Pass 1: walk one parsed file and record declarations as plain data. Nothing here evaluates,
// compiles, or imports scanned code. Function and accessor bodies are only read to collect
// effect evidence; they are never descended into for declarations (local declarations are not
// callable from generated code).

enum DeclKind: String, Sendable { case `struct`, `class`, `enum`, actor, `protocol`, `extension` }

struct StoredProperty: Sendable {
    var name: String
    var type: TypeRef?
    var typeText: String?
    var hasInitializer: Bool
    var isLet: Bool
    /// Has a property wrapper or macro attribute, such as `@Published`.
    var hasWrapper: Bool = false
    /// The type an initializer builds, when nothing else says: `let defaultAccount = Account(accountID: "local")`.
    var madeType: String? = nil
}

struct InitInfo: Sendable {
    var requiredParameterCount: Int
    var isPrivate: Bool
    var isFailable: Bool
    /// Argument labels, `_` for none.
    var labels: [String] = []
    var isAsync: Bool = false
    var isThrowing: Bool = false
    /// What the body visibly does besides setting the object's own properties.
    var effects: [EffectHint] = []
}

struct StaticInstance: Sendable {
    var name: String
    var typeText: String?
    var initializerText: String?
}

struct IntentParameterRaw: Sendable {
    var name: String
    var type: TypeRef?
    var typeText: String
    var title: String?
    var description: String?
    var defaultValue: String?
    /// `optionsProvider:` as written, such as `ColorOptions()`.
    var optionsProvider: String?
    /// `inclusiveRange: (low, high)` when both are number literals.
    var minimum: Double?
    var maximum: Double?
}

struct EnumCaseRaw: Sendable {
    var name: String
    var rawValue: String?
    var hasAssociatedValues: Bool
}

/// A type declaration or an extension. Extensions are merged into their type after all files
/// are read.
struct ContainerRaw: Sendable {
    var kind: DeclKind
    /// For types: the qualified name. For extensions: the extended path as written.
    var path: [String]
    var file: String
    var moduleHint: String?
    var inherited: [String]
    var genericParameters: [String]
    var hasWhereClause: Bool
    var isPrivate: Bool
    var accessLevel: String
    var attributes: [String]
    var line: Int
    var column: Int
    var docComment: String?
    var storedProperties: [StoredProperty] = []
    var enumCases: [EnumCaseRaw] = []
    var inits: [InitInfo] = []
    var staticInstances: [StaticInstance] = []
    /// Other objects a type keeps for the whole run: `static let history = PlacementHistory()`.
    var staticObjects: [StaticInstance] = []
    /// title, description, openAppWhenRun, authenticationPolicy, supportedModes, isDiscoverable.
    var intentStatics: [String: String] = [:]
    var intentParameters: [IntentParameterRaw] = []

    var qualifiedName: String { path.joined(separator: ".") }
}

struct ParameterRaw: Sendable {
    var model: Parameter
    var type: TypeRef
}

struct MemberRaw: Sendable {
    enum Kind: Sendable { case function, computedProperty }

    var kind: Kind
    var name: String
    var file: String
    var moduleHint: String?
    var line: Int
    var column: Int
    var conditions: [String]
    /// Enclosing container path (type path, or extension target path). Empty at top level.
    var enclosingPath: [String]
    var enclosingKind: DeclKind?
    var enclosingGenericParameters: [String]
    var enclosingHasWhereClause: Bool
    var parameters: [ParameterRaw]
    var returnType: TypeRef?
    var signature: Signature
    var isUnavailable: Bool
    var hints: [EffectHint]
    var docComment: String?
    var docTruncated: Bool
    /// `override func`: the superclass, often a framework class, declares it.
    var isOverride = false
    /// Parameters whose name appears in the body. nil when there is no body to read.
    var parametersRead: Set<String>? = nil
    /// The calls the body makes, for following effects through the module.
    var calls: [CallRaw] = []
    /// `Type.shared` style accesses and names the body does not declare, for finding what it
    /// reads from the running app.
    var outsideReads: Set<String> = []
    /// What the body reads that only the running app has, set after every file is parsed.
    var liveState: [String] = []
    /// Simple names of the error types the body throws itself.
    var thrown: Set<String> = []
    /// Of those, the ones whose text will not reach a client. Set after every file is parsed.
    var silentErrors: [String] = []
}

/// One call in a body.
struct CallRaw: Sendable {
    enum Receiver: Sendable, Equatable { case own, type(String), local, other }
    var name: String
    var argumentCount: Int
    var receiver: Receiver
    /// The first name of the receiver expression, as in `store` for `store.items.removeAll()`.
    var root: String?
    var callee: String
    var line: Int
    /// The result is not used.
    var discarded: Bool
    /// Made on a local whose origin or type is only partly known. Followed, never reported as an unexplained call.
    var viaLocal = false
}

struct FileRecords: Sendable {
    var containers: [ContainerRaw] = []
    var members: [MemberRaw] = []
    /// Qualified alias name to target.
    var typeAliases: [String: TypeRef] = [:]
    var skipped: [String: Int] = [:]
    /// Stored variables at file scope: objects the app keeps for its whole run.
    var globals: [GlobalRaw] = []
    /// Modules the file imports, in source order.
    var imports: [String] = []
}

/// `let modules: [Module] = [...]` at file scope.
struct GlobalRaw: Sendable {
    var name: String
    var typeText: String?
    var initializerText: String?
    var file: String
    var moduleHint: String?
    var line: Int
    var isPrivate: Bool
    var isVar = false
}

private struct Scope {
    var kind: DeclKind
    var path: [String]
    var genericParameters: [String]
    var hasWhereClause: Bool
    var isPrivate: Bool
    /// Access a member gets when it has no modifier: an extension's explicit access, else internal.
    var memberDefaultAccess: String
    var containerIndex: Int
}

let accessKeywords: Set<String> = ["private", "fileprivate", "internal", "package", "public", "open"]
private let intentStaticNames: Set<String> = [
    "title", "description", "openAppWhenRun", "authenticationPolicy", "supportedModes", "isDiscoverable",
    // `defaultQuery` names an entity's query type; `parameterSummary` is the sentence Shortcuts shows.
    "defaultQuery", "parameterSummary",
]
private let instanceNames: Set<String> = ["shared", "default", "standard", "current", "main", "instance", "sharedInstance"]
let maxDocCommentLength = 4096

final class Collector: SyntaxVisitor {
    private let file: String
    private let moduleHint: String?
    private let converter: SourceLocationConverter
    private var scopes: [Scope] = []
    private var conditions: [String] = []
    private(set) var records = FileRecords()

    init(file: String, moduleHint: String?, tree: SourceFileSyntax) {
        self.file = file
        self.moduleHint = moduleHint
        self.converter = SourceLocationConverter(fileName: file, tree: tree)
        super.init(viewMode: .sourceAccurate)
    }

    static func collect(file: String, moduleHint: String?, source: String) -> FileRecords {
        let tree = Parser.parse(source: source)
        let collector = Collector(file: file, moduleHint: moduleHint, tree: tree)
        collector.walk(tree)
        return collector.records
    }

    private func skip(_ reason: String) { records.skipped[reason, default: 0] += 1 }

    override func visit(_ node: ImportDeclSyntax) -> SyntaxVisitorContinueKind {
        records.imports.append(collapse(node.path.trimmedDescription))
        return .skipChildren
    }

    // MARK: Conditional compilation

    override func visit(_ node: IfConfigClauseSyntax) -> SyntaxVisitorContinueKind {
        let keyword = node.poundKeyword.text
        conditions.append(node.condition.map { "\(keyword) \(collapse($0.trimmedDescription))" } ?? keyword)
        return .visitChildren
    }

    override func visitPost(_ node: IfConfigClauseSyntax) { conditions.removeLast() }

    // MARK: Bodies are never searched for declarations

    override func visit(_ node: CodeBlockSyntax) -> SyntaxVisitorContinueKind { .skipChildren }
    override func visit(_ node: ClosureExprSyntax) -> SyntaxVisitorContinueKind { .skipChildren }
    override func visit(_ node: MacroExpansionDeclSyntax) -> SyntaxVisitorContinueKind { .skipChildren }

    // MARK: Types

    private func pushType(kind: DeclKind, name: TokenSyntax, modifiers: DeclModifierListSyntax,
                          attributes: AttributeListSyntax, inheritance: InheritanceClauseSyntax?,
                          generics: GenericParameterClauseSyntax?, whereClause: GenericWhereClauseSyntax?) {
        let parent = scopes.last
        let path = (parent?.path ?? []) + [stripTicks(name.text)]
        let isPrivate = (parent?.isPrivate ?? false) || isPrivateModifier(modifiers)
        let generic = generics?.parameters.map { $0.name.text } ?? []
        let location = converter.location(for: name.positionAfterSkippingLeadingTrivia)
        let container = ContainerRaw(
            kind: kind, path: path, file: file, moduleHint: moduleHint,
            inherited: inheritedNames(inheritance), genericParameters: generic,
            hasWhereClause: whereClause != nil, isPrivate: isPrivate, accessLevel: accessLevel(modifiers),
            attributes: attributeTexts(attributes), line: location.line, column: location.column,
            docComment: docComment(Syntax(name.parent ?? Syntax(name))).text)
        records.containers.append(container)
        scopes.append(Scope(kind: kind, path: path,
                            genericParameters: (parent?.genericParameters ?? []) + generic,
                            hasWhereClause: whereClause != nil || (parent?.hasWhereClause ?? false),
                            isPrivate: isPrivate, memberDefaultAccess: "internal",
                            containerIndex: records.containers.count - 1))
    }

    override func visit(_ node: StructDeclSyntax) -> SyntaxVisitorContinueKind {
        pushType(kind: .struct, name: node.name, modifiers: node.modifiers, attributes: node.attributes,
                 inheritance: node.inheritanceClause, generics: node.genericParameterClause, whereClause: node.genericWhereClause)
        return .visitChildren
    }
    override func visitPost(_ node: StructDeclSyntax) { scopes.removeLast() }

    override func visit(_ node: ClassDeclSyntax) -> SyntaxVisitorContinueKind {
        pushType(kind: .class, name: node.name, modifiers: node.modifiers, attributes: node.attributes,
                 inheritance: node.inheritanceClause, generics: node.genericParameterClause, whereClause: node.genericWhereClause)
        return .visitChildren
    }
    override func visitPost(_ node: ClassDeclSyntax) { scopes.removeLast() }

    override func visit(_ node: EnumDeclSyntax) -> SyntaxVisitorContinueKind {
        pushType(kind: .enum, name: node.name, modifiers: node.modifiers, attributes: node.attributes,
                 inheritance: node.inheritanceClause, generics: node.genericParameterClause, whereClause: node.genericWhereClause)
        return .visitChildren
    }
    override func visitPost(_ node: EnumDeclSyntax) { scopes.removeLast() }

    override func visit(_ node: ActorDeclSyntax) -> SyntaxVisitorContinueKind {
        pushType(kind: .actor, name: node.name, modifiers: node.modifiers, attributes: node.attributes,
                 inheritance: node.inheritanceClause, generics: node.genericParameterClause, whereClause: node.genericWhereClause)
        return .visitChildren
    }
    override func visitPost(_ node: ActorDeclSyntax) { scopes.removeLast() }

    override func visit(_ node: ProtocolDeclSyntax) -> SyntaxVisitorContinueKind {
        pushType(kind: .protocol, name: node.name, modifiers: node.modifiers, attributes: node.attributes,
                 inheritance: node.inheritanceClause, generics: nil, whereClause: node.genericWhereClause)
        return .visitChildren
    }
    override func visitPost(_ node: ProtocolDeclSyntax) { scopes.removeLast() }

    override func visit(_ node: ExtensionDeclSyntax) -> SyntaxVisitorContinueKind {
        let path: [String]
        if case let .named(p, _) = TypeRef.from(node.extendedType) { path = p } else { path = [collapse(node.extendedType.trimmedDescription)] }
        let isPrivate = isPrivateModifier(node.modifiers)
        records.containers.append(ContainerRaw(
            kind: .extension, path: path, file: file, moduleHint: moduleHint,
            inherited: inheritedNames(node.inheritanceClause), genericParameters: [],
            hasWhereClause: node.genericWhereClause != nil, isPrivate: isPrivate, accessLevel: accessLevel(node.modifiers),
            attributes: attributeTexts(node.attributes), line: 0, column: 0, docComment: nil))
        scopes.append(Scope(kind: .extension, path: path, genericParameters: [],
                            hasWhereClause: node.genericWhereClause != nil, isPrivate: isPrivate,
                            memberDefaultAccess: explicitAccess(node.modifiers) ?? "internal",
                            containerIndex: records.containers.count - 1))
        return .visitChildren
    }
    override func visitPost(_ node: ExtensionDeclSyntax) { scopes.removeLast() }

    override func visit(_ node: TypeAliasDeclSyntax) -> SyntaxVisitorContinueKind {
        let path = (scopes.last?.path ?? []) + [stripTicks(node.name.text)]
        records.typeAliases[path.joined(separator: ".")] = TypeRef.from(node.initializer.value)
        return .skipChildren
    }

    override func visit(_ node: EnumCaseDeclSyntax) -> SyntaxVisitorContinueKind {
        guard let scope = scopes.last else { return .skipChildren }
        for element in node.elements {
            let raw = element.rawValue.map { literalText($0.value) ?? collapse($0.value.trimmedDescription) }
            records.containers[scope.containerIndex].enumCases.append(
                EnumCaseRaw(name: stripTicks(element.name.text), rawValue: raw, hasAssociatedValues: element.parameterClause != nil))
        }
        return .skipChildren
    }

    override func visit(_ node: InitializerDeclSyntax) -> SyntaxVisitorContinueKind {
        guard let scope = scopes.last, scope.kind != .protocol else { return .skipChildren }
        let required = node.signature.parameterClause.parameters.filter { $0.defaultValue == nil }.count
        records.containers[scope.containerIndex].inits.append(
            InitInfo(requiredParameterCount: required, isPrivate: isPrivateModifier(node.modifiers),
                     isFailable: node.optionalMark != nil,
                     labels: node.signature.parameterClause.parameters.map { stripTicks($0.firstName.text) },
                     isAsync: node.signature.effectSpecifiers?.asyncSpecifier != nil,
                     isThrowing: node.signature.effectSpecifiers?.throwsClause != nil,
                     effects: HintScanner.scan(body: node.body.map(Syntax.init),
                                               parameterNames: node.signature.parameterClause.parameters.map { ($0.secondName ?? $0.firstName).text },
                                               converter: converter).filter { $0.code != .assignsState }))
        return .skipChildren
    }

    override func visit(_ node: SubscriptDeclSyntax) -> SyntaxVisitorContinueKind {
        skip("subscript")
        return .skipChildren
    }

    // MARK: Functions

    override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
        let scope = scopes.last
        if scope?.kind == .protocol { skip("protocol requirement"); return .skipChildren }
        let name = stripTicks(node.name.text)
        guard let first = name.unicodeScalars.first, first == "_" || first.properties.isAlphabetic else {
            skip("operator function")
            return .skipChildren
        }
        let modifiers = modifierNames(node.modifiers)
        let isStatic = modifiers.contains("static") || modifiers.contains("class")
        let isMutating = modifiers.contains("mutating")
        let attributes = attributeTexts(node.attributes)

        var parameters: [ParameterRaw] = []
        for p in node.signature.parameterClause.parameters {
            let firstName = stripTicks(p.firstName.text)
            let internalName = p.secondName.map { stripTicks($0.text) } ?? firstName
            let isInout = p.type.as(AttributedTypeSyntax.self)?.specifiers.tokens(viewMode: .sourceAccurate)
                .contains { $0.tokenKind == .keyword(.inout) } ?? false
            var typeAttributes: [String] = []
            if let attributed = p.type.as(AttributedTypeSyntax.self) {
                typeAttributes = attributeTexts(attributed.attributes)
            }
            let model = Parameter(
                label: firstName == "_" ? nil : firstName, name: internalName,
                type: collapse(p.type.trimmedDescription),
                defaultValue: p.defaultValue.map { collapse($0.value.trimmedDescription) },
                isVariadic: p.ellipsis != nil, isInout: isInout,
                attributes: attributeTexts(p.attributes) + typeAttributes)
            parameters.append(ParameterRaw(model: model, type: TypeRef.from(p.type)))
        }

        let effects = node.signature.effectSpecifiers
        let throwsClause = effects?.throwsClause
        let throwsKind: Signature.ThrowsKind
        if let throwsClause {
            if throwsClause.throwsSpecifier.tokenKind == .keyword(.rethrows) { throwsKind = .rethrows }
            else if throwsClause.type != nil { throwsKind = .typed }
            else { throwsKind = .throws }
        } else { throwsKind = .none }

        let returnType = node.signature.returnClause?.type
        let access = explicitAccess(node.modifiers) ?? scope?.memberDefaultAccess ?? "internal"
        let signature = Signature(
            name: name, text: declarationText(node.with(\.body, nil)),
            parameters: parameters.map(\.model),
            returnType: returnType.map { collapse($0.trimmedDescription) },
            isAsync: effects?.asyncSpecifier != nil, throwsKind: throwsKind,
            thrownType: throwsClause?.type.map { collapse($0.trimmedDescription) },
            genericParameters: node.genericParameterClause?.parameters.map {
                GenericParameter(name: $0.name.text, constraint: $0.inheritedType.map { collapse($0.trimmedDescription) })
            } ?? [],
            whereClause: node.genericWhereClause.map { collapse($0.trimmedDescription) },
            attributes: attributes, accessLevel: access,
            effectiveAccessLevel: effectiveAccess(access, scope: scope),
            isStatic: isStatic, isMutating: isMutating, hasSetter: nil)

        let isVoid = returnType == nil || returnType.map({ TypeRef.from($0) }) == .named(["Void"], [])
        let facts = HintScanner.facts(body: node.body.map(Syntax.init), parameterNames: parameters.map(\.model.name), converter: converter,
                                      returnsValue: !isVoid)
        var hints = facts.hints
        if isMutating { hints.insert(EffectHint(code: .mutating, evidence: "mutating func", line: nil), at: 0) }
        if let verb = writeVerb(name) { hints.insert(EffectHint(code: .nameSuggestsWrite, evidence: verb, line: nil), at: 0) }
        if returnType == nil || returnType.map({ TypeRef.from($0) }) == .named(["Void"], []) {
            hints.append(EffectHint(code: .returnsNothing, evidence: "returns Void", line: nil))
        }

        let location = converter.location(for: node.name.positionAfterSkippingLeadingTrivia)
        let doc = docComment(Syntax(node))
        records.members.append(MemberRaw(
            kind: .function, name: name, file: file, moduleHint: moduleHint,
            line: location.line, column: location.column, conditions: conditions,
            enclosingPath: scope?.path ?? [], enclosingKind: scope?.kind,
            enclosingGenericParameters: scope?.genericParameters ?? [],
            enclosingHasWhereClause: scope?.hasWhereClause ?? false,
            parameters: parameters, returnType: returnType.map { TypeRef.from($0) },
            signature: signature, isUnavailable: isUnavailable(attributes),
            hints: dedupe(hints), docComment: doc.text, docTruncated: doc.truncated,
            isOverride: modifiers.contains("override"),
            parametersRead: node.body.map { body in
                let names = Set(parameters.map(\.model.name))
                var read: Set<String> = []
                for token in body.tokens(viewMode: .sourceAccurate) {
                    if case let .identifier(text) = token.tokenKind, names.contains(stripTicks(text)) { read.insert(stripTicks(text)) }
                }
                return read
            },
            calls: facts.calls, outsideReads: facts.reads, thrown: facts.thrown))
        return .skipChildren
    }

    // MARK: Properties

    override func visit(_ node: VariableDeclSyntax) -> SyntaxVisitorContinueKind {
        let scope = scopes.last
        let modifiers = modifierNames(node.modifiers)
        let isStatic = modifiers.contains("static") || modifiers.contains("class")
        let attributes = attributeTexts(node.attributes)
        let bindings = Array(node.bindings)
        let isLet = node.bindingSpecifier.tokenKind == .keyword(.let)

        for (index, binding) in bindings.enumerated() {
            guard let pattern = binding.pattern.as(IdentifierPatternSyntax.self) else { continue }
            let name = stripTicks(pattern.identifier.text)
            // `var a, b: Int` puts the annotation on the last binding.
            let annotation = binding.typeAnnotation?.type ?? bindings[index...].first(where: { $0.typeAnnotation != nil })?.typeAnnotation?.type

            var getter: AccessorDeclSyntax?
            var getterBody: Syntax?
            var hasSetter = false
            var isComputed = false
            switch binding.accessorBlock?.accessors {
            case let .getter(items)?:
                isComputed = true
                getterBody = Syntax(items)
            case let .accessors(list)?:
                for accessor in list {
                    switch accessor.accessorSpecifier.tokenKind {
                    case .keyword(.get), .keyword(._read):
                        isComputed = true
                        getter = accessor
                        getterBody = accessor.body.map(Syntax.init)
                    case .keyword(.set), .keyword(._modify), .keyword(.unsafeMutableAddress):
                        isComputed = true
                        hasSetter = true
                    default: break
                    }
                }
            case nil: break
            }

            if scope?.kind == .protocol {
                skip("protocol requirement")
                continue
            }

            if !isComputed {
                guard let scope else {
                    records.globals.append(GlobalRaw(
                        name: name, typeText: annotation.map { collapse($0.trimmedDescription) },
                        initializerText: binding.initializer.map { String(collapse($0.value.trimmedDescription).prefix(80)) },
                        file: file, moduleHint: moduleHint,
                        line: converter.location(for: pattern.identifier.positionAfterSkippingLeadingTrivia).line,
                        isPrivate: isPrivateModifier(node.modifiers), isVar: !isLet))
                    continue
                }
                if isStatic {
                    if intentStaticNames.contains(name), let value = binding.initializer?.value {
                        records.containers[scope.containerIndex].intentStatics[name] = literalText(value) ?? collapse(value.trimmedDescription)
                    }
                    if instanceNames.contains(name) {
                        records.containers[scope.containerIndex].staticInstances.append(StaticInstance(
                            name: name, typeText: annotation.map { collapse($0.trimmedDescription) },
                            initializerText: binding.initializer.map { collapse($0.value.trimmedDescription) }))
                    } else if !isPrivateModifier(node.modifiers), let value = binding.initializer?.value.as(FunctionCallExprSyntax.self),
                              let made = value.calledExpression.as(DeclReferenceExprSyntax.self)?.baseName.text, made.first?.isUppercase == true {
                        records.containers[scope.containerIndex].staticObjects.append(StaticInstance(
                            name: name, typeText: annotation.map { collapse($0.trimmedDescription) } ?? made, initializerText: nil))
                    }
                    continue
                }
                records.containers[scope.containerIndex].storedProperties.append(StoredProperty(
                    name: name, type: annotation.map { TypeRef.from($0) } ?? binding.initializer.flatMap { inferredType($0.value) },
                    typeText: annotation.map { collapse($0.trimmedDescription) },
                    hasInitializer: binding.initializer != nil, isLet: isLet,
                    hasWrapper: !node.attributes.isEmpty,
                    madeType: (binding.initializer?.value.as(FunctionCallExprSyntax.self)?.calledExpression.as(DeclReferenceExprSyntax.self)?.baseName.text)
                        .flatMap { $0.first?.isUppercase == true ? $0 : nil }))
                if let parameter = node.attributes.compactMap({ $0.as(AttributeSyntax.self) })
                    .first(where: { $0.attributeName.trimmedDescription == "Parameter" }) {
                    records.containers[scope.containerIndex].intentParameters.append(
                        intentParameter(name: name, annotation: annotation, attribute: parameter, initializer: binding.initializer?.value))
                }
                continue
            }

            // Computed property.
            if isStatic, let scope, intentStaticNames.contains(name), let body = getterBody, let expression = singleExpression(body) {
                records.containers[scope.containerIndex].intentStatics[name] = literalText(expression) ?? collapse(expression.trimmedDescription)
            }
            if name == "body", let annotation, annotation.is(SomeOrAnyTypeSyntax.self) {
                skip("SwiftUI body")
                continue
            }
            guard let annotation else { skip("computed property without a type"); continue }

            let effects = getter?.effectSpecifiers
            let throwsClause = effects?.throwsClause
            let throwsKind: Signature.ThrowsKind = throwsClause == nil ? .none : (throwsClause?.type != nil ? .typed : .throws)
            let access = explicitAccess(node.modifiers) ?? scope?.memberDefaultAccess ?? "internal"
            var effectWords: [String] = []
            if effects?.asyncSpecifier != nil { effectWords.append("async") }
            if let throwsClause { effectWords.append(collapse(throwsClause.trimmedDescription)) }
            let prefix = (attributes + modifiers).joined(separator: " ")
            let accessorText = (["get"] + effectWords).joined(separator: " ") + (hasSetter ? " set" : "")
            let text = (prefix.isEmpty ? "" : prefix + " ") + "var \(name): \(collapse(annotation.trimmedDescription)) { \(accessorText) }"

            let signature = Signature(
                name: name, text: text, parameters: [], returnType: collapse(annotation.trimmedDescription),
                isAsync: effects?.asyncSpecifier != nil, throwsKind: throwsKind,
                thrownType: throwsClause?.type.map { collapse($0.trimmedDescription) },
                genericParameters: [], whereClause: nil, attributes: attributes, accessLevel: access,
                effectiveAccessLevel: effectiveAccess(access, scope: scope),
                isStatic: isStatic, isMutating: getter?.modifiers.contains { $0.name.tokenKind == .keyword(.mutating) } ?? false,
                hasSetter: hasSetter)
            let facts = HintScanner.facts(body: getterBody, parameterNames: [], converter: converter)
            var hints = facts.hints
            if signature.isMutating { hints.insert(EffectHint(code: .mutating, evidence: "mutating get", line: nil), at: 0) }
            let location = converter.location(for: pattern.identifier.positionAfterSkippingLeadingTrivia)
            let doc = docComment(Syntax(node))
            records.members.append(MemberRaw(
                kind: .computedProperty, name: name, file: file, moduleHint: moduleHint,
                line: location.line, column: location.column, conditions: conditions,
                enclosingPath: scope?.path ?? [], enclosingKind: scope?.kind,
                enclosingGenericParameters: scope?.genericParameters ?? [],
                enclosingHasWhereClause: scope?.hasWhereClause ?? false,
                parameters: [], returnType: TypeRef.from(annotation), signature: signature,
                isUnavailable: isUnavailable(attributes), hints: dedupe(hints),
                docComment: doc.text, docTruncated: doc.truncated, calls: facts.calls, outsideReads: facts.reads, thrown: facts.thrown))
        }
        return .skipChildren
    }

    private func intentParameter(name: String, annotation: TypeSyntax?, attribute: AttributeSyntax, initializer: ExprSyntax?) -> IntentParameterRaw {
        var title: String?
        var description: String?
        var defaultValue = initializer.map { collapse($0.trimmedDescription) }
        var optionsProvider: String?
        var minimum: Double?
        var maximum: Double?
        if case let .argumentList(arguments)? = attribute.arguments {
            for argument in arguments {
                switch argument.label?.text {
                case "title": title = literalText(argument.expression) ?? collapse(argument.expression.trimmedDescription)
                case "description": description = literalText(argument.expression) ?? collapse(argument.expression.trimmedDescription)
                case "default": defaultValue = collapse(argument.expression.trimmedDescription)
                case "optionsProvider": optionsProvider = collapse(argument.expression.trimmedDescription)
                case "inclusiveRange":
                    if let tuple = argument.expression.as(TupleExprSyntax.self), tuple.elements.count == 2 {
                        let numbers = tuple.elements.map { Double(collapse($0.expression.trimmedDescription).replacingOccurrences(of: "_", with: "")) }
                        if let low = numbers[0], let high = numbers[1], low <= high { minimum = low; maximum = high }
                    }
                default: break
                }
            }
        }
        return IntentParameterRaw(
            name: name, type: annotation.map { TypeRef.from($0) },
            typeText: annotation.map { collapse($0.trimmedDescription) } ?? "(inferred)",
            title: title, description: description, defaultValue: defaultValue,
            optionsProvider: optionsProvider, minimum: minimum, maximum: maximum)
    }

    // MARK: Helpers

    private func effectiveAccess(_ own: String, scope: Scope?) -> String {
        if own == "private" || own == "fileprivate" { return own }
        if scope?.isPrivate == true { return "fileprivate" }
        return own
    }

    private func docComment(_ node: Syntax) -> (text: String?, truncated: Bool) {
        var lines: [String] = []
        for piece in node.leadingTrivia {
            switch piece {
            case let .docLineComment(text):
                var line = Substring(text).dropFirst(3)
                if line.first == " " { line = line.dropFirst() }
                lines.append(String(line))
            case let .docBlockComment(text):
                var body = Substring(text).dropFirst(3)
                if body.hasSuffix("*/") { body = body.dropLast(2) }
                for raw in body.split(separator: "\n", omittingEmptySubsequences: false) {
                    var line = raw.drop { $0 == " " || $0 == "\t" }
                    if line.first == "*" { line = line.dropFirst() }
                    if line.first == " " { line = line.dropFirst() }
                    lines.append(String(line))
                }
            default: break
            }
        }
        let text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return (nil, false) }
        if text.count > maxDocCommentLength { return (String(text.prefix(maxDocCommentLength)), true) }
        return (text, false)
    }
}

// MARK: - Shared syntax helpers

func stripTicks(_ name: String) -> String {
    name.hasPrefix("`") && name.hasSuffix("`") && name.count > 1 ? String(name.dropFirst().dropLast()) : name
}

func collapse(_ text: String) -> String {
    text.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" || $0 == "\r" }).joined(separator: " ")
}

func modifierNames(_ modifiers: DeclModifierListSyntax) -> [String] {
    modifiers.map { modifier in
        modifier.detail.map { "\(modifier.name.text)(\($0.detail.text))" } ?? modifier.name.text
    }
}

func accessLevel(_ modifiers: DeclModifierListSyntax) -> String {
    explicitAccess(modifiers) ?? "internal"
}

func explicitAccess(_ modifiers: DeclModifierListSyntax) -> String? {
    modifiers.first { accessKeywords.contains($0.name.text) && $0.detail == nil }?.name.text
}

func isPrivateModifier(_ modifiers: DeclModifierListSyntax) -> Bool {
    let access = accessLevel(modifiers)
    return access == "private" || access == "fileprivate"
}

func attributeTexts(_ attributes: AttributeListSyntax) -> [String] {
    attributes.compactMap { $0.as(AttributeSyntax.self).map { collapse($0.trimmedDescription) } }
}

func isUnavailable(_ attributes: [String]) -> Bool {
    attributes.contains { $0.hasPrefix("@available") && ($0.contains("unavailable") || $0.contains("obsoleted")) }
}

func inheritedNames(_ clause: InheritanceClauseSyntax?) -> [String] {
    guard let clause else { return [] }
    var names: [String] = []
    for inherited in clause.inheritedTypes {
        switch TypeRef.from(inherited.type) {
        case let .named(path, _): names.append(path.joined(separator: "."))
        case let .composition(parts):
            for case let .named(path, _) in parts { names.append(path.joined(separator: ".")) }
        default: names.append(collapse(inherited.type.trimmedDescription))
        }
    }
    return names
}

/// Text of a plain string literal (or a call wrapping one, like `IntentDescription("...")`).
/// Returns nil when the expression contains interpolation or no literal.
func literalText(_ expression: ExprSyntax) -> String? {
    if let literal = expression.as(StringLiteralExprSyntax.self) {
        var parts: [String] = []
        for segment in literal.segments {
            guard let text = segment.as(StringSegmentSyntax.self) else { return nil }
            parts.append(text.content.text)
        }
        return parts.joined()
    }
    if let call = expression.as(FunctionCallExprSyntax.self), let first = call.arguments.first {
        return literalText(first.expression)
    }
    if let integer = expression.as(IntegerLiteralExprSyntax.self) { return integer.literal.text }
    if let prefix = expression.as(PrefixOperatorExprSyntax.self), prefix.operator.text == "-",
       let integer = prefix.expression.as(IntegerLiteralExprSyntax.self) { return "-" + integer.literal.text }
    return nil
}

func singleExpression(_ body: Syntax) -> ExprSyntax? {
    let items: CodeBlockItemListSyntax
    if let list = body.as(CodeBlockItemListSyntax.self) { items = list }
    else if let block = body.as(CodeBlockSyntax.self) { items = block.statements }
    else { return nil }
    guard items.count == 1, let item = items.first else { return nil }
    if let expression = item.item.as(ExprSyntax.self) { return expression }
    if let statement = item.item.as(ReturnStmtSyntax.self) { return statement.expression }
    return nil
}

/// The declaration with every run of trivia (whitespace, comments) turned into one space.
func declarationText(_ node: some SyntaxProtocol) -> String {
    var output = ""
    for token in node.tokens(viewMode: .sourceAccurate) {
        if !token.leadingTrivia.isEmpty, !output.isEmpty, output.last != " " { output += " " }
        output += token.text
        if !token.trailingTrivia.isEmpty { output += " " }
    }
    return output.trimmingCharacters(in: .whitespaces)
}

private let writeVerbs: Set<String> = [
    "delete", "remove", "set", "save", "write", "send", "clear", "reset", "update", "create", "add",
    "insert", "move", "rename", "post", "upload", "open", "close", "quit", "terminate", "kill",
    "publish", "purchase", "pay", "buy", "submit", "apply", "replace", "append", "toggle", "select",
    "copy", "paste", "cut", "undo", "redo", "import", "export", "share", "archive", "trash", "empty",
    "destroy", "drop", "push", "commit", "install", "uninstall", "enable", "disable", "start", "stop",
    "play", "pause", "launch", "run", "execute", "schedule", "cancel", "mark", "store", "change", "edit",
    "follow", "unfollow", "like", "unlike", "favorite", "unfavorite", "boost", "block", "mute", "reply",
    "pin", "unpin", "bookmark", "flush", "sync", "lock", "unlock", "register", "unregister", "revert",
]

/// The leading lowercase word of a camelCase or snake_case name when it is a write-like verb.
func writeVerb(_ name: String) -> String? {
    var word = ""
    for (index, character) in name.enumerated() {
        if character == "_" { if word.isEmpty { continue } else { break } }
        if index > 0, character.isUppercase, !word.isEmpty { break }
        word.append(Character(character.lowercased()))
    }
    return writeVerbs.contains(word) ? word : nil
}

func dedupe(_ hints: [EffectHint]) -> [EffectHint] {
    var seen = Set<String>()
    var output: [EffectHint] = []
    for hint in hints where seen.insert("\(hint.code.rawValue)|\(hint.evidence)").inserted {
        output.append(hint)
        if output.count == 12 { break }
    }
    return output
}

import Foundation

/// The type of a stored property written without one, when its initial value leaves no doubt:
/// a literal, or a call with no arguments on a type name, such as `UUID()` or `[String]()`.
/// Anything else stays unknown, because a failable or overloaded initializer could change it.
func inferredType(_ value: ExprSyntax) -> TypeRef? {
    if value.is(StringLiteralExprSyntax.self) { return .named(["String"], []) }
    if value.is(BooleanLiteralExprSyntax.self) { return .named(["Bool"], []) }
    if value.is(IntegerLiteralExprSyntax.self) { return .named(["Int"], []) }
    if value.is(FloatLiteralExprSyntax.self) { return .named(["Double"], []) }
    if let prefix = value.as(PrefixOperatorExprSyntax.self), prefix.operator.text == "-" {
        return inferredType(prefix.expression)
    }
    guard let call = value.as(FunctionCallExprSyntax.self), call.arguments.isEmpty, call.trailingClosure == nil else { return nil }
    func typeName(_ expression: ExprSyntax) -> [String]? {
        if let reference = expression.as(DeclReferenceExprSyntax.self) {
            let name = reference.baseName.text
            return name.first?.isUppercase == true ? [name] : nil
        }
        if let member = expression.as(MemberAccessExprSyntax.self), let base = member.base, let path = typeName(base) {
            let name = member.declName.baseName.text
            return name.first?.isUppercase == true ? path + [name] : nil
        }
        return nil
    }
    if let path = typeName(call.calledExpression) { return .named(path, []) }
    if let array = call.calledExpression.as(ArrayExprSyntax.self), array.elements.count == 1,
       let element = array.elements.first.flatMap({ typeName($0.expression) }) {
        return .array(.named(element, []))
    }
    return nil
}
