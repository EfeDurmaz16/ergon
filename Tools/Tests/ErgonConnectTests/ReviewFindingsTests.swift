import ErgonAdd
import Foundation
import Testing

@testable import ErgonConnect

/// Findings from the write-safety review of 2026-12-19, each with the fix it got.
@Suite("Connect review findings")
struct ConnectReviewFindings {
    /// Codex lets an entry keep its environment in a subtable. Removing the entry takes the
    /// subtable too: left behind, it is a server with no command.
    @Test func removingACodexEntryTakesItsSubtablesToo() throws {
        let text = "[mcp_servers.ergon]\ncommand = \"/e/ergon\"\nargs = [\"catalog\", \"mcp\"]\n\n[mcp_servers.ergon.env]\nA = \"1\"\n\n[other]\nx = 1\n\n[mcp_servers.ergon.tools.x]\ny = 2\n"
        let removed = try #require(TOMLConfig.remove("ergon", in: text))
        #expect(removed.text?.contains("mcp_servers.ergon") == false)
        #expect(removed.text?.contains("A = \"1\"") == false && removed.text?.contains("y = 2") == false)
        #expect(removed.text?.contains("[other]\nx = 1") == true)
        #expect(!removed.exact)
        // A neighbour whose name only starts the same way stays.
        let neighbour = "[mcp_servers.ergon]\ncommand = \"/e/ergon\"\nargs = [\"catalog\", \"mcp\"]\n\n[mcp_servers.ergon.env]\nA = \"1\"\n\n[mcp_servers.ergon-two]\ncommand = \"/x\"\n"
        #expect(TOMLConfig.remove("ergon", in: neighbour)?.text?.contains("[mcp_servers.ergon-two]\ncommand = \"/x\"") == true)
    }

    /// Pointing an entry at a new build must not drop what the user put beside the command.
    @Test func updatingAJSONEntryKeepsItsOtherKeys() throws {
        let text = """
            {
              "mcpServers": {
                "notes": {
                  "command": "/old/Notes",
                  "args": ["mcp"],
                  "env": { "NOTES_TOKEN": "kept" },
                  "disabled": true
                }
              }
            }

            """
        let updated = try JSONConfig.upsert(ServerEntry(name: "notes", command: "/new/Notes", args: ["mcp"]), in: text)
        #expect(updated == text.replacingOccurrences(of: "/old/Notes", with: "/new/Notes"))
        // An entry with a command and no args gets the args after its last key, and keeps the rest.
        let bare = "{\n  \"mcpServers\": {\n    \"notes\": {\n      \"command\": \"/old/Notes\",\n      \"cwd\": \"/w\"\n    }\n  }\n}\n"
        #expect(try JSONConfig.upsert(.app(name: "notes", binary: "/new/Notes"), in: bare)
            == "{\n  \"mcpServers\": {\n    \"notes\": {\n      \"command\": \"/new/Notes\",\n      \"cwd\": \"/w\",\n      \"args\": [\"mcp\"]\n    }\n  }\n}\n")
    }

    /// With --per-app the entry is named after the app. A server of the user's own with that
    /// name is not Ergon's to replace or remove, in either format; doctor judged a bare `npx`
    /// as a missing file and offered to overwrite it.
    @Test func anEntryErgonDidNotWriteIsNeverReplacedOrRemoved() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("ergon-review-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".cursor"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let environment = ClientEnvironment(home: home, variables: [:])
        let ours = ServerEntry.app(name: "notes", binary: "/b/Notes")
        func both(_ client: Client, _ text: String, refused: Bool) throws {
            try text.write(to: environment.configFile(for: client), atomically: true, encoding: .utf8)
            if refused {
                #expect(throws: ConnectError.self) { try Connector.plan(client, entry: ours, environment: environment) }
                #expect(throws: ConnectError.self) { try Connector.planRemoval(client, entry: .app(name: "notes", binary: "/"), environment: environment) }
            } else {
                #expect(try Connector.plan(client, entry: ours, environment: environment).action == .update)
                #expect(try Connector.planRemoval(client, entry: ours, environment: environment).action == .remove)
            }
        }
        try both(.cursor, "{\n  \"mcpServers\": {\n    \"notes\": {\n      \"command\": \"npx\",\n      \"args\": [\"-y\", \"notes-mcp\"],\n      \"env\": { \"TOKEN\": \"s\" }\n    }\n  }\n}\n", refused: true)
        try both(.cursor, "{\n  \"mcpServers\": {\n    \"notes\": { \"url\": \"https://example.com/mcp\" }\n  }\n}\n", refused: true)
        try both(.cursor, "{\n  \"mcpServers\": {\n    \"notes\": {\n      \"command\": \"/a/Notes\",\n      \"args\": [\"mcp\"]\n    }\n  }\n}\n", refused: false)
        try both(.codex, "[mcp_servers.notes]\ncommand = \"npx\"\nargs = [\"-y\", \"notes-mcp\"]\n", refused: true)
        try both(.codex, "[mcp_servers.notes]\nurl = \"https://example.com\"\n", refused: true)
        try both(.codex, "[mcp_servers.notes]\ncommand = \"/a/Notes\"\nargs = [\"mcp\"]\n", refused: false)
        #expect(!ServerEntry(name: "n", command: "npx", args: ["mcp"]).isErgons)
        #expect(ServerEntry.catalog(ergon: "/opt/homebrew/bin/ergon").isErgons)
    }

    /// The table behind a diff is n by m. A one-line edit to a 40,000 line file must not build it.
    @Test func aDiffOfAVeryLongFileStaysSmall() {
        let lines = (0..<40_000).map { "line \($0)" }
        var edited = lines
        edited[20_000] = "changed"
        let diff = unifiedDiff(old: lines.joined(separator: "\n"), new: edited.joined(separator: "\n"), path: "project.pbxproj")
        #expect(diff.contains("-line 20000\n+changed"))
        #expect(diff.split(separator: "\n").count < 12)
        // Two files with nothing in common past the limit: every old line, then every new one.
        let other = (0..<3_000).map { "other \($0)" }
        let whole = unifiedDiff(old: lines.prefix(3_000).joined(separator: "\n"), new: other.joined(separator: "\n"), path: "x")
        #expect(whole.contains("-line 2999\n+other 0"))
    }
}
