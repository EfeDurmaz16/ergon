import Foundation

@available(macOS 26.0, iOS 26.1, *)
extension CapabilityCatalog {
    public enum IntentSourceError: Error, Equatable {
        case emptySelection
        case unsupportedCapability(String)
        case conflictingType(String)
    }

    /// Emit a complete Swift file for the app target. Regenerate when the reviewed catalog changes.
    /// The app supplies ErgonIntentHost.invoke(_:arguments:) and enforces authorization on every call.
    public func appIntentSource(exposing names: [String]) throws -> String {
        guard !names.isEmpty else { throw IntentSourceError.emptySelection }
        var types = Set<String>()
        let intents = try names.sorted().map { name in
            guard let capability = self[name] else { throw CatalogError.unknownTool(name) }
            let unsupported = IntentSourceError.unsupportedCapability(name)
            guard capability.effect == .read, capability.availability != .unavailable,
                let title = Self.label(name), let output = Self.scalar(capability.outputSchema),
                case .object(let schema) = capability.inputSchema, case .object(let fields) = schema["properties"],
                case .array(let required) = schema["required"] ?? .array([]),
                required.count == fields.count, Set(required.compactMap(\.stringValue)) == Set(fields.keys)
            else { throw unsupported }
            let type = "Ergon" + name.prefix(1).uppercased() + name.dropFirst() + "Intent"
            guard types.insert(type).inserted else { throw IntentSourceError.conflictingType(type) }

            var lines = [
                "struct \(type): AppIntent {",
                "    static let title: LocalizedStringResource = \"\(title)\"",
            ]
            var variables = Set<String>()
            var guards = [String]()
            var arguments = [String]()
            for key in fields.keys.sorted() {
                guard let label = Self.label(key), let input = Self.scalar(fields[key]) else { throw unsupported }
                // Preserve Shortcuts parameter identities when the app adds a new field.
                let variable = "input" + key.prefix(1).uppercased() + key.dropFirst()
                guard variables.insert(variable).inserted else { throw unsupported }
                lines.append("    @Parameter(title: \"\(label)\") var \(variable): \(input)")
                let value: String
                switch input {
                case "Int":
                    guards.append("(-9_007_199_254_740_991...9_007_199_254_740_991).contains(\(variable))")
                    value = ".number(Double(\(variable)))"
                case "Double":
                    guards.append("\(variable).isFinite")
                    value = ".number(\(variable))"
                case "Bool": value = ".bool(\(variable))"
                default: value = ".string(\(variable))"
                }
                arguments.append("\"\(key)\": \(value)")
            }
            lines.append("")
            lines.append("    @MainActor")
            lines.append("    func perform() async throws -> some IntentResult & ReturnsValue<\(output)> {")
            for check in guards {
                lines.append("        guard \(check) else { throw ErgonError.generation(\"Invalid number.\") }")
            }
            let dictionary = arguments.isEmpty ? ":" : arguments.joined(separator: ", ")
            lines.append("        let arguments = ToolArguments([\(dictionary)])")
            lines.append("        let raw = try await ErgonIntentHost.invoke(\"\(name)\", arguments: arguments)")
            if output == "String" {
                lines.append("        return .result(value: raw)")
            } else {
                lines.append("        let value = try JSONDecoder().decode(\(output).self, from: Data(raw.utf8))")
                lines.append("        return .result(value: value)")
            }
            return (lines + ["    }", "}"]).joined(separator: "\n")
        }
        return "import AppIntents\nimport Ergon\nimport Foundation\n\n" + intents.joined(separator: "\n\n") + "\n"
    }

    // Only ASCII names enter identifiers and literals. Never interpolate catalog descriptions into Swift.
    private static func label(_ name: String) -> String? {
        guard name.utf8.allSatisfy({ $0 < 128 }), name.wholeMatch(of: /[A-Za-z][A-Za-z0-9_]{0,127}/) != nil else {
            return nil
        }
        let words = name.replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "([a-z0-9])([A-Z])", with: "$1 $2", options: .regularExpression)
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    private static func scalar(_ schema: JSONValue?) -> String? {
        guard case .object(let field) = schema,
            field.keys.allSatisfy({ ["type", "description", "title"].contains($0) })
        else { return nil }
        switch field["type"]?.stringValue {
        case "string": return "String"
        case "integer": return "Int"
        case "boolean": return "Bool"
        case "number": return "Double"
        default: return nil
        }
    }
}
