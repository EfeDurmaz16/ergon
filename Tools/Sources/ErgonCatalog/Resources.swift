import ErgonVerify
import Foundation

/// MCP resources through the catalog.
///
/// An app's resources are reachable exactly when its tools are: the client has a grant for the
/// app with at least one tool, and the app is installed. Nothing else is granted for them. An
/// Ergon app serves one resource, its about page, which is developer text that names every
/// action the app exposes, including ones this client was not allowed. Reading it calls no action.
///
/// Addresses are rewritten into the catalog's own namespace, `ergon://<app id>/<path>`, from the
/// app's `ergon://<its own slug>/<path>`. A read is routed by the app id in the address and
/// forwarded only when that app's own `resources/list` names the same path, so no address can
/// reach another app, and nothing the app did not list is ever asked of it. Other schemes are not
/// forwarded. A read never opens a closed app: the app's `mcp` serves its resources by itself.
extension CatalogServer {
    /// `ergon://<host>/<path>` split, or nil for anything else.
    static func splitResource(_ uri: String) -> (host: String, path: String)? {
        let prefix = "ergon://"
        guard uri.hasPrefix(prefix) else { return nil }
        let rest = uri.dropFirst(prefix.count)
        guard let slash = rest.firstIndex(of: "/") else { return nil }
        let host = String(rest[..<slash])
        let path = String(rest[rest.index(after: slash)...])
        guard !host.isEmpty, !path.isEmpty else { return nil }
        return (host, path)
    }

    static func catalogURI(app: String, path: String) -> String { "ergon://\(app)/\(path)" }

    /// The app's listed resources, renamed into the catalog's namespace, by catalog address.
    /// An app without resources (`Method not found`) has none.
    private func resources(of app: AllowedApp) async throws -> [(catalog: String, original: String, descriptor: [String: JSON])] {
        let reply = try await process(for: app).request("resources/list", .object([:]), timeout: .seconds(30))
        guard let items = reply["result"]?["resources"]?.arrayValue else { return [] }
        var seen = Set<String>()
        var found: [(String, String, [String: JSON])] = []
        for item in items {
            guard case .object(var fields) = item, let original = fields["uri"]?.stringValue,
                let (_, path) = Self.splitResource(original)
            else { continue }
            let catalog = Self.catalogURI(app: app.id, path: path)
            guard seen.insert(catalog).inserted else { continue }
            fields["uri"] = .string(catalog)
            if let description = fields["description"]?.stringValue {
                fields["description"] = .string("[\(app.name)] " + description)
            }
            found.append((catalog, original, fields))
        }
        return found
    }

    /// The one path the catalog serves for an app. See `CatalogAbout` for why it is not forwarded.
    static let aboutPath = "about"

    /// The app's about page as the catalog serves it: present only when the app lists one, with the
    /// app's own descriptor fields but text the catalog writes from this client's grant.
    private func about(of app: AllowedApp) async throws -> (catalog: String, original: String, descriptor: [String: JSON])? {
        try await resources(of: app).first { Self.splitResource($0.original)?.path == Self.aboutPath }
    }

    /// Every allowed, installed app's about page. An app that fails to answer is left out and logged.
    func listResources() async -> [JSON] {
        var listed: [JSON] = []
        for app in (try? allowedAppsOrError()) ?? [] where FileManager.default.isExecutableFile(atPath: app.command[0]) {
            do {
                if var about = try await about(of: app) {
                    about.descriptor["mimeType"] = "text/markdown"
                    listed.append(.object(about.descriptor))
                }
            } catch {
                logLine("ergon catalog: \(app.id) resources left out of the list. \(error)")
            }
        }
        return listed
    }

    func readResource(id: JSON, params: [String: JSON]) async -> String {
        guard let uri = params["uri"]?.stringValue else { return Self.failure(id, -32602, "Expected a uri") }
        let apps: [AllowedApp]
        do { apps = try allowedAppsOrError() } catch { return Self.allowlistUnreadable(id, error) }
        guard let (appID, _) = Self.splitResource(uri), let app = apps.first(where: { $0.id == appID }) else {
            return Self.unknownResource(id, uri)
        }
        guard FileManager.default.isExecutableFile(atPath: app.command[0]) else {
            return Self.resourceFailure(
                id, ErrorCode.appMissing,
                "\(app.name) is not at \(app.command[0]) any more: it was moved or deleted. Open the app from its new place so it registers again.")
        }
        do {
            guard let match = try await about(of: app), match.catalog == uri else {
                return Self.unknownResource(id, uri)
            }
            let process = try await process(for: app)
            let reply = try await process.request(
                "resources/read", ["uri": .string(match.original)], timeout: .seconds(30))
            if case .object(let error)? = reply["error"] {
                return Self.encode(["jsonrpc": "2.0", "id": id, "error": .object(error)])
            }
            guard let contents = reply["result"]?["contents"]?.arrayValue else {
                return Self.resourceFailure(id, ErrorCode.appUnreachable, "\(app.name) sent a reply without a result.")
            }
            let page = contents.first { $0["uri"]?.stringValue == match.original }?["text"]?.stringValue
            let text = CatalogAbout.text(
                appID: app.id, appName: app.name, appPage: page, descriptors: try await process.tools(),
                granted: app.tools, writesWhenClosed: Self.writesWhenClosed(app))
            return Self.success(id, [
                "contents": [["uri": .string(uri), "mimeType": "text/markdown", "text": .string(text)]]
            ])
        } catch {
            logLine("ergon catalog: reading \(uri) failed. \(error)")
            return Self.resourceFailure(id, ErrorCode.appUnreachable, "\(app.name) did not answer. \(error)")
        }
    }

    /// `-32002 Resource not found`, the code MCP uses for it, with `unknown_resource` in `data`.
    static func unknownResource(_ id: JSON, _ uri: String) -> String {
        encode([
            "jsonrpc": "2.0", "id": id,
            "error": [
                "code": -32002, "message": "Resource not found",
                "data": ["uri": .string(String(uri.prefix(200))), "dev.ergon/error": ["code": .string(ErrorCode.unknownResource)]],
            ],
        ])
    }

    /// A read that reached an allowed app but could not be served. `resources/read` has no
    /// `isError`, so this is a JSON-RPC error `-32603` with the code in `data`.
    static func resourceFailure(_ id: JSON, _ code: String, _ message: String) -> String {
        encode([
            "jsonrpc": "2.0", "id": id,
            "error": ["code": -32603, "message": .string(message), "data": ["dev.ergon/error": ["code": .string(code)]]],
        ])
    }
}
