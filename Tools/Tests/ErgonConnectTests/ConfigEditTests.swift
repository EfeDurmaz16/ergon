import ErgonVerify
import Foundation
import Testing
@testable import ErgonConnect

private let catalog = ServerEntry.catalog(ergon: "/opt/homebrew/bin/ergon")

@Suite("JSON client config")
struct JSONConfigTests {
    @Test func createsAFileThatDoesNotExist() throws {
        let text = try JSONConfig.upsert(catalog, in: nil)
        #expect(text == """
            {
              "mcpServers": {
                "ergon": {
                  "command": "/opt/homebrew/bin/ergon",
                  "args": ["catalog", "mcp"]
                }
              }
            }

            """)
        #expect(try JSONConfig.servers(in: text) == ["ergon": catalog])
        #expect(try JSONConfig.upsert(catalog, in: "  \n") == text)
    }

    @Test func addsBesideOtherServersWithoutTouchingThem() throws {
        let old = """
            {
              "preferences": { "theme":"dark",   "sidebar" : true },
              "mcpServers": {
                "filesystem": {
                  "command": "npx",
                  "args": ["-y", "@modelcontextprotocol/server-filesystem", "/Users/me/My Desk"],
                  "env": {"BRACE": "}{", "QUOTE": "a \\"b\\" ]"}
                },
                "remote": {"type": "http", "url": "https://example.com/mcp", "headers": {"X": "y"}}
              },
              "coworkUserFilesPath": "/Users/me/Files"
            }
            """
        let new = try JSONConfig.upsert(catalog, in: old)
        // Everything up to the end of the last existing server is the same bytes.
        let marker = #""headers": {"X": "y"}}"#
        let cut = try #require(old.range(of: marker)).upperBound
        #expect(new.hasPrefix(old[..<cut]))
        #expect(new.hasSuffix("\n  },\n  \"coworkUserFilesPath\": \"/Users/me/Files\"\n}"))
        #expect(new.contains("""
            ,
                "ergon": {
                  "command": "/opt/homebrew/bin/ergon",
                  "args": ["catalog", "mcp"]
                }
              },
            """))
        // Only the new entry differs for a JSON reader.
        var expected = try JSON.parse(old).objectValue!
        var servers = expected["mcpServers"]!.objectValue!
        servers["ergon"] = ["command": "/opt/homebrew/bin/ergon", "args": ["catalog", "mcp"]]
        expected["mcpServers"] = .object(servers)
        #expect(try JSON.parse(new) == .object(expected))
        // Remote servers have no command and are not listed as stdio servers.
        #expect(try JSONConfig.servers(in: new).keys.sorted() == ["ergon", "filesystem"])
    }

    @Test func aSecondRunChangesNothing() throws {
        for old in [nil, "{}", #"{"mcpServers":{}}"#, "{\n\t\"a\": 1\n}\n", #"{"mcpServers":{"x":{"command":"y"}},"z":[1,{"q":"}"}]}"#] {
            let once = try JSONConfig.upsert(catalog, in: old)
            #expect(try JSONConfig.upsert(catalog, in: once) == once)
            #expect(try JSONConfig.servers(in: once)["ergon"] == catalog)
            if let old, let before = try JSON.parse(old).objectValue {
                // Every key that was there is still there with the same value, except mcpServers.
                let after = try JSON.parse(once).objectValue!
                for (key, value) in before where key != "mcpServers" { #expect(after[key] == value) }
                for (name, value) in before["mcpServers"]?.objectValue ?? [:] { #expect(after["mcpServers"]?[name] == value) }
            }
        }
    }

    @Test func addsTheServersObjectWhenTheFileHasNone() throws {
        let old = "{\n    \"numStartups\": 76,\n    \"tips\": {\"a\": 1}\n}\n"
        let new = try JSONConfig.upsert(catalog, in: old, type: "stdio")
        #expect(new == """
            {
                "numStartups": 76,
                "tips": {"a": 1},
                "mcpServers": {
                    "ergon": {
                        "type": "stdio",
                        "command": "/opt/homebrew/bin/ergon",
                        "args": ["catalog", "mcp"]
                    }
                }
            }

            """)
    }

    @Test func keepsTabsAndOneLineFiles() throws {
        let tabs = try JSONConfig.upsert(catalog, in: "{\n\t\"mcpServers\": {\n\t\t\"a\": {\"command\": \"b\"}\n\t}\n}")
        #expect(tabs.contains("\n\t\t\"ergon\": {\n\t\t\t\"command\""))
        let oneLine = try JSONConfig.upsert(catalog, in: #"{"mcpServers":{"a":{"command":"b"}}}"#)
        #expect(oneLine.hasPrefix(#"{"mcpServers":{"a":{"command":"b"},"#))
        #expect(try JSONConfig.servers(in: oneLine).count == 2)
    }

    @Test func updatesOnlyAnEntryThatPointsElsewhere() throws {
        let old = """
            {
              "mcpServers": {
                "ergon": { "command": "/old/ergon", "args": ["catalog", "mcp"], "disabled": true },
                "other": { "command": "x" }
              }
            }
            """
        let new = try JSONConfig.upsert(catalog, in: old)
        #expect(try JSONConfig.servers(in: new)["ergon"] == catalog)
        #expect(new.hasSuffix(",\n    \"other\": { \"command\": \"x\" }\n  }\n}"))
        // Same command and arguments: extra keys the user added are kept and nothing is written.
        let same = old.replacingOccurrences(of: "/old/ergon", with: "/opt/homebrew/bin/ergon")
        #expect(try JSONConfig.upsert(catalog, in: same) == same)
    }

    @Test func escapesPathsWithSpacesQuotesAndUnicode() throws {
        let entry = ServerEntry.app(name: "my-app", binary: "/Users/me/My \"Apps\"/Caf\u{E9} \\ \u{1F600}/App.app/Contents/MacOS/App")
        let text = try JSONConfig.upsert(entry, in: #"{"mcpServers": {}}"#)
        #expect(try JSONConfig.servers(in: text) == ["my-app": entry])
        #expect(try JSONConfig.upsert(entry, in: text) == text)
    }

    @Test func readsPastAByteOrderMark() throws {
        let text = try JSONConfig.upsert(catalog, in: "\u{FEFF}{\"a\": 1}")
        #expect(text.hasPrefix("\u{FEFF}{\"a\": 1,"))
    }

    @Test func refusesWhatItCannotEditSafely() {
        for bad in ["{", "{\"mcpServers\": {,}}", "[]", "\"text\"", "{\"mcpServers\": []}", "{\"mcpServers\": \"x\"}", "{'a': 1}", "{\"a\": 1,}"] {
            #expect(throws: ConnectError.self, "\(bad)") { try JSONConfig.upsert(catalog, in: bad) }
        }
        #expect(throws: ConnectError.self) { try JSONConfig.servers(in: "{ nope") }
    }
}

@Suite("Codex config.toml")
struct TOMLConfigTests {
    static let existing = """
        model = "gpt-5.6"   # [not a table]
        approval_policy = "on-request"

        [mcp_servers.mobbin]
        url = "https://example.com/mcp"

        [mcp_servers."node repl"]
        command = "node"
        args = [
          "--experimental-strip-types",  # a ] in a comment
          "repl.ts",
        ]

        [mcp_servers."node repl".env]
        KEY = "[value]"
        """

    @Test func createsAFileThatDoesNotExist() throws {
        #expect(try TOMLConfig.upsert(catalog, in: nil) == """
            [mcp_servers.ergon]
            command = "/opt/homebrew/bin/ergon"
            args = ["catalog", "mcp"]
            startup_timeout_sec = 30

            """)
    }

    @Test func appendsATableAndKeepsEveryExistingByte() throws {
        let new = try TOMLConfig.upsert(catalog, in: Self.existing)
        #expect(new.hasPrefix(Self.existing + "\n\n[mcp_servers.ergon]\n"))
        #expect(try TOMLConfig.upsert(catalog, in: new) == new)
        let servers = TOMLConfig.servers(in: new)
        #expect(servers["ergon"] == catalog)
        #expect(servers["node repl"] == ServerEntry(name: "node repl", command: "node", args: ["--experimental-strip-types", "repl.ts"]))
        #expect(servers["mobbin"] == nil)
        // A file that already ends in a blank line gets no second one.
        #expect(try TOMLConfig.upsert(catalog, in: "a = 1\n\n") == "a = 1\n\n" + (try TOMLConfig.upsert(catalog, in: nil)))
    }

    @Test func updatesCommandAndArgsAndNothingElse() throws {
        let old = """
            [mcp_servers.ergon]
            # mine
            command = '/old/ergon'  # literal string
            args = [
              "catalog",
              "serve",
            ]
            startup_timeout_sec = 90
            env_vars = ["HOME"]

            [mcp_servers.ergon.tools.x]
            approval_mode = "approve"

            [other]
            command = "untouched"
            """
        let new = try TOMLConfig.upsert(catalog, in: old)
        #expect(new == """
            [mcp_servers.ergon]
            # mine
            command = "/opt/homebrew/bin/ergon"
            args = ["catalog", "mcp"]
            startup_timeout_sec = 90
            env_vars = ["HOME"]

            [mcp_servers.ergon.tools.x]
            approval_mode = "approve"

            [other]
            command = "untouched"
            """)
        #expect(try TOMLConfig.upsert(catalog, in: new) == new)
    }

    @Test func addsMissingKeysToAnExistingTable() throws {
        let new = try TOMLConfig.upsert(catalog, in: "[mcp_servers.ergon]\nenabled = false\n")
        #expect(new == "[mcp_servers.ergon]\ncommand = \"/opt/homebrew/bin/ergon\"\nargs = [\"catalog\", \"mcp\"]\nenabled = false\n")
    }

    @Test func doesNotConfuseSimilarNames() throws {
        let old = "[mcp_servers.ergon-2]\ncommand = \"a\"\n\n[mcp_servers.ergon.env]\nA = \"b\"\n"
        let new = try TOMLConfig.upsert(catalog, in: old)
        #expect(new.hasPrefix(old))
        #expect(TOMLConfig.servers(in: new)["ergon-2"]?.command == "a")
        #expect(TOMLConfig.servers(in: new)["ergon"] == catalog)
    }

    @Test func quotesNamesAndPathsThatNeedIt() throws {
        let entry = ServerEntry.app(name: "my app", binary: "/Users/me/My \"Apps\"/Caf\u{E9} \\ x/App")
        let text = try TOMLConfig.upsert(entry, in: nil)
        #expect(text.hasPrefix("[mcp_servers.\"my app\"]\n"))
        #expect(TOMLConfig.servers(in: text) == ["my app": entry])
        #expect(try TOMLConfig.upsert(entry, in: text) == text)
    }

    @Test func refusesFormsItDoesNotEdit() {
        for bad in [
            "mcp_servers.ergon.command = \"x\"\n",
            "[mcp_servers]\nergon = { command = \"x\" }\n",
            "[mcp_servers]\nergon.command = \"x\"\n",
        ] {
            #expect(throws: ConnectError.self, "\(bad)") { try TOMLConfig.upsert(catalog, in: bad) }
        }
        // The same forms for another server are no obstacle.
        #expect(throws: Never.self) { try TOMLConfig.upsert(catalog, in: "[mcp_servers]\nother = { command = \"x\" }\n") }
    }

    @Test func turnsAFeatureOnInTheFormTheFileUses() throws {
        let name = TOMLConfig.liveListFeature
        #expect(TOMLConfig.enableFeature(name, in: "") == "[features]\nmcp_tool_list_changed = true\n")
        #expect(TOMLConfig.enableFeature(name, in: "model = \"x\"") == "model = \"x\"\n\n[features]\nmcp_tool_list_changed = true\n")
        // Dotted keys already define the table, so the new key joins them.
        let dotted = "features.apps = false\nfeatures.hooks = false\nmodel = \"x\"\n\n[mcp_servers.a]\ncommand = \"b\"\n"
        #expect(TOMLConfig.enableFeature(name, in: dotted)
            == "features.apps = false\nfeatures.hooks = false\nfeatures.mcp_tool_list_changed = true\nmodel = \"x\"\n\n[mcp_servers.a]\ncommand = \"b\"\n")
        let table = "[features]\napps = false\n\n[other]\nmcp_tool_list_changed = false\n"
        #expect(TOMLConfig.enableFeature(name, in: table) == "[features]\nmcp_tool_list_changed = true\napps = false\n\n[other]\nmcp_tool_list_changed = false\n")
        let off = "[features]\nmcp_tool_list_changed = false  # later\n"
        #expect(TOMLConfig.enableFeature(name, in: off) == "[features]\nmcp_tool_list_changed = true\n")
        #expect(TOMLConfig.enableFeature(name, in: "features.mcp_tool_list_changed = false\n") == "features.mcp_tool_list_changed = true\n")
        for text in [dotted, table, off, "", "model = \"x\""] {
            #expect(!TOMLConfig.isFeatureOn(name, in: text))
            let on = TOMLConfig.enableFeature(name, in: text)
            #expect(TOMLConfig.isFeatureOn(name, in: on))
            #expect(TOMLConfig.enableFeature(name, in: on) == on)
        }
    }

    /// A real TOML reader must accept the edited file and see the same values. Uses any
    /// Python with `tomllib` (3.11+); the test passes without one, like the Codex config test.
    @Test func aRealTOMLParserAgrees() throws {
        guard let python = ["/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"].first(where: {
            run($0, ["-c", "import tomllib"]) == 0
        }) else { return }
        let entry = ServerEntry.app(name: "my app", binary: "/Users/me/My \"Apps\"/Caf\u{E9} \\ x/App")
        var text = try TOMLConfig.upsert(catalog, in: Self.existing)
        text = try TOMLConfig.upsert(entry, in: text)
        text = try TOMLConfig.upsert(ServerEntry(name: "node repl", command: "/bin/node", args: ["a b", "c\"d"]), in: text)
        text = TOMLConfig.enableFeature(TOMLConfig.liveListFeature, in: text)
        let file = FileManager.default.temporaryDirectory.appending(path: "ergon-connect-\(UUID()).toml")
        try text.write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let script = """
            import json, sys, tomllib
            doc = tomllib.load(open(sys.argv[1], "rb"))
            assert doc["features"] == {"mcp_tool_list_changed": True}, doc.get("features")
            s = doc["mcp_servers"]
            assert s["ergon"] == {"command": "/opt/homebrew/bin/ergon", "args": ["catalog", "mcp"], "startup_timeout_sec": 30}, s["ergon"]
            assert s["my app"]["command"] == "/Users/me/My \\"Apps\\"/Caf\\u00e9 \\\\ x/App", s["my app"]
            assert s["node repl"] == {"command": "/bin/node", "args": ["a b", "c\\"d"], "env": {"KEY": "[value]"}}, s["node repl"]
            assert s["mobbin"] == {"url": "https://example.com/mcp"}
            """
        #expect(run(python, ["-c", script, file.path(percentEncoded: false)]) == 0)
    }
}

/// Runs a short helper and returns its exit status, or -1 when it cannot start.
func run(_ executable: String, _ arguments: [String], environment: [String: String]? = nil) -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    if let environment { process.environment = environment }
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    do { try process.run() } catch { return -1 }
    process.waitUntilExit()
    return process.terminationStatus
}
