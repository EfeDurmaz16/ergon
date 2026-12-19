import ErgonCatalog
import ErgonLog
import Foundation

/// An AI client as the menu bar shows it. `key` is the client key in `allowed.json`, or `*` for
/// the grant that applies to every client.
public struct BarClient: Equatable, Hashable, Sendable, Identifiable {
    public var key: String
    public var label: String
    public var id: String { key }

    public init(key: String, label: String) {
        self.key = key
        self.label = label
    }

    public static let anyClient = BarClient(key: AppStatus.anyClient, label: "Any client")

    /// The `ergon connect` names, then keys found in the allowlist, then any client.
    public static func all(in list: AllowList?) -> [BarClient] {
        let known = ClientKey.known.keys.sorted().map { BarClient(key: $0, label: label(for: $0)) }
        let extra = (list?.clients.keys.sorted() ?? []).filter { ClientKey.known[$0] == nil }
            .map { BarClient(key: $0, label: $0) }
        return known + extra + [anyClient]
    }

    public static func label(for key: String) -> String {
        switch key {
        case AppStatus.anyClient: "Any client"
        case "codex": "Codex"
        case "claude-code": "Claude Code"
        case "claude-desktop": "Claude Desktop"
        case "cursor": "Cursor"
        case "gemini": "Gemini CLI"
        default: key
        }
    }

    /// The label for a `clientInfo.name` from a receipt, such as `codex-mcp-client`.
    public static func label(forClientName name: String) -> String {
        let key = ClientKey.known.keys.sorted().first { ClientKey.matches(key: $0, clientName: name) }
        return key.map(label(for:)) ?? name
    }

    var catalogClient: String? { key == AppStatus.anyClient ? nil : key }
}

/// One client's grant for one app.
public struct BarAccess: Equatable, Sendable, Identifiable {
    public var client: BarClient
    /// Granted tools that the app still registers with the same effect, by name.
    public var reads: [String]
    public var writes: [String]
    public var paused: Bool
    /// False when the grant is for another command: the app moved or another copy registered.
    public var current: Bool
    /// Tools whose effect changed since this grant.
    public var effectChanged: [String]
    public var id: String { client.key }

    /// One calm line, such as "2 reads, 1 write" or "Paused".
    public var summary: String {
        if !current { return "Allowed for an older copy" }
        if paused { return "Paused" }
        func count(_ n: Int, _ word: String) -> String? { n == 0 ? nil : "\(n) \(word)\(n == 1 ? "" : "s")" }
        let parts = [count(reads.count, "read"), count(writes.count, "write")].compactMap { $0 }
        return parts.isEmpty ? "Nothing it still registers" : parts.joined(separator: ", ")
    }
}

public struct BarApp: Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var installed: Bool
    public var open: Bool
    public var readCount: Int
    public var writeCount: Int
    /// Clients with a grant, in `BarClient.all` order.
    public var access: [BarAccess]
    /// Clients that have no grant and could be given one.
    public var allowable: [BarClient]

    /// "Open", "Closed" or "Missing", for the line under the name.
    public var state: String { !installed ? "Missing" : open ? "Open" : "Closed" }
}

public struct BarActivity: Equatable, Sendable, Identifiable {
    public var time: Date
    /// The app's name, or nil when the receipts folder is shared by several apps.
    public var app: String?
    public var tool: String
    public var write: Bool
    public var result: LogEntry.Result
    public var client: String?
    public var id: String { "\(time.timeIntervalSince1970)|\(app ?? "")|\(tool)|\(result.rawValue)" }
}

extension BarActivity {
    /// How the menu bar shows a call's result. It is built from the result's raw value, so a
    /// result that ErgonLog adds later is shown as itself with no change here: a request nobody
    /// answered in time (`expired`, from PR 49's `Receipt.isExpired`) is shown apart from one
    /// the user denied as soon as ErgonLog reports it. Until then such a call reads `denied`.
    public enum Outcome: Equatable, Sendable {
        case ran, approved, denied, expired, notRun, failed, interrupted, undone
        /// A result this build does not know, shown by its raw value.
        case other(String)

        public init(_ result: LogEntry.Result) { self.init(rawValue: result.rawValue) }

        public init(rawValue: String) {
            switch rawValue {
            case "ran": self = .ran
            case "approved": self = .approved
            case "denied": self = .denied
            case "expired": self = .expired
            case "notRun": self = .notRun
            case "failed": self = .failed
            case "interrupted": self = .interrupted
            case "undone": self = .undone
            default: self = .other(rawValue)
            }
        }

        public enum Tone: Sendable { case quiet, attention, failure }

        public var label: String {
            switch self {
            case .notRun: "not run"
            case .expired: "expired, not answered"
            case .other(let raw): raw
            default: "\(self)"
            }
        }

        /// `attention` for a call the user should look at but that changed nothing: nobody
        /// answered in time, Ergon refused to run it, or it never finished.
        public var tone: Tone {
            switch self {
            case .ran, .approved, .denied, .undone, .other: .quiet
            case .expired, .notRun, .interrupted: .attention
            case .failed: .failure
            }
        }
    }

    public var outcome: Outcome { Outcome(result) }
}

public struct BarSnapshot: Equatable, Sendable {
    public var apps: [BarApp]
    public var activity: [BarActivity]
    /// Set when `allowed.json` cannot be read. Nothing is served then, and nothing can be changed.
    public var problem: String?
    /// App ids that hold a grant but have no entry, such as an app that was uninstalled.
    public var unregistered: [String]

    public static let empty = BarSnapshot(apps: [], activity: [], problem: nil, unregistered: [])
}

/// The menu bar's model: it reads the catalog files and receipts and changes `allowed.json`
/// through `CatalogStore`, under the same `allowed.json.lock` as `ergon catalog`. It holds no
/// state of its own, so the files stay the one source of truth.
public struct Bar: Sendable {
    public let store: CatalogStore
    let receipts: @Sendable (AppEntry) -> [LogEntry]
    let receiptFolder: @Sendable (AppEntry) -> URL?
    let openExecutables: @Sendable () -> Set<String>

    /// - Parameters:
    ///   - receiptFolder: where an app keeps `receipts.jsonl`; nil when it has none to read.
    ///   - openExecutables: the resolved executables of running apps.
    public init(
        store: CatalogStore,
        receiptFolder: @escaping @Sendable (AppEntry) -> URL?,
        openExecutables: @escaping @Sendable () -> Set<String> = { RunningApps.openExecutables() }
    ) {
        self.store = store
        self.receiptFolder = receiptFolder
        self.receipts = { entry in
            guard let folder = receiptFolder(entry) else { return [] }
            return (try? ReceiptLogReader.read(directory: folder).entries) ?? []
        }
        self.openExecutables = openExecutables
    }

    /// The standard folders: `$ERGON_CATALOG_DIR` or the user's catalog, and each app's receipts
    /// folder by the rule `ergon log` uses, inside the app's container when it is sandboxed.
    public static func standard(environment: [String: String] = ProcessInfo.processInfo.environment) throws -> Bar {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return Bar(store: try CatalogStore.standard(environment: environment)) { entry in
            let plain = ReceiptLogReader.directory(app: entry.name, override: nil, environment: environment, home: home)
            guard environment["ERGON_RECEIPTS_DIR"]?.isEmpty ?? true, let bundle = entry.bundleID else { return plain }
            let container = home.appending(path: "Library/Containers/\(bundle)/Data")
            let sandboxed = ReceiptLogReader.directory(app: entry.name, override: nil, environment: [:], home: container)
            return FileManager.default.fileExists(atPath: sandboxed.path) ? sandboxed : plain
        }
    }

    public func snapshot(activityLimit: Int = 8) -> BarSnapshot {
        let entries = store.entries().apps
        let list: AllowList
        do { list = try store.allowList() } catch {
            return BarSnapshot(
                apps: [], activity: [], problem: "allowed.json cannot be read, so no app is served. \(error)",
                unregistered: [])
        }
        let clients = BarClient.all(in: list)
        let open = openExecutables()
        let apps = CatalogPolicy.status(entries: entries, list: list).map { status in
            app(status, clients: clients, list: list, open: open)
        }
        return BarSnapshot(
            apps: apps, activity: activity(entries, limit: activityLimit), problem: nil,
            unregistered: CatalogPolicy.unregisteredGrants(entries: entries, list: list))
    }

    private func app(_ status: AppStatus, clients: [BarClient], list: AllowList, open: Set<String>) -> BarApp {
        let entry = status.entry
        var access: [BarAccess] = []
        var allowable: [BarClient] = []
        for client in clients {
            let grant = client.key == AppStatus.anyClient ? list.apps[entry.id] : list.clients[client.key]?[entry.id]
            guard let grant else {
                allowable.append(client)
                continue
            }
            let current = grant.command == entry.command
            let same = entry.tools.filter { grant.tools[$0.name] == $0.effect }
            access.append(BarAccess(
                client: client,
                reads: current ? same.filter { $0.effect == .read }.map(\.name).sorted() : [],
                writes: current ? same.filter { $0.effect == .write }.map(\.name).sorted() : [],
                paused: grant.isPaused, current: current,
                effectChanged: entry.tools.filter { tool in grant.tools[tool.name].map { $0 != tool.effect } ?? false }
                    .map(\.name).sorted()))
        }
        return BarApp(
            id: entry.id, name: entry.name, installed: status.installed,
            open: open.contains(RunningApps.resolved(entry.command[0])),
            readCount: entry.tools.filter { $0.effect == .read }.count,
            writeCount: entry.tools.filter { $0.effect == .write }.count,
            access: access, allowable: allowable)
    }

    /// Newest first across every registered app. Apps that share one receipts folder are read
    /// once, and their receipts carry no app name.
    private func activity(_ entries: [AppEntry], limit: Int) -> [BarActivity] {
        var byFolder: [String: [AppEntry]] = [:]
        var order: [String] = []
        for entry in entries {
            guard let folder = receiptFolder(entry)?.standardizedFileURL.path else { continue }
            if byFolder[folder] == nil { order.append(folder) }
            byFolder[folder, default: []].append(entry)
        }
        // Receipts come oldest first; within one second, the later line is the newer one.
        var all: [(item: BarActivity, order: Int)] = []
        for folder in order {
            guard let owners = byFolder[folder], let first = owners.first else { continue }
            let name = owners.count == 1 ? first.name : nil
            all += receipts(first).enumerated().map { index, receipt in
                (BarActivity(
                    time: receipt.time, app: name, tool: receipt.tool, write: receipt.kind == .write,
                    result: receipt.result, client: receipt.client.map(BarClient.label(forClientName:))), index)
            }
        }
        let newest = all.sorted { $0.item.time != $1.item.time ? $0.item.time > $1.item.time : $0.order > $1.order }
        return Array(newest.prefix(max(0, limit)).map(\.item))
    }

    // MARK: Changes. Each one goes through CatalogStore, under allowed.json.lock.

    /// Allows the app's reads, or its reads and writes, for one client. Replaces that client's
    /// grant, so it also resumes a paused one and moves a grant to the copy that registered last.
    @discardableResult
    public func allow(_ app: String, for client: BarClient, writes: Bool) throws -> Grant {
        try store.allow(app, writes: writes, client: client.catalogClient)
    }

    /// Accepts the command the app registers now for this client's grant, keeping what it allows.
    @discardableResult
    public func acceptCommand(_ app: String, for client: BarClient) throws -> Int {
        try store.acceptCommand(app, client: client.key)
    }

    /// Removes one client's grant. The app stays registered.
    @discardableResult
    public func revoke(_ app: String, for client: BarClient) throws -> Bool {
        guard let key = client.catalogClient else {
            // `deny` without a client removes every grant; here only the every-client one goes.
            return try store.denyAnyClientGrant(app)
        }
        return try store.deny(app, client: key)
    }

    @discardableResult
    public func setPaused(_ paused: Bool, app: String, for client: BarClient) throws -> Bool {
        try store.setPaused(paused, app: app, client: client.catalogClient)
    }
}
