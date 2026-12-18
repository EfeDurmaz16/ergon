import ErgonScan
import Foundation

/// How a return value becomes the tool's structured output.
extension CodeGenerator {
    // MARK: Outputs

    struct OutputPlan {
        enum Style: Equatable { case direct, rawValue, wrap(String), wrapEach(String), void }
        var style: Style
        var swiftType: String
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
        if let scalar = scalar(type) { return OutputPlan(style: .direct, swiftType: scalar) }
        switch type {
        case .void: return OutputPlan(style: .void, swiftType: "String")
        case let .array(element):
            if let scalar = scalar(element) { return OutputPlan(style: .direct, swiftType: "[\(scalar)]") }
            if case let .object(name, properties) = element {
                let wrapper = try makeWrapper(name, properties, wrappers: &wrappers)
                return OutputPlan(style: .wrapEach(wrapper), swiftType: "[\(wrapper)]")
            }
        case .enumeration(_, "string", _): return OutputPlan(style: .rawValue, swiftType: "String")
        case let .optional(wrapped):
            // `nil` is JSON null. Only scalars and arrays of them: a wrapper or raw value would need a map.
            if let scalar = scalar(wrapped) { return OutputPlan(style: .direct, swiftType: scalar + "?") }
            if case let .array(element) = wrapped, let scalar = scalar(element) {
                return OutputPlan(style: .direct, swiftType: "[\(scalar)]?")
            }
        case let .object(name, properties), let .entity(name, properties):
            let wrapper = try makeWrapper(name, properties, wrappers: &wrappers)
            return OutputPlan(style: .wrap(wrapper), swiftType: wrapper)
        default: break
        }
        throw NotGeneratable(description: "the result is \(type.shortDescription); this version returns String, Bool, Int, Double, arrays of them, optionals of those, String enums, and structs")
    }

    /// A private copy of the developer's type that describes its own JSON shape, so their type is
    /// not changed.
    func makeWrapper(_ name: String, _ properties: [ObjectProperty], wrappers: inout [String: String]) throws -> String {
        let wrapper = "Ergon" + name.replacingOccurrences(of: ".", with: "") + "Output"
        if wrappers[wrapper] != nil { return wrapper }
        if properties.isEmpty { throw NotGeneratable(description: "\(name) has no stored properties that map to JSON") }
        var fields: [String] = []
        var stored: [String] = []
        var copies: [String] = []
        for property in properties {
            var type = property.type
            var optional = false
            if case let .optional(inner) = type { type = inner; optional = true }
            let swift: String
            let id = identifier(property.name)
            var copy = "value.\(id)"
            if let scalar = scalar(type) { swift = scalar }
            else if case let .array(element) = type, let scalar = scalar(element) { swift = "[\(scalar)]" }
            else if case .string(swift: "URL", format: _) = type {
                // A URL is a JSON string: the path for a file URL, the whole URL otherwise.
                swift = "String"
                copy = optional ? "value.\(id).map { $0.isFileURL ? $0.path : $0.absoluteString }"
                    : "value.\(id).isFileURL ? value.\(id).path : value.\(id).absoluteString"
            }
            else { throw NotGeneratable(description: "field \(name).\(property.name) is \(property.type.shortDescription); result fields must be String, Bool, Int, Double, URL, or arrays of them") }
            stored.append("    let \(id): \(swift)\(optional ? "?" : "")")
            fields.append("        .\(optional ? "optional" : "required")(\(literal(property.name)), \(swift).self),")
            copies.append("        \(id) = \(copy)")
        }
        wrappers[wrapper] = ([
            "/// The JSON result for `\(name)`. Copies its fields; `\(name)` itself is not changed.",
            "private struct \(wrapper): ActionOutputObject {",
        ] + stored + [
            "",
            "    static let actionOutputFields: [OutputField] = [",
        ] + fields + [
            "    ]",
            "",
            "    init(_ value: \(name)) {",
        ] + copies + [
            "    }",
            "}",
        ]).joined(separator: "\n")
        return wrapper
    }
}
