import Foundation

extension ErgonSchema {
    /// Whether every renderer can express this schema without weakening it.
    /// Ranges are checked here because FoundationModels traps on an inverted
    /// `ClosedRange`, and a one-sided range has no closed form.
    package var isValid: Bool {
        var shapes: [String: [SchemaProperty]] = [:]
        return isWellFormed && hasOneShapePerName(&shapes, root: true)
    }

    /// Nested objects are published under their name, so two different shapes cannot share one.
    private func hasOneShapePerName(_ shapes: inout [String: [SchemaProperty]], root: Bool = false) -> Bool {
        switch self {
        case .object(let name, let properties):
            if !root {
                if let known = shapes[name], known != properties { return false }
                shapes[name] = properties
            }
            return properties.allSatisfy { $0.schema.hasOneShapePerName(&shapes) }
        case .array(let item): return item.hasOneShapePerName(&shapes)
        default: return true
        }
    }

    /// Whether any part of this schema is an object.
    package var containsObject: Bool {
        switch self {
        case .object: true
        case .array(let item): item.containsObject
        default: false
        }
    }

    private var isWellFormed: Bool {
        switch self {
        case .object(let name, let properties):
            return isValidName(name) && Set(properties.map(\.name)).count == properties.count
                && properties.allSatisfy { isValidName($0.name) && $0.schema.isWellFormed && $0.limits.fits($0.schema) }
        case .array(let item): return item.isWellFormed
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
        case .formatted(let format):
            return .object(["type": .string("string"), "format": .string(format.rawValue)])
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
                property.limits.render(into: &fields)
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

extension InputLimits {
    /// Whether every limit applies to this kind of field and leaves at least one value allowed.
    package func fits(_ schema: ErgonSchema) -> Bool {
        if isEmpty { return true }
        switch schema {
        case .integer(let low, let high):
            guard low == nil, high == nil, onlyRange else { return false }
            return [minimum, maximum].allSatisfy { $0.map { $0.rounded() == $0 && abs($0) <= 9_007_199_254_740_991 } ?? true }
                && ordered(minimum, maximum)
        case .number(let low, let high):
            guard low == nil, high == nil, onlyRange else { return false }
            return [minimum, maximum].allSatisfy { $0?.isFinite ?? true } && ordered(minimum, maximum)
        case .string(let choices):
            guard minimum == nil, maximum == nil, maxItems == nil else { return false }
            guard (minLength ?? 0) >= 0, (maxLength ?? 0) >= 0,
                ordered(minLength.map(Double.init), maxLength.map(Double.init))
            else { return false }
            guard let allowed else { return true }
            return !allowed.isEmpty && Set(allowed).count == allowed.count
                && (choices.isEmpty || Set(allowed).isSubset(of: choices))
                && allowed.allSatisfy { value in
                    let length = value.unicodeScalars.count
                    return length >= (minLength ?? 0) && length <= (maxLength ?? .max)
                }
        case .array:
            return self == InputLimits(maxItems: maxItems) && (maxItems ?? 0) >= 0
        case .boolean, .object, .formatted:
            return false
        }
    }

    private var onlyRange: Bool { self == InputLimits(minimum: minimum, maximum: maximum) }

    private func ordered(_ low: Double?, _ high: Double?) -> Bool {
        guard let low, let high else { return true }
        return low <= high
    }

    /// Adds the JSON Schema keywords. `allowed` replaces any `enum` the type already had: `fits`
    /// has checked it is a subset.
    package func render(into fields: inout [String: JSONValue]) {
        if let minimum { fields["minimum"] = .number(minimum) }
        if let maximum { fields["maximum"] = .number(maximum) }
        if let minLength { fields["minLength"] = .number(Double(minLength)) }
        if let maxLength { fields["maxLength"] = .number(Double(maxLength)) }
        if let maxItems { fields["maxItems"] = .number(Double(maxItems)) }
        if let allowed { fields["enum"] = .array(allowed.map(JSONValue.string)) }
    }
}

/// Names are trimmed and non-empty. Anything stricter belongs to the surface
/// that publishes the name, such as the MCP server.
package func isValidName(_ name: String) -> Bool {
    !name.isEmpty && name == name.trimmingCharacters(in: .whitespacesAndNewlines)
}
