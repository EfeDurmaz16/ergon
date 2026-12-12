import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros

public struct ReadMacro: PeerMacro {
    public static func expansion(
        of node: AttributeSyntax, providingPeersOf declaration: some DeclSyntaxProtocol,
        in context: some MacroExpansionContext
    ) throws -> [DeclSyntax] {
        guard let function = declaration.as(FunctionDeclSyntax.self),
            context.lexicalContext.isEmpty,
            case .identifier = function.name.tokenKind, !function.name.text.contains("`"),
            function.genericParameterClause == nil,
            function.signature.parameterClause.parameters.count == 1,
            let input = function.signature.parameterClause.parameters.first,
            case .identifier = input.firstName.tokenKind, !input.firstName.text.contains("`"), input.ellipsis == nil,
            function.signature.returnClause != nil,
            case .argumentList(let arguments) = node.arguments, arguments.count == 2,
            let description = arguments.first?.expression,
            let effect = arguments.last?.expression.as(MemberAccessExprSyntax.self),
            effect.base == nil, effect.declName.baseName.text == "read"
        else {
            throw MacroExpansionErrorMessage(
                "Expected a free function with one labeled argument, a result and explicit .read")
        }
        let name = function.name.trimmed
        let tool: DeclSyntax = """
            func \(name)Tool() -> DynamicTool {
                .read(\(literal: name.text), description: \(description),
                      argument: \(literal: input.firstName.text), run: \(name))
            }
            """
        return [tool]
    }
}
