import ErgonScan
import Foundation

/// How a return value becomes the tool's structured output.
extension CodeGenerator {
    // MARK: Outputs

    struct OutputPlan {
        /// The type the generated closure returns.
        var swiftType: String
        var isVoid = false
        /// Turns the call expression into the returned value. nil returns it as it is.
        var convert: (@Sendable (String) -> String)?

        /// The statements that end the generated closure.
        func statements(_ expression: String, completed: String) -> [String] {
            if isVoid { return [expression, "return \(completed)"] }
            return ["return \(convert?(expression) ?? expression)"]
        }
    }

    func scalar(_ type: ErgonType) -> String? {
        switch type {
        case .string(swift: "String", format: nil): return "String"
        case .boolean: return "Bool"
        case .integer(swift: "Int"): return "Int"
        case .number(swift: "Double"): return "Double"
        default: return nil
        }
    }

    func outputPlan(_ type: ErgonType, wrappers: inout [String: String]) throws -> OutputPlan {
        if case .void = type { return OutputPlan(swiftType: "String", isVoid: true) }
        do {
            let value = try outputValue(type, wrappers: &wrappers, depth: 0)
            return OutputPlan(swiftType: value.swift, convert: value.convert)
        } catch let error as NotGeneratable {
            throw NotGeneratable(description: "the result is \(type.shortDescription): \(error.description)")
        }
    }

    /// The JSON-ready Swift type for `type`, and how to get it from a value of the app's type.
    func outputValue(_ type: ErgonType, wrappers: inout [String: String], depth: Int) throws -> (swift: String, convert: (@Sendable (String) -> String)?) {
        if depth > 8 { throw NotGeneratable(description: "the type nests too deeply") }
        if let scalar = scalar(type) { return (scalar, nil) }
        let item = "item\(depth == 0 ? "" : String(depth))"
        switch type {
        case .string(swift: "Date", format: _): return ("Date", nil)
        case .string(swift: "UUID", format: _): return ("UUID", nil)
        // A URL is a JSON string: the path for a file URL, the whole URL otherwise.
        case .string(swift: "URL", format: _): return ("String", { "ActionValue.text(\($0))" })
        // Bytes are a base64 string, the form `Data` encodes itself as.
        case .string(swift: "Data", format: _): return ("String", { "\($0).base64EncodedString()" })
        case .string(swift: "Substring", format: nil), .string(swift: "Character", format: _): return ("String", { "String(\($0))" })
        case .integer: return ("Int", { "Int(clamping: \($0))" })
        case .number: return ("Double", { "Double(\($0))" })
        case .enumeration(_, "string", _): return ("String", { "\($0).rawValue" })
        case let .enumeration(name, "case", cases):
            // Named by a switch, not `String(describing:)`, which a custom description would change.
            let arms = cases.map { "case .\($0.name): return \(literal($0.name))" }.joined(separator: "; ")
            return ("String", { "({ (value: \(name)) -> String in switch value { \(arms) } })(\($0))" })
        case let .optional(inner):
            if case .optional = inner { throw NotGeneratable(description: "an optional of an optional has no JSON form") }
            let value = try outputValue(inner, wrappers: &wrappers, depth: depth + 1)
            guard let convert = value.convert else { return (value.swift + "?", nil) }
            return (value.swift + "?", { "\($0).map { \(item) in \(convert(item)) }" })
        case let .array(inner):
            let value = try outputValue(inner, wrappers: &wrappers, depth: depth + 1)
            guard let convert = value.convert else { return ("[\(value.swift)]", nil) }
            if convert("x") == "\(value.swift)(x)" { return ("[\(value.swift)]", { "\($0).map(\(value.swift).init)" }) }
            return ("[\(value.swift)]", { "\($0).map { \(item) in \(convert(item)) }" })
        case let .object(name, properties):
            let wrapper = try makeWrapper(name, properties, wrappers: &wrappers, depth: depth)
            return (wrapper, { "\(wrapper)(\($0))" })
        case let .entity(name, properties):
            let wrapper = try makeWrapper(name, properties, wrappers: &wrappers, isEntity: true, depth: depth)
            return (wrapper, { "\(wrapper)(\($0))" })
        case .reference:
            throw NotGeneratable(description: "a type that contains itself has no fixed result schema")
        default:
            throw NotGeneratable(description: "this version returns String, Bool, numbers, Date, URL, UUID, String enums, structs and App Entities of those, and arrays and optionals of them")
        }
    }

    /// A private copy of the developer's type that describes its own JSON shape, so their type is
    /// not changed. An App Entity always carries its `id`, so a client can pass the entity back.
    func makeWrapper(_ name: String, _ properties: [ObjectProperty], wrappers: inout [String: String],
                     isEntity: Bool = false, depth: Int = 0) throws -> String {
        let wrapper = "Ergon" + name.replacingOccurrences(of: ".", with: "") + "Output"
        if wrappers[wrapper] != nil { return wrapper }
        var properties = properties
        let needsIdentifier = isEntity && !properties.contains { $0.name == "id" }
        if properties.isEmpty, !needsIdentifier { throw NotGeneratable(description: "\(name) has no stored properties that map to JSON") }
        // An entity result that cannot be described field by field still has its id.
        if isEntity {
            properties = properties.filter { (try? outputValue($0.type, wrappers: &wrappers, depth: depth + 1)) != nil }
        }
        // Reserve the name first, so a type that reaches itself through another stops here.
        wrappers[wrapper] = ""
        var fields: [String] = []
        var stored: [String] = []
        var copies: [String] = []
        var keys: [String] = []
        var renamed = false
        if needsIdentifier {
            stored.append("    let id: String")
            fields.append("        .required(\"id\", String.self),")
            copies.append("        id = AppIntentAdapter.identifier(of: value)")
            keys.append("id")
        }
        for property in properties {
            var type = property.type
            var optional = false
            if case let .optional(inner) = type { type = inner; optional = true }
            let source = identifier(property.swiftName ?? property.name)
            let value: (swift: String, convert: (@Sendable (String) -> String)?)
            do {
                value = try outputValue(type, wrappers: &wrappers, depth: depth + 1)
            } catch let error as NotGeneratable {
                wrappers[wrapper] = nil
                throw NotGeneratable(description: "field \(name).\(property.name) is \(property.type.shortDescription): \(error.description)")
            }
            var copy = "value.\(source)"
            if let convert = value.convert {
                copy = optional ? "value.\(source).map { field in \(convert("field")) }" : convert("value.\(source)")
            }
            stored.append("    let \(source): \(value.swift)\(optional ? "?" : "")")
            fields.append("        .\(optional ? "optional" : "required")(\(literal(property.name)), \(value.swift).self),")
            copies.append("        \(source) = \(copy)")
            if let swiftName = property.swiftName, swiftName != property.name {
                renamed = true
                keys.append("\(source) = \(literal(property.name))")
            } else {
                keys.append(source)
            }
        }
        var lines = [
            "/// The JSON result for `\(name)`. Copies its fields; `\(name)` itself is not changed.",
            "private struct \(wrapper): ActionOutputObject {",
        ] + stored
        if renamed {
            lines += ["", "    enum CodingKeys: String, CodingKey {"] + keys.map { "        case \($0)" } + ["    }"]
        }
        lines += ["", "    static let actionOutputFields: [OutputField] = ["] + fields + ["    ]", "", "    init(_ value: \(name)) {"] + copies + ["    }", "}"]
        wrappers[wrapper] = lines.joined(separator: "\n")
        return wrapper
    }
}
