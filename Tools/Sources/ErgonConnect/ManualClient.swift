import Foundation

/// A client `ergon connect` does not write a config file for, because its own documentation
/// does not give one stable file and format to write. The developer gets the entry to paste and
/// where that client's documentation says it goes. Read from each client's documentation on
/// 2026-12-19; none of these was confirmed in the running client.
public enum ManualClient: String, CaseIterable, Sendable {
    case vscode, zed, windsurf

    public var displayName: String {
        switch self {
        case .vscode: "VS Code"
        case .zed: "Zed"
        case .windsurf: "Windsurf"
        }
    }

    /// Why ergon does not write the file itself.
    var reason: String {
        switch self {
        case .vscode: "its documentation names more than one file and format (a Copilot file with \"mcpServers\", and an older profile file with \"servers\"), and points to its own Add Server command"
        case .zed: "the entry goes inside Zed's settings file, which can hold comments that ergon's strict JSON writer would refuse or lose, and the documentation gives no path for it"
        case .windsurf: "its documentation now redirects to docs.devin.ai and names a different file than before, and shows no example entry"
        }
    }

    /// Where the documentation says the entry goes, and the way through the client's own UI.
    var place: [String] {
        switch self {
        case .vscode: [
            "File: ~/.copilot/mcp-config.json (or $COPILOT_HOME/mcp-config.json), under \"mcpServers\".",
            "Or in VS Code: run \"MCP: Add Server\", choose \"Command (stdio)\", and give the command and arguments below.",
        ]
        case .zed: [
            "File: Zed's settings file, under \"context_servers\". Open it with the command \"zed: open settings file\".",
            "Or in Zed: Settings, AI, MCP Servers, Add Server, Add Local Server.",
        ]
        case .windsurf: [
            "File: ~/.config/devin/mcp_config.json (user), as its documentation names it today.",
            "Or in the app: the Customize page, MCPs, then open the config file from there.",
            "The documentation shows no example entry; the one below is the common \"mcpServers\" shape and is not confirmed by that page.",
        ]
        }
    }

    var documentation: String {
        switch self {
        case .vscode: "https://code.visualstudio.com/docs/copilot/customization/mcp-servers"
        case .zed: "https://zed.dev/docs/ai/mcp"
        case .windsurf: "https://docs.devin.ai/desktop/cascade/mcp"
        }
    }

    /// The entry as JSON, inside the key the client reads it under.
    public func snippet(_ entry: ServerEntry) -> String {
        var server: [String: Any] = ["command": entry.command, "args": entry.args]
        if self == .vscode { server["type"] = "stdio" }
        let key = self == .zed ? "context_servers" : "mcpServers"
        let data = (try? JSONSerialization.data(withJSONObject: [key: [entry.name: server]], options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// What `ergon connect <client>` prints. Nothing is written anywhere.
    public func answer(_ entry: ServerEntry, removing: Bool = false) -> String {
        var lines = ["ergon connect does not write \(displayName)'s config: \(reason). Nothing was changed."]
        lines.append(removing ? "To disconnect, take the \"\(entry.name)\" entry out by hand:" : "Add this entry yourself:")
        lines += place.map { "  " + $0 }
        lines.append(snippet(entry))
        lines.append("If the file already has that key, add only the \"\(entry.name)\" part inside it. Their documentation: \(documentation)")
        lines.append("Not confirmed in a running \(displayName). Codex, Claude Desktop, Claude Code, Cursor and Gemini CLI are written for you: ergon connect <client>.")
        return lines.joined(separator: "\n")
    }
}
