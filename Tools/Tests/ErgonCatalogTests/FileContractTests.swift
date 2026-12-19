import ErgonCatalog
import Foundation
import Testing

/// The two catalog files are a contract with readers outside this package, such as the in-app
/// access pane in ErgonMCP, which keeps its own copy of these types. The writers' exact output is
/// pinned here, so any change to it fails. See docs/local-catalog.md, "File contract".
@Suite("Catalog file contract")
struct FileContractTests {
    let catalog = TempCatalog()

    func text(_ path: String) throws -> String {
        try String(contentsOf: catalog.root.appending(path: path), encoding: .utf8)
    }

    @Test func allowedJSONIsByteForByteStable() throws {
        defer { catalog.remove() }
        let launch = LaunchTarget(bundleID: "com.example.Timesheet", appPath: "/Applications/Timesheet.app", socket: "/tmp/ergon-501/Timesheet.sock")
        try catalog.store.save(AllowList(
            apps: ["timesheet": Grant(command: ["/Applications/Timesheet.app/Contents/MacOS/Timesheet", "mcp"], tools: ["hoursLogged": .read])],
            clients: ["codex": ["timesheet": Grant(
                command: ["/Applications/Timesheet.app/Contents/MacOS/Timesheet", "mcp"],
                tools: ["hoursLogged": .read, "logMinutes": .write], launch: launch)]]))
        #expect(try text("allowed.json") == #"""
            {
              "apps" : {
                "timesheet" : {
                  "command" : [
                    "/Applications/Timesheet.app/Contents/MacOS/Timesheet",
                    "mcp"
                  ],
                  "tools" : {
                    "hoursLogged" : "read"
                  }
                }
              },
              "clients" : {
                "codex" : {
                  "timesheet" : {
                    "command" : [
                      "/Applications/Timesheet.app/Contents/MacOS/Timesheet",
                      "mcp"
                    ],
                    "launch" : {
                      "appPath" : "/Applications/Timesheet.app",
                      "bundleID" : "com.example.Timesheet",
                      "socket" : "/tmp/ergon-501/Timesheet.sock"
                    },
                    "tools" : {
                      "hoursLogged" : "read",
                      "logMinutes" : "write"
                    }
                  }
                }
              },
              "format" : 1
            }

            """#)
    }

    @Test func anAppEntryIsByteForByteStableAndOmitsUnsetFields() throws {
        defer { catalog.remove() }
        try catalog.store.write(AppEntry(
            id: "coteditor", name: "CotEditor", command: ["/usr/local/bin/coteditor-host"], sdk: "0.1.0",
            tools: [AppEntry.Tool(name: "countWords", effect: .read, description: "Count words")]))
        #expect(try text("apps/coteditor.json") == #"""
            {
              "command" : [
                "/usr/local/bin/coteditor-host"
              ],
              "format" : 1,
              "id" : "coteditor",
              "name" : "CotEditor",
              "sdk" : "0.1.0",
              "tools" : [
                {
                  "description" : "Count words",
                  "effect" : "read",
                  "name" : "countWords"
                }
              ]
            }

            """#)
    }

    /// What a reader that knows only format 1 as first shipped declares: `apps`, `clients`,
    /// and a grant of `command` and `tools`. Unknown keys such as `launch` are ignored.
    private struct OldGrant: Decodable, Equatable {
        var command: [String]
        var tools: [String: String]
    }

    private struct OldAllowList: Decodable {
        var format: Int
        var apps: [String: OldGrant]
        var clients: [String: [String: OldGrant]]?
    }

    private struct OldEntry: Decodable {
        var format: Int
        var id: String
        var name: String
        var command: [String]
        var sdk: String
        var tools: [[String: String]]
    }

    @Test func theLaunchGrantIsAdditiveForAnOlderReader() throws {
        defer { catalog.remove() }
        let command = ["/Apps/T", "mcp"]
        try catalog.register(AppEntry(
            id: "timesheet", name: "Timesheet", command: command,
            tools: [AppEntry.Tool(name: "log", effect: .write)], bundleID: "com.example.T", appPath: "/Apps/T.app",
            socket: "/tmp/t.sock"))
        try catalog.store.allow("timesheet", writes: true, client: "codex", launch: true)
        let list = try JSONDecoder().decode(OldAllowList.self, from: Data(text("allowed.json").utf8))
        #expect(list.format == 1)
        #expect(list.clients?["codex"]?["timesheet"] == OldGrant(command: command, tools: ["log": "write"]))
        let entry = try JSONDecoder().decode(OldEntry.self, from: Data(text("apps/timesheet.json").utf8))
        #expect(entry.format == 1 && entry.tools.first?["effect"] == "write")

        // And the other way: a grant written without `launch` reads as no launch.
        let old = #"{"format":1,"apps":{"timesheet":{"command":["/Apps/T","mcp"],"tools":{"log":"write"}}}}"#
        let decoded = try JSONDecoder().decode(AllowList.self, from: Data(old.utf8))
        #expect(decoded.apps["timesheet"]?.launch == nil)
        #expect(decoded.clients.isEmpty)
    }

    /// `paused` is written only when true, as the last key of its grant, and an older reader
    /// decodes the grant as before (it ignores the key, so it would serve the grant).
    @Test func aPausedGrantIsByteForByteStableAndAdditive() throws {
        defer { catalog.remove() }
        let command = ["/Apps/T", "mcp"]
        try catalog.register(AppEntry(
            id: "timesheet", name: "Timesheet", command: command, tools: [AppEntry.Tool(name: "hours", effect: .read)]))
        try catalog.store.allow("timesheet", client: "codex")
        #expect(try catalog.store.setPaused(true, app: "timesheet", client: "codex"))
        #expect(try text("allowed.json") == #"""
            {
              "apps" : {

              },
              "clients" : {
                "codex" : {
                  "timesheet" : {
                    "command" : [
                      "/Apps/T",
                      "mcp"
                    ],
                    "paused" : true,
                    "tools" : {
                      "hours" : "read"
                    }
                  }
                }
              },
              "format" : 1
            }

            """#)
        let old = try JSONDecoder().decode(OldAllowList.self, from: Data(text("allowed.json").utf8))
        #expect(old.clients?["codex"]?["timesheet"] == OldGrant(command: command, tools: ["hours": "read"]))

        // Resuming removes the key, so the file is what it was before the pause.
        #expect(try catalog.store.setPaused(false, app: "timesheet", client: "codex"))
        #expect(try !text("allowed.json").contains("paused"))
        let decoded = try JSONDecoder().decode(AllowList.self, from: Data(text("allowed.json").utf8))
        #expect(decoded.clients["codex"]?["timesheet"]?.paused == nil)
    }
}
