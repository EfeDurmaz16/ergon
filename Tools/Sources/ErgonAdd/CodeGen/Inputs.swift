import ErgonScan
import Foundation

/// How each input is typed, limited and decoded.
extension CodeGenerator {
    struct InputPlan {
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

    func inputType(_ type: ErgonType, subject: String) throws -> (swift: String, choices: [String]?, enumType: String?) {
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

    func decode(_ plan: InputPlan) -> [String] {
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
