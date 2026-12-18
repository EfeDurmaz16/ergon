import Foundation

/// An app's own entry, as `ErgonMCP.CatalogEntry` writes it to `apps/<id>.json`. This package
/// does not depend on the Ergon library, so the format is mirrored here and only read.
public struct AppEntry: Codable, Equatable, Sendable {
    public struct Tool: Codable, Equatable, Sendable {
        public var name: String
        public var effect: Effect
        public var description: String

        public init(name: String, effect: Effect, description: String = "") {
            self.name = name
            self.effect = effect
            self.description = description
        }
    }

    public var format: Int
    public var id: String
    public var name: String
    public var command: [String]
    public var sdk: String
    public var tools: [Tool]

    public init(id: String, name: String, command: [String], sdk: String = "0.1.0", tools: [Tool]) {
        format = 1
        self.id = id
        self.name = name
        self.command = command
        self.sdk = sdk
        self.tools = tools
    }
}

public enum Effect: String, Codable, Sendable, Comparable {
    case read, write
    public static func < (a: Effect, b: Effect) -> Bool { a == .read && b == .write }
}

/// What the user allowed for one app: the exact command and each tool with its effect. A grant
/// stops matching when the app re-registers with another command, and covers only the tools
/// named here, so a tool the app adds later stays hidden until the user allows it.
public struct Grant: Codable, Equatable, Sendable {
    public var command: [String]
    public var tools: [String: Effect]

    public init(command: [String], tools: [String: Effect]) {
        self.command = command
        self.tools = tools
    }
}

/// The user's allowlist, `allowed.json`. Only `ergon catalog allow` and `deny` write it.
public struct AllowList: Codable, Equatable, Sendable {
    public var format = 1
    public var apps: [String: Grant] = [:]
    public init(apps: [String: Grant] = [:]) { self.apps = apps }
}

public struct CatalogError: Error, CustomStringConvertible, Equatable {
    public var description: String
    public init(_ description: String) { self.description = description }
}

/// The catalog directory: `apps/` written by apps, `allowed.json` written by the user.
public struct CatalogStore: Sendable {
    public let directory: URL

    public init(directory: URL) { self.directory = directory }

    /// `$ERGON_CATALOG_DIR`, or `~/Library/Application Support/Ergon/Catalog`. Same rule as ErgonMCP.
    public static func standard(environment: [String: String] = ProcessInfo.processInfo.environment) throws
        -> CatalogStore
    {
        if let override = environment["ERGON_CATALOG_DIR"], !override.isEmpty {
            return CatalogStore(directory: URL(filePath: override, directoryHint: .isDirectory))
        }
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
        return CatalogStore(directory: base.appending(path: "Ergon/Catalog", directoryHint: .isDirectory))
    }

    var appsDirectory: URL { directory.appending(path: "apps", directoryHint: .isDirectory) }
    var allowFile: URL { directory.appending(path: "allowed.json") }

    /// Registered apps sorted by id, and a note for each file that could not be used.
    public func entries() -> (apps: [AppEntry], problems: [String]) {
        let files =
            (try? FileManager.default.contentsOfDirectory(at: appsDirectory, includingPropertiesForKeys: nil)) ?? []
        var apps: [AppEntry] = []
        var problems: [String] = []
        var seen = Set<String>()
        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where file.pathExtension == "json" {
            let stem = file.deletingPathExtension().lastPathComponent
            guard let data = try? Data(contentsOf: file), let entry = try? JSONDecoder().decode(AppEntry.self, from: data)
            else {
                problems.append("\(file.lastPathComponent): not a catalog entry, ignored.")
                continue
            }
            guard entry.format == 1 else {
                problems.append("\(file.lastPathComponent): format \(entry.format) is not supported, ignored.")
                continue
            }
            guard entry.id == stem, CatalogName.isValidAppID(entry.id) else {
                problems.append("\(file.lastPathComponent): id \"\(entry.id)\" does not match the file name, ignored.")
                continue
            }
            guard let executable = entry.command.first, executable.hasPrefix("/"), entry.command.count >= 2 else {
                problems.append("\(file.lastPathComponent): command needs an absolute executable and `mcp`, ignored.")
                continue
            }
            guard seen.insert(entry.id).inserted else { continue }
            apps.append(entry)
        }
        return (apps, problems)
    }

    public func allowList() throws -> AllowList {
        guard let data = try? Data(contentsOf: allowFile) else { return AllowList() }
        do {
            let list = try JSONDecoder().decode(AllowList.self, from: data)
            guard list.format == 1 else { throw CatalogError("allowed.json has format \(list.format).") }
            return list
        } catch let error as CatalogError {
            throw error
        } catch {
            // Fail closed: a damaged allowlist allows nothing and says so.
            throw CatalogError("\(allowFile.path(percentEncoded: false)) is not a valid allowlist. Fix or remove it.")
        }
    }

    public func save(_ list: AllowList) throws {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(list)
        data.append(0x0A)
        try data.write(to: allowFile, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: allowFile.path)
    }

    /// Allows the app's registered tools: reads, plus writes when `writes` is true, or only the
    /// names in `only`. Returns the grant written.
    @discardableResult
    public func allow(_ id: String, writes: Bool = false, only: Set<String> = []) throws -> Grant {
        guard let entry = entries().apps.first(where: { $0.id == id }) else {
            throw CatalogError("No registered app \"\(id)\". Run `ergon catalog list`.")
        }
        let known = Set(entry.tools.map(\.name))
        let unknown = only.subtracting(known)
        guard unknown.isEmpty else {
            throw CatalogError(
                "\(id) does not register \(unknown.sorted().joined(separator: ", ")). It registers \(known.sorted().joined(separator: ", ")).")
        }
        var tools: [String: Effect] = [:]
        for tool in entry.tools {
            if only.isEmpty ? (tool.effect == .read || writes) : only.contains(tool.name) { tools[tool.name] = tool.effect }
        }
        guard !tools.isEmpty else {
            throw CatalogError("\(id) registers only writes. Pass --writes to allow them.")
        }
        var list = try allowList()
        let grant = Grant(command: entry.command, tools: tools)
        list.apps[id] = grant
        try save(list)
        return grant
    }

    /// Removes the app's grant. Its entry stays, so it can be allowed again. Returns false when
    /// the app was not allowed.
    @discardableResult
    public func deny(_ id: String) throws -> Bool {
        var list = try allowList()
        guard list.apps.removeValue(forKey: id) != nil else { return false }
        try save(list)
        return true
    }

    /// The bytes that decide what is exposed, to notice a change cheaply.
    func fingerprint() -> Data {
        var data = (try? Data(contentsOf: allowFile)) ?? Data()
        let files = (try? FileManager.default.contentsOfDirectory(at: appsDirectory, includingPropertiesForKeys: nil)) ?? []
        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            data.append(Data(file.lastPathComponent.utf8))
            data.append((try? Data(contentsOf: file)) ?? Data())
        }
        return data
    }
}

/// One app as the aggregator may serve it: registered, allowed and unchanged since then.
public struct AllowedApp: Equatable, Sendable {
    public var id: String
    public var name: String
    public var command: [String]
    /// Allowed tools that the app still registers, with the effect the user allowed.
    public var tools: [String: Effect]
}

/// The state of one registered app, for `ergon catalog list`.
public struct AppStatus: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case notAllowed
        case allowed
        /// The app re-registered with another command, so its grant no longer applies.
        case commandChanged
    }

    public struct ToolStatus: Equatable, Sendable {
        public var name: String
        public var effect: Effect
        public var allowed: Bool
    }

    public var entry: AppEntry
    public var state: State
    public var tools: [ToolStatus]
}

public enum CatalogPolicy {
    /// Apps that may be served, in id order. Deny by default: an entry needs a grant with the
    /// same command, and a tool needs the same name and effect in both.
    public static func allowed(entries: [AppEntry], list: AllowList) -> [AllowedApp] {
        entries.compactMap { entry in
            guard let grant = list.apps[entry.id], grant.command == entry.command else { return nil }
            var tools: [String: Effect] = [:]
            for tool in entry.tools where grant.tools[tool.name] == tool.effect { tools[tool.name] = tool.effect }
            return tools.isEmpty ? nil : AllowedApp(id: entry.id, name: entry.name, command: entry.command, tools: tools)
        }
    }

    public static func status(entries: [AppEntry], list: AllowList) -> [AppStatus] {
        entries.map { entry in
            let grant = list.apps[entry.id]
            let state: AppStatus.State =
                grant == nil ? .notAllowed : grant!.command == entry.command ? .allowed : .commandChanged
            let tools = entry.tools.sorted { $0.name < $1.name }.map {
                AppStatus.ToolStatus(
                    name: $0.name, effect: $0.effect, allowed: state == .allowed && grant?.tools[$0.name] == $0.effect)
            }
            return AppStatus(entry: entry, state: state, tools: tools)
        }
    }
}
