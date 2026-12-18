import ErgonVerify
import Foundation
import Testing
@testable import ErgonConnect

/// Add, update, remove: the client's file ends as it started, for every client and every
/// shape of file `ergon connect` can meet.
@Suite("Connect round trip")
struct RoundTripTests {
    private static let jsonStarts: [String?] = [
        nil,
        "{}",
        "{\n  \"theme\": \"dark\"\n}\n",
        "{\n  \"mcpServers\": {\n    \"files\": {\n      \"command\": \"/usr/local/bin/files\",\n      \"args\": [\"--root\", \"/tmp\"]\n    }\n  },\n  \"theme\": \"dark\"\n}",
        "{\n\t\"mcpServers\": {\n\t\t\"remote\": { \"url\": \"https://example.com/mcp\" }\n\t}\n}\n",
        #"{"mcpServers":{"files":{"command":"/usr/local/bin/files","args":[]}},"numStartups":12}"#,
    ]
    private static let tomlStarts: [String?] = [
        nil,
        "model = \"gpt-5\"\n",
        "model = \"gpt-5\"",
        "# mine\n[mcp_servers.files]\ncommand = \"/usr/local/bin/files\"\nargs = [\"--root\", \"/tmp\"]\n\n[features]\nweb_search = true\n",
    ]
    static let cases: [(Client, String?)] = Client.allCases.flatMap { client in
        (client.format == .toml ? tomlStarts : jsonStarts).map { (client, $0) }
    }

    private func run(_ plan: ConnectPlan) throws { _ = try Connector.apply(plan) }

    @Test(arguments: cases.indices)
    func addUpdateRemoveLeavesTheFileAsItWas(_ index: Int) throws {
        let (client, start) = Self.cases[index]
        let home = try FakeHome()
        defer { home.remove() }
        if let start { try home.write(client, start) }
        for entry in [ServerEntry.catalog(ergon: "/opt/homebrew/bin/ergon"), .app(name: "notes", binary: "/Applications/My Notes.app/Contents/MacOS/Notes")] {
            let moved = ServerEntry(name: entry.name, command: "/Users/someone/.local/bin/other", args: entry.args)
            try run(Connector.plan(client, entry: entry, environment: home.environment))
            #expect(try Connector.servers(client, environment: home.environment)[entry.name] == entry)
            // Update: the same name at another path.
            let update = try Connector.plan(client, entry: moved, environment: home.environment)
            #expect(update.action == .update)
            try run(update)
            let removal = try Connector.planRemoval(client, entry: entry, environment: home.environment)
            #expect(removal.action == .remove && removal.restoresOriginal)
            #expect(removal.deletesFile == (start == nil))
            try run(removal)
            let after = FileManager.default.contents(atPath: home.file(client).path(percentEncoded: false)).map { String(decoding: $0, as: UTF8.self) }
            // connect ends a TOML file with one blank line before its table, so a file that ended
            // with none, one or two line breaks gives the same bytes. Removal leaves one.
            #expect(after == start || (client.format == .toml && after == start.map { $0 + "\n" }), "\(client.rawValue) \(entry.name), start \(String(reflecting: start)) after \(String(reflecting: after)) exact \(removal.restoresOriginal)")
            // A second removal finds nothing to do.
            #expect(try Connector.planRemoval(client, entry: entry, environment: home.environment).action == .unchanged)
        }
    }

    @Test func twoStartsThatGiveTheSameFileGoBackToTheSimplerOne() throws {
        // connect writes the same bytes for a missing file, an empty object and an empty
        // "mcpServers", so removal cannot know which it was. It takes the one with less in it.
        let entry = ServerEntry.catalog(ergon: "/opt/homebrew/bin/ergon")
        for (start, end) in [("{}\n", nil as String?), ("{\n  \"mcpServers\": {}\n}\n", nil),
                             ("{\n  \"theme\": \"dark\",\n  \"mcpServers\": {}\n}\n", "{\n  \"theme\": \"dark\"\n}\n")] {
            let home = try FakeHome()
            defer { home.remove() }
            try home.write(.cursor, start)
            try run(Connector.plan(.cursor, entry: entry, environment: home.environment))
            let removal = try Connector.planRemoval(.cursor, entry: entry, environment: home.environment)
            let backup = try #require(try Connector.apply(removal).backup)
            #expect(FileManager.default.contents(atPath: home.file(.cursor).path(percentEncoded: false)).map { String(decoding: $0, as: UTF8.self) } == end)
            // What is cut is always in the backup beside the file.
            #expect(try String(contentsOf: backup, encoding: .utf8) == removal.old)
        }
    }

    @Test func anEntryChangedByHandIsCutAndSaidNotToBeTheOriginal() throws {
        let home = try FakeHome()
        defer { home.remove() }
        let entry = ServerEntry.catalog(ergon: "/opt/homebrew/bin/ergon")
        try home.write(.cursor, "{\n  \"mcpServers\": {\n    \"ergon\": {\n      \"command\": \"/opt/homebrew/bin/ergon\",\n      \"args\": [\"catalog\", \"mcp\"],\n      \"env\": {\"A\": \"1\"}\n    },\n    \"later\": {\n      \"command\": \"/bin/later\",\n      \"args\": []\n    }\n  }\n}\n")
        let removal = try Connector.planRemoval(.cursor, entry: entry, environment: home.environment)
        #expect(removal.action == .remove && !removal.restoresOriginal && !removal.deletesFile)
        try run(removal)
        #expect(try home.read(.cursor) == "{\n  \"mcpServers\": {\n    \"later\": {\n      \"command\": \"/bin/later\",\n      \"args\": []\n    }\n  }\n}\n")

        // Codex: a table with a key of the user's own, and another table after it.
        try home.write(.codex, "[mcp_servers.ergon]\ncommand = \"/opt/homebrew/bin/ergon\"\nargs = [\"catalog\", \"mcp\"]\nenv = { A = \"1\" }\n\n[mcp_servers.later]\ncommand = \"/bin/later\"\n")
        let codex = try Connector.planRemoval(.codex, entry: entry, environment: home.environment)
        #expect(codex.action == .remove && !codex.restoresOriginal)
        try run(codex)
        #expect(try home.read(.codex) == "[mcp_servers.later]\ncommand = \"/bin/later\"\n")
    }

    @Test func removalKeepsABackupAndACatalogEntryUnderAnotherNameIsFound() throws {
        let home = try FakeHome()
        defer { home.remove() }
        let start = "{\n  \"mcpServers\": {\n    \"ergon-catalog\": {\n      \"command\": \"/opt/homebrew/bin/ergon\",\n      \"args\": [\"catalog\", \"mcp\"]\n    }\n  }\n}\n"
        try home.write(.claudeDesktop, start)
        let removal = try Connector.planRemoval(.claudeDesktop, entry: .catalog(ergon: "/somewhere/else/ergon"), environment: home.environment)
        #expect(removal.action == .remove && removal.entry.name == "ergon-catalog")
        let result = try Connector.apply(removal)
        let backup = try #require(result.backup)
        #expect(try String(contentsOf: backup, encoding: .utf8) == start)
        // No file at all: nothing to remove, nothing created.
        #expect(try Connector.planRemoval(.cursor, entry: .catalog(ergon: "/x/ergon"), environment: home.environment).action == .unchanged)
        #expect(!FileManager.default.fileExists(atPath: home.file(.cursor).path(percentEncoded: false)))
    }
}
