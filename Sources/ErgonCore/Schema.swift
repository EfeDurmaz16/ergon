import Foundation

/// A JSON value. Tool arguments arrive as one, HTTP bodies are built from one,
/// and descriptors are parsed into one, so it is the single shape data takes
/// as it crosses the boundary between the model, the catalog, and the network.
///
/// One numeric case, not two: JSON has one number type, and carrying the
/// integer/float distinction here only creates two ways to be wrong about the
/// same value.
public indirect enum JSONValue: Sendable, Equatable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case array([JSONValue])
    case object([String: JSONValue])
    case null

    public var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    public var doubleValue: Double? {
        if case .number(let value) = self { return value }
        return nil
    }

    public var intValue: Int? {
        doubleValue.flatMap { Int(exactly: $0.rounded(.towardZero)) }
    }

    public var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    /// Decodes JSON text. Returns nil rather than throwing: every caller here
    /// is handling untrusted model output and has a sensible fallback.
    public init?(jsonString: String) {
        guard let data = jsonString.data(using: .utf8),
              let any = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return nil
        }
        self = JSONValue(any)
    }

    package init(_ any: Any) {
        switch any {
        case let value as String: self = .string(value)
        case let value as Bool where type(of: any) == type(of: true): self = .bool(value)
        case let value as NSNumber:
            // NSNumber erases Bool into a number, so the boolean check has to
            // happen through the type encoding before the numeric one.
            self = String(cString: value.objCType) == "c" ? .bool(value.boolValue) : .number(value.doubleValue)
        case let value as [Any]: self = .array(value.map(JSONValue.init))
        case let value as [String: Any]: self = .object(value.mapValues(JSONValue.init))
        default: self = .null
        }
    }

    package var foundationValue: Any {
        switch self {
        case .string(let value): value
        case .number(let value): value
        case .bool(let value): value
        case .array(let values): values.map(\.foundationValue)
        case .object(let fields): fields.mapValues(\.foundationValue)
        case .null: NSNull()
        }
    }

    public var jsonString: String {
        guard let data = try? JSONSerialization.data(withJSONObject: foundationValue,
                                                     options: [.sortedKeys, .fragmentsAllowed]),
              let text = String(data: data, encoding: .utf8) else {
            return "null"
        }
        return text
    }
}

/// The arguments a tool was called with, already decoded. Accessors return
/// optionals because the values came from a model: a missing or mistyped
/// field is an ordinary Tuesday, not an exceptional condition.
public struct ToolArguments: Sendable, Equatable {
    public let fields: [String: JSONValue]

    public init(_ fields: [String: JSONValue]) {
        self.fields = fields
    }

    public init(jsonString: String) {
        if case .object(let fields)? = JSONValue(jsonString: jsonString) {
            self.fields = fields
        } else {
            self.fields = [:]
        }
    }

    public subscript(key: String) -> JSONValue? { fields[key] }
    public func string(_ key: String) -> String? { fields[key]?.stringValue }
    public func number(_ key: String) -> Double? { fields[key]?.doubleValue }
    public func integer(_ key: String) -> Int? { fields[key]?.intValue }
    public func bool(_ key: String) -> Bool? { fields[key]?.boolValue }

    public var jsonString: String { JSONValue.object(fields).jsonString }
}

/// A tool's argument shape, as data rather than as a Swift type.
///
/// This is the seam the whole catalog turns on. While a tool's arguments are
/// expressed as a Swift generic, a tool can only be added by shipping an app
/// build, and only on a platform that has Swift macros. Expressed as a value,
/// the same tool can arrive from a descriptor at runtime and be rendered for
/// whatever the model backend happens to be.
public indirect enum ErgonSchema: Sendable, Equatable {
    /// Free text, or a closed set of allowed strings when `oneOf` is non-empty.
    case string(oneOf: [String])
    /// A string in one fixed format, such as an ISO 8601 date. Published as the JSON Schema
    /// `format` keyword and checked with the same parser that decodes the value.
    case formatted(StringFormat)
    case number(minimum: Double?, maximum: Double?)
    case integer(minimum: Int?, maximum: Int?)
    case boolean
    case array(of: ErgonSchema)
    case object(name: String, properties: [SchemaProperty])
}

/// The string formats an input can declare. Each one names a JSON Schema `format` and has one
/// parser, used both to check an argument and to decode it, so the two cannot drift apart.
public enum StringFormat: String, Sendable, Equatable, CaseIterable {
    /// An ISO 8601 date and time with a time zone, such as `2026-12-18T09:30:00Z`.
    case dateTime = "date-time"
    /// A URL with a scheme, such as `https://example.com/a`, or an absolute file path such as
    /// `/Users/me/a.txt`, which is read as a file URL.
    case uriReference = "uri-reference"
    case uuid

    /// Whether `text` is a value of this format.
    public func accepts(_ text: String) -> Bool {
        switch self {
        case .dateTime: ActionValue.date(text) != nil
        case .uriReference: ActionValue.url(text) != nil
        case .uuid: UUID(uuidString: text) != nil
        }
    }

    /// What a client is told when a value does not fit.
    package var requirement: String {
        switch self {
        case .dateTime: "an ISO 8601 date and time with a time zone, such as 2026-12-18T09:30:00Z"
        case .uriReference: "a URL with a scheme, such as https://example.com/a, or an absolute file path"
        case .uuid: "a UUID, such as 123E4567-E89B-12D3-A456-426614174000"
        }
    }
}

/// The text forms of dates and URLs in tool arguments and results.
public enum ActionValue {
    /// Parses an ISO 8601 date and time with a time zone, with or without fractional seconds.
    public static func date(_ text: String) -> Date? {
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let date = plain.date(from: text) { return date }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text)
    }

    /// A date as ISO 8601 in UTC, such as `2026-12-18T09:30:00Z`. Fractional seconds are
    /// written only when the date has them.
    public static func text(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        let seconds = date.timeIntervalSinceReferenceDate
        formatter.formatOptions = seconds.rounded(.down) == seconds
            ? [.withInternetDateTime] : [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    /// Parses a URL that has a scheme, or an absolute file path.
    public static func url(_ text: String) -> URL? {
        guard !text.isEmpty, text == text.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        if text.hasPrefix("/") {
            return text.unicodeScalars.contains(where: { $0.value == 0 }) ? nil : URL(fileURLWithPath: text)
        }
        guard let url = URL(string: text), let scheme = url.scheme, !scheme.isEmpty else { return nil }
        return url
    }

    /// A URL as a string: the path for a file URL, the whole URL otherwise.
    public static func text(_ url: URL) -> String {
        url.isFileURL ? url.path : url.absoluteString
    }
}

public struct SchemaProperty: Sendable, Equatable {
    public let name: String
    /// Written for the model, not for a developer: this is the only place the
    /// model learns what to put in the field.
    public let description: String
    public let schema: ErgonSchema
    public let isOptional: Bool
    /// Bounds a client must stay within. Advertised in the JSON Schema and enforced before the
    /// action runs, from that same document.
    public let limits: InputLimits

    public init(
        name: String, description: String, schema: ErgonSchema, isOptional: Bool = false, limits: InputLimits = .none
    ) {
        self.name = name
        self.description = description
        self.schema = schema
        self.isOptional = isOptional
        self.limits = limits
    }

    /// The same field with other limits.
    public func limited(_ limits: InputLimits) -> SchemaProperty {
        SchemaProperty(name: name, description: description, schema: schema, isOptional: isOptional, limits: limits)
    }
}

/// Static bounds for one input field, named after the JSON Schema keywords they render as.
///
/// Each applies to one kind of field: `minimum` and `maximum` to numbers and integers,
/// `minLength`, `maxLength` and `allowed` (rendered as `enum`) to strings, `maxItems` to arrays.
/// A limit on the wrong kind of field, or an empty or inverted range, makes the schema invalid,
/// so the action is refused at registration instead of publishing a bound nobody enforces.
/// String lengths count Unicode scalars, as JSON Schema does.
public struct InputLimits: Sendable, Equatable {
    public var minimum: Double?
    public var maximum: Double?
    public var minLength: Int?
    public var maxLength: Int?
    public var maxItems: Int?
    public var allowed: [String]?

    public init(
        minimum: Double? = nil, maximum: Double? = nil, minLength: Int? = nil, maxLength: Int? = nil,
        maxItems: Int? = nil, allowed: [String]? = nil
    ) {
        self.minimum = minimum
        self.maximum = maximum
        self.minLength = minLength
        self.maxLength = maxLength
        self.maxItems = maxItems
        self.allowed = allowed
    }

    public static let none = InputLimits()

    public var isEmpty: Bool { self == .none }
}

// Preserve the JSON document in a Codable snapshot, without enum tags or double encoding.
extension JSONValue: Codable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let values): try container.encode(values)
        case .object(let fields): try container.encode(fields)
        }
    }
}
