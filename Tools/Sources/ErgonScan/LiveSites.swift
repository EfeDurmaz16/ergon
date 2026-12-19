import Foundation
import SwiftSyntax
import SwiftParser

/// Where a SwiftUI view hands one of its model objects to the rest of the app: a focused value
/// for menu commands, or Ergon's own `.ergonLive`.
///
/// SwiftUI gives focused values to the active app only, and an AI client calls while its own app
/// is in front. So a focused value cannot be read at call time. But the place where a view
/// publishes one is the place where each window names its own model, which is exactly where
/// `.ergonLive(model)` belongs.
public struct LiveSite: Equatable, Sendable {
    public enum Kind: String, Sendable {
        /// `.focusedValue`, `.focusedSceneValue`, `.focusedObject` or `.focusedSceneObject`.
        case focused
        /// `.ergonLive(model)`: the window already tells Ergon.
        case ergonLive
    }

    public var kind: Kind
    /// The modifier as written, such as `focusedSceneValue`.
    public var modifier: String
    /// The model's type, such as `Board`, from the property the view holds it in.
    public var type: String
    /// The expression passed to the modifier, such as `board`.
    public var expression: String
    /// The view that holds the model.
    public var view: String
    public var line: Int
    /// UTF-8 offset right after the modifier call's closing parenthesis.
    public var endOffset: Int
}

/// A type that keeps a model object in a property: the view a window shows, most of the time.
public struct LiveHolder: Equatable, Sendable {
    /// The model's type, such as `Board`.
    public var type: String
    /// The type that holds it, such as `BoardView`.
    public var view: String
    /// The property, such as `board`.
    public var property: String
    /// True when the property has a SwiftUI wrapper such as `@State` or `@StateObject`.
    public var isViewState: Bool
    public var line: Int
}

public enum LiveSites {
    /// What marks an edit `ergon add` made, so `ergon remove` can take it out again.
    public static let marker = "ergon:live"
    static let focusedModifiers: Set<String> = ["focusedValue", "focusedSceneValue", "focusedObject", "focusedSceneObject"]

    /// The sites in one source file, in source order.
    public static func find(in source: String) -> [LiveSite] {
        let tree = Parser.parse(source: source)
        let visitor = Visitor(converter: SourceLocationConverter(fileName: "", tree: tree))
        visitor.walk(tree)
        return visitor.sites.sorted { $0.endOffset < $1.endOffset }
    }

    /// The properties in one source file that hold a value of one of `types`.
    public static func holders(of types: Set<String>, in source: String) -> [LiveHolder] {
        let tree = Parser.parse(source: source)
        let visitor = Visitor(converter: SourceLocationConverter(fileName: "", tree: tree))
        visitor.walk(tree)
        return visitor.holders.filter { types.contains($0.type) }
    }

    /// `source` with `.ergonLive(model)` put after each focused value of one of `types` that
    /// the same view does not attach already, and without the ones an earlier run put in for a
    /// type no longer in `types`. Returns nil when nothing changes. Running it twice changes nothing more.
    public static func attach(_ types: Set<String>, in source: String) -> String? {
        let plain = strip(source)
        var edited = plain
        let sites = find(in: plain)
        let attached = Set(sites.filter { $0.kind == .ergonLive }.map { $0.view + "." + $0.expression })
        var seen = Set<String>()
        var insertions: [(offset: Int, text: String)] = []
        for site in sites where site.kind == .focused && types.contains(site.type) {
            let key = site.view + "." + site.expression
            guard !attached.contains(key), seen.insert(key).inserted else { continue }
            insertions.append((site.endOffset, ".ergonLive(\(site.expression)) /* \(marker) */"))
        }
        if !insertions.isEmpty {
            var bytes = Array(plain.utf8)
            for insertion in insertions.sorted(by: { $0.offset > $1.offset }) {
                bytes.insert(contentsOf: Array(insertion.text.utf8), at: insertion.offset)
            }
            edited = String(decoding: bytes, as: UTF8.self)
            if !importsErgon(edited) { edited = addImport(edited) }
        }
        return edited == source ? nil : edited
    }

    /// `source` without the edits of ``attach(_:in:)``.
    public static func strip(_ source: String) -> String {
        var text = source.replacingOccurrences(
            of: #"\.ergonLive\([^()\n]*\) /\* ergon:live \*/"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?m)^import ErgonMCP // ergon:live\n"#, with: "", options: .regularExpression)
        return text
    }

    static func importsErgon(_ source: String) -> Bool {
        source.range(of: #"(?m)^\s*(@\w+\s+)?import\s+(ErgonMCP|Ergon)\b"#, options: .regularExpression) != nil
    }

    /// After the last import, or first in the file.
    static func addImport(_ source: String) -> String {
        let tree = Parser.parse(source: source)
        var offset: Int?
        for item in tree.statements where item.item.is(ImportDeclSyntax.self) { offset = item.endPositionBeforeTrailingTrivia.utf8Offset }
        let line = "import ErgonMCP // \(marker)"
        guard let offset else { return line + "\n" + source }
        var bytes = Array(source.utf8)
        bytes.insert(contentsOf: Array(("\n" + line).utf8), at: offset)
        return String(decoding: bytes, as: UTF8.self)
    }

    private final class Visitor: SyntaxVisitor {
        let converter: SourceLocationConverter
        var sites: [LiveSite] = []
        var holders: [LiveHolder] = []
        private static let wrappers: Set<String> = ["State", "StateObject", "ObservedObject", "Bindable", "Environment", "EnvironmentObject"]
        /// The enclosing types, innermost last, each with its stored properties by name.
        private var scopes: [(name: String, properties: [String: String])] = []

        init(converter: SourceLocationConverter) {
            self.converter = converter
            super.init(viewMode: .sourceAccurate)
        }

        override func visit(_ node: StructDeclSyntax) -> SyntaxVisitorContinueKind { enter(node.name.text, node.memberBlock) }
        override func visitPost(_ node: StructDeclSyntax) { scopes.removeLast() }
        override func visit(_ node: ClassDeclSyntax) -> SyntaxVisitorContinueKind { enter(node.name.text, node.memberBlock) }
        override func visitPost(_ node: ClassDeclSyntax) { scopes.removeLast() }

        private func enter(_ name: String, _ members: MemberBlockSyntax) -> SyntaxVisitorContinueKind {
            var properties: [String: String] = [:]
            for member in members.members {
                guard let variable = member.decl.as(VariableDeclSyntax.self) else { continue }
                let wrapped = variable.attributes.contains { attribute in
                    attribute.as(AttributeSyntax.self).map { Self.wrappers.contains($0.attributeName.trimmedDescription) } ?? false
                }
                defer {
                    for binding in variable.bindings {
                        guard let property = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier.text, let type = properties[property] else { continue }
                        holders.append(LiveHolder(type: type, view: name, property: property, isViewState: wrapped,
                                                  line: converter.location(for: variable.positionAfterSkippingLeadingTrivia).line))
                    }
                }
                for binding in variable.bindings {
                    guard let name = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier.text else { continue }
                    if let type = binding.typeAnnotation?.type {
                        properties[name] = Self.plain(type.trimmedDescription)
                    } else if let call = binding.initializer?.value.as(FunctionCallExprSyntax.self),
                        let callee = call.calledExpression.as(DeclReferenceExprSyntax.self)?.baseName.text, callee.first?.isUppercase == true {
                        // `@State private var board = Board()`
                        properties[name] = callee
                    }
                }
            }
            scopes.append((name, properties))
            return .visitChildren
        }

        /// `Board?` and `Board!` are a `Board` here.
        private static func plain(_ type: String) -> String {
            var type = type
            while type.hasSuffix("?") || type.hasSuffix("!") { type.removeLast() }
            return type
        }

        override func visitPost(_ node: FunctionCallExprSyntax) {
            guard let member = node.calledExpression.as(MemberAccessExprSyntax.self), let scope = scopes.last else { return }
            let modifier = member.declName.baseName.text
            let kind: LiveSite.Kind
            if LiveSites.focusedModifiers.contains(modifier) { kind = .focused } else if modifier == "ergonLive" { kind = .ergonLive } else { return }
            // The value is the last argument: after the key path, or the only one.
            guard let argument = node.arguments.last?.expression else { return }
            var name: String?
            if let reference = argument.as(DeclReferenceExprSyntax.self) {
                name = reference.baseName.text
            } else if let access = argument.as(MemberAccessExprSyntax.self), access.base?.trimmedDescription == "self" {
                name = access.declName.baseName.text
            }
            guard let name, let type = scope.properties[name] else { return }
            let end = node.endPositionBeforeTrailingTrivia
            sites.append(LiveSite(
                kind: kind, modifier: modifier, type: type, expression: argument.trimmedDescription, view: scope.name,
                line: converter.location(for: end).line, endOffset: end.utf8Offset))
        }
    }
}
