import ErgonVerify
import Foundation
import Testing
@testable import ErgonConnect

/// A throwaway home folder. Every test in this target reads and writes here, never in the
/// real home: `ClientEnvironment` has no default.
struct FakeHome {
    let root: URL
    var environment: ClientEnvironment

    init(name: String = "home") throws {
        // A space and a quote in the path, as a real user folder can have.
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: "ergon connect '\(UUID().uuidString)'/\(name)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        environment = ClientEnvironment(home: root)
    }

    func file(_ client: Client) -> URL { environment.configFile(for: client) }

    func write(_ client: Client, _ text: String, mode: Int = 0o644) throws {
        let file = file(client)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: file.path(percentEncoded: false))
    }

    func read(_ client: Client) throws -> String { try String(contentsOf: file(client), encoding: .utf8) }

    func siblings(_ client: Client) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: file(client).deletingLastPathComponent().path(percentEncoded: false))) ?? []).sorted()
    }

    func remove() { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
}

private let catalog = ServerEntry.catalog(ergon: "/opt/homebrew/bin/ergon")

@Suite("Connect")
struct ConnectorTests {
    /// Gemini CLI keeps its servers in the settings file it keeps everything else in.
    @Test func geminiGetsItsEntryBesideItsOtherSettingsAndLosesOnlyThat() throws {
        let home = try FakeHome()
        defer { home.remove() }
        #expect(home.file(.gemini).path(percentEncoded: false) == home.root.path(percentEncoded: false) + ".gemini/settings.json")
        #expect(!home.environment.isInstalled(.gemini))
        let before = "{\n  \"theme\": \"Default\",\n  \"mcpServers\": {\n    \"notes\": {\n      \"command\": \"npx\",\n      \"args\": [\"-y\", \"notes-mcp\"]\n    }\n  }\n}\n"
        try home.write(.gemini, before)
        #expect(home.environment.isInstalled(.gemini))
        _ = try Connector.apply(Connector.plan(.gemini, entry: catalog, environment: home.environment))
        let after = try JSON.parse(home.read(.gemini))
        #expect(after["theme"] == "Default" && after["mcpServers"]?["notes"]?["command"] == "npx")
        #expect(after["mcpServers"]?["ergon"]?["command"] == "/opt/homebrew/bin/ergon")
        #expect(after["mcpServers"]?["ergon"]?["args"] == ["catalog", "mcp"] && after["mcpServers"]?["ergon"]?["type"] == nil)
        #expect(try Connector.servers(.gemini, environment: home.environment)["ergon"] == catalog)
        _ = try Connector.apply(Connector.planRemoval(.gemini, entry: catalog, environment: home.environment))
        #expect(try home.read(.gemini) == before)
        // The user's own server of another name is never Ergon's to remove.
        #expect(throws: ConnectError.self) { try Connector.planRemoval(.gemini, entry: ServerEntry(name: "notes", command: "x", args: []), environment: home.environment) }
        // A settings file with comments is not plain JSON: refused, and left as it is.
        let commented = "{\n  // my theme\n  \"theme\": \"Default\"\n}\n"
        try home.write(.gemini, commented)
        #expect(throws: ConnectError.self) { try Connector.plan(.gemini, entry: catalog, environment: home.environment) }
        #expect(try home.read(.gemini) == commented)
    }

    @Test func putsEachClientsFileWhereThatClientReadsIt() throws {
        let home = try FakeHome()
        defer { home.remove() }
        let base = home.root.path(percentEncoded: false)
        #expect(home.file(.codex).path(percentEncoded: false) == base + ".codex/config.toml")
        #expect(home.file(.claudeDesktop).path(percentEncoded: false) == base + "Library/Application Support/Claude/claude_desktop_config.json")
        #expect(home.file(.claudeCode).path(percentEncoded: false) == base + ".claude.json")
        #expect(home.file(.cursor).path(percentEncoded: false) == base + ".cursor/mcp.json")
        let moved = ClientEnvironment(home: home.root, variables: ["CODEX_HOME": "/tmp/x/codex", "CLAUDE_CONFIG_DIR": "/tmp/x/claude"])
        #expect(moved.configFile(for: .codex).path(percentEncoded: false) == "/tmp/x/codex/config.toml")
        #expect(moved.configFile(for: .claudeCode).path(percentEncoded: false) == "/tmp/x/claude/.claude.json")
    }

    @Test func createsMissingFilesWithoutABackup() throws {
        let home = try FakeHome()
        defer { home.remove() }
        for client in Client.allCases {
            #expect(!home.environment.isInstalled(client))
            let plan = try Connector.plan(client, entry: catalog, environment: home.environment)
            #expect(plan.action == .create)
            #expect(plan.diff.hasPrefix("--- /dev/null\n+++ b/"))
            // Planning alone writes nothing.
            #expect(!FileManager.default.fileExists(atPath: home.file(client).path(percentEncoded: false)))
            let result = try Connector.apply(plan)
            #expect(result.backup == nil)
            #expect(try Connector.servers(client, environment: home.environment) == ["ergon": catalog])
            #expect(home.siblings(client).filter { $0.contains("ergon-") } == [])
            #expect(home.environment.isInstalled(client))
        }
        // Claude Code names the transport; the others do not.
        #expect(try JSON.parse(home.read(.claudeCode))["mcpServers"]?["ergon"]?["type"] == "stdio")
        #expect(try JSON.parse(home.read(.cursor))["mcpServers"]?["ergon"]?["type"] == nil)
        #expect(try home.read(.codex).contains("[mcp_servers.ergon]\n"))
    }

    /// What `claude mcp add --scope user ergon -- <ergon> catalog mcp` (Claude Code 2.1.340, fake
    /// HOME) wrote: the same entry as `ergon connect`, plus an empty `env`. Connect reads it as
    /// the catalog entry, so it does not add a second one. See docs/local-catalog.md, "Clients".
    @Test func anEntryClaudeMcpAddWroteIsTheSameEntry() throws {
        let home = try FakeHome()
        defer { home.remove() }
        try home.write(.claudeCode, """
            {"firstStartTime": "2026-12-18T21:56:00.000Z", "mcpServers": {"ergon": {"type": "stdio",
             "command": "/opt/homebrew/bin/ergon", "args": ["catalog", "mcp"], "env": {}}}}
            """)
        #expect(try Connector.servers(.claudeCode, environment: home.environment) == ["ergon": catalog])
        #expect(try Connector.plan(.claudeCode, entry: catalog, environment: home.environment).action == .unchanged)
    }

    @Test func backsUpTheOldFileAndKeepsItsMode() throws {
        let home = try FakeHome()
        defer { home.remove() }
        let old = "{\n  \"mcpServers\": {\n    \"keep\": {\"command\": \"keep-me\", \"args\": []}\n  },\n  \"secret\": \"s3\"\n}\n"
        try home.write(.claudeDesktop, old, mode: 0o600)
        let plan = try Connector.plan(.claudeDesktop, entry: catalog, environment: home.environment)
        #expect(plan.action == .add)
        #expect(plan.diff.contains("+    \"ergon\": {"))
        // The one removed line is the last server, which gains a comma. Nothing else is touched.
        #expect(plan.diff.split(separator: "\n").filter { $0.hasPrefix("-") && !$0.hasPrefix("---") } == ["-    \"keep\": {\"command\": \"keep-me\", \"args\": []}"])
        let result = try Connector.apply(plan, now: Date(timeIntervalSince1970: 0))
        let backup = try #require(result.backup)
        #expect(backup.lastPathComponent.hasPrefix("claude_desktop_config.json.ergon-backup-19"))
        #expect(try String(contentsOf: backup, encoding: .utf8) == old)
        for url in [backup, home.file(.claudeDesktop)] {
            let mode = try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.posixPermissions] as? Int
            #expect(mode == 0o600)
        }
        let servers = try Connector.servers(.claudeDesktop, environment: home.environment)
        #expect(servers["keep"]?.command == "keep-me")
        #expect(servers["ergon"] == catalog)
        #expect(try JSON.parse(home.read(.claudeDesktop))["secret"] == "s3")
        // No temporary file is left behind.
        #expect(home.siblings(.claudeDesktop) == [backup.lastPathComponent, "claude_desktop_config.json"].sorted())
    }

    @Test func aSecondRunWritesNothing() throws {
        let home = try FakeHome()
        defer { home.remove() }
        for client in Client.allCases {
            try home.write(client, client.format == .toml ? "model = \"x\"\n" : "{\"a\": 1}")
            _ = try Connector.apply(Connector.plan(client, entry: catalog, environment: home.environment))
            let before = try home.read(client)
            let files = home.siblings(client)
            let again = try Connector.plan(client, entry: catalog, environment: home.environment)
            #expect(again.action == .unchanged)
            #expect(again.diff == "")
            #expect(try Connector.apply(again).backup == nil)
            #expect(try home.read(client) == before)
            #expect(home.siblings(client) == files)
        }
    }

    @Test func updatesAnEntryThatPointsAtAnotherBinary() throws {
        let home = try FakeHome()
        defer { home.remove() }
        try home.write(.codex, "[mcp_servers.ergon]\ncommand = \"/old\"\nargs = [\"catalog\", \"mcp\"]\n\n[mcp_servers.other]\ncommand = \"o\"\n")
        let plan = try Connector.plan(.codex, entry: catalog, environment: home.environment)
        #expect(plan.action == .update)
        #expect(plan.diff.contains("-command = \"/old\"\n+command = \"/opt/homebrew/bin/ergon\"\n"))
        _ = try Connector.apply(plan)
        #expect(try Connector.servers(.codex, environment: home.environment)["other"]?.command == "o")
    }

    @Test func refusesWhenTheFileChangedAfterPlanning() throws {
        let home = try FakeHome()
        defer { home.remove() }
        try home.write(.claudeCode, "{\"numStartups\": 1}")
        let plan = try Connector.plan(.claudeCode, entry: catalog, environment: home.environment)
        // Claude Code rewrites this file while it runs.
        try home.write(.claudeCode, "{\"numStartups\": 2}")
        #expect(throws: ConnectError.self) { try Connector.apply(plan) }
        #expect(try home.read(.claudeCode) == "{\"numStartups\": 2}")
        #expect(home.siblings(.claudeCode) == [".claude.json"])
        // The same for a file that appeared, or went away, in between.
        let fresh = try Connector.plan(.cursor, entry: catalog, environment: home.environment)
        try home.write(.cursor, "{}")
        #expect(throws: ConnectError.self) { try Connector.apply(fresh) }
        #expect(try home.read(.cursor) == "{}")
    }

    @Test func leavesAnUneditableFileExactlyAsItIs() throws {
        let home = try FakeHome()
        defer { home.remove() }
        try home.write(.cursor, "{ \"mcpServers\": { broken")
        #expect(throws: ConnectError.self) { try Connector.plan(.cursor, entry: catalog, environment: home.environment) }
        #expect(throws: ConnectError.self) { try Connector.servers(.cursor, environment: home.environment) }
        #expect(try home.read(.cursor) == "{ \"mcpServers\": { broken")
        #expect(home.siblings(.cursor) == ["mcp.json"])

        try FileManager.default.createDirectory(at: home.file(.codex), withIntermediateDirectories: true)
        #expect(throws: ConnectError.self) { try Connector.plan(.codex, entry: catalog, environment: home.environment) }

        let file = home.file(.claudeDesktop)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([0x7B, 0xFF, 0xFE, 0x7D]).write(to: file)
        #expect(throws: ConnectError.self) { try Connector.plan(.claudeDesktop, entry: catalog, environment: home.environment) }
        #expect(try Data(contentsOf: file) == Data([0x7B, 0xFF, 0xFE, 0x7D]))
    }

    @Test func writesThroughASymlinkedConfig() throws {
        let home = try FakeHome()
        defer { home.remove() }
        // Dotfile managers link the config into a repository.
        let real = home.root.appending(path: "dotfiles/codex.toml")
        try FileManager.default.createDirectory(at: real.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "model = \"x\"\n".write(to: real, atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: home.file(.codex).deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: home.file(.codex), withDestinationURL: real)
        let result = try Connector.apply(Connector.plan(.codex, entry: catalog, environment: home.environment))
        let link = try FileManager.default.attributesOfItem(atPath: home.file(.codex).path(percentEncoded: false))[.type] as? FileAttributeType
        #expect(link == .typeSymbolicLink)
        #expect(try String(contentsOf: real, encoding: .utf8).hasPrefix("model = \"x\"\n\n[mcp_servers.ergon]\n"))
        #expect(result.backup?.deletingLastPathComponent().lastPathComponent == "dotfiles")
    }

    @Test func tellsTheCatalogEntryFromAnAppEntry() {
        #expect(catalog.isCatalog)
        #expect(ServerEntry(name: "anything", command: "/x/y/ergon", args: ["catalog", "mcp"]).isCatalog)
        #expect(!ServerEntry.app(name: "timesheet", binary: "/x/Timesheet").isCatalog)
        #expect(!ServerEntry(name: "ergon", command: "/x/ergon", args: ["mcp"]).isCatalog)
    }

    @Test func aCatalogEntryWrittenByHandIsUpdatedNotDoubled() throws {
        let home = try FakeHome()
        defer { home.remove() }
        // The quickstart's block, with an ergon that has since moved.
        try home.write(.codex, """
            [mcp_servers.ergon-catalog]
            command = "/old/place/ergon"
            args = ["catalog", "mcp"]

            """)
        let plan = try Connector.plan(.codex, entry: catalog, environment: home.environment)
        #expect(plan.action == .update)
        #expect(plan.entry.name == "ergon-catalog")
        try Connector.apply(plan)
        let servers = try Connector.servers(.codex, environment: home.environment)
        #expect(servers.keys.sorted() == ["ergon-catalog"])
        #expect(servers["ergon-catalog"]?.command == "/opt/homebrew/bin/ergon")
        #expect(try Connector.plan(.codex, entry: catalog, environment: home.environment).action == .unchanged)
    }

    /// For a client ergon does not write a file for, the developer gets the exact entry and where it goes.
    @Test func aClientWeDoNotWriteGetsTheEntryToPaste() throws {
        let entry = ServerEntry.catalog(ergon: "/usr/local/bin/ergon")
        for client in ManualClient.allCases {
            #expect(Client(rawValue: client.rawValue) == nil)
            let object = try #require(try JSONSerialization.jsonObject(with: Data(client.snippet(entry).utf8)) as? [String: [String: [String: Any]]])
            let server = try #require(object[client == .zed ? "context_servers" : "mcpServers"]?["ergon"])
            #expect(server["command"] as? String == "/usr/local/bin/ergon" && server["args"] as? [String] == entry.args)
            #expect((server["type"] as? String) == (client == .vscode ? "stdio" : nil))
            let answer = client.answer(entry)
            #expect(answer.contains("Nothing was changed") && answer.contains("Not confirmed in a running") && answer.contains("https://"))
            #expect(!answer.contains("\u{2014}"))
        }
        #expect(ManualClient.zed.answer(entry).contains("zed: open settings file"))
        #expect(ManualClient.vscode.answer(entry, removing: true).contains("take the \"ergon\" entry out by hand"))
    }
}
