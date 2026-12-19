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

// MARK: - Live objects

/// A receiver that is a live app object: a document, a window, a view. Generated code looks it
/// up on every call, because the one the user is working in changes with every click.
struct LiveReceiver {
    /// The receiver type as written, such as `EditorTextView`.
    var type: String
    /// The framework class it descends from, such as `NSTextView`.
    var base: String?
    var mode: ErgonManifest.Action.LiveReceiver
    var context: ErgonManifest.Action.Context?
    /// The member is `mutating`, so the changed value has to be written back.
    var mutates = false
    /// The member is an action a menu item can send, such as an `@IBAction`: its selector and
    /// the title for a refusal.
    var menuAction: (selector: String, title: String)?

    /// A value type document, reached through the `ErgonLiveValue` box its window attached.
    var isValue: Bool { base == "FileDocument" }
    /// What the accessor returns.
    var found: String { isValue ? "ErgonLiveValue<\(type)>" : type }
    /// What to read the selection, the name and the window from.
    var anchor: String { isValue ? "box" : "receiver" }

    private var typeID: String { type.replacingOccurrences(of: ".", with: "") }
    /// The generated member of `ErgonActions` that returns the object or throws `InputRejected`.
    var accessor: String { (mode == .hook ? "provided" : "current") + typeID }
    /// The protocol the app conforms `ErgonActions` to, with `--receiver hook`.
    var hookProtocol: String { "ErgonReceiver" + typeID }
    var hookMethod: String { "receiver" + typeID }
    /// The statements that bind `receiver` in generated closures.
    func lookup(mutable: Bool = false) -> [String] {
        guard isValue else { return ["let receiver = try ErgonActions.\(accessor)()"] }
        return ["let box = try ErgonActions.\(accessor)()", "\(mutable && mutates ? "var" : "let") receiver = box.value"]
    }
}

private let documentBases: Set<String> = ["FileDocument", "NSDocument", "NSPersistentDocument", "NSDocumentController", "NSTextView", "NSText"]
private let windowBases: Set<String> = ["NSWindow", "NSWindowController", "NSPanel"]
private let modelBases: Set<String> = ["ObservableObject", "ReferenceFileDocument", "Observable"]
/// Stored records: a SwiftData `@Model` class or a Core Data entity class.
private let recordBases: Set<String> = ["PersistentModel", "NSManagedObject"]
private let appKitOnly = "--receiver current knows AppKit objects only"

extension CodeGenerator {
    /// The live receiver an action asks for, checked against what the scan found.
    func liveReceiver(_ candidate: Candidate, action: ErgonManifest.Action) throws -> LiveReceiver? {
        let receiver = candidate.binding.receiver
        let isLive = receiver.strategies.contains(.liveObject)
        let type = receiver.type ?? ""
        guard let mode = action.receiver else {
            if receiver.strategies.first == .liveObject {
                throw NotGeneratable(description: "\(type) is a live app object, so a new instance would not be the one the user sees. "
                    + "Pass --receiver current to run on the one the user is working in, or --receiver hook to find it in your own code")
            }
            if action.context != nil { throw NotGeneratable(description: "--context \(action.context!.rawValue) needs --receiver: the selection is read from the live object") }
            return nil
        }
        guard isLive else {
            throw NotGeneratable(description: "--receiver is for members of live app objects such as documents, windows and views; \(type.isEmpty ? "this candidate" : type) is not one. Pass --receiver none")
        }
        if mode == .current, let base = receiver.liveBase, base.hasPrefix("UI") {
            throw NotGeneratable(description: "\(appKitOnly), and \(type) is a \(base). Pass --receiver hook")
        }
        if let base = receiver.liveBase, recordBases.contains(base) {
            if mode == .current {
                throw NotGeneratable(description: "\(type) is a stored record, and no window shows just one of them. Pass --receiver hook and return the one a call means, usually the selected row")
            }
            if action.context != nil {
                throw NotGeneratable(description: "--context selection reads the selection of a view or a model, and a \(type) has none. Leave it out: the write is still pinned to the record your hook returned, so another row selected while the prompt is up means nothing is written")
            }
        }
        if action.context != nil, action.effect != .write {
            throw NotGeneratable(description: "--context is for writes: it pins what the user approved. A read has no approval")
        }
        if mode == .hook, receiver.liveBase == "FileDocument" {
            throw NotGeneratable(description: "\(type) is a value, so there is no object for a hook to return. Pass --receiver current and put .ergonLive($document) on the view that edits it")
        }
        if action.showChanges == true, candidate.signature.isAsync {
            throw NotGeneratable(description: "--show-changes tries the action before the prompt, and an async action cannot be tried in place. Pass --no-show-changes, or --preview to write the text yourself")
        }
        return LiveReceiver(type: type, base: receiver.liveBase, mode: mode, context: action.context,
                            mutates: candidate.signature.isMutating,
                            menuAction: menuSelector(candidate).map { ($0, undoActionName(candidate.signature.name)) })
    }

    /// The Objective-C selector of a member a menu item can send: an `@IBAction` or `@objc`
    /// instance method that takes nothing or one unlabeled sender. Nil for anything else.
    func menuSelector(_ candidate: Candidate) -> String? {
        let signature = candidate.signature
        guard candidate.kind == .method, !signature.isStatic, !signature.isAsync, !signature.isMutating else { return nil }
        let exposed = signature.attributes.first { $0 == "@IBAction" || $0 == "@objc" || $0.hasPrefix("@objc(") }
        guard let exposed else { return nil }
        if exposed.hasPrefix("@objc("), exposed.hasSuffix(")") { return String(exposed.dropFirst(6).dropLast()) }
        switch signature.parameters.count {
        case 0: return signature.name
        case 1 where signature.parameters[0].label == nil && candidate.binding.omittedParameters.contains(signature.parameters[0].name):
            return signature.name + ":"
        default: return nil
        }
    }

    /// `--receiver menu`: the action runs as the app's own menu command. No object is looked up
    /// in generated code, so it also binds an action whose target only the responder chain knows.
    func menuCode(_ candidate: Candidate, action: ErgonManifest.Action) throws -> ActionCode {
        let path = MenuCommands.path(ofID: candidate.id)
        guard path != nil || menuSelector(candidate) != nil else {
            throw NotGeneratable(description: "--receiver menu is for an action a menu item can send: an @IBAction or @objc method that takes nothing or one sender. \(candidate.qualifiedName) is not one. Pass --receiver current or --receiver hook")
        }
        guard action.effect == .write else {
            throw NotGeneratable(description: "--receiver menu runs a menu command, and a menu command returns nothing to read. Pass --write")
        }
        if action.context != nil || action.showChanges == true || action.check == true || action.preview == true {
            throw NotGeneratable(description: "--receiver menu takes no --context, --show-changes, --check or --preview: Ergon does not hold the object the command runs on, the app's responder chain does. The write is pinned to the front window and follows the menu item's enabled state. Pass --receiver current for the others")
        }
        var lines = ["DynamicTool.menuCommand(", "    \(literal(action.name)), description: \(literal(action.description)),"]
        if let path {
            lines.append("    path: [\(path.map(literal).joined(separator: ", "))]")
        } else if let selector = menuSelector(candidate) {
            lines.append("    action: \(literal(selector)), title: \(literal(undoActionName(candidate.signature.name)))")
        }
        lines.append(")")
        lines += writeRuleModifiers(action)
        return ActionCode(name: action.name, effect: action.effect, expression: lines.joined(separator: "\n"), isIntent: false,
                          wrappers: [:], imports: [])
    }

    /// What the client is told when there is no object to act on.
    private func nothingOpen(_ live: LiveReceiver) -> String {
        let simple = live.type.split(separator: ".").last.map(String.init) ?? live.type
        if live.base == "NSApplicationDelegate" { return "\(appName) has no \(simple) as its app delegate, so there is nothing to run this on." }
        if let base = live.base, documentBases.contains(base) { return "No document is open in \(appName). Open one first." }
        if let base = live.base, recordBases.contains(base) { return "No \(simple) is selected in \(appName). Select one first." }
        if let base = live.base, windowBases.contains(base) { return "\(appName) has no open window. Open one first." }
        if let base = live.base, modelBases.contains(base) { return "\(appName) has no open window that shows a \(simple). Open one first." }
        return "\(appName) has no open \(simple) to act on. Open a document or window first."
    }

    /// The member of `ErgonActions` that finds the object, keyed by its name.
    func liveAccessor(_ live: LiveReceiver) -> (name: String, text: String) {
        var lines: [String] = []
        switch live.mode {
        case .current:
            if live.isValue {
                lines += [
                    "/// The \(live.type) of the window the user is working in, found again on every call. It is a",
                    "/// value, so the window hands out a box around its binding: put `.ergonLive($document)` on",
                    "/// the view that edits it. Throws when no window shows one.",
                ]
            } else if live.base == "NSApplicationDelegate" {
                lines += [
                    "/// The app's own \(live.type): `NSApp.delegate`, not a new one. With SwiftUI's",
                    "/// `@NSApplicationDelegateAdaptor` the delegate is not reachable that way: pass",
                    "/// `--receiver hook` and return the adaptor's object.",
                ]
            } else if let base = live.base, modelBases.contains(base) {
                lines += [
                    "/// The \(live.type) of the window the user is working in, found again on every call. A window",
                    "/// says which one it shows with `.ergonLive(model)` on its SwiftUI view, or with",
                    "/// `ErgonLiveObject.attach(model, to: window)`. Throws when no window shows one.",
                ]
            } else {
                lines += [
                    "/// The \(live.type) the user is working in, found again on every call: the front one, or the one",
                    "/// with focus in the front window. Throws when there is none.",
                ]
            }
            lines += [
                "@MainActor static func \(live.accessor)() throws -> \(live.found) {",
                "    guard let object = ErgonLiveObject.current(\(live.found).self) else { throw InputRejected(\(literal(nothingOpen(live)))) }",
                "    return object",
                "}",
            ]
        case .menu:
            // Never asked for: a menu command has no accessor.
            break
        case .hook:
            lines += [
                "/// The \(live.type) your `\(live.hookProtocol)` conformance returns. Throws when there is none.",
                "@MainActor static func \(live.accessor)() throws -> \(live.type) {",
                "    guard let finder = (ErgonActions.self as Any) as? \(live.hookProtocol).Type else {",
                "        throw InputRejected(\(literal("\(appName) does not say which \(live.type) to act on. Its developer has to add \(live.hookProtocol).")))",
                "    }",
                "    guard let object = finder.\(live.hookMethod)() else { throw InputRejected(\(literal(nothingOpen(live)))) }",
                "    return object",
                "}",
            ]
        }
        return (live.accessor, lines.map { "    " + $0 }.joined(separator: "\n"))
    }

    /// The protocol declaration for `--receiver hook`, keyed by its name.
    func liveHook(_ live: LiveReceiver) -> (name: String, text: String)? {
        guard live.mode == .hook else { return nil }
        return (live.hookProtocol, [
            "/// Finds the \(live.type) an action runs on. Called on every call, so return the one the user is",
            "/// working in now, or nil when there is none. Conform in your own file:",
            "///",
            "///     extension ErgonActions: \(live.hookProtocol) {",
            "///         static func \(live.hookMethod)() -> \(live.type)? {",
            "///             NSApp.mainWindow?.contentViewController as? \(live.type)",
            "///         }",
            "///     }",
            "protocol \(live.hookProtocol) {",
            "    @MainActor static func \(live.hookMethod)() -> \(live.type)?",
            "}",
        ].joined(separator: "\n"))
    }

    /// `.pinned { ... }` after a write on a live object. With `--context selection` it is pinned to
    /// the object, its content and its selection. Without, to the object alone: a write never
    /// lands on another document than the one that was in front when the user was asked.
    func pinnedModifier(_ live: LiveReceiver?, effect: ErgonManifest.Action.Effect, undoName: String) -> [String] {
        guard let live, effect == .write else { return [] }
        // An action that is also a menu command is refused while the app would show it disabled.
        let enabled = live.menuAction.map {
            [".enabledLikeItsMenuItem(\(literal($0.selector)), title: \(literal($0.title))) { try ErgonActions.\(live.accessor)() }"]
        } ?? []
        return [".registersUndo(as: \(literal(undoName))) { try ErgonActions.\(live.accessor)() }"] + pin(live) + enabled
    }

    private func pin(_ live: LiveReceiver) -> [String] {
        if live.context == .selection { return [".pinned { ErgonContextToken.selection(of: try ErgonActions.\(live.accessor)()) }"] }
        return [".pinnedToReceiver { try ErgonActions.\(live.accessor)() }"]
    }

    /// `.hook(.receiver, ...)` after the tool, so `mcp --check` names a missing receiver hook.
    func liveHookModifier(_ live: LiveReceiver?) -> [String] {
        guard let live, live.mode == .hook else { return [] }
        return [".hook(.receiver, \(literal(live.hookProtocol)), found: (ErgonActions.self as Any) is \(live.hookProtocol).Type)"]
    }

    /// The `preview:` argument of a write on a live object. The app's `ErgonPreview<Tool>` gets
    /// the object first. Without one, `--show-changes` tries the action (`dry`, statements that
    /// call it on `receiver`) and shows the lines it would remove and add, and a selection write
    /// shows the document and the selected text.
    func livePreviewClosure(_ action: ErgonManifest.Action, _ plans: [InputPlan], live: LiveReceiver, dry: [String] = []) -> [String] {
        let name = hookName(action)
        let custom = action.preview == true
        let selection = live.context == .selection
        let changes = action.showChanges == true
        var lines = ["preview: { inputs in"]
        lines.append("    let plain = ActionPreview(title: \(literal(action.name)), detail: inputs.arguments.jsonString)")
        guard custom || selection || changes else { return lines + ["    return plain", "},"] }
        lines.append("    // The runtime asks for a preview on the main thread. Anywhere else, use the plain one.")
        lines.append("    guard Thread.isMainThread else { return plain }")
        lines.append("    return MainActor.assumeIsolated {")
        if live.isValue {
            lines.append("        guard let box = try? ErgonActions.\(live.accessor)() else { return plain }")
            lines.append("        let receiver = box.value")
        } else {
            lines.append("        guard let receiver = try? ErgonActions.\(live.accessor)() else { return plain }")
        }
        if custom {
            lines.append("        if let custom = (ErgonActions.self as Any) as? ErgonPreview\(name).Type {")
            lines.append("            let make = { () throws -> ActionPreview in")
            lines += plans.flatMap(decode).map { "                " + $0 }
            lines.append("                return custom.preview\(name)(\(hookArguments(plans, live: live)))")
            lines.append("            }")
            lines.append("            if let made = try? make() { return made }")
            lines.append("        }")
        }
        let title = literal(action.name)
        let fallback = "ActionPreview.selection(\(title), of: \(live.anchor))"
        var shown: [String]
        if changes, live.isValue {
            // A value is tried on a copy, so nothing can reach the document.
            shown = ["let tried = { () throws -> \(live.type) in", "    \(live.mutates ? "var" : "let") receiver = receiver"]
            shown += dry.map { "    " + $0 }
            shown += ["    return receiver", "}"]
            shown.append("guard let after = try? tried() else { return \(fallback) }")
            shown.append("var shown = ActionPreview.changes(\(title), from: receiver, to: after, name: ErgonLiveObject.name(of: box))")
        } else if changes {
            // Tried on the object itself, with every change it asks for recorded and refused.
            shown = ["var shown = ActionPreview.changes(\(title), in: receiver) {"] + dry.map { "    " + $0 } + ["}"]
        } else if selection {
            shown = ["var shown = \(fallback)"]
        } else {
            lines.append("        _ = receiver")
            lines.append("        return plain")
            return lines + ["    }", "},"]
        }
        if plans.isEmpty {
            shown = shown.map { $0.replacingOccurrences(of: "var shown = ", with: "return ") }
        } else {
            shown.append("shown.detail = \"Arguments: \\(inputs.arguments.jsonString)\\n\\n\" + shown.detail")
            shown.append("return shown")
        }
        lines += shown.map { "        " + $0 }
        lines.append("    }")
        lines.append("},")
        return lines
    }
}

extension Workspace {
    /// The receiver and context an `ergon add` asks for: the flag, or what ergon.json has.
    func liveChoice(_ request: AddRequest, existing: ErgonManifest.Action?, candidate: Candidate,
                    effect: ErgonManifest.Action.Effect) throws
        -> (receiver: ErgonManifest.Action.LiveReceiver?, context: ErgonManifest.Action.Context?) {
        var receiver = existing?.receiver
        if MenuCommands.path(ofID: candidate.id) != nil {
            // Its only way in is the menu item.
            guard request.receiver == nil || request.receiver == "menu" else {
                throw AddError("\(candidate.qualifiedName) is a menu command, so it runs through its menu item. Leave --receiver out.")
            }
            receiver = .menu
        } else if let flag = request.receiver {
            if flag == "none" { receiver = nil }
            else if let mode = ErgonManifest.Action.LiveReceiver(rawValue: flag) { receiver = mode }
            else { throw AddError("--receiver takes current, hook, menu or none, not \(flag).") }
        }
        var context = existing?.context
        if let flag = request.context {
            if flag == "none" { context = nil }
            else if let kind = ErgonManifest.Action.Context(rawValue: flag) { context = kind }
            else { throw AddError("--context takes selection or none, not \(flag).") }
        }
        if context != nil, effect != .write {
            if request.context != nil { throw AddError("--context is for writes: it pins what the user approved. A read has no approval.") }
            context = nil
        }
        return (receiver, context)
    }
}

extension CodeGenerator {
    /// The read `--read-context` puts next to a pinned write: what the write would act on now.
    func contextRead(for candidate: Candidate, action: ErgonManifest.Action) throws -> ActionCode? {
        guard action.readContext == true, action.effect == .write, let live = try liveReceiver(candidate, action: action),
            live.context == .selection
        else { return nil }
        let name = action.name + "Context"
        let description = "What \(action.name) would act on right now: the document, an excerpt of the selection, and a context value. "
            + "Pass that value to \(action.name) as `context` and it refuses if anything changed since this read."
        let expression = [
            "DynamicTool.liveContext(",
            "    \(literal(name)), description: \(literal(description))",
            ") { try ErgonActions.\(live.accessor)() }",
        ].joined(separator: "\n")
        return ActionCode(name: name, effect: .read, expression: expression, isIntent: false, wrappers: [:], imports: [])
    }
}

/// "deleteDuplicateLines" as the Edit menu would say it: "Delete Duplicate Lines".
func undoActionName(_ tool: String) -> String {
    var words: [String] = []
    var word = ""
    for character in tool {
        if character == "_" || character == "-" || character == " " {
            if !word.isEmpty { words.append(word) }
            word = ""
        } else if character.isUppercase, let last = word.last, last.isLowercase || last.isNumber {
            words.append(word)
            word = String(character)
        } else {
            word.append(character)
        }
    }
    if !word.isEmpty { words.append(word) }
    return words.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
}
