import SwiftSyntax

/// Collects side-effect evidence from a function or getter body. The result is evidence for the
/// developer, never a read/write decision: an empty list does not mean "read only".
final class HintScanner: SyntaxVisitor {
    private let converter: SourceLocationConverter
    private var locals: Set<String>
    private var hints: [EffectHint] = []
    private var assignments: [(root: String, text: String, line: Int)] = []

    private init(parameterNames: [String], converter: SourceLocationConverter) {
        self.converter = converter
        self.locals = Set(parameterNames)
        super.init(viewMode: .sourceAccurate)
    }

    static func scan(body: Syntax?, parameterNames: [String], converter: SourceLocationConverter) -> [EffectHint] {
        guard let body else { return [] }
        let scanner = HintScanner(parameterNames: parameterNames, converter: converter)
        scanner.walk(body)
        for assignment in scanner.assignments {
            if assignment.root == "self" || !scanner.locals.contains(assignment.root) {
                if assignment.text.contains("Pasteboard") {
                    scanner.add(.pasteboardWrite, assignment.text, line: assignment.line)
                } else if assignment.text.contains("UserDefaults") {
                    scanner.add(.userDefaultsWrite, assignment.text, line: assignment.line)
                } else {
                    scanner.add(.assignsState, assignment.text, line: assignment.line)
                }
            }
        }
        return scanner.hints
    }

    private func add(_ code: EffectHint.Code, _ evidence: String, line: Int?) {
        let trimmed = evidence.count > 120 ? String(evidence.prefix(117)) + "..." : evidence
        hints.append(EffectHint(code: code, evidence: trimmed, line: line))
    }

    private func line(_ node: some SyntaxProtocol) -> Int {
        converter.location(for: node.positionAfterSkippingLeadingTrivia).line
    }

    // Local names: anything bound by a pattern or closure parameter inside the body.
    override func visit(_ node: IdentifierPatternSyntax) -> SyntaxVisitorContinueKind {
        locals.insert(stripTicks(node.identifier.text))
        return .visitChildren
    }

    override func visit(_ node: ClosureShorthandParameterSyntax) -> SyntaxVisitorContinueKind {
        locals.insert(node.name.text)
        return .visitChildren
    }

    override func visit(_ node: ClosureParameterSyntax) -> SyntaxVisitorContinueKind {
        locals.insert((node.secondName ?? node.firstName).text)
        return .visitChildren
    }

    override func visit(_ node: OptionalBindingConditionSyntax) -> SyntaxVisitorContinueKind {
        if let pattern = node.pattern.as(IdentifierPatternSyntax.self) { locals.insert(pattern.identifier.text) }
        return .visitChildren
    }

    // `a = b` and `a += b` are unfolded sequence expressions after parsing.
    override func visit(_ node: SequenceExprSyntax) -> SyntaxVisitorContinueKind {
        let elements = Array(node.elements)
        for index in elements.indices.dropFirst() {
            let element = elements[index]
            let isAssignment = element.is(AssignmentExprSyntax.self)
                || (element.as(BinaryOperatorExprSyntax.self).map { ["+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "<<=", ">>="].contains($0.operator.text) } ?? false)
            guard isAssignment else { continue }
            let target = elements[index - 1]
            guard let root = rootName(target) else { continue }
            assignments.append((root, collapse(target.trimmedDescription), line(target)))
        }
        return .visitChildren
    }

    override func visit(_ node: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
        let callee = collapse(node.calledExpression.trimmedDescription)
        let member: String
        if let access = node.calledExpression.as(MemberAccessExprSyntax.self) {
            member = access.declName.baseName.text
        } else if let reference = node.calledExpression.as(DeclReferenceExprSyntax.self) {
            member = reference.baseName.text
        } else {
            member = ""
        }
        let labels = Set(node.arguments.compactMap { $0.label?.text })
        let at = line(node)
        let lower = callee.lowercased()

        let fileWrites: Set<String> = ["removeItem", "trashItem", "moveItem", "copyItem", "createFile", "createDirectory",
                                       "replaceItem", "replaceItemAt", "setAttributes", "createSymbolicLink", "linkItem"]
        if fileWrites.contains(member) || (member == "write" && !labels.isDisjoint(with: ["to", "toFile", "atomically", "contents"])) {
            add(.fileSystemWrite, callee, line: at)
        }
        if (callee.contains("UserDefaults") || lower.contains("defaults")),
           ["set", "setValue", "removeObject", "removePersistentDomain", "setPersistentDomain"].contains(member) {
            add(.userDefaultsWrite, callee, line: at)
        }
        if callee.contains("URLSession") || callee.contains("NWConnection")
            || ["dataTask", "uploadTask", "downloadTask", "webSocketTask"].contains(member)
            || (["data", "upload", "download", "bytes"].contains(member) && !labels.isDisjoint(with: ["for", "from"])) {
            add(.network, callee, line: at)
        }
        if (callee.contains("NSWorkspace") && (member.hasPrefix("open") || member == "activateFileViewerSelecting" || member == "launchApplication"))
            || (callee.contains("UIApplication") && member == "open")
            || member == "openURL" || member == "openWindow" || callee == "openURL" || callee == "openWindow" {
            add(.opensOrLaunches, callee, line: at)
        }
        if callee == "Process" || callee.hasPrefix("Process.") || member == "launchedProcess" || callee.contains("NSAppleScript")
            || member == "executeAndReturnError" || callee == "posix_spawn" || callee == "system" {
            add(.processLaunch, callee, line: at)
        }
        if callee.contains("Pasteboard"),
           ["setString", "setData", "clearContents", "writeObjects", "declareTypes", "setPropertyList", "setItems", "addItems"].contains(member) {
            add(.pasteboardWrite, callee, line: at)
        }
        if ["insert", "delete", "save", "rollback"].contains(member),
           ["context", "store", "realm", "database", "db."].contains(where: { lower.contains($0) }) {
            add(.persistenceWrite, callee, line: at)
        }
        if ["registerUndo", "registerUndoWithTarget", "beginUndoGrouping", "setActionName"].contains(member) || lower.contains("undomanager") && member == "prepare" {
            add(.registersUndo, callee, line: at)
        }
        if member == "post", lower.contains("notificationcenter") || lower.contains("center") {
            add(.postsNotification, callee, line: at)
        }
        if ["SecItemAdd", "SecItemDelete", "SecItemUpdate"].contains(callee) {
            add(.keychainWrite, callee, line: at)
        }
        if (member == "terminate" && (callee.contains("NSApp") || callee.contains("NSApplication"))) || callee == "exit" {
            add(.terminates, callee, line: at)
        }
        return .visitChildren
    }

    private func rootName(_ expression: ExprSyntax) -> String? {
        var current = expression
        while true {
            if let reference = current.as(DeclReferenceExprSyntax.self) { return stripTicks(reference.baseName.text) }
            if current.is(DiscardAssignmentExprSyntax.self) { return nil }
            if let access = current.as(MemberAccessExprSyntax.self) {
                guard let base = access.base else { return nil }
                current = base
                continue
            }
            if let subscriptCall = current.as(SubscriptCallExprSyntax.self) { current = subscriptCall.calledExpression; continue }
            if let forced = current.as(ForceUnwrapExprSyntax.self) { current = forced.expression; continue }
            if let optional = current.as(OptionalChainingExprSyntax.self) { current = optional.expression; continue }
            if current.is(TupleExprSyntax.self) { return nil }
            return nil
        }
    }
}
