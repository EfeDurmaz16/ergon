import Foundation

/// A JSON value. Tool arguments arrive as one, HTTP bodies are built from one,
/// and descriptors are parsed into one, so it is the single shape data takes
/// as it crosses the boundary between the model, the catalog, and the network.
///
/// One numeric case, not two: JSON has one number type, and carrying the
/// integer/float distinction here only creates two ways to be wrong about the
/// same value.
public indirect enum JSONValue: Sendable, Equatable {
    /// A string.
    case string(String)
    /// A number. Whole numbers are kept as doubles too.
    case number(Double)
    /// `true` or `false`.
    case bool(Bool)
    /// An array.
    case array([JSONValue])
    /// An object. The order of its keys is not kept.
    case object([String: JSONValue])
    /// JSON `null`.
    case null

    /// The string, or nil when this is not a string.
    public var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    /// The number, or nil when this is not a number.
    public var doubleValue: Double? {
        if case .number(let value) = self { return value }
        return nil
    }

    /// The number with its fraction dropped, or nil when this is not a number or does not fit.
    public var intValue: Int? {
        doubleValue.flatMap { Int(exactly: $0.rounded(.towardZero)) }
    }

    /// The boolean, or nil when this is not a boolean.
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

    /// The value as JSON text with sorted keys, so equal values give equal text.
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
    /// The arguments by name.
    public let fields: [String: JSONValue]

    /// Arguments from values you already have.
    public init(_ fields: [String: JSONValue]) {
        self.fields = fields
    }

    /// Arguments from JSON text. Text that is not a JSON object gives no arguments.
    public init(jsonString: String) {
        if case .object(let fields)? = JSONValue(jsonString: jsonString) {
            self.fields = fields
        } else {
            self.fields = [:]
        }
    }

    /// The argument of that name, or nil when it was not sent.
    public subscript(key: String) -> JSONValue? { fields[key] }
    /// The argument as a string, or nil when it is missing or not a string.
    public func string(_ key: String) -> String? { fields[key]?.stringValue }
    /// The argument as a number, or nil when it is missing or not a number.
    public func number(_ key: String) -> Double? { fields[key]?.doubleValue }
    /// The argument as a whole number, or nil when it is missing or not a number.
    public func integer(_ key: String) -> Int? { fields[key]?.intValue }
    /// The argument as a boolean, or nil when it is missing or not a boolean.
    public func bool(_ key: String) -> Bool? { fields[key]?.boolValue }

    /// All arguments as JSON text with sorted keys.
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
    /// A number, within the bounds that are set.
    case number(minimum: Double?, maximum: Double?)
    /// A whole number, within the bounds that are set.
    case integer(minimum: Int?, maximum: Int?)
    /// `true` or `false`.
    case boolean
    /// A list whose elements all have this schema.
    case array(of: ErgonSchema)
    /// An object with these named fields.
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
    /// A UUID, such as `8E2B1C4A-0D7F-4B6E-9A3C-5F1D2E7B8C90`.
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

/// One named field of a tool's arguments or of an object result.
public struct SchemaProperty: Sendable, Equatable {
    /// The field name, as the client sends it.
    public let name: String
    /// Written for the model, not for a developer: this is the only place the
    /// model learns what to put in the field.
    public let description: String
    /// What kind of value the field holds.
    public let schema: ErgonSchema
    /// Whether the client may leave the field out.
    public let isOptional: Bool
    /// Bounds a client must stay within. Advertised in the JSON Schema and enforced before the
    /// action runs, from that same document.
    public let limits: InputLimits

    /// A field. It is required and has no limits unless you say otherwise.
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
    /// The smallest number allowed.
    public var minimum: Double?
    /// The largest number allowed.
    public var maximum: Double?
    /// The shortest string allowed.
    public var minLength: Int?
    /// The longest string allowed.
    public var maxLength: Int?
    /// The most elements a list may have.
    public var maxItems: Int?
    /// The only strings allowed.
    public var allowed: [String]?

    /// Limits with the bounds you name. Anything left out is not limited.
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

    /// No limit at all.
    public static let none = InputLimits()

    /// Whether nothing is limited.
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
