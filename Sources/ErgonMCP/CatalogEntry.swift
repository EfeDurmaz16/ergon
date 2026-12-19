import ErgonCore
import Foundation

/// One installed app's entry in the per-user Ergon catalog: what `ergon catalog` shows the user
/// and what `ergon catalog mcp` launches once the user allows the app.
///
/// Only the app writes its entry, to `apps/<id>.json` in the catalog directory. Only the user
/// writes the allowlist, with `ergon catalog allow`. A registered app is not reachable until then.
public struct CatalogEntry: Codable, Equatable, Sendable {
    /// One tool of the app, as the catalog lists it.
    public struct Tool: Codable, Equatable, Sendable {
        /// The app's own name for the tool.
        public var name: String
        /// `read` or `write`.
        public var effect: String
        public var description: String

        /// A tool record.
        public init(name: String, effect: String, description: String) {
            self.name = name
            self.effect = effect
            self.description = description
        }
    }

    /// The format number this version writes. An entry with another number is skipped.
    package static let currentFormat = 1

    /// The format number of this entry.
    public var format: Int
    /// Lowercase letters, digits and single hyphens, from the server name. Tool names in the
    /// catalog are `<id>__<tool>`.
    public var id: String
    /// The server name the app passes to `serveIfRequested`.
    public var name: String
    /// The executable and the arguments that start the app's MCP server, `mcp` included.
    public var command: [String]
    /// The Ergon version the app was built with.
    public var sdk: String
    /// The tools the app serves.
    public var tools: [Tool]
    /// The app's bundle identifier, when the executable is inside an app bundle. With `socket`,
    /// it lets `ergon catalog` open the app for a write when the user allowed that (`--launch`).
    public var bundleID: String?
    /// The `.app` bundle path, used to open the app when there is no bundle identifier.
    public var appPath: String?
    /// The live socket the running app listens on, when the app serves one. Its writes are
    /// approved in the open app, so they fail while it is closed.
    public var socket: String?

    /// An entry for the current format. The id is made from `name`.
    public init(
        name: String, command: [String], tools: [Tool], bundleID: String? = nil, appPath: String? = nil,
        socket: String? = nil
    ) {
        format = Self.currentFormat
        id = Self.id(for: name)
        self.name = name
        self.command = command
        sdk = MCPServer.sdkVersion
        self.tools = tools.sorted { $0.name < $1.name }
        self.bundleID = bundleID
        self.appPath = appPath
        self.socket = socket
    }

    /// Kebab case with no underscores, so `<id>__<tool>` splits at its first `__`.
    /// `MaccyTesting` becomes `maccy-testing`, `My App` becomes `my-app`.
    public static func id(for name: String) -> String {
        let characters = Array(name)
        var spaced = ""
        for (index, character) in characters.enumerated() {
            if character.isUppercase, index > 0 {
                let previous = characters[index - 1]
                let next = index + 1 < characters.count ? characters[index + 1] : nil
                if previous.isLowercase || previous.isNumber || (previous.isUppercase && next?.isLowercase == true) {
                    spaced.append("-")
                }
            }
            spaced.append(character)
        }
        var folded = ""
        for scalar in spaced.lowercased().unicodeScalars {
            if (scalar >= "a" && scalar <= "z") || (scalar >= "0" && scalar <= "9") {
                folded.unicodeScalars.append(scalar)
            } else if !folded.isEmpty, !folded.hasSuffix("-") {
                folded.append("-")
            }
        }
        var id = String(folded.prefix(32))
        while id.hasSuffix("-") { id.removeLast() }
        if let first = id.unicodeScalars.first, !(first >= "a" && first <= "z") { id = "app-" + id }
        return id.isEmpty ? "app" : id
    }

    /// `$ERGON_CATALOG_DIR`, or `~/Library/Application Support/Ergon/Catalog`. A sandboxed app
    /// resolves the second inside its container and may not write the first, so it cannot share
    /// this catalog; such an app is registered with `ergon catalog register`, which runs
    /// `mcp --register` with `ERGON_CATALOG_PRINT=1` and writes the entry the app prints.
    ///
    /// Inside a test process the default is `TestFolders.root/Catalog`, never the user's catalog.
    public static func directory(
        environment: [String: String] = ProcessInfo.processInfo.environment, testRun: Bool = TestFolders.isTestRun
    ) throws -> URL {
        if let override = environment["ERGON_CATALOG_DIR"], !override.isEmpty {
            return URL(filePath: override, directoryHint: .isDirectory)
        }
        if testRun { return TestFolders.root.appending(path: "Catalog", directoryHint: .isDirectory) }
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return base.appending(path: "Ergon/Catalog", directoryHint: .isDirectory)
    }

    /// The bytes of `apps/<id>.json`: sorted, pretty-printed JSON and a newline.
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(self)
        data.append(0x0A)
        return data
    }

    /// Writes `apps/<id>.json` when it is missing or differs. Returns true when it wrote.
    @discardableResult
    public func register(in directory: URL) throws -> Bool {
        let apps = directory.appending(path: "apps", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(
            at: apps, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = apps.appending(path: id + ".json")
        let data = try encoded()
        if let existing = try? Data(contentsOf: file), existing == data { return false }
        try data.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return true
    }
}

extension MCPServer {
    /// The entry for an app's selected actions.
    static func catalogEntry(
        name: String, actions: [DynamicTool], reads: Set<String>, writes: Set<String>, command: [String],
        liveSocket: String? = nil, bundle: Bundle = .main
    ) throws -> CatalogEntry {
        let selected = reads.union(writes)
        let tools = try ActionRuntime.describe(actions).filter { selected.contains($0.name) }.map {
            CatalogEntry.Tool(name: $0.name, effect: writes.contains($0.name) ? "write" : "read", description: $0.description)
        }
        let appPath = bundle.bundleURL.pathExtension == "app" ? bundle.bundleURL.resolvingSymlinksInPath().path : nil
        var socket: String?
        #if canImport(Darwin)
        if let liveSocket { socket = try? LiveSocket.path(for: liveSocket) }
        #endif
        return CatalogEntry(
            name: name, command: command, tools: tools, bundleID: appPath == nil ? nil : bundle.bundleIdentifier,
            appPath: appPath, socket: socket)
    }

    /// This process's own executable, resolved, or nil when it cannot be found.
    nonisolated static func ownExecutable() -> String? {
        if let url = Bundle.main.executableURL { return url.resolvingSymlinksInPath().path }
        guard let first = CommandLine.arguments.first, first.hasPrefix("/") else { return nil }
        return URL(filePath: first).resolvingSymlinksInPath().path
    }
}
