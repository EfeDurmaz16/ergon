import ErgonCore
@testable import ErgonMCP
import Foundation
import Testing

/// `ergon://<app>/about`: one text a client can load to learn what the app is and what it lets
/// an agent do. Off until the developer writes the summary.
@MainActor
struct AboutResourceTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "ergon-about-\(UUID())")
    private let metadata =
        #""_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}"#

    private func server(about: String? = nil) throws -> MCPServer {
        let actions: [DynamicTool] = [
            DynamicTool(name: "hoursLogged", description: "Hours logged on a project.\nSecond line.", arguments: [], effect: .read) { _ in "5" },
            DynamicTool(name: "logWork", description: "Log minutes on a project.", arguments: [], effect: .irreversible) { _ in "ok" },
            DynamicTool(name: "clearLog", description: "Remove every entry.", arguments: [], effect: .irreversible) { _ in "ok" }
                .requiringDeviceOwner().repeatable(),
            DynamicTool(name: "hidden", description: "Never selected.", arguments: [], effect: .read) { _ in "x" },
        ]
        let server = try MCPServer(
            name: "Time Sheet", actions: actions, exposing: ["hoursLogged"], allowingWrites: ["logWork", "clearLog"],
            receiptsURL: directory.appending(path: "receipts.jsonl")
        ) { _ in false }
        server.about = about
        return server
    }

    private func ask(_ server: MCPServer, _ method: String, _ params: String = "") async throws -> [String: JSONValue] {
        let line = #"{"jsonrpc":"2.0","id":1,"method":"\#(method)","params":{\#(metadata)\#(params)}}"#
        let text = try #require(await server.handle(line))
        guard case .object(let response)? = JSONValue(jsonString: text) else { throw CancellationError() }
        return response
    }

    private func field(_ value: JSONValue?, _ key: String) -> JSONValue? {
        if case .object(let fields)? = value { return fields[key] }
        return nil
    }

    private func first(_ value: JSONValue?) -> JSONValue? {
        if case .array(let values)? = value { return values.first }
        return nil
    }

    @Test func withoutASummaryThereAreNoResources() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = try server()
        let discover = try await ask(server, "server/discover")
        #expect(field(field(discover["result"], "capabilities"), "resources") == nil)
        for method in ["resources/list", "resources/read", "resources/templates/list"] {
            #expect(field(try await ask(server, method, #","uri":"ergon://time-sheet/about""#)["error"], "code") == .number(-32601), "\(method)")
        }
    }

    @Test func theSummaryAndEveryExposedActionAreListedAndRead() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = try server(about: "Tracks hours per project for freelancers.")
        let discover = try await ask(server, "server/discover")
        #expect(field(field(discover["result"], "capabilities"), "resources") == .object([:]))

        let list = try await ask(server, "resources/list")
        guard case .array(let resources)? = field(list["result"], "resources") else { Issue.record("no list"); return }
        #expect(resources.count == 1)
        #expect(field(resources.first, "uri") == .string("ergon://time-sheet/about"))
        #expect(field(resources.first, "name") == .string("about"))
        #expect(field(resources.first, "mimeType") == .string("text/markdown"))
        #expect(field(list["result"], "resultType") == .string("complete"))
        #expect(field(list["result"], "cacheScope") == .string("private"))

        let templates = try await ask(server, "resources/templates/list")
        #expect(field(templates["result"], "resourceTemplates") == .array([]))

        let read = try await ask(server, "resources/read", #","uri":"ergon://time-sheet/about""#)
        let content = first(field(read["result"], "contents"))
        #expect(field(content, "uri") == .string("ergon://time-sheet/about"))
        #expect(field(content, "mimeType") == .string("text/markdown"))
        let text = try #require(field(content, "text")?.stringValue)
        #expect(text == """
            # Time Sheet

            Tracks hours per project for freelancers.

            ## What an agent can do

            Reads run at once, with nobody asked:

            - `hoursLogged`: Hours logged on a project. Second line.

            Writes change the user's data. Each call waits until the user presses Approve in Time Sheet, and a denied call must not be retried:

            - `clearLog`: Remove every entry. Also asks for Touch ID or the account password. Every approved call runs.
            - `logWork`: Log minutes on a project. The same call within 10 minutes of a success is refused as a duplicate.

            Nothing else in Time Sheet can be reached.

            """)
        #expect(!text.contains("hidden"))
    }

    @Test func anUnknownAddressIsAnErrorNotAnEmptyAnswer() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = try server(about: "x")
        for params in ["", #","uri":7"#, #","uri":"ergon://time-sheet/other""#, #","uri":"ergon://other/about""#, #","uri":"file:///etc/passwd""#,
                       #","uri":"ergon://time-sheet/about/../x""#, #","uri":"ERGON://TIME-SHEET/ABOUT""#] {
            let response = try await ask(server, "resources/read", params)
            #expect(field(response["error"], "code") == .number(-32602), "\(params)")
            #expect(response["result"] == nil)
        }
        #expect(field(try await ask(server, "resources/list", #","cursor":"next""#)["error"], "code") == .number(-32602))
        // A legacy client gets the code its revision names.
        let session = MCPServer.Session()
        _ = await server.handle(
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"c","version":"1"}}}"#,
            session: session)
        _ = await server.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#, session: session)
        let legacy = await server.handle(
            #"{"jsonrpc":"2.0","id":2,"method":"resources/read","params":{"uri":"ergon://time-sheet/nope"}}"#, session: session)
        #expect(legacy?.contains(#""code":-32002"#) == true)
        let listed = await server.handle(#"{"jsonrpc":"2.0","id":3,"method":"resources/list"}"#, session: session)
        #expect(listed?.contains(#"time-sheet\/about"#) == true && listed?.contains("resultType") == false)
    }

    @Test func theTextFollowsTheUsersSwitchesAndTheAppBeingClosed() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = try server(about: "Tracks hours.")
        func text() async throws -> String {
            let read = try await ask(server, "resources/read", #","uri":"ergon://time-sheet/about""#)
            return try #require(field(first(field(read["result"], "contents")), "text")?.stringValue)
        }
        func save(_ settings: AccessSettings) throws {
            try JSONEncoder().encode(settings).write(to: directory.appending(path: AccessSettings.fileName))
        }
        try save(AccessSettings(enabled: true, disabledActions: ["logWork"]))
        var now = try await text()
        #expect(!now.contains("logWork") && now.contains("clearLog") && now.contains("hoursLogged"))

        try save(AccessSettings(enabled: false))
        now = try await text()
        #expect(now.contains("AI access is turned off in Time Sheet") && !now.contains("hoursLogged") && !now.contains("clearLog"))
        #expect(now.contains("Tracks hours."))

        try save(AccessSettings())
        server.writesUnavailableMessage = "Time Sheet is not open."
        now = try await text()
        #expect(now.contains("Time Sheet is not open, so writes are refused until the user opens it:"))
    }

    @Test func aSummaryIsOneBoundedBlockOfPlainText() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = try server(about: "  First\u{0} line.\u{202E}\n\n\n\n# Not a heading\n" + String(repeating: "long ", count: 2000))
        let read = try await ask(server, "resources/read", #","uri":"ergon://time-sheet/about""#)
        let text = try #require(field(first(field(read["result"], "contents")), "text")?.stringValue)
        #expect(text.hasPrefix("# Time Sheet\n\nFirst line. # Not a heading long long"))
        #expect(!text.contains("\u{202E}") && !text.contains("\u{0}"))
        // The summary is cut to 2000 characters; the action list after it is always there.
        #expect(text.contains("## What an agent can do"))
        #expect(text.count < 3200)
        // An empty summary is the same as none.
        server.about = " \n "
        #expect(field(try await ask(server, "resources/list")["error"], "code") == .number(-32601))
    }
}
