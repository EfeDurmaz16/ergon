import Foundation

/// An AI client whose config file `ergon connect` can edit.
public enum Client: String, CaseIterable, Sendable, Codable {
    case codex
    case claudeDesktop = "claude-desktop"
    case claudeCode = "claude-code"
    case cursor
    /// Gemini CLI. Its user settings file holds `mcpServers` beside its other settings.
    case gemini

    public var displayName: String {
        switch self {
        case .codex: "Codex"
        case .claudeDesktop: "Claude Desktop"
        case .claudeCode: "Claude Code"
        case .cursor: "Cursor"
        case .gemini: "Gemini CLI"
        }
    }

    public enum Format: Sendable { case toml, json }

    public var format: Format { self == .codex ? .toml : .json }

    /// What the user does after the file changed, so the client picks the entry up.
    public var reloadHint: String {
        switch self {
        case .codex: "Start a new Codex session. Running sessions keep the old list."
        case .claudeDesktop: "Quit and reopen Claude Desktop."
        case .claudeCode: "Start a new Claude Code session, then run /mcp to see it."
        case .cursor: "Open Cursor Settings > MCP and check that the server is on."
        case .gemini: "Start a new Gemini CLI session, then run /mcp to see it."
        }
    }
}

/// Where client configs live. Nothing in this module reads the real home on its own: the
/// caller passes it, so tests and dry runs can point at a throwaway folder.
public struct ClientEnvironment: Sendable {
    public var home: URL
    /// Only CODEX_HOME and CLAUDE_CONFIG_DIR are read.
    public var variables: [String: String]

    public init(home: URL, variables: [String: String] = [:]) {
        self.home = home
        self.variables = variables
    }

    /// The process environment: $HOME when set, so a caller can redirect every path.
    public static func current() -> ClientEnvironment {
        let variables = ProcessInfo.processInfo.environment
        let home = variables["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
        return ClientEnvironment(home: URL(filePath: home, directoryHint: .isDirectory), variables: variables)
    }

    private func override(_ name: String) -> URL? {
        guard let value = variables[name], !value.isEmpty else { return nil }
        return URL(filePath: (value as NSString).expandingTildeInPath, directoryHint: .isDirectory)
    }

    /// The folder whose existence means the client was used on this Mac.
    public func folder(for client: Client) -> URL {
        switch client {
        case .codex: override("CODEX_HOME") ?? home.appending(path: ".codex", directoryHint: .isDirectory)
        case .claudeDesktop: home.appending(path: "Library/Application Support/Claude", directoryHint: .isDirectory)
        case .claudeCode: override("CLAUDE_CONFIG_DIR") ?? home
        case .cursor: home.appending(path: ".cursor", directoryHint: .isDirectory)
        case .gemini: home.appending(path: ".gemini", directoryHint: .isDirectory)
        }
    }

    public func configFile(for client: Client) -> URL {
        let folder = folder(for: client)
        return switch client {
        case .codex: folder.appending(path: "config.toml")
        case .claudeDesktop: folder.appending(path: "claude_desktop_config.json")
        case .claudeCode: folder.appending(path: ".claude.json")
        case .cursor: folder.appending(path: "mcp.json")
        case .gemini: folder.appending(path: "settings.json")
        }
    }

    /// True when the client left a trace on this Mac. Claude Code keeps its file in the home
    /// folder itself, so the file is the trace.
    public func isInstalled(_ client: Client) -> Bool {
        let path = (client == .claudeCode ? configFile(for: client) : folder(for: client)).path(percentEncoded: false)
        return FileManager.default.fileExists(atPath: path)
    }
}

/// One stdio MCP server as a client config names it.
public struct ServerEntry: Sendable, Equatable, Codable {
    public var name: String
    public var command: String
    public var args: [String]

    public init(name: String, command: String, args: [String]) {
        self.name = name
        self.command = command
        self.args = args
    }

    /// The single entry that reaches every app the user allowed.
    public static let catalogName = "ergon"
    public static let catalogArguments = ["catalog", "mcp"]

    public static func catalog(ergon: String) -> ServerEntry {
        ServerEntry(name: catalogName, command: ergon, args: catalogArguments)
    }

    /// One app served by its own binary.
    public static func app(name: String, binary: String) -> ServerEntry {
        ServerEntry(name: name, command: binary, args: ["mcp"])
    }

    public var isCatalog: Bool {
        (args == Self.catalogArguments || args == Self.catalogArguments + ["--lazy"] || args == Self.catalogArguments + ["--eager"])
            && (command as NSString).lastPathComponent == "ergon"
    }

    /// True when the entry is one `ergon connect` wrote, told by its form: it carries the
    /// catalog's own name, starts `ergon`, has the catalog's arguments, or starts an app's own
    /// binary with the one argument `mcp`. Anything else in a client's config (a server run
    /// through npx, a script) is the user's, whatever its name, and is never rewritten, removed
    /// or judged.
    public var isErgons: Bool {
        name == Self.catalogName || (command as NSString).lastPathComponent == "ergon" || args == Self.catalogArguments
            || (args == ["mcp"] && command.contains("/"))
    }

    /// Why an existing entry of `name` must be left alone, or nil when Ergon may rewrite or
    /// remove it. `current` is nil for an entry with no command (a remote server).
    static func refusal(name: String, current: ServerEntry?) -> ConnectError? {
        guard let current else {
            guard name != catalogName else { return nil }
            return ConnectError("There is already a server named \"\(name)\" that is not started by a command, so Ergon did not write it. It is left as it is.")
        }
        guard !current.isErgons else { return nil }
        let line = ([current.command] + current.args).joined(separator: " ")
        return ConnectError("There is already a server named \"\(name)\" that Ergon did not write (\(line)). It is left as it is.")
    }
}

public struct ConnectError: Error, CustomStringConvertible, Equatable {
    public var description: String
    public init(_ description: String) { self.description = description }
}
