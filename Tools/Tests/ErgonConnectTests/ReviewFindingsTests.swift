import Foundation
import Testing

@testable import ErgonConnect

/// Findings from the write-safety review of 2026-12-19. Each test states what should hold and is
/// wrapped in `withKnownIssue` while it does not, so the suite stays green and the wrapper starts
/// failing the day the code is fixed. Remove the wrapper with the fix.
@Suite("Connect review findings")
struct ConnectReviewFindings {
    /// Codex lets an entry keep its environment in a subtable. `--remove` cuts the entry's own
    /// table and leaves the subtable, which is then a server with no command.
    @Test func removingACodexEntryTakesItsSubtablesToo() throws {
        let text = "[mcp_servers.ergon]\ncommand = \"/e\"\nargs = []\n\n[mcp_servers.ergon.env]\nA = \"1\"\n\n[other]\nx = 1\n"
        let removed = try #require(TOMLConfig.remove("ergon", in: text))
        withKnownIssue("TOMLConfig.remove ends the table at the next header, which is its own subtable") {
            #expect(removed.text?.contains("mcp_servers.ergon") == false)
        }
        #expect(removed.text?.contains("[other]") == true)
    }

    /// Pointing an entry at a new build must not drop what the user put beside the command. The
    /// TOML edit keeps other keys; the JSON edit replaces the whole entry, `env` included.
    @Test func updatingAJSONEntryKeepsItsOtherKeys() throws {
        let text = """
            {
              "mcpServers": {
                "notes": {
                  "command": "/old/Notes",
                  "args": ["mcp"],
                  "env": { "NOTES_TOKEN": "kept" }
                }
              }
            }

            """
        let updated = try JSONConfig.upsert(ServerEntry(name: "notes", command: "/new/Notes", args: ["mcp"]), in: text)
        #expect(updated.contains("/new/Notes"))
        withKnownIssue("JSONConfig.upsert replaces the whole member value") {
            #expect(updated.contains("NOTES_TOKEN"))
        }
    }
}
