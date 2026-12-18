import ErgonCatalog
import ErgonConnect
import Foundation
import Testing

/// `ergon connect <client>` and `ergon catalog allow --client <client>` take the same names, and
/// a grant made under that name reaches the client that `connect` configured.
@Suite("Connect and catalog agree on clients")
struct CatalogClientNamesTests {
    /// What each client sends as `clientInfo.name`. Codex: codex-rs/codex-mcp rmcp_client.rs at
    /// rust-v0.172.0. Claude Code: recorded live (evidence-catalog/two-clients.json).
    static let sent: [Client: String] = [
        .codex: "codex-mcp-client", .claudeCode: "claude-code", .claudeDesktop: "claude-ai", .cursor: "cursor-vscode",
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
    }
}
