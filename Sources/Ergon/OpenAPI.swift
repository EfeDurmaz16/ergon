import Foundation

extension ServiceDescriptor {
    /// Imports selected public GET operations from a reviewed OpenAPI 3.0 or 3.1 JSON document.
    /// The host owns the server URL, exact read-only paths and response fields. Import performs no I/O.
    public init(openAPI json: String, baseURL: URL, reads: [String: ResponseProjection]) throws {
        guard let url = URLComponents(url: baseURL, resolvingAgainstBaseURL: false),
            url.scheme == "https", url.host?.isEmpty == false, url.user == nil, url.password == nil,
            url.query == nil, url.fragment == nil
        else {
            throw DescriptorError("baseURL", "provide an absolute HTTPS URL without credentials, query or fragment")
        }
        guard case .object(let document)? = JSONValue(jsonString: json),
            document["openapi"]?.stringValue?.wholeMatch(of: /3\.[01]\.[0-9]+/) != nil
        else {
            throw DescriptorError("openapi", "expected OpenAPI 3.0 or 3.1 JSON")
        }
        guard case .object(let info) = document["info"], let name = info["title"]?.stringValue, !name.isEmpty,
            case .object(let paths) = document["paths"], !reads.isEmpty
        else {
            throw DescriptorError("paths", "expected info.title, paths and at least one selected read")
        }
        if let servers = document["servers"] {
            guard case .array(let entries) = servers, entries.count == 1,
                case .object(let server) = entries[0], server["url"]?.stringValue == baseURL.absoluteString,
                server["variables"] == nil
            else {
                throw DescriptorError("servers", "expected one fixed server matching baseURL")
            }
        }
        try OpenAPI.requirePublic(document, at: "security")

        var names = Set<String>()
        let operations = try reads.sorted { $0.key < $1.key }.map { path, projection in
            let field = "paths.\(path).get"
            guard path.wholeMatch(of: /\/[a-zA-Z0-9_~-]+(?:\/[a-zA-Z0-9_~-]+)*/) != nil,
                case .object(let item) = paths[path], case .object(let get) = item["get"]
            else {
                throw DescriptorError(field, "expected a selected GET with a literal path")
            }
            guard !projection.fields.isEmpty, projection.maximumItems > 0, projection.maximumCharacters > 0,
                projection.fields.allSatisfy({ !$0.path.isEmpty && $0.maximumLength > 0 })
            else {
                throw DescriptorError(field, "provide response fields and positive projection limits")
            }
            guard item["$ref"] == nil, item["parameters"] == nil, item["servers"] == nil,
                get["$ref"] == nil, get["servers"] == nil, get["requestBody"] == nil, get["callbacks"] == nil
            else {
                throw DescriptorError(field, "unsupported reference, shared parameters, server, body or callback")
            }
            try OpenAPI.requirePublic(get, at: "\(field).security")
            guard let id = get["operationId"]?.stringValue, OpenAPI.validName(id), names.insert(id).inserted else {
                throw DescriptorError("\(field).operationId", "expected a unique tool name")
            }
            guard case .array(let parameters) = get["parameters"] ?? .array([]) else {
                throw DescriptorError("\(field).parameters", "expected an array")
            }
            var keys = Set<String>()
            let arguments = try parameters.enumerated().map { index, value in
                let location = "\(field).parameters[\(index)]"
                let argument = try OpenAPI.query(value, at: location)
                guard keys.insert(argument.property.name).inserted else {
                    throw DescriptorError(location, "duplicate parameter")
                }
                return argument
            }
            return ServiceOperation(
                name: id, description: get["summary"]?.stringValue ?? get["description"]?.stringValue ?? id,
                method: "GET", path: path, effect: .read, parameters: arguments, projection: projection)
        }
        self.init(name: name, baseURL: baseURL, headers: ["Accept": "application/json"], operations: operations)
    }
}

private enum OpenAPI {
    static func validName(_ name: String) -> Bool {
        name.wholeMatch(of: /[a-zA-Z_][a-zA-Z0-9_]{0,63}/) != nil
    }

    static func requirePublic(_ object: [String: JSONValue], at field: String) throws {
        if let security = object["security"], security != .array([]) {
            throw DescriptorError(field, "only public operations are supported")
        }
    }

    static func query(_ value: JSONValue, at field: String) throws -> ServiceParameter {
        let allowed: Set<String> = ["name", "in", "schema", "required", "description", "example"]
        guard case .object(let parameter) = value, allowed.isSuperset(of: parameter.keys),
            parameter["in"] == .string("query"), let name = parameter["name"]?.stringValue, validName(name),
            let required = (parameter["required"] ?? .bool(false)).boolValue,
            case .object(let schema) = parameter["schema"]
        else {
            throw DescriptorError(field, "expected an inline query parameter with default serialization")
        }
        let type: ErgonSchema
        let constraints = Set(schema.keys).subtracting(["type", "description", "example"])
        switch schema["type"]?.stringValue {
        case "string" where constraints.isEmpty:
            type = .string(oneOf: [])
        case "string" where constraints == ["enum"]:
            guard case .array(let values) = schema["enum"], !values.isEmpty,
                values.allSatisfy({ $0.stringValue != nil })
            else {
                throw DescriptorError("\(field).schema.enum", "expected a nonempty array of strings")
            }
            type = .string(oneOf: values.compactMap(\.stringValue))
        case "boolean" where constraints.isEmpty:
            type = .boolean
        case "integer" where constraints.isEmpty:
            type = .integer(minimum: nil, maximum: nil)
        case "number" where constraints.isEmpty:
            type = .number(minimum: nil, maximum: nil)
        default:
            throw DescriptorError("\(field).schema", "unsupported query type or constraint")
        }
        let help = parameter["description"]?.stringValue ?? schema["description"]?.stringValue ?? name
        return ServiceParameter(
            SchemaProperty(name: name, description: help, schema: type, isOptional: !required),
            in: .query)
    }
}
