import SwiftSyntax

/// Collects side-effect evidence from a function or getter body. The result is evidence for the
/// developer, never a read/write decision: an empty list does not mean "read only".
final class HintScanner: SyntaxVisitor {
    private let converter: SourceLocationConverter
    private var locals: Set<String>
    private var hints: [EffectHint] = []
    private var assignments: [(root: String, text: String, line: Int)] = []
    private var calls: [CallRaw] = []
    private var system: (evidence: String, line: Int)?
    private var reads: Set<String> = []
    private var thrown: Set<String> = []
    /// Locals that are another name for something the body did not make: `let source = Store.shared`,
    /// `guard let delegate = NSApp.delegate as? AppDelegate`. A call or assignment through one
    /// reaches the app's object, so it is not treated as work on a local value.
    private var aliases: Set<String> = []
    /// Locals whose origin the body does not show: a helper's result, a tuple part, a choice
    /// between two values, a name assigned later. A call on one is followed by member name.
    private var unresolved: Set<String> = []
    /// Locals declared with a type: `let source: Library = .shared`. A call on one is that type's member.
    private var typed: [String: String] = [:]
    private var bodyID: SyntaxIdentifier?
    private var returnsValue = false

    private init(parameterNames: [String], converter: SourceLocationConverter) {
        self.converter = converter
        self.locals = Set(parameterNames)
        super.init(viewMode: .sourceAccurate)
    }

    static func scan(body: Syntax?, parameterNames: [String], converter: SourceLocationConverter) -> [EffectHint] {
        facts(body: body, parameterNames: parameterNames, converter: converter).hints
    }

    /// The hints, plus the calls the body makes, for the pass that follows calls inside the module.
    static func facts(body: Syntax?, parameterNames: [String], converter: SourceLocationConverter,
                      returnsValue: Bool = true) -> (hints: [EffectHint], calls: [CallRaw], reads: Set<String>, thrown: Set<String>) {
        guard let body else { return ([], [], [], []) }
        let scanner = HintScanner(parameterNames: parameterNames, converter: converter)
        scanner.bodyID = body.id
        scanner.returnsValue = returnsValue
        scanner.walk(body)
        for assignment in scanner.assignments {
            if assignment.root == "self" || !scanner.locals.contains(assignment.root) || scanner.aliases.contains(assignment.root) {
                if assignment.text.contains("Pasteboard") {
                    scanner.add(.pasteboardWrite, assignment.text, line: assignment.line)
                } else if assignment.text.contains("UserDefaults") {
                    scanner.add(.userDefaultsWrite, assignment.text, line: assignment.line)
                } else {
                    scanner.add(.assignsState, assignment.text, line: assignment.line)
                }
            }
        }
        // One line for a body that touches the app, the window server or a system service at all.
        if let system = scanner.system { scanner.add(.systemService, system.evidence, line: system.line) }
        let locals = scanner.locals.subtracting(scanner.aliases)
        return (scanner.hints, scanner.calls.map { call in
            var call = call
            if let root = call.root, locals.contains(root) {
                if let type = scanner.typed[root] {
                    call.receiver = call.callee == root + "." + call.name ? .type(type) : .other
                    call.viaLocal = true
                } else if scanner.unresolved.contains(root) {
                    call.receiver = .other
                    call.viaLocal = true
                } else {
                    call.receiver = .local
                }
            }
            return call
        }, scanner.reads.filter { !scanner.locals.contains($0) }, scanner.thrown)
    }

    /// Names that reach outside the process's own data: the running app, other apps, windows,
    /// input events, hardware and the services that ask the user for access.
    static let systemNames: Set<String> = [
        "NSApp", "NSApplication", "NSWorkspace", "NSRunningApplication", "NSWindow", "NSPanel", "NSStatusBar", "NSMenu",
        "NSEvent", "NSCursor", "NSSound", "NSDocumentController", "NSAppleEventManager", "NSAppleScript", "NSUserNotificationCenter",
        "DistributedNotificationCenter", "SMAppService", "EKEventStore", "CNContactStore", "AVCaptureDevice", "AVAudioSession",
        "CLLocationManager", "UNUserNotificationCenter", "PHPhotoLibrary", "LAContext", "NSSharingService", "NSOpenPanel",
        "NSSavePanel", "NSAlert", "NSPopover", "NSColorPanel", "NSFontPanel", "UIApplication", "MPRemoteCommandCenter",
        "MPNowPlayingInfoCenter", "CGEvent", "CGEventSource",
    ]
    static let systemPrefixes = ["AXUIElement", "AXObserver", "AXIsProcess", "AXValue", "CGWindowList", "CGDisplay", "CGEvent", "CGWarp",
                                 "CGRequest", "CGPreflight", "IOService", "IOHID", "IOPM", "IORegistry", "SecItem", "SecKeychain",
                                 "LSCopy", "LSSet", "TIS", "CGSSet", "CGSMove", "SLS"]

    static func isSystemName(_ name: String) -> Bool {
        systemNames.contains(name) || systemPrefixes.contains { name.hasPrefix($0) }
    }

    override func visit(_ node: DeclReferenceExprSyntax) -> SyntaxVisitorContinueKind {
        let name = node.baseName.text
        if system == nil, Self.isSystemName(name) { system = (name, line(node)) }
        // A bare name, when it is not the called function or a member name: `modules` in `modules.count`.
        if node.parent?.as(FunctionCallExprSyntax.self)?.calledExpression.id != node.id { reads.insert(stripTicks(name)) }
        return .visitChildren
    }

    /// `throw StoreError.missing`, `throw Missing(name: name)`: the type's name.
    override func visit(_ node: ThrowStmtSyntax) -> SyntaxVisitorContinueKind {
        var expression = ExprSyntax(node.expression)
        while true {
            if let call = expression.as(FunctionCallExprSyntax.self) { expression = call.calledExpression; continue }
            if let member = expression.as(MemberAccessExprSyntax.self), let base = member.base {
                if member.declName.baseName.text.first?.isUppercase == true { break }
                expression = base
                continue
            }
            break
        }
        let name = expression.as(MemberAccessExprSyntax.self)?.declName.baseName.text ?? expression.as(DeclReferenceExprSyntax.self)?.baseName.text
        if let name, name.first?.isUppercase == true { thrown.insert(name) }
        return .visitChildren
    }

    override func visit(_ node: MemberAccessExprSyntax) -> SyntaxVisitorContinueKind {
        // `Store.shared`, `NSApp.delegate`.
        if let base = node.base?.as(DeclReferenceExprSyntax.self), base.baseName.text.first?.isUppercase == true {
            reads.insert(base.baseName.text + "." + node.declName.baseName.text)
        }
        // A property read on a type or on an alias may run a getter that does more than read.
        if node.parent?.as(FunctionCallExprSyntax.self)?.calledExpression.id != node.id, let base = node.base, let root = rootName(base),
           root.first?.isUppercase == true || aliases.contains(root) {
            let text = collapse(base.trimmedDescription)
            calls.append(CallRaw(name: node.declName.baseName.text, argumentCount: 0,
                                 receiver: base.is(DeclReferenceExprSyntax.self) && text.first?.isUppercase == true ? .type(text) : .other,
                                 root: root, callee: collapse(node.trimmedDescription), line: line(node), discarded: false))
        }
        return .visitChildren
    }

    /// True when the call is a statement of its own: its result is not used, so it is made for
    /// what it does.
    private func isStatement(_ node: FunctionCallExprSyntax) -> Bool {
        var current = Syntax(node)
        while let parent = current.parent {
            if parent.is(TryExprSyntax.self) || parent.is(AwaitExprSyntax.self) || parent.is(OptionalChainingExprSyntax.self)
                || parent.is(ForceUnwrapExprSyntax.self) {
                current = parent
                continue
            }
            if parent.is(ExpressionStmtSyntax.self) { current = parent; continue }
            guard parent.is(CodeBlockItemSyntax.self), let list = parent.parent?.as(CodeBlockItemListSyntax.self) else { return false }
            // The only expression of a body or closure is usually its value, not a statement.
            if list.count == 1 { return list.parent?.id == bodyID && !returnsValue }
            return true
        }
        return false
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

    override func visit(_ node: PatternBindingSyntax) -> SyntaxVisitorContinueKind {
        var names: [String] = []
        if let pattern = node.pattern.as(IdentifierPatternSyntax.self) { names = [stripTicks(pattern.identifier.text)] }
        else if let tuple = node.pattern.as(TuplePatternSyntax.self) {
            names = tuple.elements.compactMap { $0.pattern.as(IdentifierPatternSyntax.self).map { stripTicks($0.identifier.text) } }
        }
        classify(names, annotation: node.typeAnnotation?.type, value: node.initializer?.value, isTuple: node.pattern.is(TuplePatternSyntax.self))
        return .visitChildren
    }

    private static let valueTypes: Set<String> = ["String", "Int", "Double", "Bool", "Float", "CGFloat", "Date", "URL", "Data", "UUID", "Character",
                                                  "Substring", "CGRect", "CGPoint", "CGSize", "TimeInterval", "Decimal", "Any", "Never", "Void",
                                                  "Int64", "Int32", "UInt", "UInt64", "UInt32", "UInt8", "IndexPath", "IndexSet", "Range", "NSRange"]

    private func classify(_ names: [String], annotation: TypeSyntax?, value: ExprSyntax?, isTuple: Bool) {
        guard !names.isEmpty else { return }
        if !isTuple, let value, isAlias(value) { aliases.formUnion(names); return }
        if !isTuple, let value, isMade(value) { return }
        if !isTuple, let type = annotation?.as(IdentifierTypeSyntax.self), type.genericArgumentClause == nil, !Self.valueTypes.contains(type.name.text) {
            typed[names[0]] = type.name.text
            return
        }
        if annotation != nil, value == nil || !isTuple { return }  // `var count: Int`, `let names: [String] = helper()`
        unresolved.formUnion(names)
    }

    /// Whether a value is made in the body, so work on it stays in the body: a literal, `Thing(...)`,
    /// a closure, or something computed from a plain local or a parameter.
    private func isMade(_ value: ExprSyntax) -> Bool {
        var current = value
        while true {
            if let tried = current.as(TryExprSyntax.self) { current = tried.expression; continue }
            if let awaited = current.as(AwaitExprSyntax.self) { current = awaited.expression; continue }
            break
        }
        if current.is(StringLiteralExprSyntax.self) || current.is(IntegerLiteralExprSyntax.self) || current.is(FloatLiteralExprSyntax.self)
            || current.is(BooleanLiteralExprSyntax.self) || current.is(NilLiteralExprSyntax.self) || current.is(ArrayExprSyntax.self)
            || current.is(DictionaryExprSyntax.self) || current.is(ClosureExprSyntax.self) || current.is(PrefixOperatorExprSyntax.self)
            || current.is(RegexLiteralExprSyntax.self) || current.is(KeyPathExprSyntax.self) { return true }
        // `var copy = self`: the pasteable wrapper for a mutating member works on a copy.
        if let reference = current.as(DeclReferenceExprSyntax.self), reference.baseName.text == "self" { return true }
        if let call = current.as(FunctionCallExprSyntax.self) {
            let callee = call.calledExpression
            if callee.is(ArrayExprSyntax.self) || callee.is(DictionaryExprSyntax.self) || callee.is(GenericSpecializationExprSyntax.self) { return true }
            // `Optional(Store.shared)` wraps the app's object; `Thing(name: "a")` makes a new one.
            if let reference = callee.as(DeclReferenceExprSyntax.self) {
                return reference.baseName.text.first?.isUppercase == true && !call.arguments.contains { isAlias($0.expression) }
            }
            if let access = callee.as(MemberAccessExprSyntax.self), access.declName.baseName.text == "init" { return true }
        }
        // Computed from a parameter or from a local that was itself made here.
        if let root = rootName(current) ?? rootName(current.as(FunctionCallExprSyntax.self)?.calledExpression ?? current),
           locals.contains(root), !aliases.contains(root), !unresolved.contains(root), typed[root] == nil { return true }
        // An operator expression that is not a choice between two values: `a + b`, `x == y`.
        if let sequence = current.as(SequenceExprSyntax.self) {
            return !sequence.elements.contains { $0.is(UnresolvedTernaryExprSyntax.self) || $0.is(UnresolvedAsExprSyntax.self) }
        }
        return false
    }

    /// Whether a value is reached, not made: a chain that starts at a type (`Store.shared`,
    /// `NSApp.delegate`), at a name the body does not declare (a file-scope object, a property),
    /// or at another alias. `Thing()` and `helper()` make or compute a value and are not.
    private func isAlias(_ value: ExprSyntax) -> Bool {
        var current = value
        var sawMember = false
        while true {
            if let tried = current.as(TryExprSyntax.self) { current = tried.expression; continue }
            if let awaited = current.as(AwaitExprSyntax.self) { current = awaited.expression; continue }
            if let sequence = current.as(SequenceExprSyntax.self), let first = sequence.elements.first {
                // `NSApp.delegate as? AppDelegate`: the cast keeps the object.
                guard sequence.elements.dropFirst().contains(where: { $0.is(UnresolvedAsExprSyntax.self) }) else { return false }
                current = first
                continue
            }
            if let cast = current.as(AsExprSyntax.self) { current = cast.expression; continue }
            if let tuple = current.as(TupleExprSyntax.self), tuple.elements.count == 1, let only = tuple.elements.first { current = only.expression; continue }
            if let call = current.as(FunctionCallExprSyntax.self) {
                guard call.calledExpression.is(MemberAccessExprSyntax.self) else { return false }
                current = call.calledExpression
                continue
            }
            if let access = current.as(MemberAccessExprSyntax.self) {
                guard let base = access.base else { return false }
                sawMember = true
                current = base
                continue
            }
            if let forced = current.as(ForceUnwrapExprSyntax.self) { current = forced.expression; continue }
            if let optional = current.as(OptionalChainingExprSyntax.self) { current = optional.expression; continue }
            if let subscripted = current.as(SubscriptCallExprSyntax.self) { current = subscripted.calledExpression; sawMember = true; continue }
            guard let reference = current.as(DeclReferenceExprSyntax.self) else { return false }
            let name = stripTicks(reference.baseName.text)
            if name == "self" || name == "Self" { return false }
            if aliases.contains(name) { return true }
            if locals.contains(name) { return false }
            // A type needs a member after it (`Store.shared`); a bare lowercase name is an object kept elsewhere.
            return name.first?.isUppercase == true ? sawMember : true
        }
    }

    override func visit(_ node: OptionalBindingConditionSyntax) -> SyntaxVisitorContinueKind {
        if let pattern = node.pattern.as(IdentifierPatternSyntax.self) {
            // `if let source` alone rebinds a name the body already knows.
            if let value = node.initializer?.value {
                classify([pattern.identifier.text], annotation: node.typeAnnotation?.type, value: value, isTuple: false)
            } else if !locals.contains(pattern.identifier.text) {
                aliases.insert(pattern.identifier.text)
            }
        }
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

        if !member.isEmpty {
            let receiver: CallRaw.Receiver
            var root: String?
            if let access = node.calledExpression.as(MemberAccessExprSyntax.self), let base = access.base {
                root = rootName(base)
                let text = collapse(base.trimmedDescription)
                if text == "self" || text == "Self" { receiver = .own }
                else if base.is(DeclReferenceExprSyntax.self), text.first?.isUppercase == true { receiver = .type(text) }
                else { receiver = .other }
            } else {
                receiver = .own
            }
            calls.append(CallRaw(name: member, argumentCount: node.arguments.count + (node.trailingClosure == nil ? 0 : 1),
                                 receiver: receiver, root: root, callee: callee, line: at, discarded: isStatement(node)))
        }

        // Other apps' windows and controls, through Accessibility.
        if callee.hasPrefix("AXUIElement") || callee.hasPrefix("AXObserver") || callee.hasPrefix("_AXUIElement") {
            add(.accessibility, callee, line: at)
        }
        // Anything that asks the user for access shows a system prompt.
        let asks = ["AXIsProcessTrustedWithOptions", "CGRequestScreenCaptureAccess", "CGRequestPostEventAccess", "CGRequestListenEventAccess",
                    "IOHIDRequestAccess", "AEDeterminePermissionToAutomateTarget"]
        if asks.contains(callee) || asks.contains(member)
            || ["requestAccess", "requestAuthorization", "requestWhenInUseAuthorization", "requestAlwaysAuthorization",
                "requestRecordPermission", "requestFullAccessToEvents", "requestWriteOnlyAccessToEvents", "registerForRemoteNotifications"].contains(member)
            || (member.lowercased().hasPrefix("request")
                && ["permission", "authorization", "access"].contains { member.lowercased().contains($0) }) {
            add(.requestsPermission, callee, line: at)
        }
        // Windows, panels, alerts and menus put on screen, moved or closed.
        let shows: Set<String> = ["makeKeyAndOrderFront", "orderFront", "orderFrontRegardless", "orderOut", "runModal", "beginSheet",
                                  "beginSheetModal", "presentAsSheet", "presentAsModalWindow", "presentError", "showWindow", "popUp",
                                  "popUpMenu", "popUpContextMenu", "orderFrontStandardAboutPanel", "orderFrontCharacterPalette",
                                  "showSettingsWindow", "showPreferencesWindow", "openSettings", "toggleFullScreen", "miniaturize",
                                  "deminiaturize", "performMiniaturize", "performZoom", "performClose", "setFrame", "setFrameOrigin",
                                  "setFrameTopLeftPoint", "setContentSize", "setIsVisible", "unhide", "hide", "activate"]
        let onScreen = ["window", "panel", "popover", "alert", "nsapp", "sheet", "menu", "app."].contains { lower.contains($0) }
        if (shows.contains(member) && (onScreen || member.count > 8))
            || (["show", "close", "center", "zoom", "present", "dismiss", "toggle"].contains(member) && onScreen)
            || ["NSAlert", "NSOpenPanel", "NSSavePanel"].contains(callee) {
            add(.presentsUI, callee, line: at)
        }
        // Keyboard and mouse events sent to the system.
        if (member == "post" && (labels.contains("tap") || lower.contains("event")))
            || ["CGWarpMouseCursorPosition", "CGDisplayMoveCursorToPoint", "IOHIDPostEvent", "CGEventPost"].contains(callee) {
            add(.postsEvents, callee, line: at)
        }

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
        if member == "post" || member == "postNotificationName", lower.contains("notificationcenter") || lower.contains("center") {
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
