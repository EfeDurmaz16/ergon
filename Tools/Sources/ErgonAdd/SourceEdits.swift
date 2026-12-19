import Foundation
import SwiftParser
import SwiftSyntax

// Minimal, position-based edits of developer files. Each edit changes as few lines as possible
// and is idempotent: applying it to its own output returns the same text.

private func splice(_ text: String, _ edits: [(start: Int, end: Int, replacement: String)]) -> String {
    var bytes = Array(text.utf8)
    for edit in edits.sorted(by: { $0.start > $1.start }) {
        bytes.replaceSubrange(edit.start..<edit.end, with: Array(edit.replacement.utf8))
    }
    return String(decoding: bytes, as: UTF8.self)
}

private func lineStart(_ bytes: [UInt8], _ offset: Int) -> Int {
    var index = offset
    while index > 0, bytes[index - 1] != UInt8(ascii: "\n") { index -= 1 }
    return index
}

private func column(_ text: String, _ offset: Int) -> Int {
    let bytes = Array(text.utf8)
    return offset - lineStart(bytes, offset)
}

// MARK: - @main

/// Attributes that mark the app's entry type. `@NSApplicationMain` and `@UIApplicationMain` come from
/// Xcode templates before Swift 5.10; `@main` on the same delegate class starts the app the same way.
let entryAttributes: Set<String> = ["main", "NSApplicationMain", "UIApplicationMain"]

private final class MainFinder: SyntaxVisitor {
    var found: [(name: String, attribute: AttributeSyntax?, decl: DeclSyntax)] = []
    init() { super.init(viewMode: .sourceAccurate) }

    private func check(_ name: TokenSyntax, _ attributes: AttributeListSyntax, _ decl: DeclSyntax) {
        let main = attributes.compactMap { $0.as(AttributeSyntax.self) }.first { entryAttributes.contains($0.attributeName.trimmedDescription) }
        found.append((name.text, main, decl))
    }
    override func visit(_ node: StructDeclSyntax) -> SyntaxVisitorContinueKind { check(node.name, node.attributes, DeclSyntax(node)); return .skipChildren }
    override func visit(_ node: ClassDeclSyntax) -> SyntaxVisitorContinueKind { check(node.name, node.attributes, DeclSyntax(node)); return .skipChildren }
    override func visit(_ node: EnumDeclSyntax) -> SyntaxVisitorContinueKind { check(node.name, node.attributes, DeclSyntax(node)); return .skipChildren }
    override func visit(_ node: ActorDeclSyntax) -> SyntaxVisitorContinueKind { check(node.name, node.attributes, DeclSyntax(node)); return .skipChildren }
    override func visit(_ node: CodeBlockSyntax) -> SyntaxVisitorContinueKind { .skipChildren }
}

private func topLevelTypes(_ text: String) -> [(name: String, attribute: AttributeSyntax?, decl: DeclSyntax)] {
    let finder = MainFinder()
    finder.walk(Parser.parse(source: text))
    return finder.found
}

/// The name of the type marked `@main` in this file, if any.
func mainType(in text: String) -> String? {
    topLevelTypes(text).first { $0.attribute != nil }?.name
}

/// The entry attribute's name in this file, such as `main` or `NSApplicationMain`, if any.
func mainAttribute(in text: String) -> String? {
    topLevelTypes(text).first { $0.attribute != nil }?.attribute?.attributeName.trimmedDescription
}

/// Removes `@main` from `typeName`. When the attribute is alone on its line, the line goes.
func removeMainAttribute(_ text: String, typeName: String) -> String {
    guard let attribute = topLevelTypes(text).first(where: { $0.name == typeName })?.attribute else { return text }
    let bytes = Array(text.utf8)
    let start = attribute.positionAfterSkippingLeadingTrivia.utf8Offset
    var end = attribute.endPositionBeforeTrailingTrivia.utf8Offset
    let lineBegin = lineStart(bytes, start)
    let before = bytes[lineBegin..<start].allSatisfy { $0 == UInt8(ascii: " ") || $0 == UInt8(ascii: "\t") }
    var after = end
    while after < bytes.count, bytes[after] == UInt8(ascii: " ") || bytes[after] == UInt8(ascii: "\t") { after += 1 }
    if before, after < bytes.count, bytes[after] == UInt8(ascii: "\n") {
        return splice(text, [(lineBegin, after + 1, "")])
    }
    end = after
    return splice(text, [(start, end, "")])
}

/// Puts `@main` (or the attribute the app had, such as `@NSApplicationMain`) back on its own line above `typeName`.
func restoreMainAttribute(_ text: String, typeName: String, attribute: String = "main") -> String {
    guard let type = topLevelTypes(text).first(where: { $0.name == typeName }), type.attribute == nil else { return text }
    let start = type.decl.positionAfterSkippingLeadingTrivia.utf8Offset
    let indent = String(repeating: " ", count: column(text, start))
    return splice(text, [(start, start, "@\(attribute)\n" + indent)])
}

// MARK: - main.swift

let entryMarker = "// ergon:entry"

/// Inserts (or refreshes) the serve call right after the imports of a `main.swift`. Passing nil
/// removes the inserted lines.
func editMainSwift(_ text: String, appName: String?, live: Bool = false, about: String? = nil, limits: String = "") -> String {
    var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    lines.removeAll { $0.hasSuffix(entryMarker) }
    let cleaned = lines.joined(separator: "\n")
    guard let appName else { return cleaned }
    let tree = Parser.parse(source: cleaned)
    var insertAt = 0
    for item in tree.statements {
        if item.item.is(ImportDeclSyntax.self) {
            insertAt = item.endPositionBeforeTrailingTrivia.utf8Offset
        }
    }
    let socket = live ? ", liveSocket: \(literal(appName)), whenAppIsClosed: .readsOnly" : ""
    var call = "MCPServer.serveIfRequested(name: \(literal(appName)), actions: ErgonActions.all, reads: ErgonActions.reads, writes: ErgonActions.writes\(socket), prepare: { try await ErgonActions.prepare() }\(about.map { ", about: \(literal($0))" } ?? "")\(limits)) \(entryMarker)"
    if live { call += "\nErgonActions.serveLiveAfterLaunch() \(entryMarker)" }
    let insertion = "import ErgonMCP \(entryMarker)\n" + call
    if insertAt == 0 { return insertion + "\n" + cleaned }
    return splice(cleaned, [(insertAt, insertAt, "\n" + insertion)])
}

// MARK: - Package.swift

private func functionName(_ call: FunctionCallExprSyntax) -> String {
    if let member = call.calledExpression.as(MemberAccessExprSyntax.self) { return member.declName.baseName.text }
    if let reference = call.calledExpression.as(DeclReferenceExprSyntax.self) { return reference.baseName.text }
    return ""
}

private final class CallFinder: SyntaxVisitor {
    var calls: [FunctionCallExprSyntax] = []
    init() { super.init(viewMode: .sourceAccurate) }
    override func visit(_ node: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
        calls.append(node)
        return .visitChildren
    }
}

private func stringValue(_ expression: ExprSyntax) -> String? {
    guard let literal = expression.as(StringLiteralExprSyntax.self) else { return nil }
    var parts: [String] = []
    for segment in literal.segments {
        guard let text = segment.as(StringSegmentSyntax.self) else { return nil }
        parts.append(text.content.text)
    }
    return parts.joined()
}

struct PackageTarget: Equatable {
    var name: String
    var kind: String
    var path: String?
}

/// Targets declared in a Package.swift, read without evaluating it.
func packageTargets(_ text: String) -> [PackageTarget] {
    let finder = CallFinder()
    finder.walk(Parser.parse(source: text))
    return finder.calls.compactMap { call in
        let kind = functionName(call)
        guard ["target", "executableTarget", "testTarget", "macro", "plugin"].contains(kind),
              let name = call.arguments.first(where: { $0.label?.text == "name" }).flatMap({ stringValue($0.expression) })
        else { return nil }
        let path = call.arguments.first { $0.label?.text == "path" }.flatMap { stringValue($0.expression) }
        return PackageTarget(name: name, kind: kind, path: path)
    }
}

/// Appends `element` to an array literal, keeping its layout.
private func appendElement(_ array: ArrayExprSyntax, _ element: String, in text: String) -> (Int, Int, String) {
    let elements = Array(array.elements)
    let multiline = array.trimmedDescription.contains("\n")
    guard let last = elements.last else {
        let start = array.leftSquare.endPositionBeforeTrailingTrivia.utf8Offset
        let end = array.rightSquare.positionAfterSkippingLeadingTrivia.utf8Offset
        if multiline {
            let indent = String(repeating: " ", count: column(text, array.rightSquare.positionAfterSkippingLeadingTrivia.utf8Offset))
            return (start, end, "\n\(indent)    \(element),\n\(indent)")
        }
        return (start, end, element)
    }
    let end = last.endPositionBeforeTrailingTrivia.utf8Offset
    if multiline {
        let indent = String(repeating: " ", count: column(text, last.positionAfterSkippingLeadingTrivia.utf8Offset))
        let comma = last.trailingComma == nil ? "," : ""
        return (end, end, "\(comma)\n\(indent)\(element),")
    }
    return (end, end, (last.trailingComma == nil ? ", " : " ") + element)
}

/// Adds the ergon package and the ErgonMCP product to `targetName`. Returns the text unchanged
/// when both are already present.
/// - Parameter root: the package's folder. With it, a `.package(path:)` line that points at the
///   same checkout under another spelling (`../..` for an absolute path) is seen as the one
///   already there, and keeps its spelling.
func addErgonDependency(_ text: String, targetName: String, dependency: ErgonManifest.Dependency, root: String? = nil) throws -> String {
    try ergonDependencyEdit(text, targetName: targetName, dependency: dependency, root: root).text
}

/// ``addErgonDependency`` and what it had to write besides its two elements: a comma after the
/// element before its own ("package-comma", "product-comma") or a whole `dependencies:` argument
/// ("package-argument", "product-argument"). Removal cannot read that from the result, so
/// ergon.json keeps it.
func ergonDependencyEdit(_ text: String, targetName: String, dependency: ErgonManifest.Dependency, root: String? = nil) throws -> (text: String, commas: [String]) {
    var commas: [String] = []
    guard let source = dependency.packageExpression else {
        throw AddError("ergon.json has no ergon dependency path or url.")
    }
    let product = ".product(name: \"ErgonMCP\", package: \(literal(dependency.identity)))"

    let finder = CallFinder()
    finder.walk(Parser.parse(source: text))
    guard let package = finder.calls.first(where: { functionName($0) == "Package" }) else {
        throw AddError("Package.swift has no Package(...) call.")
    }
    var edits: [(Int, Int, String)] = []

    let key = dependency.path ?? dependency.url ?? ""
    if let dependencies = package.arguments.first(where: { $0.label?.text == "dependencies" }) {
        guard let array = dependencies.expression.as(ArrayExprSyntax.self) else {
            throw AddError("Package.swift `dependencies:` is not an array literal; add \(source) by hand.")
        }
        func folder(_ path: String) -> String {
            URL(fileURLWithPath: path.hasPrefix("/") || root == nil ? path : root! + "/" + path).resolvingSymlinksInPath().standardizedFileURL.path
        }
        /// The `path:` of a `.package(...)` element, as written.
        func writtenPath(_ element: ArrayElementSyntax) -> String? {
            guard let call = element.expression.as(FunctionCallExprSyntax.self), functionName(call) == "package" else { return nil }
            return call.arguments.first(where: { $0.label?.text == "path" }).flatMap { stringValue($0.expression) }
        }
        let existing = array.elements.first(where: { $0.trimmedDescription.contains(literal(key)) })
            ?? array.elements.first(where: { element in
                guard let wanted = dependency.path, root != nil, let written = writtenPath(element) else { return false }
                return folder(written) == folder(wanted)
            })
        if let existing {
            // A line without `name:` takes its identity from the folder name, which the product
            // line does not use. It gets the name and keeps the path as it was written.
            let named = existing.expression.as(FunctionCallExprSyntax.self)?.arguments.contains { $0.label?.text == "name" } ?? false
            if dependency.path != nil, !named, let written = writtenPath(existing) {
                edits.append((existing.expression.positionAfterSkippingLeadingTrivia.utf8Offset,
                              existing.expression.endPositionBeforeTrailingTrivia.utf8Offset,
                              ErgonManifest.Dependency.local(path: written).packageExpression ?? source))
            }
        } else {
            if let last = array.elements.last, last.trailingComma == nil { commas.append("package-comma") }
            edits.append(appendElement(array, source, in: text))
        }
    } else if let targets = package.arguments.first(where: { $0.label?.text == "targets" }), let label = targets.label {
        let start = label.positionAfterSkippingLeadingTrivia.utf8Offset
        let indent = String(repeating: " ", count: column(text, start))
        edits.append((start, start, "dependencies: [\n\(indent)    \(source),\n\(indent)],\n\(indent)"))
        commas.append("package-argument")
    } else {
        throw AddError("Package.swift has no `targets:` argument.")
    }

    guard let target = finder.calls.first(where: { call in
        ["target", "executableTarget"].contains(functionName(call))
            && call.arguments.first(where: { $0.label?.text == "name" }).flatMap({ stringValue($0.expression) }) == targetName
    }) else {
        throw AddError("Package.swift declares no target named \(targetName).")
    }
    if let dependencies = target.arguments.first(where: { $0.label?.text == "dependencies" }) {
        guard let array = dependencies.expression.as(ArrayExprSyntax.self) else {
            throw AddError("The \(targetName) `dependencies:` is not an array literal; add \(product) by hand.")
        }
        if let existing = array.elements.first(where: { $0.trimmedDescription.contains("\"ErgonMCP\"") }) {
            // Point an older product line at the declared name.
            if existing.expression.trimmedDescription.hasPrefix(".product(name: \"ErgonMCP\", package:"),
               existing.expression.trimmedDescription != product {
                edits.append((existing.expression.positionAfterSkippingLeadingTrivia.utf8Offset,
                              existing.expression.endPositionBeforeTrailingTrivia.utf8Offset, product))
            }
        } else {
            if let last = array.elements.last, last.trailingComma == nil { commas.append("product-comma") }
            edits.append(appendElement(array, product, in: text))
        }
    } else if let name = target.arguments.first(where: { $0.label?.text == "name" }) {
        let end = name.expression.endPositionBeforeTrailingTrivia.utf8Offset
        edits.append((end, end, ", dependencies: [\(product)]"))
        commas.append("product-argument")
    }
    return (edits.isEmpty ? text : splice(text, edits.map { (start: $0.0, end: $0.1, replacement: $0.2) }), commas)
}

// MARK: Taking the ergon dependency back out

/// The inverse of ``addErgonDependency``. `exact` is true when adding the dependency to the
/// returned text gives `text` back byte for byte, which is what "as it was before ergon" means.
/// When no such text is found (the lines were edited by hand since), the ergon lines are cut the
/// plain way and `exact` is false. Returns `text` itself when there is nothing of ergon in it.
///
/// Several starting texts can give the same bytes once the dependency is added: with or without
/// a comma after the element before ergon's, with an empty `dependencies: []` or none. `commas`
/// is what ergon.json recorded when the lines were written. Without a record, a comma on the
/// line above is kept, one on the same line is cut, and an argument that holds only ergon's
/// element is taken out whole.
func removeErgonDependency(_ text: String, targetName: String, dependency: ErgonManifest.Dependency, root: String? = nil,
                           commas: [String]? = nil) -> (text: String, exact: Bool) {
    let finder = CallFinder()
    finder.walk(Parser.parse(source: text))
    let bytes = Array(text.utf8)
    typealias Cut = (start: Int, end: Int)
    func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || byte == 0x0A || byte == 0x09 || byte == 0x0D }

    /// Ways to cut one array element, the likeliest first. `comma` is whether ergon put the comma before it.
    func cuts(_ element: ArrayElementSyntax, comma: Bool?) -> [Cut] {
        let start = element.expression.positionAfterSkippingLeadingTrivia.utf8Offset
        let end = element.expression.endPositionBeforeTrailingTrivia.utf8Offset
        var gap = start
        while gap > 0, isSpace(bytes[gap - 1]) { gap -= 1 }
        var lefts = [gap, start]
        if gap > 0, bytes[gap - 1] == UInt8(ascii: ",") {
            let ownLine = bytes[gap..<start].contains(0x0A)
            if comma ?? !ownLine { lefts.insert(gap - 1, at: 0) } else { lefts.append(gap - 1) }
        }
        var afterComma = end
        if afterComma < bytes.count, bytes[afterComma] == UInt8(ascii: ",") { afterComma += 1 }
        var afterSpace = afterComma
        while afterSpace < bytes.count, isSpace(bytes[afterSpace]) { afterSpace += 1 }
        var result: [Cut] = []
        for right in [afterComma, end, afterSpace] { for left in lefts where !result.contains(where: { $0 == (left, right) }) { result.append((left, right)) } }
        return result
    }
    func folder(_ path: String) -> String {
        URL(fileURLWithPath: path.hasPrefix("/") || root == nil ? path : root! + "/" + path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    var packageCuts: [Cut] = []
    if let package = finder.calls.first(where: { functionName($0) == "Package" }) {
        let arguments = Array(package.arguments)
        if let index = arguments.firstIndex(where: { $0.label?.text == "dependencies" }),
           let array = arguments[index].expression.as(ArrayExprSyntax.self) {
            let key = dependency.path ?? dependency.url ?? ""
            let mine = array.elements.first { element in
                guard let call = element.expression.as(FunctionCallExprSyntax.self), functionName(call) == "package" else { return false }
                if !key.isEmpty, element.trimmedDescription.contains(literal(key)) { return true }
                guard let wanted = dependency.path, root != nil,
                      let written = call.arguments.first(where: { $0.label?.text == "path" }).flatMap({ stringValue($0.expression) }) else { return false }
                return folder(written) == folder(wanted)
            }
            if let mine {
                packageCuts = cuts(mine, comma: commas.map { $0.contains("package-comma") })
                // The whole argument, as ergon writes it in front of the next one.
                if array.elements.count == 1, index + 1 < arguments.count, let label = arguments[index].label, let next = arguments[index + 1].label {
                    packageCuts.insert((label.positionAfterSkippingLeadingTrivia.utf8Offset, next.positionAfterSkippingLeadingTrivia.utf8Offset),
                                       at: commas?.contains("package-argument") ?? true ? 0 : packageCuts.count)
                }
            }
        }
    }
    var productCuts: [Cut] = []
    if let target = finder.calls.first(where: { call in
        ["target", "executableTarget"].contains(functionName(call))
            && call.arguments.first(where: { $0.label?.text == "name" }).flatMap({ stringValue($0.expression) }) == targetName
    }) {
        let arguments = Array(target.arguments)
        if let index = arguments.firstIndex(where: { $0.label?.text == "dependencies" }),
           let array = arguments[index].expression.as(ArrayExprSyntax.self),
           let mine = array.elements.first(where: { $0.trimmedDescription.contains("\"ErgonMCP\"") }) {
            productCuts = cuts(mine, comma: commas.map { $0.contains("product-comma") })
            // `, dependencies: [product]` after the argument before it.
            if array.elements.count == 1, index > 0 {
                productCuts.insert((arguments[index - 1].expression.endPositionBeforeTrailingTrivia.utf8Offset,
                                    array.endPositionBeforeTrailingTrivia.utf8Offset),
                                   at: commas?.contains("product-argument") ?? true ? 0 : productCuts.count)
            }
        }
    }
    guard !packageCuts.isEmpty || !productCuts.isEmpty else { return (text, true) }
    func without(_ package: Cut?, _ product: Cut?) -> String {
        splice(text, [package, product].compactMap { $0 }.map { (start: $0.start, end: $0.end, replacement: "") })
    }
    let packages: [Cut?] = packageCuts.isEmpty ? [nil] : packageCuts
    let products: [Cut?] = productCuts.isEmpty ? [nil] : productCuts
    for package in packages {
        for product in products {
            let candidate = without(package, product)
            if (try? addErgonDependency(candidate, targetName: targetName, dependency: dependency, root: root)) == text { return (candidate, true) }
        }
    }
    // No candidate is proven. Something was added after ergon's element, so the comma that
    // came with it may now separate its neighbours: take the first cut that still parses.
    for package in packages {
        for product in products {
            let candidate = without(package, product)
            if !Parser.parse(source: candidate).hasError { return (candidate, false) }
        }
    }
    return (without(packages[0], products[0]), false)
}
