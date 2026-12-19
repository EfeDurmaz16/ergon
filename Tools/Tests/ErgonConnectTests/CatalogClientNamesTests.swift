import ErgonCatalog
import ErgonConnect
import Foundation
import Testing

/// `ergon connect <client>` and `ergon catalog allow --client <client>` take the same names, and
/// a grant made under that name reaches the client that `connect` configured.
@Suite("Connect and catalog agree on clients")
struct CatalogClientNamesTests {
    /// What each client sends as `clientInfo.name`. Codex: codex-rs/codex-mcp rmcp_client.rs at
    /// rust-v0.172.0. Claude Code: recorded live (evidence-catalog/two-clients.json). Cursor: the
    /// editor name is assumed; the CLI sends `Cursor` (see theNameCursorsCLISendsMatchesTheCursorKeyOnly).
    static let sent: [Client: String] = [
        .codex: "codex-mcp-client", .claudeCode: "claude-code", .claudeDesktop: "claude-ai", .cursor: "cursor-vscode",
        .gemini: "gemini-cli-mcp-client",
    ]

    @Test(arguments: Client.allCases)
    func everyConnectNameIsACatalogClientKeyForThatClient(_ client: Client) throws {
        let key = client.rawValue
        #expect(ClientKey.isValid(key))
        #expect(ClientKey.known[key] != nil, "add \(key) to ClientKey.known")
        let name = try #require(Self.sent[client])
        #expect(ClientKey.matches(key: key, clientName: name))
        for other in Client.allCases where other != client {
            #expect(!ClientKey.matches(key: key, clientName: try #require(Self.sent[other])), "\(key) also matches \(other)")
        }
    }

    /// Cursor's CLI (cursor-agent 2026.11.22) sent `Cursor` 1.0.0, recorded with a fake HOME (see
    /// docs/local-catalog.md, "Clients"). The `cursor` key matches it by folding alone.
    @Test func theNameCursorsCLISendsMatchesTheCursorKeyOnly() {
        #expect(ClientKey.matches(key: Client.cursor.rawValue, clientName: "Cursor"))
        for other in Client.allCases where other != .cursor {
            #expect(!ClientKey.matches(key: other.rawValue, clientName: "Cursor"))
        }
    }

    @Test func aGrantUnderTheConnectNameReachesThatClientOnly() throws {
        var list = AllowList()
        let grant = Grant(command: ["/Apps/T", "mcp"], tools: ["read": .read])
        list.clients[Client.claudeCode.rawValue] = ["timesheet": grant]
        #expect(list.grant(for: "timesheet", client: Self.sent[.claudeCode]) == grant)
        #expect(list.grant(for: "timesheet", client: Self.sent[.codex]) == nil)
        #expect(list.grant(for: "timesheet", client: Self.sent[.claudeDesktop]) == nil)
    }

    /// The default `ergon connect` entry is the one that serves the catalog.
    @Test func theDefaultEntryIsTheCatalog() {
        let entry = ServerEntry.catalog(ergon: "/usr/local/bin/ergon")
        #expect(entry.isCatalog)
        #expect(entry.args == ["catalog", "mcp"])
        // A user may add the exposure flag to the entry; it is still the catalog.
        for flag in ["--lazy", "--eager"] {
            #expect(ServerEntry(name: "ergon", command: "/usr/local/bin/ergon", args: ["catalog", "mcp", flag]).isCatalog)
        }
        #expect(!ServerEntry(name: "ergon", command: "/usr/local/bin/ergon", args: ["catalog", "mcp", "--other"]).isCatalog)
    }
}
