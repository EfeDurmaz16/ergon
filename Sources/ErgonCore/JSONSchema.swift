import Foundation

extension ErgonSchema {
    /// Whether every renderer can express this schema without weakening it.
    /// Ranges are checked here because FoundationModels traps on an inverted
    /// `ClosedRange`, and a one-sided range has no closed form.
    package var isValid: Bool {
        switch self {
        case .object(let name, let properties):
            return isValidName(name) && Set(properties.map(\.name)).count == properties.count
                && properties.allSatisfy { isValidName($0.name) && $0.schema.isValid }
        case .array(let item): return item.isValid
        case .integer(nil, nil), .number(nil, nil): return true
        case .integer(let low?, let high?): return low <= high
        case .number(let low?, let high?): return low.isFinite && high.isFinite && low <= high
        case .integer, .number: return false
        default: return true
        }
    }

    /// JSON Schema for an object schema, rendered without FoundationModels.
    ///
    /// The document is the same one `GenerationSchema` encodes to, field for
    /// field: `title`, `x-order`, `additionalProperties: false`, and nested
    /// objects under `$defs`. ErgonTests compares the two, so an MCP client
    /// sees the same `inputSchema` whichever module produced it.
    package var jsonSchema: JSONValue {
        var definitions: [String: JSONValue] = [:]
        // The root object is inline; only nested objects become definitions.
        let root = render(&definitions)
        guard case .object(var fields) = root, !definitions.isEmpty else { return root }
        fields["$defs"] = .object(definitions)
        return .object(fields)
    }

    private func render(_ definitions: inout [String: JSONValue], nested: Bool = false) -> JSONValue {
        switch self {
        case .string(let choices):
            var fields: [String: JSONValue] = ["type": .string("string")]
            if !choices.isEmpty { fields["enum"] = .array(choices.map(JSONValue.string)) }
            return .object(fields)
        case .number(let minimum, let maximum):
            var fields: [String: JSONValue] = ["type": .string("number")]
            if let minimum, let maximum {
                fields["minimum"] = .number(minimum)
                fields["maximum"] = .number(maximum)
            }
            return .object(fields)
        case .integer(let minimum, let maximum):
            var fields: [String: JSONValue] = ["type": .string("integer")]
            if let minimum, let maximum {
                fields["minimum"] = .number(Double(minimum))
                fields["maximum"] = .number(Double(maximum))
            }
            return .object(fields)
        case .boolean:
            return .object(["type": .string("boolean")])
        case .array(let item):
            return .object(["type": .string("array"), "items": item.render(&definitions, nested: true)])
        case .object(let name, let properties):
            var rendered: [String: JSONValue] = [:]
            for property in properties {
                guard case .object(var fields) = property.schema.render(&definitions, nested: true) else { continue }
                fields["description"] = .string(property.description)
                rendered[property.name] = .object(fields)
            }
            let body: JSONValue = .object([
                "type": .string("object"), "title": .string(name),
                "properties": .object(rendered),
                "required": .array(properties.filter { !$0.isOptional }.map { .string($0.name) }),
                "additionalProperties": .bool(false),
                "x-order": .array(properties.map { .string($0.name) }),
            ])
            guard nested else { return body }
            definitions[name] = body
            return .object(["$ref": .string("#/$defs/" + name)])
        }
    }
}

/// Names are trimmed and non-empty. Anything stricter belongs to the surface
/// that publishes the name, such as the MCP server.
package func isValidName(_ name: String) -> Bool {
    !name.isEmpty && name == name.trimmingCharacters(in: .whitespacesAndNewlines)
}
