import ErgonScan
import Foundation

/// Marker on the first line of every file `ergon add` writes. `ergon scan` skips such files.
public let generatedMarker = ErgonScanner.generatedMarker

/// Prefix the body with the marker line and a hash of the body, so hand edits are detected.
/// The second line turns SwiftLint off for the file: the project's rules are not ergon's.
func stamped(_ body: String) -> String {
    let body = "// swiftlint:disable all\n" + body
    return "// \(generatedMarker) sha256:\(sha256(body)). Do not edit; run `ergon generate`.\n" + body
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
    /// ergon.json's `about`, passed to every generated server call when present.
    var about: String?
    /// ergon.json's `callLimits`, passed to every generated server call when present.
    var callLimits: ErgonManifest.CallLimits?

    /// `, limits: CallLimits(...)` for a generated call, or nothing when the app keeps the standard.
    var limitsArgument: String { Self.limitsArgument(callLimits) }

    static func limitsArgument(_ limits: ErgonManifest.CallLimits?) -> String {
        guard let limits, limits.reads != nil || limits.writes != nil else { return "" }
        func rate(_ rate: ErgonManifest.CallLimits.Rate?, _ standard: String) -> String {
            rate.map { "CallLimits.Rate(burst: \($0.burst), perMinute: \($0.perMinute))" } ?? "CallLimits.standard.\(standard)"
        }
        return ", limits: CallLimits(reads: \(rate(limits.reads, "reads")), writes: \(rate(limits.writes, "writes")))"
    }
    /// `about: "<text>", ` for a generated call, or nothing.

    /// `appName` escaped as inside a Swift string literal, for comments and string literals in
    /// generated code. A target or folder name with a quote, a backslash or a newline stays text.
    var shownName: String { String(literal(appName).dropFirst().dropLast()) }

    // MARK: Files

    func actionsFile(_ actions: [(ErgonManifest.Action, Candidate)]) throws -> String {
        var codes: [ActionCode] = []
        var problems: [String] = []
        for (action, candidate) in actions.sorted(by: { $0.0.name < $1.0.name }) {
            do {
                codes.append(try code(for: candidate, action: action))
                if let read = try contextRead(for: candidate, action: action) { codes.append(read) }
            }
            catch let error as NotGeneratable { problems.append("\(action.name) (\(action.id)): \(error.description)") }
        }
        if !problems.isEmpty {
            throw AddError("Cannot generate:\n  " + problems.joined(separator: "\n  "))
        }

        var imports: Set<String> = ["ErgonMCP", "Foundation"]
        for code in codes { imports.formUnion(code.imports) }
        // The same rule as the entry point: a write, or a tool only the running app can answer.
        let live = codes.contains { $0.effect == .write } || actions.contains { $0.0.needsRunningApp }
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
        lines.append("")
        lines.append("    /// Whether AI access to \(shownName) is paused. While it is, every tool call from every client fails")
        lines.append("    /// with `paused` and nothing runs. The pause holds across launches until it is taken back.")
        lines.append("    static var isAIPaused: Bool { AIPause.isPaused(app: \(literal(appName))) }")
        lines.append("")
        lines.append("    /// Pauses or resumes AI access to \(shownName). Wire it to a menu item or a button in your app.")
        lines.append("    static func setAIPaused(_ paused: Bool) throws { try AIPause.set(paused, app: \(literal(appName))) }")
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


    /// `text` when a default value reads the same anywhere it is written: a number, a string
    /// without interpolation, `true`, `false`, an empty array or dictionary, or `.member`.
    /// Anything else may name something only the declaration can see.
    static func literalDefault(_ text: String) -> String? {
        if ["true", "false", "[]", "[:]"].contains(text) { return text }
        let digits = text.hasPrefix("-") ? text.dropFirst() : text[...]
        if let first = digits.first, first.isNumber, digits.allSatisfy({ $0.isNumber || $0 == "." || $0 == "_" }) { return text }
        if text.count >= 2, text.hasPrefix("\""), text.hasSuffix("\""), !text.hasPrefix("\"\"\""), !text.contains("\\("),
           !text.dropFirst().dropLast().contains("\"") { return text }
        if text.hasPrefix("."), text.count > 1, text.dropFirst().allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) { return text }
        return nil
    }

    func memberCode(_ candidate: Candidate, action: ErgonManifest.Action) throws -> ActionCode {
        if action.receiver == .menu { return try menuCode(candidate, action: action) }
        let binding = candidate.binding
        var inputs = binding.inputs[...]
        var plans: [InputPlan] = []
        var receiverValue: InputPlan?
        if binding.receiver.strategies.first == .valueInput, let first = inputs.first, first.name == "self" {
            receiverValue = try inputPlan(json: "self", variable: "receiver", label: nil, type: first.type, mode: .required, subject: "the receiver")
            inputs = inputs.dropFirst()
        }
        var used: Set<String> = ["inputs", "receiver", "value"]
        let notes = Descriptions.text(for: candidate).parameters
        // Call arguments in declaration order: an input by its variable, or a literal.
        var slots: [(variable: String?, text: String)] = []
        var literalDefaults: Set<String> = []
        // Up to three defaults are kept the way Swift keeps them, by leaving the argument out.
        // Past that, the literal ones are repeated at the call so the rest still fit.
        let manyDefaults = candidate.signature.parameters.filter {
            $0.defaultValue != nil && !binding.omittedParameters.contains($0.name)
        }.count > 3
        for parameter in candidate.signature.parameters {
            if binding.omittedParameters.contains(parameter.name) {
                // No default to fall back on, as in `@IBAction func run(_ sender: Any?)`.
                if parameter.defaultValue == nil { slots.append((nil, (parameter.label.map { "\($0): " } ?? "") + "nil")) }
                continue
            }
            guard let input = inputs.popFirst() else { throw NotGeneratable(description: "inputs do not match the parameters") }
            let isOptional: Bool
            if case .optional = input.type { isOptional = true } else { isOptional = false }
            let mode: InputPlan.Mode
            if parameter.defaultValue == nil { mode = isOptional ? .passthrough : .required }
            else if isOptional && parameter.defaultValue == "nil" { mode = .passthrough }
            else { mode = .defaulted }
            var variable = identifier(parameter.name)
            while used.contains(variable) { variable += "_" }
            used.insert(variable)
            defer { if !plans.isEmpty { describe(&plans[plans.count - 1], input: input, notes: notes) } }
            plans.append(try inputPlan(json: input.name, variable: variable, label: parameter.label, type: input.type,
                                       mode: mode, subject: "parameter \(parameter.name)"))
            let label = parameter.label.map { "\($0): " } ?? ""
            if mode == .defaulted, manyDefaults, let fallback = parameter.defaultValue.flatMap(Self.literalDefault) {
                // A default that is a literal is repeated at the call, so it costs no extra call form.
                literalDefaults.insert(variable)
                slots.append((nil, label + "\(variable) ?? \(fallback)"))
            } else {
                // JSON has no sets: the input is decoded as an array.
                let isSet = parameter.type.hasPrefix("Set<") && !parameter.type.hasSuffix("?")
                slots.append((mode == .defaulted ? variable : nil, label + (isSet ? "Set(\(variable))" : variable)))
            }
        }
        // Any other default can only be kept by leaving the argument out, which takes one call
        // form per combination: two to the power of their count.
        let defaulted = plans.filter { $0.mode == .defaulted && !literalDefaults.contains($0.variable) }
        if defaulted.count > 3 {
            throw NotGeneratable(description: "more than three parameters whose default value is an expression (\(defaulted.map(\.variable).joined(separator: ", "))); add a wrapper with fewer of them")
        }

        var wrappers: [String: String] = [:]
        var output = try outputPlan(binding.output ?? .void, wrappers: &wrappers)
        if candidate.signature.returnType?.hasPrefix("Set<") == true, !(candidate.signature.returnType ?? "").hasSuffix("?") {
            // A set has no order, and a page of one needs the same order on every call.
            let convert = output.convert
            let sortable = ["Set<String>", "Set<Int>", "Set<Double>"].contains(candidate.signature.returnType ?? "")
            output.convert = { expression in let list = sortable ? "(\(expression)).sorted()" : "Array(\(expression))"; return convert?(list) ?? list }
        }
        // A read that returns a collection hands out one page per call.
        let paged = pages(action, output: binding.output, taken: plans.map(\.json) + (receiverValue == nil ? [] : ["self"]))
        if paged {
            let convert = output.convert
            output.convert = { expression in "ResultPage.page(\(convert?(expression) ?? expression), limit: pageLimit, offset: pageOffset)" }
        }

        // Body
        var body: [String] = []
        for plan in [receiverValue].compactMap({ $0 }) + plans { body += decodeForCall(plan) }
        if paged { body += Self.pageDecoding }
        let live = try liveReceiver(candidate, action: action)
        let receiver = try live.map { _ in ReceiverExpression(text: "receiver", prefixTry: "") } ?? receiverExpression(candidate)
        if let live {
            body += live.lookup(mutable: true)
            // Last check, with no suspension point before a synchronous change.
            if action.effect == .write { body.append("try ErgonPinnedContext.verify()") }
        }
        // A live object is already in hand, so only the member's own effects count.
        let effects = candidate.signature
        let prefix = live == nil
            ? callPrefix(candidate)
            : (effects.throwsKind != .none ? "try " : "") + (effects.isAsync ? "await " : "")

        func call(_ present: Set<String>) -> String {
            let member = identifier(candidate.signature.name)
            let target = receiver.isEmpty ? member : "\(receiver.text).\(member)"
            if candidate.kind == .computedProperty { return prefix + target }
            let arguments = slots.filter { $0.variable.map(present.contains) ?? true }.map(\.text)
            return prefix + "\(target)(\(arguments.joined(separator: ", ")))"
        }
        let writesBack = live.map { $0.isValue && $0.mutates } ?? false
        func result(_ expression: String) -> [String] {
            let completed = literal(action.name + " completed.")
            let statements: [String]
            if !writesBack {
                statements = output.statements(expression, completed: completed)
            } else if output.isVoid {
                // The changed value goes back through the binding before the result is returned.
                statements = [expression, "box.value = receiver", "return \(completed)"]
            } else {
                statements = ["let returned = \(expression)", "box.value = receiver"] + output.statements("returned", completed: completed)
            }
            return prefix.hasPrefix("try") ? reportingFailures(statements) : statements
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

        // The same call as statements, for `--show-changes` to try before the prompt. `_ =` on a
        // call that returns nothing warns in Swift 6.
        func discard(_ expression: String) -> String { output.isVoid ? expression : "_ = " + expression }
        var dry: [String] = []
        if action.showChanges == true, live != nil {
            dry += plans.flatMap(decode)
            if defaulted.isEmpty {
                dry.append(discard(call([])))
            } else {
                let subjects = defaulted.map(\.variable)
                dry.append("switch (\(subjects.joined(separator: ", "))\(subjects.count == 1 ? ", ()" : "")) {")
                for mask in 0..<(1 << defaulted.count) {
                    var present = Set<String>()
                    var patterns: [String] = []
                    for (index, plan) in defaulted.enumerated() {
                        if mask & (1 << index) != 0 { present.insert(plan.variable); patterns.append("let \(plan.variable)?") }
                        else { patterns.append(".none") }
                    }
                    if subjects.count == 1 { patterns.append("_") }
                    dry.append("case (\(patterns.joined(separator: ", "))):")
                    dry.append("    " + discard(call(present)))
                }
                dry.append("}")
            }
        }

        let all = try withLimits([receiverValue].compactMap { $0 } + plans, action: action)
        var imports: Set<String> = []
        if usesAppIntents(all, wrappers) { imports.insert("AppIntents") }
        if let module = candidate.moduleHint, let targetModule, module != targetModule { imports.insert(module) }
        let expression = tool(action: action, plans: all, outputType: output.swiftType, body: body, live: live, dry: dry, paged: paged)
        var members: [String: String] = [:]
        if let live { let accessor = liveAccessor(live); members[accessor.name] = accessor.text }
        return ActionCode(name: action.name, effect: action.effect, expression: expression, isIntent: false,
                          wrappers: wrappers, imports: imports, hooks: hooks(action, all, live: live), members: members)
    }

    func tool(action: ErgonManifest.Action, plans: [InputPlan], outputType: String, body: [String], live: LiveReceiver? = nil,
              dry: [String] = [], paged: Bool = false) -> String {
        var lines: [String] = []
        let schema = plans.map(schemaEntry) + (paged ? Self.pageSchema : [])
        let head = action.effect == .read ? "DynamicTool.read(" : "DynamicTool.approvalRequired("
        lines.append(head)
        lines.append("    \(literal(action.name)), description: \(literal(action.description)),")
        lines.append("    inputs: [" + (schema.isEmpty ? "]," : ""))
        if !schema.isEmpty {
            lines += schema.map { "        " + $0.replacingOccurrences(of: "\n", with: "\n        ") + "," }
            lines.append("    ],")
        }
        if action.effect == .write {
            lines += (live.map { livePreviewClosure(action, plans, live: $0, dry: dry) } ?? previewClosure(action, plans, parameter: "inputs")).map { "    " + $0 }
        }
        lines.append("    run: { @MainActor (inputs: ActionInputs) async throws -> \(outputType) in")
        lines += body.map { "        " + $0 }
        lines.append("    }")
        lines.append(")")
        // Pinned first, so after approval a changed context is named before the app's own check runs.
        lines += pinnedModifier(live, effect: action.effect, undoName: undoActionName(action.name))
        lines += checkModifier(action, plans, live: live)
        lines += hookModifiers(action)
        lines += liveHookModifier(live)
        lines += writeRuleModifiers(action)
        return lines.joined(separator: "\n")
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
        // AppIntentAdapter binds at most one plain input and needs a returned value. Everything
        // else sets the parameters itself: several inputs, an App Entity found by id, a value
        // that needs converting, or an intent that returns nothing.
        let inputs = candidate.binding.inputs
        if try !fitsAdapter(candidate, action: action, info: info) {
            return try directIntentCode(candidate, action: action, info: info)
        }
        let type = candidate.qualifiedName
        var wrappers: [String: String] = [:]
        let output = candidate.binding.output ?? .void
        var map: String?
        if scalar(output) == nil {
            switch output {
            case let .array(element) where scalar(element) != nil: break
            case let .entity(name, properties):
                let wrapper = try makeWrapper(name, properties, wrappers: &wrappers, isEntity: true)
                map = "map: { \(wrapper)($0) }"
            case let .object(name, properties):
                let wrapper = try makeWrapper(name, properties, wrappers: &wrappers)
                map = "map: { \(wrapper)($0) }"
            default:
                throw NotGeneratable(description: "the intent returns \(output.shortDescription); this version maps scalars, arrays of them, entities, and structs")
            }
        }

        var arguments = ["\(type).self", "name: \(literal(action.name))", "description: \(literal(action.description))"]
        var plans: [InputPlan] = []
        if let input = inputs.first {
            let made = try inputPlan(json: input.name, variable: identifier(input.name), label: input.name, type: input.type,
                                     mode: .required, subject: "parameter \(input.name)")
            let plan = (swift: made.swiftType, enumType: made.enumType)
            plans = try withLimits([made], action: action)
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
