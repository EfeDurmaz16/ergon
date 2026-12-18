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

    private var typeID: String { type.replacingOccurrences(of: ".", with: "") }
    /// The generated member of `ErgonActions` that returns the object or throws `InputRejected`.
    var accessor: String { (mode == .current ? "current" : "provided") + typeID }
    /// The protocol the app conforms `ErgonActions` to, with `--receiver hook`.
    var hookProtocol: String { "ErgonReceiver" + typeID }
    var hookMethod: String { "receiver" + typeID }
    /// The statement that binds `receiver` in generated closures.
    var lookup: String { "let receiver = try ErgonActions.\(accessor)()" }
}

private let documentBases: Set<String> = ["NSDocument", "NSPersistentDocument", "NSDocumentController", "NSTextView", "NSText"]
private let windowBases: Set<String> = ["NSWindow", "NSWindowController", "NSPanel"]
private let modelBases: Set<String> = ["ObservableObject", "ReferenceFileDocument", "Observable"]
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
        if action.context != nil, action.effect != .write {
            throw NotGeneratable(description: "--context is for writes: it pins what the user approved. A read has no approval")
        }
        return LiveReceiver(type: type, base: receiver.liveBase, mode: mode, context: action.context)
    }

    /// What the client is told when there is no object to act on.
    private func nothingOpen(_ live: LiveReceiver) -> String {
        let simple = live.type.split(separator: ".").last.map(String.init) ?? live.type
        if let base = live.base, documentBases.contains(base) { return "No document is open in \(appName). Open one first." }
        if let base = live.base, windowBases.contains(base) { return "\(appName) has no open window. Open one first." }
        if let base = live.base, modelBases.contains(base) { return "\(appName) has no open window that shows a \(simple). Open one first." }
        return "\(appName) has no open \(simple) to act on. Open a document or window first."
    }

    /// The member of `ErgonActions` that finds the object, keyed by its name.
    func liveAccessor(_ live: LiveReceiver) -> (name: String, text: String) {
        var lines: [String] = []
        switch live.mode {
        case .current:
            if let base = live.base, modelBases.contains(base) {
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
                "@MainActor static func \(live.accessor)() throws -> \(live.type) {",
                "    guard let object = ErgonLiveObject.current(\(live.type).self) else { throw InputRejected(\(literal(nothingOpen(live)))) }",
                "    return object",
                "}",
            ]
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

    /// `.pinned { ... }` after the tool, for `--context selection`.
    func pinnedModifier(_ live: LiveReceiver?) -> [String] {
        guard let live, live.context == .selection else { return [] }
        return [".pinned { ErgonContextToken.selection(of: try ErgonActions.\(live.accessor)()) }"]
    }

    /// `.hook(.receiver, ...)` after the tool, so `mcp --check` names a missing receiver hook.
    func liveHookModifier(_ live: LiveReceiver?) -> [String] {
        guard let live, live.mode == .hook else { return [] }
        return [".hook(.receiver, \(literal(live.hookProtocol)), found: (ErgonActions.self as Any) is \(live.hookProtocol).Type)"]
    }

    /// The `preview:` argument of a write on a live object. The app's `ErgonPreview<Tool>` gets
    /// the object first. Without one, a selection write shows the document and the selected text.
    func livePreviewClosure(_ action: ErgonManifest.Action, _ plans: [InputPlan], live: LiveReceiver) -> [String] {
        let name = hookName(action)
        let custom = action.preview == true
        let selection = live.context == .selection
        var lines = ["preview: { inputs in"]
        lines.append("    let plain = ActionPreview(title: \(literal(action.name)), detail: inputs.arguments.jsonString)")
        guard custom || selection else { return lines + ["    return plain", "},"] }
        lines.append("    // The runtime asks for a preview on the main thread. Anywhere else, use the plain one.")
        lines.append("    guard Thread.isMainThread else { return plain }")
        lines.append("    return MainActor.assumeIsolated {")
        lines.append("        guard let receiver = try? ErgonActions.\(live.accessor)() else { return plain }")
        if custom {
            lines.append("        if let custom = (ErgonActions.self as Any) as? ErgonPreview\(name).Type {")
            lines.append("            let make = { () throws -> ActionPreview in")
            lines += plans.flatMap(decode).map { "                " + $0 }
            lines.append("                return custom.preview\(name)(\(hookArguments(plans, live: live)))")
            lines.append("            }")
            lines.append("            if let made = try? make() { return made }")
            lines.append("        }")
        }
        if selection {
            if plans.isEmpty {
                lines.append("        return ActionPreview.selection(\(literal(action.name)), of: receiver)")
            } else {
                lines.append("        var shown = ActionPreview.selection(\(literal(action.name)), of: receiver)")
                lines.append("        shown.detail = \"Arguments: \\(inputs.arguments.jsonString)\\n\\n\" + shown.detail")
                lines.append("        return shown")
            }
        } else {
            lines.append("        _ = receiver")
            lines.append("        return plain")
        }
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
        if let flag = request.receiver {
            if flag == "none" { receiver = nil }
            else if let mode = ErgonManifest.Action.LiveReceiver(rawValue: flag) { receiver = mode }
            else { throw AddError("--receiver takes current, hook or none, not \(flag).") }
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
