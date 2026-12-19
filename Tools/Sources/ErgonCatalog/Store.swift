import Darwin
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
    public var bundleID: String?
    public var appPath: String?
    /// The running app's live socket. An app with one approves writes in the open app.
    public var socket: String?

    public init(
        id: String, name: String, command: [String], sdk: String = "0.1.0", tools: [Tool], bundleID: String? = nil,
        appPath: String? = nil, socket: String? = nil
    ) {
        format = 1
        self.id = id
        self.name = name
        self.command = command
        self.sdk = sdk
        self.tools = tools
        self.bundleID = bundleID
        self.appPath = appPath
        self.socket = socket
    }

    /// Whether the registered executable is still there. False when the app was moved or deleted
    /// after it registered: the entry stays until the app registers again from its new place.
    public var isInstalled: Bool {
        command.first.map { FileManager.default.isExecutableFile(atPath: $0) } ?? false
    }

    /// How to open the app and know it is ready, when the entry says both.
    public var launchTarget: LaunchTarget? {
        guard let socket, socket.hasPrefix("/"), bundleID != nil || appPath?.hasPrefix("/") == true else { return nil }
        return LaunchTarget(bundleID: bundleID, appPath: appPath, socket: socket)
    }
}

/// What `--launch` pins: how to open the app (`open <appPath>` while it is there, else
/// `open -b <bundleID>`) and the socket that shows it is ready. A registration with another bundle
/// or app path loses the launch grant (see ``opensSameApp(as:)``); a new socket alone does not.
public struct LaunchTarget: Codable, Equatable, Sendable {
    public var bundleID: String?
    public var appPath: String?
    public var socket: String

    public init(bundleID: String?, appPath: String?, socket: String) {
        self.bundleID = bundleID
        self.appPath = appPath
        self.socket = socket
    }

    /// True when `other` opens the same app: the same bundle id and app path. The socket is left
    /// out: its name follows the executable, which the grant's command already pins, and an app
    /// that updates Ergon may name it differently. The registered socket is the one waited on.
    public func opensSameApp(as other: LaunchTarget?) -> Bool {
        guard let other else { return false }
        return bundleID == other.bundleID && appPath == other.appPath
    }

    /// Arguments for `/usr/bin/open`.
    /// The pinned app path while a bundle is there, else the bundle id. The path opens the exact
    /// copy that registered: LaunchServices resolves no bundle id for an app under /tmp, and
    /// every `ergon build` copy of an app shares one `.ergon-test` id.
    public var openArguments: [String] {
        var isFolder: ObjCBool = false
        if let appPath, appPath.hasPrefix("/"),
           FileManager.default.fileExists(atPath: appPath, isDirectory: &isFolder), isFolder.boolValue {
            return [appPath]
        }
        if let bundleID { return ["-b", bundleID] }
        return [appPath ?? ""]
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
    /// Set by `allow --writes --launch`: a write to the closed app opens it first.
    public var launch: LaunchTarget?
    /// Set by `ergon catalog pause`: the grant is kept but serves nothing until `resume`. Written
    /// only when true. Additive: a reader that predates it ignores it and serves the grant.
    public var paused: Bool?

    public init(command: [String], tools: [String: Effect], launch: LaunchTarget? = nil, paused: Bool? = nil) {
        self.command = command
        self.tools = tools
        self.launch = launch
        self.paused = paused == true ? true : nil
    }

    public var isPaused: Bool { paused == true }
}

/// The user's allowlist, `allowed.json`. Only `ergon catalog allow` and `deny` write it.
///
/// `apps` holds grants for every client. `clients` holds grants for one client, keyed by client
/// key and then app id; for that client they replace the every-client grant. The client is the
/// `clientInfo.name` it sends in `initialize`, which it chooses itself: a client grant is a
/// visibility preference, not a security boundary.
public struct AllowList: Codable, Equatable, Sendable {
    public var format = 1
    public var apps: [String: Grant] = [:]
    public var clients: [String: [String: Grant]] = [:]
    /// How `ergon catalog mcp` lists tools, by client key or `*` for every client. Written by
    /// `ergon catalog expose`; nil when never set. Additive: an older reader ignores it and lists eagerly.
    public var exposure: [String: Exposure]?

    public init(apps: [String: Grant] = [:], clients: [String: [String: Grant]] = [:], exposure: [String: Exposure]? = nil) {
        self.apps = apps
        self.clients = clients
        self.exposure = exposure
    }

    private enum CodingKeys: String, CodingKey { case format, apps, clients, exposure }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decode(Int.self, forKey: .format)
        apps = try c.decodeIfPresent([String: Grant].self, forKey: .apps) ?? [:]
        clients = try c.decodeIfPresent([String: [String: Grant]].self, forKey: .clients) ?? [:]
        // A mode this version does not know is ignored, not a damaged file: it only changes how tools are listed.
        exposure = try c.decodeIfPresent([String: String].self, forKey: .exposure)?.compactMapValues(Exposure.init(rawValue:))
    }

    /// The mode set for a client, by the longest matching client key, then `*`. Nil when unset.
    public func exposure(for client: String?) -> Exposure? {
        guard let exposure else { return nil }
        if let client, let key = exposure.keys.filter({ $0 != AppStatus.anyClient }).sorted(by: { $0.count > $1.count })
            .first(where: { ClientKey.matches(key: $0, clientName: client) })
        {
            return exposure[key]
        }
        return exposure[AppStatus.anyClient]
    }

    /// The grant that applies to `id` for a client, or for any client when `client` is nil.
    /// Every client key that matches is tried, longest first, and the first one with a grant for
    /// this app wins, a paused one included. Only when no matching key has one does the
    /// every-client grant apply. A key that matches but has grants for other apps only says
    /// nothing about this one, so it must not hide a shorter key's narrower or paused grant.
    public func grant(for id: String, client: String?) -> Grant? {
        if let client {
            let matching = clients.keys.filter { ClientKey.matches(key: $0, clientName: client) }
                .sorted { ($0.count, $1) > ($1.count, $0) }
            for key in matching {
                if let grant = clients[key]?[id] { return grant }
            }
        }
        return apps[id]
    }
}

/// How the catalog lists tools. `eager`: every allowed tool, as before. `lazy`: only `ergon_apps`,
/// `ergon_search` and `ergon_activate`, plus the tools of apps this session activated.
public enum Exposure: String, Codable, Sendable, CaseIterable {
    case eager
    case lazy
}

/// Client keys are lowercase letters, digits and hyphens, such as `codex` or `claude`. A key
/// matches a client whose `clientInfo.name`, folded the same way, equals it or starts with it and
/// a hyphen: `codex` matches `codex`, `Codex` and `codex-mcp-client`. The names `ergon connect`
/// takes also match the names those clients send (see `known`): `claude-desktop` matches
/// `claude-ai`.
public enum ClientKey {
    public static func fold(_ name: String) -> String {
        var out = ""
        for scalar in name.lowercased().unicodeScalars {
            if (scalar >= "a" && scalar <= "z") || (scalar >= "0" && scalar <= "9") {
                out.unicodeScalars.append(scalar)
            } else if !out.isEmpty, !out.hasSuffix("-") {
                out.append("-")
            }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out
    }

    public static func isValid(_ key: String) -> Bool { !key.isEmpty && fold(key) == key }

    public static func matches(key: String, clientName: String) -> Bool {
        let name = fold(clientName)
        if name == key || name.hasPrefix(key + "-") { return true }
        return known[key]?.contains { name == $0 || name.hasPrefix($0 + "-") } == true
    }

    /// The `clientInfo.name` each client `ergon connect` knows sends, by its `ergon connect` name,
    /// so `allow --client <name>` uses the same names as `ergon connect <name>`. Codex and Claude
    /// Code were read from the live clients (docs/local-catalog.md); the other two are what those
    /// clients are documented to send and are not verified here.
    public static let known: [String: [String]] = [
        "codex": ["codex-mcp-client"],
        "claude-code": ["claude-code"],
        "claude-desktop": ["claude-ai"],
        "cursor": ["cursor-vscode"],
        // packages/core/src/tools/mcp-client.ts in google-gemini/gemini-cli, read 2026-12-19; not recorded live.
        "gemini": ["gemini-cli-mcp-client"],
    ]
}

public struct CatalogError: Error, CustomStringConvertible, Equatable {
    public var description: String
    public init(_ description: String) { self.description = description }
}

/// The catalog directory: `apps/` written by apps, `allowed.json` written by the user.
public struct CatalogStore: Sendable {
    public let directory: URL

    public init(directory: URL) { self.directory = directory }

    /// `$ERGON_CATALOG_DIR`, or `~/Library/Application Support/Ergon/Catalog`. Same rule as ErgonMCP,
    /// including the test default: inside a test process, `$TMPDIR/ergon-test-<pid>/Catalog`.
    public static func standard(
        environment: [String: String] = ProcessInfo.processInfo.environment, testRun: Bool = isTestRun
    ) throws -> CatalogStore {
        if let override = environment["ERGON_CATALOG_DIR"], !override.isEmpty {
            return CatalogStore(directory: URL(filePath: override, directoryHint: .isDirectory))
        }
        if testRun {
            return CatalogStore(
                directory: FileManager.default.temporaryDirectory.appending(
                    path: "ergon-test-\(ProcessInfo.processInfo.processIdentifier)/Catalog", directoryHint: .isDirectory))
        }
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
        return CatalogStore(directory: base.appending(path: "Ergon/Catalog", directoryHint: .isDirectory))
    }

    /// True under XCTest or Swift Testing. A copy of `ErgonCore.TestFolders.isTestRun`, which this
    /// package does not link.
    public static var isTestRun: Bool {
        let info = ProcessInfo.processInfo
        return NSClassFromString("XCTestCase") != nil || info.environment["XCTestConfigurationFilePath"] != nil
            || info.processName.hasSuffix("PackageTests") || info.processName == "xctest"
            || info.processName == "swiftpm-testing-helper"
    }

    var appsDirectory: URL { directory.appending(path: "apps", directoryHint: .isDirectory) }
    var allowFile: URL { directory.appending(path: "allowed.json") }

    /// Registered apps sorted by id, and a note for each file that could not be used.
    public func entries() -> (apps: [AppEntry], problems: [String]) {
        let scan = scanEntries()
        return (scan.apps, scan.damaged.map(\.problem))
    }

    /// As `entries()`, with the file each problem is about, so a fix can name that file without
    /// parsing the note (a file name may contain `:` or anything else).
    func scanEntries() -> (apps: [AppEntry], damaged: [(file: URL, problem: String)]) {
        let files =
            (try? FileManager.default.contentsOfDirectory(at: appsDirectory, includingPropertiesForKeys: nil)) ?? []
        var apps: [AppEntry] = []
        var problems: [(file: URL, problem: String)] = []
        var seen = Set<String>()
        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where file.pathExtension == "json" {
            let stem = file.deletingPathExtension().lastPathComponent
            guard let data = try? Data(contentsOf: file), let entry = try? JSONDecoder().decode(AppEntry.self, from: data)
            else {
                problems.append((file, "\(file.lastPathComponent): not a catalog entry, ignored."))
                continue
            }
            guard entry.format == 1 else {
                problems.append((file, "\(file.lastPathComponent): format \(entry.format) is not supported, ignored."))
                continue
            }
            guard entry.id == stem, CatalogName.isValidAppID(entry.id) else {
                problems.append((file, "\(file.lastPathComponent): id \"\(entry.id)\" does not match the file name, ignored."))
                continue
            }
            guard let executable = entry.command.first, executable.hasPrefix("/") else {
                problems.append((file, "\(file.lastPathComponent): command needs an absolute executable, ignored."))
                continue
            }
            guard seen.insert(entry.id).inserted else { continue }
            apps.append(entry)
        }
        return (apps, problems)
    }

    public func allowList() throws -> AllowList {
        // Only a file that is not there means no grants. Anything else that stops the read
        // (permissions, a folder in its place, an I/O error) fails closed, so a writer never
        // saves a fresh list over grants it could not read.
        let data: Data
        do {
            data = try Data(contentsOf: allowFile)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return AllowList()
        } catch {
            let reason = (error as NSError).localizedFailureReason ?? (error as NSError).localizedDescription
            throw CatalogError(
                "\(allowFile.path(percentEncoded: false)) cannot be read (\(reason)). Nothing was changed. Fix its permissions or remove it.")
        }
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

    var lockFile: URL { directory.appending(path: "allowed.json.lock") }

    /// Runs a read, change and write of `allowed.json` while holding an exclusive `flock` on
    /// `allowed.json.lock`, so two `allow` or `deny` runs at once (two processes, or two threads)
    /// never lose each other's change. The write itself is atomic, so a reader never sees half a
    /// file. Readers take no lock.
    func withAllowListLock<T>(_ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = Darwin.open(lockFile.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CatalogError("Could not open \(lockFile.path): \(String(cString: strerror(errno))).") }
        defer { Darwin.close(fd) }
        while flock(fd, LOCK_EX) != 0 {
            guard errno == EINTR else { throw CatalogError("Could not lock \(lockFile.path): \(String(cString: strerror(errno))).") }
        }
        defer { flock(fd, LOCK_UN) }
        return try body()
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
    /// names in `only`. With `launch`, a write to the closed app opens it and waits for it.
    /// Returns the grant written.
    @discardableResult
    public func allow(
        _ id: String, writes: Bool = false, only: Set<String> = [], client: String? = nil, launch: Bool = false
    ) throws -> Grant {
        if let client, !ClientKey.isValid(client) {
            throw CatalogError("Client \"\(client)\" must be lowercase letters, digits and hyphens, such as codex.")
        }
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
        var target: LaunchTarget?
        if launch {
            guard tools.values.contains(.write) else {
                throw CatalogError("--launch opens \(id) for writes. Allow a write too, with --writes or --only.")
            }
            guard let launchTarget = entry.launchTarget else {
                throw CatalogError(
                    "\(id) does not register an app bundle and a live socket, so Ergon cannot open it for a write.")
            }
            target = launchTarget
        }
        let grant = Grant(command: entry.command, tools: tools, launch: target)
        try withAllowListLock {
            var list = try allowList()
            if let client { list.clients[client, default: [:]][id] = grant } else { list.apps[id] = grant }
            try save(list)
        }
        return grant
    }

    /// Accepts the command an app registers now for its grants that name another command, or
    /// another bundle or path to open: every grant, or the one for `client` (`*` for the
    /// every-client one). Only the command changes, and a grant that opens the app for a write
    /// gets the entry's current launch target; one the entry has none for is refused. Tools,
    /// `--only`, writes, client and pause stay as they were. Returns how many grants changed.
    @discardableResult
    public func acceptCommand(_ id: String, client: String? = nil) throws -> Int {
        guard let entry = entries().apps.first(where: { $0.id == id }) else {
            throw CatalogError("No registered app \"\(id)\". Run `ergon catalog list`.")
        }
        return try withAllowListLock {
            var list = try allowList()
            func accept(_ grant: inout Grant) throws -> Bool {
                // A launch grant also follows a new bundle or path of the same command.
                let launchMoved = grant.launch.map { !$0.opensSameApp(as: entry.launchTarget) } ?? false
                guard grant.command != entry.command || launchMoved else { return false }
                if grant.launch != nil {
                    guard let target = entry.launchTarget else {
                        throw CatalogError(
                            "\(id) no longer registers an app bundle and a live socket, so a grant that opens it for a write cannot follow it. Allow it again.")
                    }
                    grant.launch = target
                }
                grant.command = entry.command
                return true
            }
            var changed = 0
            if client == nil || client == AppStatus.anyClient, var grant = list.apps[id] {
                if try accept(&grant) { list.apps[id] = grant; changed += 1 }
            }
            for key in list.clients.keys.sorted() where client == nil || client == key {
                guard var grant = list.clients[key]?[id] else { continue }
                if try accept(&grant) { list.clients[key]?[id] = grant; changed += 1 }
            }
            let any = list.apps[id] != nil || list.clients.values.contains { $0[id] != nil }
            guard any else { throw CatalogError("\(id) has no grant. Allow it with `ergon catalog allow \(id)`.") }
            if changed > 0 { try save(list) }
            return changed
        }
    }

    /// Pauses or resumes the app's grant for one client, or its every-client grant when `client` is
    /// nil. A paused grant is kept as it is and serves nothing. Returns false when it was already so.
    @discardableResult
    public func setPaused(_ paused: Bool, app id: String, client: String? = nil) throws -> Bool {
        try withAllowListLock {
            var list = try allowList()
            let current = client.map { list.clients[$0]?[id] } ?? list.apps[id]
            guard var grant = current else {
                let whose = client.map { " for \($0)" } ?? " for every client"
                throw CatalogError("\(id) has no grant\(whose). Run `ergon catalog list` to see its grants.")
            }
            guard grant.isPaused != paused else { return false }
            grant.paused = paused ? true : nil
            if let client { list.clients[client]?[id] = grant } else { list.apps[id] = grant }
            try save(list)
            return true
        }
    }

    /// Deletes the app's entry and every grant for it, for an app that no longer has Ergon in
    /// it. Returns false when there was neither.
    @discardableResult
    public func unregister(_ id: String) throws -> Bool {
        try validateID(id)
        let file = appsDirectory.appending(path: id + ".json")
        let existed = FileManager.default.fileExists(atPath: file.path(percentEncoded: false))
        if existed { try FileManager.default.removeItem(at: file) }
        return try deny(id) || existed
    }

    /// Removes the app's grant for one client, or every grant for it when `client` is nil. Its
    /// entry stays, so it can be allowed again. Returns false when nothing was removed.
    @discardableResult
    public func deny(_ id: String, client: String? = nil) throws -> Bool {
        try withAllowListLock { try denyLocked(id, client: client) }
    }

    /// Sets how `ergon catalog mcp` lists tools for one client, or for every client when `client`
    /// is nil. `nil` removes the setting. Returns false when nothing changed.
    @discardableResult
    public func setExposure(_ mode: Exposure?, client: String? = nil) throws -> Bool {
        if let client, !ClientKey.isValid(client) {
            throw CatalogError("Client \"\(client)\" must be lowercase letters, digits and hyphens, such as codex.")
        }
        return try withAllowListLock {
            var list = try allowList()
            let key = client ?? AppStatus.anyClient
            guard list.exposure?[key] != mode else { return false }
            var modes = list.exposure ?? [:]
            modes[key] = mode
            list.exposure = modes.isEmpty ? nil : modes
            try save(list)
            return true
        }
    }

    /// Removes only the every-client grant (`apps.<id>`), keeping per-client grants.
    @discardableResult
    public func denyAnyClientGrant(_ id: String) throws -> Bool {
        try withAllowListLock {
            var list = try allowList()
            guard list.apps.removeValue(forKey: id) != nil else { return false }
            try save(list)
            return true
        }
    }

    private func denyLocked(_ id: String, client: String?) throws -> Bool {
        var list = try allowList()
        var removed = false
        if let client {
            removed = list.clients[client]?.removeValue(forKey: id) != nil
            if list.clients[client]?.isEmpty == true { list.clients[client] = nil }
        } else {
            removed = list.apps.removeValue(forKey: id) != nil
            for key in list.clients.keys where list.clients[key]?.removeValue(forKey: id) != nil {
                removed = true
                if list.clients[key]?.isEmpty == true { list.clients[key] = nil }
            }
        }
        guard removed else { return false }
        try save(list)
        return true
    }

    func validateID(_ id: String) throws {
        guard CatalogName.isValidAppID(id) else {
            throw CatalogError("App id \"\(id)\" must be kebab case: lowercase letters, digits and single hyphens, at most 32 characters, starting with a letter.")
        }
    }

    /// Writes an entry on the app's behalf, for a stdio server that cannot register itself.
    public func write(_ entry: AppEntry) throws {
        try validateID(entry.id)
        try FileManager.default.createDirectory(
            at: appsDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(entry)
        data.append(0x0A)
        let file = appsDirectory.appending(path: entry.id + ".json")
        try data.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    /// Writes the entry an app printed for `mcp --register` under `ERGON_CATALOG_PRINT=1`, byte for
    /// byte, and returns it. Returns nil when `output` is not an entry: an app built with an older
    /// Ergon ignores the variable and writes its entry itself. A sandboxed app needs this, because
    /// it may not write outside its container.
    ///
    /// `binary` is the executable that printed it. The entry's command must start that same file
    /// (symlinks resolved), so an app cannot register a command that runs something else under
    /// its name. Nothing is written when it does not.
    public func registerPrinted(_ output: Data, binary: String) throws -> AppEntry? {
        guard output.first(where: { ![0x20, 0x0A, 0x0D, 0x09].contains($0) }) == UInt8(ascii: "{"),
              let entry = try? JSONDecoder().decode(AppEntry.self, from: output) else { return nil }
        try validateID(entry.id)
        func resolved(_ path: String) -> String {
            URL(filePath: path).standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false)
        }
        guard let first = entry.command.first, first.hasPrefix("/"), resolved(first) == resolved(binary) else {
            throw CatalogError(
                "\(binary) printed an entry whose command starts \(entry.command.first.map { "\"\($0)\"" } ?? "nothing"), not itself. Nothing was registered.")
        }
        try FileManager.default.createDirectory(
            at: appsDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = appsDirectory.appending(path: entry.id + ".json")
        try output.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return entry
    }

    /// Lists a stdio MCP server's tools and writes its entry under `id`. Effects come from each
    /// tool's `readOnlyHint`: anything not marked read-only is a write.
    public func registerServer(id: String, command: [String], environment: [String: String]) async throws -> AppEntry {
        try validateID(id)
        guard let executable = command.first, executable.hasPrefix("/"),
            FileManager.default.isExecutableFile(atPath: executable)
        else { throw CatalogError("No executable at \(command.first ?? "")") }
        let process = AppProcess(app: AllowedApp(id: id, name: id, command: command, tools: [:]), environment: environment)
        do {
            try await process.start()
            let tools = try await process.listTools().values.compactMap { descriptor -> AppEntry.Tool? in
                guard let name = descriptor["name"]?.stringValue else { return nil }
                return AppEntry.Tool(
                    name: name, effect: CatalogServer.effect(of: descriptor),
                    description: descriptor["description"]?.stringValue ?? "")
            }.sorted { $0.name < $1.name }
            await process.stop()
            // A hand-written server often keeps the default name "ergon", which says nothing.
            let name = process.serverName.flatMap { $0 == "ergon" || $0.isEmpty ? nil : $0 } ?? id
            let entry = AppEntry(
                id: id, name: name, command: command, sdk: process.sdkVersion ?? "", tools: tools)
            try write(entry)
            return entry
        } catch {
            await process.stop()
            throw CatalogError("\(command.joined(separator: " ")) did not list its tools. \(error)")
        }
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
    /// The app's live socket. When set, its writes need the app open.
    public var socket: String?
    /// Set when the user allowed opening the app for a write and the registration still matches.
    public var launch: LaunchTarget?

    public init(
        id: String, name: String, command: [String], tools: [String: Effect], socket: String? = nil,
        launch: LaunchTarget? = nil
    ) {
        self.id = id
        self.name = name
        self.command = command
        self.tools = tools
        self.socket = socket
        self.launch = launch
    }
}

/// The state of one registered app, for `ergon catalog list`.
public struct AppStatus: Equatable, Sendable {
    public enum State: String, Equatable, Sendable {
        case notAllowed = "not-allowed"
        case allowed
        /// The app re-registered with another command, so its grants no longer apply.
        case commandChanged = "command-changed"
    }

    public struct ToolStatus: Equatable, Sendable {
        public var name: String
        public var effect: Effect
        /// `*` for every client, or client keys, sorted. Empty when no grant covers this tool.
        public var allowedFor: [String]
        /// `*` or client keys whose grant names this tool with the other effect: it was allowed as
        /// a read and is now a write, or the reverse. Not served to them until allowed again.
        public var effectChangedFor: [String] = []
    }

    public static let anyClient = "*"

    public var entry: AppEntry
    public var state: State
    public var tools: [ToolStatus]
    /// `*` or client keys whose grant opens the closed app for a write. Empty when none does.
    public var launchFor: [String] = []
    /// The commands of grants that no longer match the registered command, such as the old path
    /// of a moved app or another copy of it. Sorted, without repeats.
    public var staleCommands: [[String]] = []
    /// False when the registered executable is gone. See `AppEntry.isInstalled`.
    public var installed = true
    /// `*` or client keys whose grant is paused. Their tools stay in `allowedFor`.
    public var pausedFor: [String] = []
}

public enum CatalogPolicy {
    /// Apps that may be served, in id order. Deny by default: an entry needs a grant with the
    /// same command, and a tool needs the same name and effect in both.
    /// `client` is the connected client's `clientInfo.name`; nil means grants for any client only.
    public static func allowed(entries: [AppEntry], list: AllowList, client: String? = nil) -> [AllowedApp] {
        entries.compactMap { entry in
            guard let grant = list.grant(for: entry.id, client: client), grant.command == entry.command,
                !grant.isPaused
            else { return nil }
            var tools: [String: Effect] = [:]
            for tool in entry.tools where grant.tools[tool.name] == tool.effect { tools[tool.name] = tool.effect }
            guard !tools.isEmpty else { return nil }
            // The registered target, so a renamed socket is the one waited on.
            let launch = grant.launch?.opensSameApp(as: entry.launchTarget) == true ? entry.launchTarget : nil
            return AllowedApp(
                id: entry.id, name: entry.name, command: entry.command, tools: tools, socket: entry.socket, launch: launch)
        }
    }

    public static func status(entries: [AppEntry], list: AllowList) -> [AppStatus] {
        entries.map { entry in
            var grants: [(String, Grant)] = list.apps[entry.id].map { [(AppStatus.anyClient, $0)] } ?? []
            for (client, apps) in list.clients.sorted(by: { $0.key < $1.key }) {
                if let grant = apps[entry.id] { grants.append((client, grant)) }
            }
            let current = grants.filter { $0.1.command == entry.command }
            let state: AppStatus.State =
                grants.isEmpty ? .notAllowed : current.isEmpty ? .commandChanged : .allowed
            let tools = entry.tools.sorted { $0.name < $1.name }.map { tool in
                AppStatus.ToolStatus(
                    name: tool.name, effect: tool.effect,
                    allowedFor: current.filter { $0.1.tools[tool.name] == tool.effect }.map(\.0),
                    effectChangedFor: current.filter { $0.1.tools[tool.name].map { $0 != tool.effect } ?? false }.map(\.0))
            }
            let launchFor = current.filter { $0.1.launch?.opensSameApp(as: entry.launchTarget) == true }.map(\.0)
            let stale = Set(grants.map(\.1.command).filter { $0 != entry.command })
                .sorted { $0.joined(separator: " ") < $1.joined(separator: " ") }
            return AppStatus(
                entry: entry, state: state, tools: tools, launchFor: launchFor, staleCommands: stale,
                installed: entry.isInstalled, pausedFor: current.filter { $0.1.isPaused }.map(\.0))
        }
    }

    /// Ids that have a grant but no usable registration: the app's entry was removed or cannot be
    /// read. The grant stays until `deny`, and applies again if the app registers with the same
    /// command and tools.
    public static func unregisteredGrants(entries: [AppEntry], list: AllowList) -> [String] {
        let registered = Set(entries.map(\.id))
        let granted = Set(list.apps.keys).union(list.clients.values.flatMap(\.keys))
        return granted.subtracting(registered).sorted()
    }

    /// Why a client may not call `tool` of app `id`, when it is not served.
    public enum Refusal: Equatable, Sendable {
        /// Not registered, not allowed for this client, or never allowed.
        case unknownTool
        /// This client's grant is for another command: the app moved, or another copy registered.
        case commandChanged
        /// This client's grant names the tool with the other effect.
        case effectChanged
        /// This client's grant is paused.
        case paused
    }

    public static func refusal(app id: String, tool: String, entries: [AppEntry], list: AllowList, client: String?)
        -> Refusal
    {
        guard let entry = entries.first(where: { $0.id == id }), let grant = list.grant(for: id, client: client),
            let granted = grant.tools[tool]
        else { return .unknownTool }
        if grant.isPaused { return .paused }
        guard grant.command == entry.command else { return .commandChanged }
        guard let registered = entry.tools.first(where: { $0.name == tool }) else { return .unknownTool }
        return registered.effect == granted ? .unknownTool : .effectChanged
    }
}
