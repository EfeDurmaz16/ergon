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
    /// Extra members of `ErgonActions` by name, such as the lookup of a live receiver.
    var members: [String: String] = [:]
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
        var members: [String: String] = [:]
        for code in codes { members.merge(code.members) { first, _ in first } }
        for name in members.keys.sorted() {
            lines.append("")
            lines.append(members[name]!)
        }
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


    // MARK: One action

    func code(for candidate: Candidate, action: ErgonManifest.Action) throws -> ActionCode {
        if candidate.binding.status != .bindable {
            let reasons = candidate.binding.issues.map { "\($0.code.rawValue): \($0.message)" }.joined(separator: "; ")
            throw NotGeneratable(description: "not bindable: \(reasons)")
        }
        if candidate.kind == .appIntent { return try intentCode(candidate, action: action) }
        return try memberCode(candidate, action: action)
    }


    func memberCode(_ candidate: Candidate, action: ErgonManifest.Action) throws -> ActionCode {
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
        // Call arguments in declaration order: an input by its variable, or a literal.
        var slots: [(variable: String?, text: String)] = []
        for parameter in candidate.signature.parameters {
            if binding.omittedParameters.contains(parameter.name) {
                // No default to fall back on, as in `@IBAction func run(_ sender: Any?)`.
                if parameter.defaultValue == nil { slots.append((nil, (parameter.label.map { "\($0): " } ?? "") + "nil")) }
                continue
            }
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
            slots.append((mode == .defaulted ? variable : nil, (parameter.label.map { "\($0): " } ?? "") + variable))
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
        let live = try liveReceiver(candidate, action: action)
        let receiver = try live.map { _ in ReceiverExpression(text: "receiver", prefixTry: "") } ?? receiverExpression(candidate)
        if let live {
            body.append(live.lookup)
            // Last check, with no suspension point before a synchronous change.
            if live.context != nil { body.append("try ErgonPinnedContext.verify()") }
        }
        let effects = candidate.signature
        let prefix = (effects.throwsKind != .none ? "try " : "") + (effects.isAsync ? "await " : "")

        func call(_ present: Set<String>) -> String {
            let member = identifier(candidate.signature.name)
            let target = receiver.isEmpty ? member : "\(receiver.text).\(member)"
            if candidate.kind == .computedProperty { return prefix + receiver.prefixTry + target }
            let arguments = slots.filter { $0.variable.map(present.contains) ?? true }.map(\.text)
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
        let expression = tool(action: action, plans: all, outputType: output.swiftType, body: body, live: live)
        var members: [String: String] = [:]
        if let live { let accessor = liveAccessor(live); members[accessor.name] = accessor.text }
        return ActionCode(name: action.name, effect: action.effect, expression: expression, isIntent: false,
                          wrappers: wrappers, imports: imports, hooks: hooks(action, all, live: live), members: members)
    }

    func tool(action: ErgonManifest.Action, plans: [InputPlan], outputType: String, body: [String], live: LiveReceiver? = nil) -> String {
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
            lines += (live.map { livePreviewClosure(action, plans, live: $0) } ?? previewClosure(action, plans, parameter: "inputs")).map { "    " + $0 }
        }
        lines.append("    run: { @MainActor (inputs: ActionInputs) async throws -> \(outputType) in")
        lines += body.map { "        " + $0 }
        lines.append("    }")
        lines.append(")")
        // Pinned first, so after approval a changed context is named before the app's own check runs.
        lines += pinnedModifier(live)
        lines += checkModifier(action, plans, live: live)
        lines += hookModifiers(action)
        lines += liveHookModifier(live)
        lines += writeRuleModifiers(action)
        return lines.joined(separator: "\n")
    }

    func schemaEntry(_ plan: InputPlan) -> String {
        let optional = plan.mode == .required ? "" : ", optional: true"
        let limits = plan.limit.map { ", limits: " + limitsLiteral($0) } ?? ""
        if let choices = plan.choices {
            return ".choice(\(literal(plan.json)), [\(choices.map(literal).joined(separator: ", "))]\(optional)\(limits))"
        }
        return ".input(\(literal(plan.json)), \(plan.swiftType).self\(optional)\(limits))"
    }


    // MARK: App Intents

    func intentCode(_ candidate: Candidate, action: ErgonManifest.Action) throws -> ActionCode {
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
        for line in hookModifiers(action) + writeRuleModifiers(action) { expression += "\n" + line }
        var imports: Set<String> = ["AppIntents"]
        if let module = candidate.moduleHint, let targetModule, module != targetModule { imports.insert(module) }
        return ActionCode(name: action.name, effect: action.effect, expression: expression, isIntent: true,
                          wrappers: wrappers, imports: imports, hooks: hooks(action, plans))
    }

    /// A read intent with several parameters. AppIntentAdapter binds one input, so this sets each
    /// `@Parameter` on a fresh intent itself, after the same checks the adapter makes. A parameter
    /// left out keeps the intent's own default.
    func multiInputIntentCode(_ candidate: Candidate, action: ErgonManifest.Action, info: AppIntentInfo) throws -> ActionCode {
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

let swiftKeywords: Set<String> = [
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


func setLiteral(_ names: [String]) -> String {
    names.isEmpty ? "[]" : "[" + names.sorted().map(literal).joined(separator: ", ") + "]"
}

func indent(_ text: String, by count: Int) -> String {
    let pad = String(repeating: " ", count: count)
    return text.split(separator: "\n", omittingEmptySubsequences: false).map { $0.isEmpty ? "" : pad + $0 }.joined(separator: "\n")
}
