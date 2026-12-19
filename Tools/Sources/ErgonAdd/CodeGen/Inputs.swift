import ErgonScan
import Foundation

/// How each input is typed, limited and decoded.
extension CodeGenerator {
    /// How the JSON value of one input becomes the Swift value the app's code takes.
    enum Conversion {
        /// The decoded value is the Swift value.
        case none
        /// A failable initializer call on one decoded element, such as `Mode(rawValue: x)`.
        case failable(@Sendable (String) -> String)
        /// A conversion that always succeeds, such as `Float(x)`.
        case total(@Sendable (String) -> String)
        /// An App Entity found by its identifier through the entity's own query.
        case entity(type: String)
        /// A Codable value decoded whole from a JSON object.
        case object
        /// `NSRange` or a Core Graphics value, decoded as one of ErgonCore's named-field shapes.
        case shape
    }

    struct InputPlan {
        enum Mode { case required, passthrough, defaulted }
        var json: String
        var variable: String
        var label: String?
        /// The Swift type decoded from JSON, such as `String`, `[Date]` or `TimeEntry`.
        var swiftType: String
        var choices: [String]?
        /// The enum type, for a String enum that is not in an array.
        var enumType: String?
        var mode: Mode
        var limit: ErgonManifest.Limit? = nil
        /// The JSON-facing type without its optional wrapper.
        var type: ErgonType = .string(swift: "String", format: nil)
        /// The Swift type the app's code takes, without its optional wrapper.
        var valueType: String = "String"
        var conversion: Conversion = .none
        var isArray = false
        /// What the source says about this input: a doc comment field, an intent parameter's
        /// title and description, a default. Published as the input's description.
        var note: String? = nil
        /// An App Entity the app can also find by text.
        var textSearch = false
        /// An intent parameter's options provider, as a call such as `ColorOptions()`.
        var optionsProvider: String? = nil

        /// Whether the value is found with `await`, which a preview cannot do.
        var isEntity: Bool {
            if case .entity = conversion { return true }
            return false
        }

        /// The Swift type the app's check and preview hooks receive. An entity arrives as its id.
        var hookType: String { (isEntity ? swiftType : valueType) + (mode == .required ? "" : "?") }
    }

    /// Framework values that encode as bare arrays, and the ErgonCore type that reads their named fields.
    static let shapes: [String: String] = ["NSRange": "ActionRange", "CGPoint": "ActionPoint", "CGSize": "ActionSize", "CGRect": "ActionRect"]
    private static let integerTypes: Set<String> = ["Int8", "Int16", "Int32", "Int64", "UInt", "UInt8", "UInt16", "UInt32", "UInt64"]
    private static let numberTypes: Set<String> = ["Float", "CGFloat", "Float32", "Float64", "TimeInterval"]

    /// One element of an input: the wire type, the Swift type, the conversion between them.
    private func element(_ type: ErgonType, subject: String) throws -> (wire: String, value: String, conversion: Conversion, choices: [String]?) {
        switch type {
        case .string(swift: "String", format: nil): return ("String", "String", .none, nil)
        // Bytes arrive as a base64 string, the form `Data` encodes itself as.
        case .string(swift: "Data", format: _): return ("String", "Data", .failable { "Data(base64Encoded: \($0))" }, nil)
        case .string(swift: "Substring", format: nil): return ("String", "Substring", .total { "Substring(\($0))" }, nil)
        case .string(swift: "Date", format: _): return ("Date", "Date", .none, nil)
        case .string(swift: "URL", format: _): return ("URL", "URL", .none, nil)
        case .string(swift: "UUID", format: _): return ("UUID", "UUID", .none, nil)
        case .boolean: return ("Bool", "Bool", .none, nil)
        case .integer(swift: "Int"): return ("Int", "Int", .none, nil)
        case let .integer(swift) where Self.integerTypes.contains(swift):
            return ("Int", swift, .failable { "\(swift)(exactly: \($0))" }, nil)
        case .number(swift: "Double"): return ("Double", "Double", .none, nil)
        case let .number(swift) where Self.numberTypes.contains(swift):
            return ("Double", swift, .total { "\(swift)(\($0))" }, nil)
        case let .enumeration(name, "string", cases):
            return ("String", name, .failable { "\(name)(rawValue: \($0))" }, cases.map(\.rawValue))
        case let .enumeration(name, "case", cases):
            // A plain enum has no `init(rawValue:)`, so the case is picked by its name.
            // Qualified, because in a function that returns `Name?` a bare `.none` is `Optional.none`.
            let arms = cases.map { "case \(literal($0.name)): return \(name).\($0.name)" }.joined(separator: "; ")
            return ("String", name, .failable { "({ (name: String) -> \(name)? in switch name { \(arms); default: return nil } })(\($0))" }, cases.map(\.name))
        case let .entity(name, _): return ("String", name, .entity(type: name), nil)
        case let .object(name, _) where Self.shapes[name] != nil:
            return (Self.shapes[name] ?? name, name, .shape, nil)
        case let .object(name, _):
            _ = try objectSchema(type, subject: subject, depth: 0)
            return (name, name, .object, nil)
        default:
            throw NotGeneratable(description: "\(subject) is \(type.shortDescription); this version accepts String, Bool, numbers, Date, URL, UUID, Data as base64, String enums, Codable structs, App Entities by id, and arrays of those")
        }
    }

    func inputPlan(json: String, variable: String, label: String?, type: ErgonType, mode: InputPlan.Mode, subject: String) throws -> InputPlan {
        var bare = type
        if case let .optional(inner) = bare { bare = inner }
        var isArray = false
        if case let .array(inner) = bare { bare = inner; isArray = true }
        if case .optional = bare { throw NotGeneratable(description: "\(subject) is \(type.shortDescription); optional values inside an array are not accepted") }
        if case .array = bare { throw NotGeneratable(description: "\(subject) is \(type.shortDescription); arrays of arrays are not accepted") }
        let part = try element(bare, subject: subject)
        var enumType: String?
        if case .enumeration = bare, !isArray { enumType = part.value }
        var unwrapped = type
        if case let .optional(inner) = unwrapped { unwrapped = inner }
        return InputPlan(
            json: json, variable: variable, label: label, swiftType: isArray ? "[\(part.wire)]" : part.wire,
            choices: isArray ? nil : part.choices, enumType: enumType, mode: mode, type: unwrapped,
            valueType: isArray ? "[\(part.value)]" : part.value, conversion: part.conversion, isArray: isArray)
    }

    // MARK: Schema

    /// The `SchemaProperty` expression for one input. Objects list their properties on their own lines.
    func schemaEntry(_ plan: InputPlan) -> String {
        let optional = plan.mode == .required ? "" : ", optional: true"
        let limits = publishedLimit(plan).map { ", limits: " + limitsLiteral($0) } ?? ""
        let described = plan.note.map { ", description: " + literal("\(plan.json): \($0)") } ?? ""
        if let choices = plan.choices {
            return ".choice(\(literal(plan.json)), [\(choices.map(literal).joined(separator: ", "))]\(described)\(optional)\(limits))"
        }
        return (try? property(plan.json, plan.type, optional: plan.mode != .required, limits: limits, depth: 0,
                              note: plan.note, textSearch: plan.textSearch))
            ?? ".input(\(literal(plan.json)), \(plan.swiftType).self\(described)\(optional)\(limits))"
    }

    /// The range of an integer type narrower than `Int`, so the schema says what the conversion takes.
    private static let integerBounds: [String: (Double, Double?)] = [
        "Int8": (-128, 127), "Int16": (-32768, 32767), "Int32": (-2_147_483_648, 2_147_483_647),
        "UInt8": (0, 255), "UInt16": (0, 65535), "UInt32": (0, 4_294_967_295), "UInt": (0, nil), "UInt64": (0, nil),
    ]

    /// The developer's limit, narrowed to what the Swift type can hold.
    private func publishedLimit(_ plan: InputPlan) -> ErgonManifest.Limit? {
        guard !plan.isArray, let (low, high) = Self.integerBounds[plan.valueType] else { return plan.limit }
        var limit = plan.limit ?? .init()
        limit.minimum = max(limit.minimum ?? low, low)
        if let high { limit.maximum = min(limit.maximum ?? high, high) }
        return limit
    }

    /// The types `.input(name, T.self)` describes by itself.
    private func inputTypeName(_ type: ErgonType) -> String? {
        switch type {
        case .string(swift: "String", format: nil), .string(swift: "Substring", format: nil): return "String"
        case .string(swift: "Date", format: _): return "Date"
        case .string(swift: "URL", format: _): return "URL"
        case .string(swift: "UUID", format: _): return "UUID"
        case .boolean: return "Bool"
        case .integer: return "Int"
        case .number: return "Double"
        case .entity: return "String"
        case let .array(element):
            if case .array = element { return nil }
            return inputTypeName(element).map { "[\($0)]" }
        default: return nil
        }
    }

    private func property(_ name: String, _ type: ErgonType, optional: Bool, limits: String = "", depth: Int,
                          note: String? = nil, textSearch: Bool = false) throws -> String {
        let flag = optional ? ", optional: true" : ""
        var bare = type
        if case let .optional(inner) = bare { bare = inner }
        // What the type needs said comes first, then what the source says about the input.
        func described(_ shape: String?) -> String {
            let parts = [shape.map { $0 + (note == nil ? "" : ".") }, note].compactMap { $0 }
            return parts.isEmpty ? "" : ", description: " + literal("\(name): " + parts.joined(separator: " "))
        }
        if case let .entity(entity, _) = bare {
            let shape = "the id of a \(entity)" + (textSearch ? ", or text to find one by" : "")
            return ".input(\(literal(name)), String.self\(described(shape))\(flag)\(limits))"
        }
        if case let .array(.entity(entity, _)) = bare {
            let shape = "ids of \(entity) items" + (textSearch ? ", or text to find each one by" : "")
            return ".input(\(literal(name)), [String].self\(described(shape))\(flag)\(limits))"
        }
        if case .string(swift: "Data", format: _) = bare {
            return ".input(\(literal(name)), String.self\(described("bytes as a base64 string"))\(flag)\(limits))"
        }
        if case .array(.string(swift: "Data", format: _)) = bare {
            return ".input(\(literal(name)), [String].self\(described("items of bytes as base64 strings"))\(flag)\(limits))"
        }
        if let swift = inputTypeName(bare) { return ".input(\(literal(name)), \(swift).self\(described(nil))\(flag)\(limits))" }
        switch bare {
        case let .enumeration(_, "string", cases), let .enumeration(_, "case", cases):
            return ".choice(\(literal(name)), [\(cases.map { literal($0.rawValue) }.joined(separator: ", "))]\(described(nil))\(flag)\(limits))"
        case .object("NSRange", _):
            let zero = ", limits: InputLimits(minimum: 0)"
            return ".object(\(literal(name)), type: \"NSRange\", [\n    .input(\"location\", Int.self\(zero)),\n    .input(\"length\", Int.self\(zero)),\n]\(described(nil))\(flag))"
        case let .object(typeName, _):
            return ".object(\(literal(name)), type: \(literal(typeName)), [\n" + (try objectFields(bare, subject: name, depth: depth)) + "\n]\(described(nil))\(flag))"
        case let .array(.object(typeName, properties)):
            return ".objects(\(literal(name)), type: \(literal(typeName)), [\n"
                + (try objectFields(.object(name: typeName, properties: properties), subject: name, depth: depth)) + "\n]\(described(nil))\(flag)\(limits))"
        case let .array(.enumeration(_, "string", cases)), let .array(.enumeration(_, "case", cases)):
            let choices = cases.map { literal($0.rawValue) }.joined(separator: ", ")
            return "SchemaProperty(name: \(literal(name)), description: \(literal(name)), schema: .array(of: .string(oneOf: [\(choices)])), isOptional: \(optional)\(limits))"
        default:
            throw NotGeneratable(description: "\(name) is \(type.shortDescription), which has no input schema in this version")
        }
    }

    private func objectFields(_ type: ErgonType, subject: String, depth: Int) throws -> String {
        try objectSchema(type, subject: subject, depth: depth).map { "    " + $0.replacingOccurrences(of: "\n", with: "\n    ") + "," }.joined(separator: "\n")
    }

    /// The property expressions of an object input. A property of a Codable struct is decoded by
    /// the struct itself, so only shapes that decode exactly as the schema says are accepted.
    private func objectSchema(_ type: ErgonType, subject: String, depth: Int) throws -> [String] {
        guard case let .object(name, properties) = type else { return [] }
        if depth > 8 { throw NotGeneratable(description: "\(subject): \(name) nests too deeply") }
        if properties.isEmpty { throw NotGeneratable(description: "\(subject): \(name) has no stored properties that decode from JSON") }
        return try properties.map { item in
            var bare = item.type
            var optional = false
            if case let .optional(inner) = bare { bare = inner; optional = true }
            var check = bare
            if case let .array(inner) = check { check = inner }
            let where_ = "\(subject): field \(name).\(item.name) is \(item.type.shortDescription)"
            switch check {
            case .string(swift: "String", format: nil), .string(swift: "Date", format: _), .string(swift: "URL", format: _),
                 .string(swift: "UUID", format: _), .boolean, .integer, .number, .enumeration(_, "string", _), .object:
                break
            case .reference:
                throw NotGeneratable(description: "\(where_); a type that contains itself has no fixed input schema")
            case .optional, .array:
                throw NotGeneratable(description: "\(where_); nested arrays and optional array items are not accepted")
            default:
                throw NotGeneratable(description: "\(where_); fields must be String, Bool, numbers, Date, URL, UUID, String enums, Codable structs, or arrays of those")
            }
            return try property(item.name, bare, optional: optional, depth: depth + 1)
        }
    }

    /// Attaches each limit in `action` to its input, after checking it fits the input's type.
    func withLimits(_ plans: [InputPlan], action: ErgonManifest.Action) throws -> [InputPlan] {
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

    // MARK: Decoding

    /// Statements that decode `plan` for the app's check and preview hooks. These run without
    /// `await`, so an entity stays the id the client sent.
    func decode(_ plan: InputPlan) -> [String] { decode(plan, lookUpEntities: false) }

    /// Statements that decode `plan` into the value the app's code takes.
    func decodeForCall(_ plan: InputPlan) -> [String] { decode(plan, lookUpEntities: true) }

    private func decode(_ plan: InputPlan, lookUpEntities: Bool) -> [String] {
        let required = plan.mode == .required
        let method = required ? "required" : "optional"
        let mark = required ? "" : "?"
        let name = literal(plan.json)
        let invalid = "throw InputRejected(\(literal(plan.json + " is not a value \(plan.valueType) can hold.")))"
        let raw = plan.variable + "Raw"
        switch plan.conversion {
        case .none:
            return ["let \(plan.variable): \(plan.swiftType)\(mark) = try inputs.\(method)(\(name))"]
        case .object:
            return ["let \(plan.variable): \(plan.swiftType)\(mark) = try inputs.\(required ? "decoded" : "decodedIfPresent")(\(name))"]
        case .shape:
            let one = plan.isArray ? "\(raw).map(\\.value)" : "\(raw).value"
            if required {
                return ["let \(raw): \(plan.swiftType) = try inputs.decoded(\(name))", "let \(plan.variable) = \(one)"]
            }
            return ["let \(raw): \(plan.swiftType)? = try inputs.decodedIfPresent(\(name))",
                    "let \(plan.variable) = \(raw).map { \(plan.isArray ? "$0.map(\\.value)" : "$0.value") }"]
        case let .entity(type):
            guard lookUpEntities else {
                return ["let \(plan.variable): \(plan.swiftType)\(mark) = try inputs.\(method)(\(name))"]
            }
            let find = plan.isArray
                ? "try await AppIntentAdapter.entities(\(type).self, ids: \(raw), argument: \(name))"
                : "try await AppIntentAdapter.entity(\(type).self, id: \(raw), argument: \(name))"
            if required {
                return ["let \(raw): \(plan.swiftType) = try inputs.required(\(name))", "let \(plan.variable) = \(find)"]
            }
            return [
                "let \(raw): \(plan.swiftType)? = try inputs.optional(\(name))",
                "var \(plan.variable): \(plan.valueType)?",
                "if let \(raw) { \(plan.variable) = \(find) }",
            ]
        case let .total(make):
            let one = plan.isArray ? "\(raw).map { \(make("$0")) }" : make(raw)
            if required {
                return ["let \(raw): \(plan.swiftType) = try inputs.required(\(name))", "let \(plan.variable) = \(one)"]
            }
            let each = plan.isArray ? "$0.map { \(make("$0")) }" : make("$0")
            return ["let \(raw): \(plan.swiftType)? = try inputs.optional(\(name))", "let \(plan.variable) = \(raw).map { \(each) }"]
        case let .failable(make):
            if required, !plan.isArray {
                return [
                    "let \(raw): \(plan.swiftType) = try inputs.required(\(name))",
                    "guard let \(plan.variable) = \(make(raw)) else { \(invalid) }",
                ]
            }
            // `map` on an optional and on an array take the same closure.
            let convert = [
                "    guard let value = \(make("raw")) else { \(invalid) }",
                "    return value",
                "}",
            ]
            if required {
                return ["let \(raw): \(plan.swiftType) = try inputs.required(\(name))",
                        "let \(plan.variable): \(plan.valueType) = try \(raw).map { raw in"] + convert
            }
            if !plan.isArray {
                return ["let \(raw): \(plan.swiftType)? = try inputs.optional(\(name))",
                        "let \(plan.variable): \(plan.valueType)? = try \(raw).map { raw in"] + convert
            }
            return [
                "let \(raw): \(plan.swiftType)? = try inputs.optional(\(name))",
                "let \(plan.variable): \(plan.valueType)? = try \(raw).map { items in",
                "    try items.map { raw in",
            ] + convert.map { "    " + $0 } + ["}"]
        }
    }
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
