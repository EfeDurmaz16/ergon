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
}

struct CodeGenerator {
    var appName: String
    var targetModule: String?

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
        var lines: [String] = []
        lines += imports.sorted().map { "import \($0)" }
        lines.append("")
        lines.append("/// Actions selected in ergon.json, exposed by `\(appName) mcp`.")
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
        lines.append("}")
        var wrappers: [String: String] = [:]
        for code in codes { wrappers.merge(code.wrappers) { first, _ in first } }
        for name in wrappers.keys.sorted() {
            lines.append("")
            lines.append(wrappers[name]!)
        }
        return stamped(lines.joined(separator: "\n") + "\n")
    }

    func entryFile(appType: String) -> String {
        stamped("""
        import ErgonMCP

        /// Starts the MCP server when launched as `\(appName) mcp`, otherwise the app as before.
        @main
        enum ErgonEntry {
            @MainActor static func main() {
                MCPServer.serveIfRequested(
                    name: \(literal(appName)), actions: ErgonActions.all, reads: ErgonActions.reads, writes: ErgonActions.writes)
                \(appType).main()
            }
        }

        """)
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
    }

    private func inputType(_ type: ErgonType, subject: String) throws -> (swift: String, choices: [String]?, enumType: String?) {
        switch type {
        case let .optional(inner): return try inputType(inner, subject: subject)
        case .string(swift: "String", format: nil): return ("String", nil, nil)
        case .boolean: return ("Bool", nil, nil)
        case .integer(swift: "Int"): return ("Int", nil, nil)
        case .number(swift: "Double"): return ("Double", nil, nil)
        case let .enumeration(name, "string", cases): return ("String", cases.map(\.rawValue), name)
        default:
            throw NotGeneratable(description: "\(subject) is \(type.shortDescription); this version accepts String, Bool, Int, Double, and String enums")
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

        let schema = ([receiverValue].compactMap { $0 } + plans).map(schemaEntry)
        var imports: Set<String> = []
        if let module = candidate.moduleHint, let targetModule, module != targetModule { imports.insert(module) }
        let expression = tool(action: action, schema: schema, outputType: output.swiftType, body: body)
        return ActionCode(name: action.name, effect: action.effect, expression: expression, isIntent: false,
                          wrappers: wrappers, imports: imports)
    }

    private func tool(action: ErgonManifest.Action, schema: [String], outputType: String, body: [String]) -> String {
        var lines: [String] = []
        let head = action.effect == .read ? "DynamicTool.read(" : "DynamicTool.approvalRequired("
        lines.append(head)
        lines.append("    \(literal(action.name)), description: \(literal(action.description)),")
        lines.append("    inputs: [" + (schema.isEmpty ? "]," : ""))
        if !schema.isEmpty {
            lines += schema.map { "        \($0)," }
            lines.append("    ],")
        }
        if action.effect == .write {
            lines.append("    preview: { inputs in ActionPreview(title: \(literal(action.name)), detail: inputs.arguments.jsonString) },")
        }
        lines.append("    run: { @MainActor (inputs: ActionInputs) async throws -> \(outputType) in")
        lines += body.map { "        " + $0 }
        lines.append("    }")
        lines.append(")")
        return lines.joined(separator: "\n")
    }

    private func schemaEntry(_ plan: InputPlan) -> String {
        let optional = plan.mode == .required ? "" : ", optional: true"
        if let choices = plan.choices {
            return ".choice(\(literal(plan.json)), [\(choices.map(literal).joined(separator: ", "))]\(optional))"
        }
        return ".input(\(literal(plan.json)), \(plan.swiftType).self\(optional))"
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
        case let .object(name, properties), let .entity(name, properties):
            let wrapper = try makeWrapper(name, properties, wrappers: &wrappers)
            return OutputPlan(style: .wrap(wrapper), swiftType: wrapper)
        default: break
        }
        throw NotGeneratable(description: "the result is \(type.shortDescription); this version returns String, Bool, Int, Double, arrays of them, String enums, and structs of those")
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
            if let scalar = scalar(type) { swift = scalar }
            else if case let .array(element) = type, let scalar = scalar(element) { swift = "[\(scalar)]" }
            else { throw NotGeneratable(description: "field \(name).\(property.name) is \(property.type.shortDescription); result fields must be String, Bool, Int, Double, or arrays of them") }
            let id = identifier(property.name)
            stored.append("    let \(id): \(swift)\(optional ? "?" : "")")
            fields.append("        .\(optional ? "optional" : "required")(\(literal(property.name)), \(swift).self),")
            copies.append("        \(id) = value.\(id)")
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
        guard inputs.count <= 1 else {
            throw NotGeneratable(description: "the intent has \(inputs.count) parameters; this version binds intents with at most one")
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
        if let input = inputs.first {
            let plan = try inputType(input.type, subject: "parameter \(input.name)")
            arguments.append("argument: \(literal(input.name))")
            let property = identifier(input.name)
            let bind: String
            if let enumType = plan.enumType {
                bind = "bind: { intent, raw in guard let value = \(enumType)(rawValue: raw) else { throw ErgonError.generation(\(literal("Invalid argument: " + input.name + "."))) }; intent.\(property) = value }"
            } else {
                bind = "bind: { (intent: inout \(type), value: \(plan.swift)) in intent.\(property) = value }"
            }
            if action.effect == .write {
                arguments.append("preview: { (value: \(plan.swift)) in ActionPreview(title: \(literal(action.name)), detail: \"\\(value)\") }")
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
        let expression = ([call] + arguments.map { "    \($0)," }).joined(separator: "\n").dropLast() + "\n)"
        var imports: Set<String> = ["AppIntents"]
        if let module = candidate.moduleHint, let targetModule, module != targetModule { imports.insert(module) }
        return ActionCode(name: action.name, effect: action.effect, expression: String(expression), isIntent: true,
                          wrappers: wrappers, imports: imports)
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

private func setLiteral(_ names: [String]) -> String {
    names.isEmpty ? "[]" : "[" + names.sorted().map(literal).joined(separator: ", ") + "]"
}

private func indent(_ text: String, by count: Int) -> String {
    let pad = String(repeating: " ", count: count)
    return text.split(separator: "\n", omittingEmptySubsequences: false).map { $0.isEmpty ? "" : pad + $0 }.joined(separator: "\n")
}
