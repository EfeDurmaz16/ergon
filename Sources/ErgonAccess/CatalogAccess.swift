import ErgonMCP
import Foundation

/// What the shared Ergon catalog (`ergon catalog mcp`) serves of this app, and to whom.
///
/// Read only. The app writes `apps/<id>.json`, and only `ergon catalog allow` and `deny` write
/// `allowed.json`; the pane reads both and repeats the catalog's rules (docs/local-catalog.md):
/// a grant counts while its command is the registered command, and a tool counts while its
/// effect is the one that was allowed.
struct CatalogAccess: Equatable, Sendable {
    enum State: Equatable, Sendable {
        /// The app has no entry in the catalog, so the catalog cannot reach it.
        case notRegistered
        /// Registered, and nobody allowed it.
        case notAllowed
        /// Allowed, but for another executable. The catalog serves nothing until it is allowed again.
        case commandChanged
        case allowed
        /// The entry or the allowlist cannot be read. The catalog itself then serves nothing.
        case unreadable
    }

    struct Grant: Identifiable, Equatable, Sendable {
        /// The client key, such as `codex`, or nil for every client.
        var client: String?
        /// The registered tools this grant serves, sorted.
        var tools: [String]
        /// Whether that is every registered tool.
        var coversAll: Bool
        /// Whether the user let the catalog open the closed app for a write (`allow --launch`).
        /// It holds only while the grant's bundle id, app path and socket are the registered ones.
        var opensApp = false
        /// Paused with `ergon catalog pause` or the menu bar: kept, but nothing is shared this way.
        var paused = false
        var id: String { client ?? "*" }
    }

    var state: State
    /// The every-client grant first, then client grants by key. A client grant replaces the
    /// every-client grant for that client, so one with no tools means that client gets nothing.
    var grants: [Grant] = []

    static func read(appName: String, directory: URL?) -> CatalogAccess {
        guard let directory else { return CatalogAccess(state: .notRegistered) }
        let id = CatalogEntry.id(for: appName)
        let entryFile = directory.appending(path: "apps/\(id).json")
        guard let entryData = try? Data(contentsOf: entryFile) else { return CatalogAccess(state: .notRegistered) }
        guard let entry = try? JSONDecoder().decode(CatalogEntry.self, from: entryData),
            entry.format == CatalogEntry.currentFormat, entry.id == id
        else { return CatalogAccess(state: .unreadable) }

        guard let listData = try? Data(contentsOf: directory.appending(path: "allowed.json")) else {
            return CatalogAccess(state: .notAllowed)
        }
        guard let list = try? JSONDecoder().decode(AllowList.self, from: listData), list.format == 1 else {
            return CatalogAccess(state: .unreadable)
        }

        var found: [(client: String?, grant: AllowList.Grant)] = []
        if let grant = list.apps?[id] { found.append((nil, grant)) }
        for key in (list.clients ?? [:]).keys.sorted() {
            if let grant = list.clients?[key]?[id] { found.append((key, grant)) }
        }
        guard !found.isEmpty else { return CatalogAccess(state: .notAllowed) }
        let current = found.filter { $0.grant.command == entry.command }
        guard !current.isEmpty else { return CatalogAccess(state: .commandChanged) }

        let grants = current.map { item in
            let served = entry.tools.filter { item.grant.tools[$0.name] == $0.effect }.map(\.name).sorted()
            // The catalog's `launchTarget` rule: a socket, and a bundle id or an app path to open.
            let openable = entry.socket?.hasPrefix("/") == true && (entry.bundleID != nil || entry.appPath?.hasPrefix("/") == true)
            let launch = item.grant.launch
            let opens = openable && launch != nil && launch?.bundleID == entry.bundleID && launch?.appPath == entry.appPath
                && launch?.socket == entry.socket
            return Grant(
                client: item.client, tools: served, coversAll: served.count == entry.tools.count, opensApp: opens,
                paused: item.grant.paused == true)
        }
        return CatalogAccess(state: .allowed, grants: grants)
    }

    /// `allowed.json` as `ergon catalog` writes it. Mirrored here because the catalog lives in
    /// the CLI package, which an app does not link.
    private struct AllowList: Decodable {
        struct Grant: Decodable {
            var command: [String]
            var tools: [String: String]
            var launch: Launch?
            var paused: Bool?
        }

        struct Launch: Decodable {
            var bundleID: String?
            var appPath: String?
            var socket: String?
        }

        var format: Int
        var apps: [String: Grant]?
        var clients: [String: [String: Grant]]?
    }
}
