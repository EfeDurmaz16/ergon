import ErgonScan
import Foundation

/// Marker on the first line of every file `ergon add` writes. `ergon scan` skips such files.
public let generatedMarker = ErgonScanner.generatedMarker

/// Prefix the body with the marker line and a hash of the body, so hand edits are detected.
func stamped(_ body: String) -> String {
    "// \(generatedMarker) sha256:\(sha256(body)). Do not edit; run `ergon generate`.\n" + body
}

enum StampState: Equatable {
    /// Not written by ergon.
    case foreign
    /// Written by ergon and unchanged since.
    case intact
    /// Written by ergon, then edited by hand.
    case edited
}

func stampState(_ text: String) -> StampState {
    guard let newline = text.firstIndex(of: "\n") else { return .foreign }
    let first = text[..<newline]
    guard first.hasPrefix("// \(generatedMarker) sha256:") else { return .foreign }
    let hash = first.dropFirst("// \(generatedMarker) sha256:".count).prefix(64)
    return String(hash) == sha256(String(text[text.index(after: newline)...])) ? .intact : .edited
}

/// Why a candidate cannot be generated in this version. Reported, never dropped silently.
public struct NotGeneratable: Error, CustomStringConvertible, Equatable {
    public var description: String
}

/// Generated Swift for one action, plus any output wrapper types it needs.
struct ActionCode {
    var name: String
    var effect: ErgonManifest.Action.Effect
    /// An expression of type `DynamicTool`, or a statement list appending to `tools` for intents.
    var expression: String
    var isIntent: Bool
    var wrappers: [String: String]
    var imports: Set<String>
    /// Uses the generated `runsInBackground` helper.
    var checksBackground = false
    /// Hook protocols by name, for the app's optional check and preview conformances.
    var hooks: [String: String] = [:]
}

struct CodeGenerator {
    var appName: String
    var targetModule: String?

    /// `appName` escaped as inside a Swift string literal, for comments and string literals in
    /// generated code. A target or folder name with a quote, a backslash or a newline stays text.
    var shownName: String { String(literal(appName).dropFirst().dropLast()) }

    // MARK: Files

    func actionsFile(_ actions: [(ErgonManifest.Action, Candidate)]) throws -> String {
        var codes: [ActionCode] = []
        var problems: [String] = []
        for (action, candidate) in actions.sorted(by: { $0.0.name < $1.0.name }) {
            do { codes.append(try code(for: candidate, action: action)) }
            catch let error as NotGeneratable { problems.append("\(action.name) (\(action.id)): \(error.description)") }
        }
        if !problems.isEmpty {
            throw AddError("Cannot generate:\n  " + problems.joined(separator: "\n  "))
        }

        var imports: Set<String> = ["ErgonMCP", "Foundation"]
        for code in codes { imports.formUnion(code.imports) }
        let live = codes.contains { $0.effect == .write }
        var lines: [String] = []
        lines += imports.sorted().map { "import \($0)" }
        if live { lines += ["#if canImport(AppKit)", "import AppKit", "#endif"] }
        lines.append("")
        lines.append("/// Actions selected in ergon.json, exposed by `\(shownName) mcp`.")
        lines.append("enum ErgonActions {")
        lines.append("    static var all: [DynamicTool] {")
        lines.append("        var tools: [DynamicTool] = []")
        for code in codes {
            if code.isIntent {
                lines.append("        tools += intent(\(literal(code.name))) {")
                lines.append(indent(code.expression, by: 12))
                lines.append("        }")
            } else {
                lines.append("        tools.append(")
                lines.append(indent(code.expression, by: 12))
                lines.append("        )")
            }
        }
        lines.append("        return tools")
        lines.append("    }")
        lines.append("")
        lines.append("    static let reads: Set<String> = \(setLiteral(codes.filter { $0.effect == .read }.map(\.name)))")
        lines.append("    static let writes: Set<String> = \(setLiteral(codes.filter { $0.effect == .write }.map(\.name)))")
        if codes.contains(where: \.isIntent) {
            lines.append("")
            lines.append("    /// An intent that fails the adapter's checks is reported on stderr and left out, so")
            lines.append("    /// `mcp --check` names it as missing instead of the app failing to start.")
            lines.append("    private static func intent(_ name: String, _ make: () throws -> DynamicTool) -> [DynamicTool] {")
            lines.append("        do { return [try make()] } catch {")
            lines.append("            FileHandle.standardError.write(Data(\"ergon: \\(name) is not exposed. \\(error)\\n\".utf8))")
            lines.append("            return []")
            lines.append("        }")
            lines.append("    }")
        }
        if codes.contains(where: \.checksBackground) {
            lines.append("")
            lines.append("    /// The adapter's rule: `supportedModes` from macOS 26 and iOS 26, `openAppWhenRun` before.")
            lines.append("    private static func runsInBackground<I: AppIntent>(_ type: I.Type) -> Bool {")
            lines.append("        if #available(macOS 26.0, iOS 26.0, *) { return type.supportedModes == .background }")
            lines.append("        return !type.openAppWhenRun")
            lines.append("    }")
        }
        lines.append("")
        lines.append("    /// Runs `ErgonSetup.setUp()` when the app conforms `ErgonActions` to it, once, before the first request.")
        lines.append("    @MainActor static func prepare() async throws {")
        lines.append("        if let setup = (ErgonActions.self as Any) as? ErgonSetup.Type { try await setup.setUp() }")
        lines.append("    }")
        if live { lines += liveServer() }
        lines.append("}")
        lines.append("")
        lines.append("/// Optional app setup for `\(shownName) mcp`, such as loading a store the actions read. Conform in your own file:")
        lines.append("///")
        lines.append("///     extension ErgonActions: ErgonSetup {")
        lines.append("///         static func setUp() async throws { try await Store.shared.load() }")
        lines.append("///     }")
        lines.append("///")
        lines.append("/// If it throws, the server exits with the error on stderr before answering anything.")
        lines.append("protocol ErgonSetup {")
        lines.append("    @MainActor static func setUp() async throws")
        lines.append("}")
        var hooks: [String: String] = [:]
        for code in codes { hooks.merge(code.hooks) { first, _ in first } }
        for name in hooks.keys.sorted() {
            lines.append("")
            lines.append(hooks[name]!)
        }
        var wrappers: [String: String] = [:]
        for code in codes { wrappers.merge(code.wrappers) { first, _ in first } }
        for name in wrappers.keys.sorted() {
            lines.append("")
            lines.append(wrappers[name]!)
        }
        return stamped(lines.joined(separator: "\n") + "\n")
    }

    func entryFile(appType: String, live: Bool = false) -> String {
        guard live else {
            return stamped("""
            import ErgonMCP

            /// Starts the MCP server when launched as `\(shownName) mcp`, otherwise the app as before.
            @main
            enum ErgonEntry {
                @MainActor static func main() {
                    MCPServer.serveIfRequested(
                        name: \(literal(appName)), actions: ErgonActions.all, reads: ErgonActions.reads, writes: ErgonActions.writes,
                        prepare: ErgonActions.prepare)
                    \(appType).main()
                }
            }

            """)
        }
        return stamped("""
        import ErgonMCP

        /// `\(shownName) mcp` relays to the running app, which shows each write for approval. When the app is
        /// closed, it serves the reads itself and each write fails with a message to open the app. Any other launch starts the app as before.
        @main
        enum ErgonEntry {
            @MainActor static func main() {
                MCPServer.serveIfRequested(
                    name: \(literal(appName)), actions: ErgonActions.all, reads: ErgonActions.reads, writes: ErgonActions.writes,
                    liveSocket: \(literal(appName)), whenAppIsClosed: .readsOnly,
                    prepare: ErgonActions.prepare)
                ErgonActions.serveLiveAfterLaunch()
                \(appType).main()
            }
        }

        """)
    }

    /// Members of `ErgonActions` that serve the tools from the running app, for writes.
    func liveServer() -> [String] {
        [
            "",
            "    /// The live server, kept while the app runs.",
            "    @MainActor private static var live: LiveSocketServer?",
            "",
            "    /// Serves these tools to `\(shownName) mcp` from the running app once it has finished launching. Each",
            "    /// write waits for Approve or Deny in a sheet on the app's front window. Call it before the app starts.",
            "    @MainActor static func serveLiveAfterLaunch() {",
            "        #if canImport(AppKit)",
            "        _ = NotificationCenter.default.addObserver(",
            "            forName: NSApplication.didFinishLaunchingNotification, object: nil, queue: .main",
            "        ) { _ in",
            "            MainActor.assumeIsolated { startLive() }",
            "        }",
            "        #endif",
            "    }",
            "",
            "    #if canImport(AppKit)",
            "    @MainActor private static func startLive() {",
            "        guard live == nil else { return }",
            "        do {",
            "            live = try MCPServer.serveOverSocket(",
            "                name: \(literal(appName)), actions: all, reads: reads, writes: writes,",
            "                confirmWrite: { await WriteAlert.confirm($0, attachedTo: NSApp.keyWindow) })",
            "        } catch {",
            "            FileHandle.standardError.write(Data(\"ergon: the \(shownName) live server did not start. \\(error)\\n\".utf8))",
            "        }",
            "    }",
            "    #endif",
        ]
    }

    // MARK: One action

    func code(for candidate: Candidate, action: ErgonManifest.Action) throws -> ActionCode {
        if candidate.binding.status != .bindable {
            let reasons = candidate.binding.issues.map { "\($0.code.rawValue): \($0.message)" }.joined(separator: "; ")
            throw NotGeneratable(description: "not bindable: \(reasons)")
        }
        if candidate.kind == .appIntent { return try intentCode(candidate, action: action) }
        return try memberCode(candidate, action: action)
    }

    private struct InputPlan {
        enum Mode { case required, passthrough, defaulted }
        var json: String
        var variable: String
        var label: String?
        var swiftType: String
        var choices: [String]?
        var enumType: String?
        var mode: Mode
        var limit: ErgonManifest.Limit? = nil

        /// The Swift type the app's check and preview hooks receive.
        var hookType: String { (enumType ?? swiftType) + (mode == .required ? "" : "?") }
    }

    private func inputType(_ type: ErgonType, subject: String) throws -> (swift: String, choices: [String]?, enumType: String?) {
        switch type {
        case let .optional(inner): return try inputType(inner, subject: subject)
        case .string(swift: "String", format: nil): return ("String", nil, nil)
        case .boolean: return ("Bool", nil, nil)
        case .integer(swift: "Int"): return ("Int", nil, nil)
        case .number(swift: "Double"): return ("Double", nil, nil)
        case let .enumeration(name, "string", cases): return ("String", cases.map(\.rawValue), name)
        case let .array(element):
            if let scalar = scalar(element) { return ("[\(scalar)]", nil, nil) }
            fallthrough
        default:
            throw NotGeneratable(description: "\(subject) is \(type.shortDescription); this version accepts String, Bool, Int, Double, String enums, and arrays of String, Bool, Int, or Double")
        }
    }

    private func memberCode(_ candidate: Candidate, action: ErgonManifest.Action) throws -> ActionCode {
        let binding = candidate.binding
        var inputs = binding.inputs[...]
        var plans: [InputPlan] = []
        var receiverValue: InputPlan?
        if binding.receiver.strategies.first == .valueInput, let first = inputs.first, first.name == "self" {
            let type = try inputType(first.type, subject: "the receiver")
            receiverValue = InputPlan(json: "self", variable: "receiver", label: nil, swiftType: type.swift,
                                      choices: type.choices, enumType: type.enumType, mode: .required)
            inputs = inputs.dropFirst()
        }
        var used: Set<String> = ["inputs", "receiver", "value"]
        for parameter in candidate.signature.parameters {
            if binding.omittedParameters.contains(parameter.name) { continue }
            guard let input = inputs.popFirst() else { throw NotGeneratable(description: "inputs do not match the parameters") }
            let type = try inputType(input.type, subject: "parameter \(parameter.name)")
            let isOptional: Bool
            if case .optional = input.type { isOptional = true } else { isOptional = false }
            let mode: InputPlan.Mode
            if parameter.defaultValue == nil { mode = isOptional ? .passthrough : .required }
            else if isOptional && parameter.defaultValue == "nil" { mode = .passthrough }
            else { mode = .defaulted }
            var variable = identifier(parameter.name)
            while used.contains(variable) { variable += "_" }
            used.insert(variable)
            plans.append(InputPlan(json: input.name, variable: variable, label: parameter.label, swiftType: type.swift,
                                   choices: type.choices, enumType: type.enumType, mode: mode))
        }
        let defaulted = plans.filter { $0.mode == .defaulted }
        if defaulted.count > 3 {
            throw NotGeneratable(description: "more than three parameters with default values; add a wrapper with fewer defaults")
        }

        var wrappers: [String: String] = [:]
        let output = try outputPlan(binding.output ?? .void, wrappers: &wrappers)

        // Body
        var body: [String] = []
        for plan in [receiverValue].compactMap({ $0 }) + plans { body += decode(plan) }
        let receiver = try receiverExpression(candidate)
        let effects = candidate.signature
        let prefix = (effects.throwsKind != .none ? "try " : "") + (effects.isAsync ? "await " : "")

        func call(_ present: Set<String>) -> String {
            let member = identifier(candidate.signature.name)
            let target = receiver.isEmpty ? member : "\(receiver.text).\(member)"
            if candidate.kind == .computedProperty { return prefix + receiver.prefixTry + target }
            var arguments: [String] = []
            for plan in plans where plan.mode != .defaulted || present.contains(plan.variable) {
                arguments.append((plan.label.map { "\($0): " } ?? "") + plan.variable)
            }
            return prefix + receiver.prefixTry + "\(target)(\(arguments.joined(separator: ", ")))"
        }
        func result(_ expression: String) -> [String] {
            switch output.style {
            case .direct: return ["return \(expression)"]
            case .rawValue: return ["return \(expression).rawValue"]
            case let .wrap(name): return ["return \(name)(\(expression))"]
            case let .wrapEach(name): return ["return \(expression).map(\(name).init)"]
            case .void: return [expression, "return \(literal(action.name + " completed."))"]
            }
        }
        if defaulted.isEmpty {
            body += result(call([]))
        } else {
            let subjects = defaulted.map(\.variable)
            body.append("switch (\(subjects.joined(separator: ", "))\(subjects.count == 1 ? ", ()" : "")) {")
            for mask in 0..<(1 << defaulted.count) {
                var present = Set<String>()
                var patterns: [String] = []
                for (index, plan) in defaulted.enumerated() {
                    if mask & (1 << index) != 0 { present.insert(plan.variable); patterns.append("let \(plan.variable)?") }
                    else { patterns.append(".none") }
                }
                if subjects.count == 1 { patterns.append("_") }
                body.append("case (\(patterns.joined(separator: ", "))):")
                body += result(call(present)).map { "    " + $0 }
            }
            body.append("}")
        }

        let all = try withLimits([receiverValue].compactMap { $0 } + plans, action: action)
        var imports: Set<String> = []
        if let module = candidate.moduleHint, let targetModule, module != targetModule { imports.insert(module) }
        let expression = tool(action: action, plans: all, outputType: output.swiftType, body: body)
        return ActionCode(name: action.name, effect: action.effect, expression: expression, isIntent: false,
                          wrappers: wrappers, imports: imports, hooks: hooks(action, all))
    }

    private func tool(action: ErgonManifest.Action, plans: [InputPlan], outputType: String, body: [String]) -> String {
        var lines: [String] = []
        let schema = plans.map(schemaEntry)
        let head = action.effect == .read ? "DynamicTool.read(" : "DynamicTool.approvalRequired("
        lines.append(head)
        lines.append("    \(literal(action.name)), description: \(literal(action.description)),")
        lines.append("    inputs: [" + (schema.isEmpty ? "]," : ""))
        if !schema.isEmpty {
            lines += schema.map { "        \($0)," }
            lines.append("    ],")
        }
        if action.effect == .write {
            lines += previewClosure(action, plans, parameter: "inputs").map { "    " + $0 }
        }
        lines.append("    run: { @MainActor (inputs: ActionInputs) async throws -> \(outputType) in")
        lines += body.map { "        " + $0 }
        lines.append("    }")
        lines.append(")")
        lines += checkModifier(action, plans)
        lines += hookModifiers(action)
        return lines.joined(separator: "\n")
    }

    private func schemaEntry(_ plan: InputPlan) -> String {
        let optional = plan.mode == .required ? "" : ", optional: true"
        let limits = plan.limit.map { ", limits: " + limitsLiteral($0) } ?? ""
        if let choices = plan.choices {
            return ".choice(\(literal(plan.json)), [\(choices.map(literal).joined(separator: ", "))]\(optional)\(limits))"
        }
        return ".input(\(literal(plan.json)), \(plan.swiftType).self\(optional)\(limits))"
    }

    // MARK: Policy and preview hooks

    /// Attaches each limit in `action` to its input, after checking it fits the input's type.
    private func withLimits(_ plans: [InputPlan], action: ErgonManifest.Action) throws -> [InputPlan] {
        let limits = action.limits ?? [:]
        let names = Set(plans.map(\.json))
        if let unknown = limits.keys.sorted().first(where: { !names.contains($0) }) {
            let known = plans.map(\.json).joined(separator: ", ")
            throw NotGeneratable(description: "--limit names \(unknown), which is not an input. Inputs: \(known.isEmpty ? "none" : known)")
        }
        return try plans.map { plan in
            var plan = plan
            guard let limit = limits[plan.json] else { return plan }
            if let problem = limitProblem(limit, swiftType: plan.swiftType, choices: plan.choices) {
                throw NotGeneratable(description: "limit on \(plan.json): \(problem)")
            }
            plan.limit = limit
            return plan
        }
    }

    private func hookName(_ action: ErgonManifest.Action) -> String {
        action.name.prefix(1).uppercased() + action.name.dropFirst()
    }

    private func hookParameters(_ plans: [InputPlan]) -> String {
        plans.map { "\($0.variable): \($0.hookType)" }.joined(separator: ", ")
    }

    private func hookArguments(_ plans: [InputPlan]) -> String {
        plans.map { "\($0.variable): \($0.variable)" }.joined(separator: ", ")
    }

    /// `.checked { ... }` after the tool, when the action asks for the app's check.
    private func checkModifier(_ action: ErgonManifest.Action, _ plans: [InputPlan]) -> [String] {
        guard action.check == true else { return [] }
        let name = hookName(action)
        var lines = [".checked { @MainActor (inputs: ActionInputs) async throws in"]
        lines.append("    guard let check = (ErgonActions.self as Any) as? ErgonCheck\(name).Type else { return }")
        lines += plans.flatMap(decode).map { "    " + $0 }
        lines.append("    try await check.check\(name)(\(hookArguments(plans)))")
        lines.append("}")
        return lines
    }

    /// `.hook(...)` after the tool for each hook the action asks for, so `mcp --check` can say
    /// which ones the app never wrote.
    private func hookModifiers(_ action: ErgonManifest.Action) -> [String] {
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
    private func previewClosure(_ action: ErgonManifest.Action, _ plans: [InputPlan], parameter: String) -> [String] {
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
    private func intentPreview(_ action: ErgonManifest.Action, _ plan: InputPlan) -> String {
        let fallback = "ActionPreview(title: \(literal(action.name)), detail: \"\\(value)\")"
        guard action.preview == true else { return "preview: { (value: \(plan.swiftType)) in \(fallback) }" }
        let name = hookName(action)
        let typed = plan.enumType.map { ", let typed = \($0)(rawValue: value)" } ?? ""
        return "preview: { (value: \(plan.swiftType)) in "
            + "guard Thread.isMainThread, let custom = (ErgonActions.self as Any) as? ErgonPreview\(name).Type\(typed) else { return \(fallback) }; "
            + "return MainActor.assumeIsolated { custom.preview\(name)(\(plan.variable): \(typed.isEmpty ? "value" : "typed")) } }"
    }

    /// Protocol declarations for the hooks an action asks for.
    private func hooks(_ action: ErgonManifest.Action, _ plans: [InputPlan]) -> [String: String] {
        let name = hookName(action)
        let parameters = hookParameters(plans)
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
        return hooks
    }

    private func decode(_ plan: InputPlan) -> [String] {
        let method = plan.mode == .required ? "required" : "optional"
        let mark = plan.mode == .required ? "" : "?"
        guard let enumType = plan.enumType else {
            return ["let \(plan.variable): \(plan.swiftType)\(mark) = try inputs.\(method)(\(literal(plan.json)))"]
        }
        let raw = plan.variable + "Raw"
        if plan.mode == .required {
            return [
                "let \(raw): String = try inputs.required(\(literal(plan.json)))",
                "guard let \(plan.variable) = \(enumType)(rawValue: \(raw)) else { throw ErgonError.generation(\(literal("Invalid argument: " + plan.json + "."))) }",
            ]
        }
        return [
            "let \(raw): String? = try inputs.optional(\(literal(plan.json)))",
            "let \(plan.variable): \(enumType)? = try \(raw).map { raw in",
            "    guard let value = \(enumType)(rawValue: raw) else { throw ErgonError.generation(\(literal("Invalid argument: " + plan.json + "."))) }",
            "    return value",
            "}",
        ]
    }

    private struct ReceiverExpression {
        var text: String
        /// Extra `try`/`await` needed by the receiver itself (an async or throwing factory).
        var prefixTry: String
        var isEmpty: Bool { text.isEmpty }
    }

    private func receiverExpression(_ candidate: Candidate) throws -> ReceiverExpression {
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

    // MARK: Outputs

    private struct OutputPlan {
        enum Style: Equatable { case direct, rawValue, wrap(String), wrapEach(String), void }
        var style: Style
        var swiftType: String
    }

    private func scalar(_ type: ErgonType) -> String? {
        switch type {
        case .string(swift: "String", format: nil): return "String"
        case .boolean: return "Bool"
        case .integer(swift: "Int"): return "Int"
        case .number(swift: "Double"): return "Double"
        default: return nil
        }
    }

    private func outputPlan(_ type: ErgonType, wrappers: inout [String: String]) throws -> OutputPlan {
        if let scalar = scalar(type) { return OutputPlan(style: .direct, swiftType: scalar) }
        switch type {
        case .void: return OutputPlan(style: .void, swiftType: "String")
        case let .array(element):
            if let scalar = scalar(element) { return OutputPlan(style: .direct, swiftType: "[\(scalar)]") }
            if case let .object(name, properties) = element {
                let wrapper = try makeWrapper(name, properties, wrappers: &wrappers)
                return OutputPlan(style: .wrapEach(wrapper), swiftType: "[\(wrapper)]")
            }
        case .enumeration(_, "string", _): return OutputPlan(style: .rawValue, swiftType: "String")
        case let .optional(wrapped):
            // `nil` is JSON null. Only scalars and arrays of them: a wrapper or raw value would need a map.
            if let scalar = scalar(wrapped) { return OutputPlan(style: .direct, swiftType: scalar + "?") }
            if case let .array(element) = wrapped, let scalar = scalar(element) {
                return OutputPlan(style: .direct, swiftType: "[\(scalar)]?")
            }
        case let .object(name, properties), let .entity(name, properties):
            let wrapper = try makeWrapper(name, properties, wrappers: &wrappers)
            return OutputPlan(style: .wrap(wrapper), swiftType: wrapper)
        default: break
        }
        throw NotGeneratable(description: "the result is \(type.shortDescription); this version returns String, Bool, Int, Double, arrays of them, optionals of those, String enums, and structs")
    }

    /// A private copy of the developer's type that describes its own JSON shape, so their type is
    /// not changed.
    private func makeWrapper(_ name: String, _ properties: [ObjectProperty], wrappers: inout [String: String]) throws -> String {
        let wrapper = "Ergon" + name.replacingOccurrences(of: ".", with: "") + "Output"
        if wrappers[wrapper] != nil { return wrapper }
        if properties.isEmpty { throw NotGeneratable(description: "\(name) has no stored properties that map to JSON") }
        var fields: [String] = []
        var stored: [String] = []
        var copies: [String] = []
        for property in properties {
            var type = property.type
            var optional = false
            if case let .optional(inner) = type { type = inner; optional = true }
            let swift: String
            let id = identifier(property.name)
            var copy = "value.\(id)"
            if let scalar = scalar(type) { swift = scalar }
            else if case let .array(element) = type, let scalar = scalar(element) { swift = "[\(scalar)]" }
            else if case .string(swift: "URL", format: _) = type {
                // A URL is a JSON string: the path for a file URL, the whole URL otherwise.
                swift = "String"
                copy = optional ? "value.\(id).map { $0.isFileURL ? $0.path : $0.absoluteString }"
                    : "value.\(id).isFileURL ? value.\(id).path : value.\(id).absoluteString"
            }
            else { throw NotGeneratable(description: "field \(name).\(property.name) is \(property.type.shortDescription); result fields must be String, Bool, Int, Double, URL, or arrays of them") }
            stored.append("    let \(id): \(swift)\(optional ? "?" : "")")
            fields.append("        .\(optional ? "optional" : "required")(\(literal(property.name)), \(swift).self),")
            copies.append("        \(id) = \(copy)")
        }
        wrappers[wrapper] = ([
            "/// The JSON result for `\(name)`. Copies its fields; `\(name)` itself is not changed.",
            "private struct \(wrapper): ActionOutputObject {",
        ] + stored + [
            "",
            "    static let actionOutputFields: [OutputField] = [",
        ] + fields + [
            "    ]",
            "",
            "    init(_ value: \(name)) {",
        ] + copies + [
            "    }",
            "}",
        ]).joined(separator: "\n")
        return wrapper
    }

    // MARK: App Intents

    private func intentCode(_ candidate: Candidate, action: ErgonManifest.Action) throws -> ActionCode {
        guard let info = candidate.appIntent else { throw NotGeneratable(description: "missing App Intent details") }
        if info.openAppWhenRun == "true" || (info.supportedModes.map { $0.contains("foreground") } ?? false) {
            throw NotGeneratable(description: "the intent opens the app; AppIntentAdapter runs only background intents")
        }
        if let policy = info.authenticationPolicy, !policy.contains("alwaysAllowed") {
            throw NotGeneratable(description: "the intent requires authentication (\(policy)); AppIntentAdapter runs only intents with alwaysAllowed")
        }
        guard info.returnsValueType != nil else {
            throw NotGeneratable(description: "the intent returns no value; AppIntentAdapter needs ReturnsValue<T>")
        }
        let inputs = candidate.binding.inputs
        if inputs.count > 1 {
            guard action.effect == .read else {
                throw NotGeneratable(description: "the intent has \(inputs.count) parameters; intent writes need exactly one in this version")
            }
            return try multiInputIntentCode(candidate, action: action, info: info)
        }
        if action.effect == .write, inputs.count != 1 {
            throw NotGeneratable(description: "intent writes need exactly one parameter in this version")
        }
        let type = candidate.qualifiedName
        var wrappers: [String: String] = [:]
        let output = candidate.binding.output ?? .void
        var map: String?
        if scalar(output) == nil {
            switch output {
            case let .array(element) where scalar(element) != nil: break
            case let .entity(name, properties), let .object(name, properties):
                let wrapper = try makeWrapper(name, properties, wrappers: &wrappers)
                map = "map: { \(wrapper)($0) }"
            default:
                throw NotGeneratable(description: "the intent returns \(output.shortDescription); this version maps scalars, arrays of them, entities, and structs")
            }
        }

        var arguments = ["\(type).self", "name: \(literal(action.name))", "description: \(literal(action.description))"]
        var plans: [InputPlan] = []
        if let input = inputs.first {
            let plan = try inputType(input.type, subject: "parameter \(input.name)")
            plans = try withLimits([InputPlan(json: input.name, variable: identifier(input.name), label: input.name,
                                              swiftType: plan.swift, choices: plan.choices, enumType: plan.enumType,
                                              mode: .required)], action: action)
            arguments.append("argument: \(literal(input.name))")
            let property = identifier(input.name)
            let bind: String
            if let enumType = plan.enumType {
                bind = "bind: { intent, raw in guard let value = \(enumType)(rawValue: raw) else { throw ErgonError.generation(\(literal("Invalid argument: " + input.name + "."))) }; intent.\(property) = value }"
            } else {
                bind = "bind: { (intent: inout \(type), value: \(plan.swift)) in intent.\(property) = value }"
            }
            if action.effect == .write {
                arguments.append(intentPreview(action, plans[0]))
            }
            arguments.append("authorize: { _ in true }")
            arguments.append(bind)
            if action.effect == .write, info.returnsValueType != "String" {
                arguments.append("summary: { _ in \(literal(action.name + " completed.")) }")
            }
        } else {
            arguments.append("authorize: { true }")
        }
        if let map, action.effect == .read { arguments.append(map) }
        let call = (action.effect == .read ? "try AppIntentAdapter.read(" : "try AppIntentAdapter.approvalRequired(")
        var expression = String(([call] + arguments.map { "    \($0)," }).joined(separator: "\n").dropLast() + "\n)")
        let limits = plans.compactMap { plan in plan.limit.map { "\(literal(plan.json)): \(limitsLiteral($0))" } }
        if !limits.isEmpty { expression += "\n.limited([\(limits.joined(separator: ", "))])" }
        let checked = checkModifier(action, plans)
        if !checked.isEmpty { expression += "\n" + checked.joined(separator: "\n") }
        for line in hookModifiers(action) { expression += "\n" + line }
        var imports: Set<String> = ["AppIntents"]
        if let module = candidate.moduleHint, let targetModule, module != targetModule { imports.insert(module) }
        return ActionCode(name: action.name, effect: action.effect, expression: expression, isIntent: true,
                          wrappers: wrappers, imports: imports, hooks: hooks(action, plans))
    }

    /// A read intent with several parameters. AppIntentAdapter binds one input, so this sets each
    /// `@Parameter` on a fresh intent itself, after the same checks the adapter makes. A parameter
    /// left out keeps the intent's own default.
    private func multiInputIntentCode(_ candidate: Candidate, action: ErgonManifest.Action, info: AppIntentInfo) throws -> ActionCode {
        let type = candidate.qualifiedName
        var plans: [InputPlan] = []
        var used: Set<String> = ["inputs", "intent", "value"]
        for input in candidate.binding.inputs {
            let plan = try inputType(input.type, subject: "parameter \(input.name)")
            var variable = identifier(input.name)
            while used.contains(variable) { variable += "_" }
            used.insert(variable)
            plans.append(InputPlan(json: input.name, variable: variable, label: input.name, swiftType: plan.swift,
                                   choices: plan.choices, enumType: plan.enumType, mode: input.required ? .required : .passthrough))
        }
        var wrappers: [String: String] = [:]
        let output = candidate.binding.output ?? .void
        let outputType: String
        let result: String
        if let scalar = scalar(output) {
            (outputType, result) = (scalar, "value")
        } else {
            switch output {
            case let .array(element) where scalar(element) != nil:
                (outputType, result) = ("[\(scalar(element)!)]", "value")
            case let .entity(name, properties), let .object(name, properties):
                let wrapper = try makeWrapper(name, properties, wrappers: &wrappers)
                (outputType, result) = (wrapper, "\(wrapper)(value)")
            default:
                throw NotGeneratable(description: "the intent returns \(output.shortDescription); this version maps scalars, arrays of them, entities, and structs")
            }
        }

        // Inputs are `@Parameter` properties only, whose setters do not mutate the intent.
        var body = ["let intent = \(type)()"]
        for plan in plans {
            body += decode(plan)
            let property = identifier(plan.json)
            body.append(plan.mode == .required ? "intent.\(property) = \(plan.variable)"
                                                : "if let \(plan.variable) { intent.\(property) = \(plan.variable) }")
        }
        body.append("guard let value = try await intent.perform().value else { throw ErgonError.generation(\"The intent returned no value.\") }")
        body.append("return \(result)")

        let limited = try withLimits(plans, action: action)
        let check = "guard \(type).authenticationPolicy == .alwaysAllowed, runsInBackground(\(type).self) else { "
            + "throw ErgonError.generation(\"Only background intents without system authentication can run directly.\") }"
        let expression = check + "\nreturn " + tool(action: action, plans: limited, outputType: outputType, body: body)
        var imports: Set<String> = ["AppIntents"]
        if let module = candidate.moduleHint, let targetModule, module != targetModule { imports.insert(module) }
        return ActionCode(name: action.name, effect: action.effect, expression: expression, isIntent: true,
                          wrappers: wrappers, imports: imports, checksBackground: true, hooks: hooks(action, limited))
    }
}

// MARK: - Helpers

private let swiftKeywords: Set<String> = [
    "class", "deinit", "enum", "extension", "func", "import", "init", "inout", "internal", "let", "operator",
    "private", "protocol", "public", "static", "struct", "subscript", "typealias", "var", "break", "case",
    "continue", "default", "defer", "do", "else", "fallthrough", "for", "guard", "if", "in", "repeat", "return",
    "switch", "where", "while", "as", "catch", "false", "is", "nil", "rethrows", "super", "self", "Self", "throw",
    "throws", "true", "try", "Any", "await", "some", "any",
]

func identifier(_ name: String) -> String { swiftKeywords.contains(name) ? "`\(name)`" : name }

/// A single-line Swift string literal. Every character outside printable ASCII is escaped, so
/// text from source comments cannot break out of the literal.
func literal(_ text: String) -> String {
    var out = "\""
    for scalar in text.unicodeScalars {
        switch scalar {
        case "\\": out += "\\\\"
        case "\"": out += "\\\""
        case "\n": out += "\\n"
        case "\t": out += "\\t"
        case "\r": out += "\\r"
        default:
            if scalar.value >= 0x20, scalar.value < 0x7F { out.unicodeScalars.append(scalar) }
            else { out += "\\u{\(String(scalar.value, radix: 16))}" }
        }
    }
    return out + "\""
}

/// `InputLimits(...)` with only the limits that are set, in declaration order.
public func limitsLiteral(_ limit: ErgonManifest.Limit) -> String {
    var parts: [String] = []
    if let value = limit.minimum { parts.append("minimum: \(numberLiteral(value))") }
    if let value = limit.maximum { parts.append("maximum: \(numberLiteral(value))") }
    if let value = limit.minLength { parts.append("minLength: \(value)") }
    if let value = limit.maxLength { parts.append("maxLength: \(value)") }
    if let value = limit.maxItems { parts.append("maxItems: \(value)") }
    if let value = limit.allowed { parts.append("allowed: [\(value.map(literal).joined(separator: ", "))]") }
    return "InputLimits(\(parts.joined(separator: ", ")))"
}

/// A limit as `ergon add --limit` takes it, such as `1...1000` or `Acme|Northwind`.
public func limitsSpec(_ limit: ErgonManifest.Limit) -> String {
    if let allowed = limit.allowed { return allowed.joined(separator: "|") }
    if let count = limit.maxItems { return "...\(count)" }
    let low = limit.minimum.map(numberLiteral) ?? limit.minLength.map(String.init) ?? ""
    let high = limit.maximum.map(numberLiteral) ?? limit.maxLength.map(String.init) ?? ""
    return "\(low)...\(high)"
}

func numberLiteral(_ value: Double) -> String {
    value.rounded() == value && abs(value) <= 9_007_199_254_740_991 ? String(Int(value)) : "\(value)"
}

/// Why `limit` cannot apply to an input of this Swift type, or nil. Mirrors the check ErgonCore
/// makes at registration, so a bad limit fails at `ergon add` rather than when the app starts.
func limitProblem(_ limit: ErgonManifest.Limit, swiftType: String, choices: [String]?) -> String? {
    let range = limit.minimum != nil || limit.maximum != nil
    let length = limit.minLength != nil || limit.maxLength != nil
    if let low = limit.minimum, let high = limit.maximum, low > high { return "the minimum \(numberLiteral(low)) is above the maximum \(numberLiteral(high))" }
    if let low = limit.minLength, let high = limit.maxLength, low > high { return "the shortest length \(low) is above the longest \(high)" }
    if [limit.minLength, limit.maxLength, limit.maxItems].contains(where: { ($0 ?? 0) < 0 }) { return "lengths and counts cannot be negative" }
    switch swiftType {
    case "Int", "Double":
        if length || limit.maxItems != nil || limit.allowed != nil { return "a number takes a range such as 1...10" }
        for value in [limit.minimum, limit.maximum].compactMap({ $0 }) {
            guard value.isFinite else { return "bounds must be finite" }
            if swiftType == "Int", value.rounded() != value || abs(value) > 9_007_199_254_740_991 {
                return "an Int takes whole-number bounds, not \(value)"
            }
        }
        if !range { return "no bound given" }
    case "String":
        if range || limit.maxItems != nil { return "a string takes a length range such as 1...80, or allowed values a|b" }
        if let allowed = limit.allowed {
            if allowed.isEmpty || Set(allowed).count != allowed.count { return "allowed values must be distinct and not empty" }
            if let choices, let extra = allowed.first(where: { !choices.contains($0) }) {
                return "\(extra) is not a case of this enum. Cases: \(choices.joined(separator: ", "))"
            }
            if length { return "give either a length range or allowed values, not both" }
        } else if !length { return "no bound given" }
        if choices != nil, length { return "an enum takes allowed values, not a length" }
    default:
        if swiftType.hasPrefix("[") {
            if range || length || limit.allowed != nil { return "an array takes a maximum count such as ...10" }
            if limit.maxItems == nil { return "no bound given" }
        } else {
            return "\(swiftType) inputs take no limits"
        }
    }
    return nil
}

private func setLiteral(_ names: [String]) -> String {
    names.isEmpty ? "[]" : "[" + names.sorted().map(literal).joined(separator: ", ") + "]"
}

private func indent(_ text: String, by count: Int) -> String {
    let pad = String(repeating: " ", count: count)
    return text.split(separator: "\n", omittingEmptySubsequences: false).map { $0.isEmpty ? "" : pad + $0 }.joined(separator: "\n")
}
