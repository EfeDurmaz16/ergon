import ErgonScan
import Foundation

/// The optional check and preview hooks an app conforms to in its own files.
extension CodeGenerator {
    // MARK: Policy and preview hooks

    func hookName(_ action: ErgonManifest.Action) -> String {
        action.name.prefix(1).uppercased() + action.name.dropFirst()
    }

    /// With a live receiver, the object comes first as `receiver`.
    func hookParameters(_ plans: [InputPlan], live: LiveReceiver? = nil) -> String {
        ((live.map { ["receiver: \($0.type)"] } ?? []) + plans.map { "\($0.variable): \($0.hookType)" }).joined(separator: ", ")
    }

    func hookArguments(_ plans: [InputPlan], live: LiveReceiver? = nil) -> String {
        ((live == nil ? [] : ["receiver: receiver"]) + plans.map { "\($0.variable): \($0.variable)" }).joined(separator: ", ")
    }

    /// `.checked { ... }` after the tool, when the action asks for the app's check.
    func checkModifier(_ action: ErgonManifest.Action, _ plans: [InputPlan], live: LiveReceiver? = nil) -> [String] {
        guard action.check == true else { return [] }
        let name = hookName(action)
        var lines = [".checked { @MainActor (inputs: ActionInputs) async throws in"]
        lines.append("    guard let check = (ErgonActions.self as Any) as? ErgonCheck\(name).Type else { return }")
        if let live { lines += live.lookup().map { "    " + $0 } }
        lines += plans.flatMap(decode).map { "    " + $0 }
        lines.append("    try await check.check\(name)(\(hookArguments(plans, live: live)))")
        lines.append("}")
        return lines
    }

    /// `.requiringDeviceOwner()`, `.exactlyOnce()` or `.repeatable()` after a write, for `--strong`
    /// and the repeat rule. The default rule, a 10 minute duplicate window, needs no line.
    func writeRuleModifiers(_ action: ErgonManifest.Action) -> [String] {
        // Served by the running app only: the `mcp` process would answer from a copy of its own.
        var lines: [String] = action.needsRunningApp ? [".runningAppOnly()"] : []
        guard action.effect == .write else { return lines }
        if action.strong == true { lines.append(".requiringDeviceOwner()") }
        switch action.repeats {
        case .exactlyOnce?: lines.append(".exactlyOnce()")
        case .repeatable?: lines.append(".repeatable()")
        case nil: break
        }
        return lines
    }

    /// `.hook(...)` after the tool for each hook the action asks for, so `mcp --check` can say
    /// which ones the app never wrote.
    func hookModifiers(_ action: ErgonManifest.Action) -> [String] {
        let name = hookName(action)
        var hooks: [(String, String)] = []
        if action.check == true { hooks.append(("check", "ErgonCheck" + name)) }
        if action.preview == true, action.effect == .write { hooks.append(("preview", "ErgonPreview" + name)) }
        return hooks.map { kind, hook in
            ".hook(.\(kind), \(literal(hook)), found: (ErgonActions.self as Any) is \(hook).Type)"
        }
    }

    /// The `preview:` argument of a write. Pure: the tool name and arguments, or the app's
    /// `ErgonPreview<Tool>` when the action asks for it and the app conforms.
    func previewClosure(_ action: ErgonManifest.Action, _ plans: [InputPlan], parameter: String) -> [String] {
        let fallback = "ActionPreview(title: \(literal(action.name)), detail: \(parameter).arguments.jsonString)"
        guard action.preview == true else { return ["preview: { \(parameter) in \(fallback) },"] }
        let name = hookName(action)
        var lines = ["preview: { \(parameter) in"]
        lines.append("    // The runtime asks for a preview on the main thread. Anywhere else, use the plain one.")
        lines.append("    guard Thread.isMainThread, let custom = (ErgonActions.self as Any) as? ErgonPreview\(name).Type else { return \(fallback) }")
        lines.append("    return MainActor.assumeIsolated {")
        lines.append("        let make = { () throws -> ActionPreview in")
        lines += plans.flatMap(decode).map { "            " + $0 }
        lines.append("            return custom.preview\(name)(\(hookArguments(plans)))")
        lines.append("        }")
        lines.append("        return (try? make()) ?? \(fallback)")
        lines.append("    }")
        lines.append("},")
        return lines
    }

    /// The `preview:` argument of a one-input intent write, on one line.
    func intentPreview(_ action: ErgonManifest.Action, _ plan: InputPlan) -> String {
        let fallback = "ActionPreview(title: \(literal(action.name)), detail: \"\\(value)\")"
        guard action.preview == true else { return "preview: { (value: \(plan.swiftType)) in \(fallback) }" }
        let name = hookName(action)
        let typed = plan.enumType.map { ", let typed = \($0)(rawValue: value)" } ?? ""
        return "preview: { (value: \(plan.swiftType)) in "
            + "guard Thread.isMainThread, let custom = (ErgonActions.self as Any) as? ErgonPreview\(name).Type\(typed) else { return \(fallback) }; "
            + "return MainActor.assumeIsolated { custom.preview\(name)(\(plan.variable): \(typed.isEmpty ? "value" : "typed")) } }"
    }

    /// Protocol declarations for the hooks an action asks for.
    func hooks(_ action: ErgonManifest.Action, _ plans: [InputPlan], live: LiveReceiver? = nil) -> [String: String] {
        let name = hookName(action)
        let parameters = hookParameters(plans, live: live)
        var hooks: [String: String] = [:]
        if action.check == true {
            let when: [String] = action.effect == .write
                ? ["/// Optional check for `\(action.name)` with its typed arguments, run before the approval sheet and again",
                   "/// after approval, before \(shownName)'s code. Conform in your own file:"]
                : ["/// Optional check for `\(action.name)` with its typed arguments, run before \(shownName)'s code. Conform in",
                   "/// your own file:"]
            hooks["ErgonCheck" + name] = (when + [
                "///",
                "///     extension ErgonActions: ErgonCheck\(name) {",
                "///         static func check\(name)(\(parameters)) throws {",
                "///             // throw InputRejected(\"Say what to change.\") to refuse the call",
                "///         }",
                "///     }",
                "///",
                "/// The `InputRejected` text becomes the tool error. Any other error is reported without its text.",
                "protocol ErgonCheck\(name) {",
                "    @MainActor static func check\(name)(\(parameters)) async throws",
                "}",
            ]).joined(separator: "\n")
        }
        if action.preview == true, action.effect == .write {
            hooks["ErgonPreview" + name] = [
                "/// Optional approval sheet text for `\(action.name)`. Keep it pure: it runs before the user decides.",
                "/// Conform in your own file:",
                "///",
                "///     extension ErgonActions: ErgonPreview\(name) {",
                "///         static func preview\(name)(\(parameters)) -> ActionPreview {",
                "///             ActionPreview(title: \"...\", detail: \"...\")",
                "///         }",
                "///     }",
                "protocol ErgonPreview\(name) {",
                "    @MainActor static func preview\(name)(\(parameters)) -> ActionPreview",
                "}",
            ].joined(separator: "\n")
        }
        if let live, let hook = liveHook(live) { hooks[hook.name] = hook.text }
        return hooks
    }
}
