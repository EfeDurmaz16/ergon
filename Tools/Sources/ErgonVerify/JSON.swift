import Foundation

/// A parsed JSON value. Integers and fractions are separate cases so values keep their exact
/// form: an integral number in JSON text (`2`, `2.0`, `2e0`) is always `.integer`, so
/// `.double` never holds a whole number that fits in 64 bits. Both are the one JSON number
/// kind: comparing 5 with 5.25 is a wrong value, not a wrong type.
public enum JSON: Sendable, Hashable {
    case null
    case bool(Bool)
    case integer(Int64)
    case double(Double)
    case string(String)
    case array([JSON])
    case object([String: JSON])

    /// Builds a number with the normalization above.
    public static func number(_ value: Double) -> JSON {
        if value.isFinite, value.rounded() == value, let exact = Int64(exactly: value) { return .integer(exact) }
        return .double(value)
    }

    /// Short type label used in mismatch messages.
    public var typeName: String {
        switch self {
        case .null: "null"
        case .bool: "boolean"
        case .integer, .double: "number"
        case .string: "string"
        case .array: "array"
        case .object: "object"
        }
    }

    public subscript(key: String) -> JSON? {
        if case .object(let fields) = self { return fields[key] }
        return nil
    }

    public var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    public var objectValue: [String: JSON]? {
        if case .object(let o) = self { return o }
        return nil
    }

    public var arrayValue: [JSON]? {
        if case .array(let a) = self { return a }
        return nil
    }

    /// A JSON document as `isJSON` in Connect defines it: finite numbers, at most 32 levels deep.
    public func isValidDocument(depth: Int = 0) -> Bool {
        if depth > 32 { return false }
        switch self {
        case .null, .bool, .integer, .string: return true
        case .double(let d): return d.isFinite
        case .array(let items): return items.allSatisfy { $0.isValidDocument(depth: depth + 1) }
        case .object(let fields): return fields.values.allSatisfy { $0.isValidDocument(depth: depth + 1) }
        }
    }

    /// Parses one JSON text.
    public static func parse(_ data: Data) throws -> JSON {
        try JSONDecoder().decode(JSON.self, from: data)
    }

    public static func parse(_ text: String) throws -> JSON { try parse(Data(text.utf8)) }

    /// Compact single-line JSON with sorted keys. Never contains a raw newline.
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    public var compactText: String {
        (try? encoded()).flatMap { String(data: $0, encoding: .utf8) } ?? "<unencodable>"
    }
}

extension JSON: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let i = try? container.decode(Int64.self) {
            self = .integer(i)
        } else if let d = try? container.decode(Double.self) {
            self = .number(d)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let a = try? container.decode([JSON].self) {
            self = .array(a)
        } else if let o = try? container.decode([String: JSON].self) {
            self = .object(o)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not a JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let b): try container.encode(b)
        case .integer(let i): try container.encode(i)
        case .double(let d): try container.encode(d)
        case .string(let s): try container.encode(s)
        case .array(let a): try container.encode(a)
        case .object(let o): try container.encode(o)
        }
    }
}

extension JSON: ExpressibleByNilLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByFloatLiteral, ExpressibleByStringLiteral, ExpressibleByArrayLiteral,
    ExpressibleByDictionaryLiteral
{
    public init(nilLiteral: ()) { self = .null }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(integerLiteral value: Int64) { self = .integer(value) }
    public init(floatLiteral value: Double) { self = .number(value) }
    public init(stringLiteral value: String) { self = .string(value) }
    public init(arrayLiteral elements: JSON...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, JSON)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, last in last }))
    }
}

/// Where and how two JSON values first differ.
public struct JSONMismatch: Sendable, Hashable, Codable, CustomStringConvertible {
    public enum Kind: String, Sendable, Codable {
        /// Different JSON kinds, such as a number versus a string. An integer versus a
        /// fraction is not a kind difference.
        case type
        /// Same kind, different scalar value, including 5 versus 5.25.
        case value
        case missingKey
        case extraKey
        case length
    }

    public var kind: Kind
    /// A JSONPath-like location such as `$.tags[0]`.
    public var path: String
    public var expected: String
    public var actual: String

    /// True when the types differ; false when the shape or value differs.
    public var isTypeMismatch: Bool { kind == .type }

    public var description: String {
        switch kind {
        case .type: "Wrong type at \(path): expected \(expected), got \(actual)."
        case .value: "Wrong value at \(path): expected \(expected), got \(actual)."
        case .missingKey: "Wrong value at \(path): missing key \(expected)."
        case .extraKey: "Wrong value at \(path): unexpected key \(actual)."
        case .length: "Wrong value at \(path): expected \(expected) items, got \(actual)."
        }
    }
}

/// Structural comparison with exact JSON types, mirroring `sameJSON` in Connect/src/verify.ts.
/// Types must match ("2" is not 2, null is not {}), arrays compare in order, objects need the
/// same key set, and an integer never equals a fraction, though both are numbers, so 5 against
/// 5.25 is a wrong value. Returns nil when the values are equal.
public func compareJSON(expected: JSON, actual: JSON, path: String = "$") -> JSONMismatch? {
    func describe(_ value: JSON) -> String {
        switch value {
        case .string, .integer, .double, .bool, .null: value.compactText
        case .array(let a): "array of \(a.count)"
        case .object(let o): "object with \(o.count) keys"
        }
    }
    switch (expected, actual) {
    case (.null, .null): return nil
    case (.bool(let a), .bool(let b)) where a == b: return nil
    case (.integer(let a), .integer(let b)) where a == b: return nil
    case (.double(let a), .double(let b)) where a == b: return nil
    case (.string(let a), .string(let b)) where a == b: return nil
    case (.bool, .bool), (.integer, .integer), (.double, .double), (.string, .string),
        (.integer, .double), (.double, .integer):
        return JSONMismatch(kind: .value, path: path, expected: describe(expected), actual: describe(actual))
    case (.array(let a), .array(let b)):
        if a.count != b.count {
            return JSONMismatch(kind: .length, path: path, expected: "\(a.count)", actual: "\(b.count)")
        }
        for (index, pair) in zip(a, b).enumerated() {
            if let m = compareJSON(expected: pair.0, actual: pair.1, path: "\(path)[\(index)]") { return m }
        }
        return nil
    case (.object(let a), .object(let b)):
        for key in a.keys.sorted() where b[key] == nil {
            return JSONMismatch(kind: .missingKey, path: path, expected: key, actual: "")
        }
        for key in b.keys.sorted() where a[key] == nil {
            return JSONMismatch(kind: .extraKey, path: path, expected: "", actual: key)
        }
        for key in a.keys.sorted() {
            if let m = compareJSON(expected: a[key]!, actual: b[key]!, path: "\(path).\(key)") { return m }
        }
        return nil
    default:
        return JSONMismatch(
            kind: .type, path: path, expected: expected.typeName,
            actual: "\(actual.typeName) \(describe(actual))")
    }
}

/// True when `compareJSON` finds no difference.
public func sameJSON(_ a: JSON, _ b: JSON) -> Bool { compareJSON(expected: a, actual: b) == nil }
