import Foundation

/// The one checker for tool arguments, reading the same JSON Schema document a client is shown.
///
/// `supports` accepts only documents whose every keyword `violation` enforces, so a server that
/// publishes a schema through `supports` cannot advertise a bound it does not check. Generated
/// bindings run `violation` again before their handler, so the bound also holds on paths that
/// do not go through the MCP server.
package enum InputValidation {
    private static let common: Set<String> = ["type", "description", "title", "enum"]
    private static let keywords: [String: Set<String>] = [
        "string": common.union(["minLength", "maxLength"]),
        "boolean": common,
        "integer": common.union(["minimum", "maximum"]),
        "number": common.union(["minimum", "maximum"]),
        "array": ["type", "description", "title", "items", "maxItems"],
    ]
    private static let largestExactInteger = 9_007_199_254_740_991.0

    /// Whether every field of this root object schema is one `violation` fully checks: scalars
    /// and arrays of scalars, with the keywords above and well-typed values.
    package static func supports(_ schema: JSONValue) -> Bool {
        guard case .object(let root) = schema, case .object(let fields) = root["properties"] else { return false }
        return fields.values.allSatisfy { supportsField($0, allowArray: true) }
    }

    private static func supportsField(_ value: JSONValue, allowArray: Bool) -> Bool {
        guard case .object(let field) = value, let type = field["type"]?.stringValue,
            let allowed = keywords[type], Set(field.keys).isSubset(of: allowed)
        else { return false }
        if type == "array" {
            guard allowArray, let items = field["items"] else { return false }
            return supportsField(items, allowArray: false) && isCount(field["maxItems"])
        }
        if case .array? = field["enum"] {} else if field["enum"] != nil { return false }
        for key in ["minimum", "maximum"] where field[key] != nil {
            guard let bound = field[key]?.doubleValue, bound.isFinite else { return false }
        }
        return isCount(field["minLength"]) && isCount(field["maxLength"])
    }

    private static func isCount(_ value: JSONValue?) -> Bool {
        guard let value else { return true }
        guard let number = value.doubleValue else { return false }
        return number >= 0 && number.rounded() == number && number <= largestExactInteger
    }

    /// Why these arguments do not satisfy the schema, in one sentence, or nil when they do.
    /// Call only with a schema `supports` accepted.
    package static func violation(_ arguments: [String: JSONValue], schema: JSONValue) -> String? {
        guard case .object(let root) = schema, case .object(let fields) = root["properties"],
            case .array(let required) = root["required"] ?? .array([])
        else { return "The tool has no usable input schema." }
        for name in required.compactMap(\.stringValue).sorted() where arguments[name] == nil {
            return "Missing argument: \(name)."
        }
        for (name, value) in arguments.sorted(by: { $0.key < $1.key }) {
            guard case .object(let field) = fields[name] else { return "Unexpected argument: \(name)." }
            if let problem = check(value, field, name) { return problem }
        }
        return nil
    }

    private static func check(_ value: JSONValue, _ field: [String: JSONValue], _ name: String) -> String? {
        let type = field["type"]?.stringValue ?? ""
        switch (type, value) {
        case ("string", .string), ("boolean", .bool), ("number", .number), ("integer", .number), ("array", .array):
            break
        default:
            return "\(name) must be \(type == "integer" || type == "array" ? "an" : "a") \(type)."
        }
        if case .array(let choices) = field["enum"], !choices.contains(value) {
            let list = choices.map { $0.stringValue ?? $0.jsonString }.joined(separator: ", ")
            return "\(name) must be one of: \(list)."
        }
        switch value {
        case .number(let number):
            guard number.isFinite else { return "\(name) must be a finite number." }
            if type == "integer", number.rounded() != number || abs(number) > largestExactInteger {
                return "\(name) must be a whole number."
            }
            if let minimum = field["minimum"]?.doubleValue, number < minimum {
                return "\(name) must be at least \(format(minimum))."
            }
            if let maximum = field["maximum"]?.doubleValue, number > maximum {
                return "\(name) must be at most \(format(maximum))."
            }
        case .string(let text):
            let length = text.unicodeScalars.count
            if let minimum = field["minLength"]?.doubleValue, Double(length) < minimum {
                return "\(name) must be at least \(format(minimum)) characters long."
            }
            if let maximum = field["maxLength"]?.doubleValue, Double(length) > maximum {
                return "\(name) must be at most \(format(maximum)) characters long."
            }
        case .array(let items):
            if let maximum = field["maxItems"]?.doubleValue, Double(items.count) > maximum {
                return "\(name) must have at most \(format(maximum)) items."
            }
            guard case .object(let item) = field["items"] else { return "\(name) has no item schema." }
            for (index, element) in items.enumerated() {
                if let problem = check(element, item, "\(name)[\(index)]") { return problem }
            }
        default: break
        }
        return nil
    }

    private static func format(_ number: Double) -> String {
        number.rounded() == number && abs(number) <= largestExactInteger ? String(Int(number)) : String(number)
    }
}
