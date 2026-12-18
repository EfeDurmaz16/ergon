import Foundation
import Testing

@testable import ErgonAccess

struct JSONEditTests {
    private let path = "/Applications/Time \"Sheet\" é.app/Contents/MacOS/Timesheet"

    private func object(_ text: String) throws -> NSDictionary {
        try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? NSDictionary)
    }

    @Test func addingKeepsEveryOtherByteOfTheUsersFile() throws {
        let original = """
            {
                "preferences": {"theme": "dark", "scale": 1.25},
                "mcpServers": {
                    "zeta": { "command": "/usr/bin/zeta", "args": [], "env": {"A": "{[\\"x\\"]}"} },
                    "alpha": { "command": "alpha" }
                }
            }

            """
        let edited = try JSONEdit.setting("timesheet", command: path, args: ["mcp"], in: original)
        // Nothing the user wrote moved or changed: removing our insertion gives the original back.
        let inserted = "\n    \"timesheet\": { \"command\": \(JSONEdit.quoted(path)), \"args\": [\"mcp\"] },"
        #expect(edited.replacingOccurrences(of: inserted, with: "") == original)
        let servers = try JSONEdit.servers(in: edited)
        #expect(servers["timesheet"]?.command == path && servers["timesheet"]?.args == ["mcp"])
        #expect(servers.keys.sorted() == ["alpha", "timesheet", "zeta"])
    }

    @Test(arguments: ["", "  \n", "{}", "{ }", #"{"other": true}"#, #"{"mcpServers": {}}"#, #"{"mcpServers":{"a":{"command":"a"}}}"#])
    func addingWorksFromEveryStartingShape(_ original: String) throws {
        let edited = try JSONEdit.setting("timesheet", command: path, args: ["mcp"], in: original)
        #expect(try JSONEdit.servers(in: edited)["timesheet"]?.command == path)
        if original.contains("other") { #expect(try object(edited)["other"] as? Bool == true) }
        // Setting it again changes nothing.
        #expect(try JSONEdit.setting("timesheet", command: path, args: ["mcp"], in: edited) == edited)
    }

    @Test func settingAnExistingEntryReplacesOnlyItsValue() throws {
        let original = #"{"mcpServers": {"timesheet": {"command": "/old", "args": ["mcp"], "env": {}}, "b": {"command": "b"}}}"#
        let edited = try JSONEdit.setting("timesheet", command: "/new", args: ["mcp"], in: original)
        #expect(edited == #"{"mcpServers": {"timesheet": { "command": "/new", "args": ["mcp"] }, "b": {"command": "b"}}}"#)
    }

    @Test(arguments: ["first", "middle", "last"])
    func removingTakesOneEntryAndItsComma(_ name: String) throws {
        let original = """
            {
              "mcpServers": {
                "first": { "command": "1" },
                "middle": { "command": "2" },
                "last": { "command": "3" }
              },
              "keep": [1, 2]
            }
            """
        let edited = try JSONEdit.removing(name, from: original)
        #expect(try JSONEdit.servers(in: edited).keys.sorted() == ["first", "last", "middle"].filter { $0 != name })
        #expect(edited.components(separatedBy: "\n").count == original.components(separatedBy: "\n").count - 1)
        #expect(try JSONEdit.removing(name, from: edited) == edited)
    }

    @Test func removingTheOnlyEntryLeavesAnEmptySection() throws {
        let edited = try JSONEdit.removing("a", from: #"{"mcpServers":{"a":{"command":"a"}},"x":1}"#)
        #expect(edited == #"{"mcpServers":{},"x":1}"#)
    }

    @Test(arguments: ["{not json", "[1, 2]", #"{"mcpServers": []}"#, #"{"mcpServers": "x"}"#])
    func aFileThatIsNotTheExpectedShapeIsNeverEdited(_ original: String) {
        #expect(throws: JSONEdit.Failure.unexpectedShape) {
            try JSONEdit.setting("timesheet", command: "/x", args: ["mcp"], in: original)
        }
    }
}

struct TOMLEditTests {
    private let existing = """
        model = "gpt-5"
        # servers
        [mcp_servers.maccy]
        command = "/Applications/Maccy.app/Contents/MacOS/Maccy"
        args = [
          "mcp", # relay
        ]

        [mcp_servers.maccy.env]
        KEY = "[not a table]"

        [mcp_servers."quoted name"]
        command = 'literal\\path'

        [profiles.work]
        model = "o3"

        """

    @Test func readsTablesIncludingMultiLineArraysQuotedNamesAndLiteralStrings() {
        let servers = TOMLEdit.servers(in: existing)
        #expect(servers["maccy"] == .init(command: "/Applications/Maccy.app/Contents/MacOS/Maccy", args: ["mcp"]))
        #expect(servers["quoted name"] == .init(command: "literal\\path", args: []))
        #expect(servers.count == 2)
    }

    @Test func addingAppendsOneTableAndKeepsTheFileAbove() throws {
        let path = "/Applications/Time \"Sheet\" é.app/Contents/MacOS/Time\\sheet"
        let edited = try TOMLEdit.setting("timesheet", command: path, args: ["mcp"], in: existing)
        #expect(edited.hasPrefix(existing))
        #expect(TOMLEdit.servers(in: edited)["timesheet"] == .init(command: path, args: ["mcp"]))
        #expect(try TOMLEdit.setting("timesheet", command: path, args: ["mcp"], in: edited) == edited)
        #expect(try TOMLEdit.removing("timesheet", from: edited) == existing)
        #expect(try TOMLEdit.setting("timesheet", command: path, args: ["mcp"], in: "").hasPrefix("[mcp_servers.timesheet]\n"))
    }

    @Test func removingTakesTheTableWithItsSubTablesAndNothingElse() throws {
        let edited = try TOMLEdit.removing("maccy", from: existing)
        #expect(edited == """
            model = "gpt-5"
            # servers

            [mcp_servers."quoted name"]
            command = 'literal\\path'

            [profiles.work]
            model = "o3"

            """)
    }

    @Test(arguments: [
        "mcp_servers = { a = { command = \"a\" } }\n", "mcp_servers.a.command = \"a\"\n",
        "[mcp_servers]\na = { command = \"a\" }\n",
    ])
    func otherWaysOfListingServersAreNeverEdited(_ original: String) {
        #expect(throws: TOMLEdit.Failure.unsupportedLayout) {
            try TOMLEdit.setting("timesheet", command: "/x", args: ["mcp"], in: original)
        }
    }
}
