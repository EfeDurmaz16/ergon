import Foundation
import FoundationModels

/// A serializable description of one registered tool. This carries no executable callbacks.
public struct Capability: Codable, Equatable, Sendable {
    public enum Effect: String, Codable, Sendable {
        case read, reversible, approval
    }

    public enum Availability: String, Codable, Sendable {
        case unknown, available, unavailable
    }

    /// Host-provided snapshot. Discovery never prompts for permission or queries a service.
    public struct Metadata: Sendable, Equatable {
        public let availability: Availability
        public let permissions: [String]

        public init(availability: Availability = .unknown, permissions: [String] = []) {
            self.availability = availability
            self.permissions = permissions
        }
    }

    public let domain: String
    public let name: String
    public let description: String
    public let inputSchema: JSONValue
    /// Schema of a typed action’s result. Legacy registrations omit it.
    public let outputSchema: JSONValue?
    public let effect: Effect
    public let availability: Availability
    public let permissions: [String]
}

/// A read-only snapshot in registration order. Tool names are global because the
/// backend calls tools by bare name, even when it receives multiple domains.
public struct CapabilityCatalog: Sendable {
    public enum CatalogError: Error, Equatable {
        case invalidName(String)
        case duplicateDomain(String)
        case duplicateTool(String)
        case unknownTool(String)
        case invalidSchema(String)
    }

    public let capabilities: [Capability]

    public subscript(_ name: String) -> Capability? {
        capabilities.first { $0.name == name }
    }

    public init(toolsets: [Toolset], metadata: [String: Capability.Metadata] = [:]) throws {
        var domains = Set<String>()
        var names = Set<String>()
        var entries: [Capability] = []

        func register(
            _ domain: String, _ name: String, _ description: String,
            _ effect: Capability.Effect, output: JSONValue? = nil, schema: () throws -> GenerationSchema
        ) throws {
            guard Self.validName(name) else { throw CatalogError.invalidName(name) }
            guard names.insert(name).inserted else { throw CatalogError.duplicateTool(name) }

            // Do not use the backend's empty-object fallback for a failed schema export.
            let bytes = try JSONEncoder().encode(schema())
            let input = try JSONDecoder().decode(JSONValue.self, from: bytes)
            guard case .object(let fields) = input, fields["type"] == .string("object"),
                case .object = fields["properties"]
            else { throw CatalogError.invalidSchema(name) }
            let info = metadata[name] ?? .init()
            entries.append(
                Capability(
                    domain: domain, name: name, description: description,
                    inputSchema: input, outputSchema: output, effect: effect,
                    availability: info.availability, permissions: info.permissions))
        }

        for set in toolsets {
            guard Self.validName(set.name) else { throw CatalogError.invalidName(set.name) }
            guard domains.insert(set.name).inserted else { throw CatalogError.duplicateDomain(set.name) }
            for tool in set.tools {
                // Match Ergon.init, including ambiguous and unclassified Swift tools.
                let effect: Capability.Effect
                switch tool {
                case is any ReversibleTool: effect = .reversible
                case is any ConsequentialTool: effect = .approval
                case is any ReadTool: effect = .read
                default: effect = .approval
                }
                try register(set.name, tool.name, tool.description, effect) { tool.parameters }
            }
            for tool in set.dynamicTools {
                let effect: Capability.Effect =
                    switch tool.effect {
                    case .read: .read
                    case .reversible: .reversible
                    case .irreversible: .approval
                    }
                try register(set.name, tool.name, tool.description, effect, output: tool.outputSchema) {
                    guard Self.valid(tool.schema) else { throw CatalogError.invalidSchema(tool.name) }
                    return try generationSchema(for: tool.schema)
                }
            }
        }
        if let unknown = metadata.keys.first(where: { !names.contains($0) }) {
            throw CatalogError.unknownTool(unknown)
        }
        capabilities = entries
    }

    private static func validName(_ name: String) -> Bool {
        !name.isEmpty && name == name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // Check ranges before FoundationModels constructs a ClosedRange, which can trap.
    static func valid(_ schema: ErgonSchema) -> Bool {
        switch schema {
        case .object(let name, let properties):
            return validName(name) && Set(properties.map(\.name)).count == properties.count
                && properties.allSatisfy { validName($0.name) && valid($0.schema) }
        case .array(let item): return valid(item)
        // The schema renderer can only express closed ranges. Never publish
        // a weaker contract when the host supplies a one-sided constraint.
        case .integer(nil, nil), .number(nil, nil): return true
        case .integer(let low?, let high?): return low <= high
        case .number(let low?, let high?): return low.isFinite && high.isFinite && low <= high
        case .integer, .number: return false
        default: return true
        }
    }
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
