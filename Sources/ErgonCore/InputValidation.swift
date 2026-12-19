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
        "string": common.union(["minLength", "maxLength", "format"]),
        "boolean": common,
        "integer": common.union(["minimum", "maximum"]),
        "number": common.union(["minimum", "maximum"]),
        "array": ["type", "description", "title", "items", "maxItems"],
    ]
    private static let largestExactInteger = 9_007_199_254_740_991.0

    private static let objectKeywords: Set<String> = [
        "type", "title", "properties", "required", "additionalProperties", "x-order",
    ]
    /// Deeper nesting than any generated binding makes. It also stops a hand-written document
    /// whose definitions refer to each other.
    private static let maximumDepth = 12

    /// Whether every field of this root object schema is one `violation` fully checks: scalars,
    /// strings in a known format, arrays of those, and objects of those under `$defs`, with the
    /// keywords above and well-typed values.
    package static func supports(_ schema: JSONValue) -> Bool {
        guard case .object(let root) = schema, case .object(let fields) = root["properties"] else { return false }
        let definitions = definitions(root)
        return fields.values.allSatisfy { supportsField($0, definitions, allowArray: true, depth: 0) }
    }

    private static func definitions(_ root: [String: JSONValue]) -> [String: JSONValue] {
        if case .object(let definitions) = root["$defs"] { return definitions }
        return [:]
    }

    /// The object schema a `{"$ref": "#/$defs/Name"}` field points to, or nil when the field is
    /// not a reference this checker follows.
    private static func referenced(_ field: [String: JSONValue], _ definitions: [String: JSONValue]) -> [String: JSONValue]? {
        guard let reference = field["$ref"]?.stringValue, reference.hasPrefix("#/$defs/"),
            case .object(let target) = definitions[String(reference.dropFirst("#/$defs/".count))]
        else { return nil }
        return target
    }

    private static func supportsField(
        _ value: JSONValue, _ definitions: [String: JSONValue], allowArray: Bool, depth: Int
    ) -> Bool {
        guard case .object(let field) = value, depth <= maximumDepth else { return false }
        if field["$ref"] != nil {
            guard Set(field.keys).isSubset(of: ["$ref", "description"]), let target = referenced(field, definitions) else {
                return false
            }
            return supportsObject(target, definitions, depth: depth + 1)
        }
        guard let type = field["type"]?.stringValue, let allowed = keywords[type], Set(field.keys).isSubset(of: allowed)
        else { return false }
        if type == "array" {
            guard allowArray, let items = field["items"] else { return false }
            return supportsField(items, definitions, allowArray: false, depth: depth + 1) && isCount(field["maxItems"])
        }
        if let format = field["format"] {
            // A format has one parser. Other string keywords next to it would be a second rule.
            guard let name = format.stringValue, StringFormat(rawValue: name) != nil,
                Set(field.keys).isSubset(of: ["type", "description", "title", "format"])
            else { return false }
        }
        if case .array? = field["enum"] {} else if field["enum"] != nil { return false }
        for key in ["minimum", "maximum"] where field[key] != nil {
            guard let bound = field[key]?.doubleValue, bound.isFinite else { return false }
        }
        return isCount(field["minLength"]) && isCount(field["maxLength"])
    }

    private static func supportsObject(_ object: [String: JSONValue], _ definitions: [String: JSONValue], depth: Int) -> Bool {
        guard object["type"] == .string("object"), Set(object.keys).isSubset(of: objectKeywords),
            object["additionalProperties"] == .bool(false), case .object(let properties) = object["properties"],
            case .array(let required) = object["required"] ?? .array([])
        else { return false }
        let names = required.compactMap(\.stringValue)
        return names.count == required.count && Set(names).isSubset(of: properties.keys)
            && properties.values.allSatisfy { supportsField($0, definitions, allowArray: true, depth: depth) }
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
        let definitions = definitions(root)
        for name in required.compactMap(\.stringValue).sorted() where arguments[name] == nil {
            return "Missing argument: \(name)."
        }
        for (name, value) in arguments.sorted(by: { $0.key < $1.key }) {
            guard case .object(let field) = fields[name] else { return "Unexpected argument: \(name)." }
            if let problem = check(value, field, name, definitions, depth: 0) { return problem }
        }
        return nil
    }

    private static func check(
        _ value: JSONValue, _ field: [String: JSONValue], _ name: String, _ definitions: [String: JSONValue], depth: Int
    ) -> String? {
        guard depth <= maximumDepth else { return "\(name) nests too deeply." }
        if field["$ref"] != nil {
            guard let target = referenced(field, definitions), case .object(let properties) = target["properties"],
                case .array(let required) = target["required"] ?? .array([])
            else { return "\(name) has no usable schema." }
            guard case .object(let object) = value else { return "\(name) must be an object." }
            for key in required.compactMap(\.stringValue).sorted() where object[key] == nil {
                return "Missing field: \(name).\(key)."
            }
            for (key, element) in object.sorted(by: { $0.key < $1.key }) {
                guard case .object(let property) = properties[key] else { return "Unexpected field: \(name).\(key)." }
                if let problem = check(element, property, "\(name).\(key)", definitions, depth: depth + 1) { return problem }
            }
            return nil
        }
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
            if let name = field["format"]?.stringValue {
                guard let format = StringFormat(rawValue: name) else { return "\(name) has an unknown format." }
                if !format.accepts(text) { return "\(name) must be \(format.requirement)." }
            }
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
                if let problem = check(element, item, "\(name)[\(index)]", definitions, depth: depth + 1) { return problem }
            }
        default: break
        }
        return nil
    }

    private static func format(_ number: Double) -> String {
        number.rounded() == number && abs(number) <= largestExactInteger ? String(Int(number)) : String(number)
    }
}
