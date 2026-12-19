import ErgonClient
import Foundation
import Testing

private let repository = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent()
private let python = "/usr/bin/python3"
private let fakeApp = repository.appending(path: "Tools/Tests/ErgonCatalogTests/Fixtures/fake_app.py")

/// The `ergon` CLI lives in the Tools package. `$ERGON_BIN`, or Tools' own debug build.
private let ergon: URL? = {
    let candidates: [String?] = [
        ProcessInfo.processInfo.environment["ERGON_BIN"], repository.appending(path: "Tools/.build/debug/ergon").path(percentEncoded: false),
    ]
    return candidates.compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(filePath: $0) }
}()

/// Set in CI, where a skipped suite would hide a broken client: missing tools then fail the run.
private let required = ProcessInfo.processInfo.environment["ERGON_REQUIRE_CLIENT_TESTS"] == "1"

struct ErgonClientSourceTests {
    /// Every code a server can send is known to the client and documented. The codes are read
    /// from the servers' sources, so a new code fails here until `ErgonErrorCode` and
    /// docs/mcp.md name it.
    @Test func everyCodeTheServersSendIsKnownAndDocumented() throws {
        func source(_ path: String) throws -> String { try String(contentsOf: repository.appending(path: path), encoding: .utf8) }
        func body(_ text: String, after start: String) throws -> Substring {
            let from = try #require(text.range(of: start), "\(start)")
            var depth = 0
            for index in text[from.upperBound...].indices {
                switch text[index] {
                case "{": depth += 1
                case "}":
                    depth -= 1
                    if depth == 0 { return text[from.upperBound...index] }
                default: break
                }
            }
            return text[from.upperBound...]
        }
        // The app: every case of `ToolErrorCode`, its raw value or its name.
        let app = try body(source("Sources/ErgonMCP/MCPServer.swift"), after: "enum ToolErrorCode")
        let appCodes = app.matches(of: /\bcase\s+(\w+)(?:\s*=\s*"(\w+)")?/).map { String($0.output.2 ?? $0.output.1) }
        // The catalog: every constant of `CatalogServer.ErrorCode`.
        let catalog = try body(source("Tools/Sources/ErgonCatalog/CatalogServer.swift"), after: "public enum ErrorCode")
        let catalogCodes = catalog.matches(of: /static\s+let\s+\w+\s*=\s*"(\w+)"/).map { String($0.output.1) }
        #expect(appCodes.count >= 15 && catalogCodes.count >= 11, "\(appCodes) \(catalogCodes)")
        let docs = try source("docs/mcp.md")
        for code in appCodes + catalogCodes {
            if case .unknown = ErgonErrorCode(code) { Issue.record("ErgonErrorCode does not know \(code)") }
            #expect(ErgonErrorCode(code).rawValue == code)
            #expect(docs.contains("`\(code)`"), "docs/mcp.md does not list \(code)")
        }
    }

    /// The library is for any Swift AI app: Foundation only, no model framework, no syntax tools.
    @Test func importsOnlyFoundation() throws {
        let folder = repository.appending(path: "Sources/ErgonClient")
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        #expect(files.count >= 3)
        for file in files {
            let imports = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
                .filter { $0.contains(/^\s*(@_exported\s+|@preconcurrency\s+)?import\s/) }
            #expect(imports.allSatisfy { $0.trimmingCharacters(in: .whitespaces) == "import Foundation" }, "\(file.lastPathComponent): \(imports)")
        }
    }

    @Test func unknownCodesNeverBreakAClient() {
        #expect(ErgonErrorCode("app_not_running") == .appNotRunning)
        #expect(ErgonErrorCode("unknown_tool").rawValue == "unknown_tool")
        #expect(ErgonErrorCode("effect_changed") == .effectChanged)
        #expect(ErgonErrorCode("allowlist_unreadable").rawValue == "allowlist_unreadable")
        #expect(ErgonErrorCode("unknown_resource") == .unknownResource)
        #expect(ErgonErrorCode("brand_new_code") == .unknown("brand_new_code"))
        #expect(ErgonErrorCode("brand_new_code").rawValue == "brand_new_code")
    }
}

/// Against the real `ergon catalog mcp` and the fake app fixture. Headless: the fake app's write
/// is refused as if the app were closed, so no approval UI can appear.
@Suite(
    "Catalog client against ergon",
    .enabled(if: required || FileManager.default.isExecutableFile(atPath: python), "needs /usr/bin/python3"),
    .enabled(if: required || ergon != nil, "needs ergon: build Tools (swift build in Tools) or set ERGON_BIN"),
    .timeLimit(.minutes(1)), .realFoldersUntouched)
struct ErgonCatalogClientTests {
    let root = FileManager.default.temporaryDirectory.appending(path: "ergon-client-test-\(UUID())")
    var environment: [String: String] {
        [
            "PATH": "/usr/bin:/bin", "ERGON_CATALOG_DIR": root.path(percentEncoded: false),
            "ERGON_RECEIPTS_DIR": root.appending(path: "receipts").path(percentEncoded: false), "ERGON_CATALOG_REGISTER": "0",
            "FAKE_APP_SOCKET": root.appending(path: "none.sock").path(percentEncoded: false),
            "FAKE_APP_ABOUT": "Echoes text for tests.",
        ]
    }

    func ergonCLI(_ arguments: String...) throws {
        let process = Process()
        process.executableURL = ergon
        process.arguments = ["catalog"] + arguments
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0, "ergon catalog \(arguments)")
    }

    func registered() throws {
        // Reached without them only when ERGON_REQUIRE_CLIENT_TESTS=1: fail, do not skip.
        try #require(ergon != nil, "ERGON_REQUIRE_CLIENT_TESTS=1 but no ergon at $ERGON_BIN or Tools/.build/debug")
        try #require(FileManager.default.isExecutableFile(atPath: python), "ERGON_REQUIRE_CLIENT_TESTS=1 but no \(python)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try ergonCLI(
            "register", "--server", "fake", python, "-I", fakeApp.path(percentEncoded: false),
            root.appending(path: "app.log").path(percentEncoded: false))
        try ergonCLI("allow", "fake", "--writes", "--only", "echo", "--only", "save")
    }

    @Test func appsToolsAReadARefusedWriteAndAnUnknownTool() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try registered()
        let client = try await ErgonCatalogClient.connect(command: ergon, environment: environment, clientName: "ergon-client-test")

        #expect(try await client.apps() == [
            ErgonApp(id: "fake", name: "fake", tools: 2, running: false, writes: ["fake__save"], writesWhenClosed: .run)
        ])

        let tools = try await client.tools()
        #expect(tools.map(\.name) == ["fake__echo", "fake__save"])
        let echo = try #require(tools.first)
        #expect(echo.appID == "fake" && echo.toolName == "echo" && echo.effect == .read)
        #expect(echo.description.hasPrefix("[fake] "))
        #expect(echo.inputSchema["properties"]?["text"]?["maxLength"] == 5)
        #expect(tools[1].effect == .write)

        let read = try await client.call("fake__echo", arguments: ["text": "hi"])
        #expect(read.value == "hi" && read.text == "hi")

        await #expect(throws: ErgonClientError.refused(
            .appNotRunning, message: "Fake is not running.", details: ["code": "app_not_running"])
        ) {
            try await client.call("fake__save", idempotencyKey: "op-1")
        }
        await #expect(throws: ErgonClientError.refused(
            .unknownTool, message: "Unknown tool", details: ["code": "unknown_tool"])
        ) {
            try await client.call("fake__extra")
        }
        // The app's own policy refuses without a code.
        await #expect(throws: ErgonClientError.failed(message: "text is too long")) {
            try await client.call("fake__echo", arguments: ["text": "too long"])
        }
        await client.close()
    }

    /// The path a user's client takes with lazy exposure, through the real `ergon catalog mcp`:
    /// search, activate, a read in each of two apps, then a write refused because the user paused
    /// that app. No model and no prompt: the grant decides before any app is asked.
    @Test func searchActivateReadInTwoAppsAndAPausedWrite() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try #require(ergon != nil, "ERGON_REQUIRE_CLIENT_TESTS=1 but no ergon at $ERGON_BIN or Tools/.build/debug")
        try #require(FileManager.default.isExecutableFile(atPath: python), "ERGON_REQUIRE_CLIENT_TESTS=1 but no \(python)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        func log(_ app: String) -> String { root.appending(path: "\(app).log").path(percentEncoded: false) }
        for app in ["notes", "timer"] {
            try ergonCLI("register", "--server", app, python, "-I", fakeApp.path(percentEncoded: false), log(app))
        }
        try ergonCLI("allow", "notes", "--writes", "--only", "echo", "--only", "save")
        try ergonCLI("allow", "timer", "--only", "echo")
        try ergonCLI("expose", "lazy")
        // `register --server` started each app once to list its tools; start the logs afresh.
        for app in ["notes", "timer"] { try? FileManager.default.removeItem(atPath: log(app)) }

        let client = try await ErgonCatalogClient.connect(command: ergon, environment: environment, clientName: "ergon-client-test")
        // Lazy: no app tool is listed yet (`tools()` leaves out the catalog's own three).
        #expect(try await client.tools().isEmpty)

        let found = try await client.call("ergon_search", arguments: ["query": "echo"])
        let hits = (found.value?.arrayValue ?? []).compactMap { $0["tool"]?.stringValue }
        #expect(Set(hits) == ["notes__echo", "timer__echo"], "\(found.text)")
        #expect(!FileManager.default.fileExists(atPath: log("notes")), "searching starts no app")

        let activated = try await client.call("ergon_activate", arguments: ["apps": ["notes", "timer"]])
        #expect(Set(activated.value?["active"]?.arrayValue?.compactMap(\.stringValue) ?? []) == ["notes", "timer"])
        #expect(Set(try await client.tools().map(\.name)) == ["notes__echo", "notes__save", "timer__echo"])

        #expect(try await client.call("notes__echo", arguments: ["text": "hi"]).value == "hi")
        #expect(try await client.call("timer__echo", arguments: ["text": "yo"]).value == "yo")

        try ergonCLI("pause", "notes")
        await #expect {
            try await client.call("notes__save", idempotencyKey: "op-1")
        } throws: { error in
            guard case .refused(.appPaused, _, _) = error as? ErgonClientError else { return false }
            return true
        }
        let notesCalls = ((try? String(contentsOfFile: log("notes"), encoding: .utf8)) ?? "").split(separator: "\n")
            .compactMap { line -> String? in
                guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                    object["method"] as? String == "tools/call" else { return nil }
                return (object["params"] as? [String: Any])?["name"] as? String
            }
        #expect(notesCalls == ["echo"], "the paused write never reached Notes")
        // The other app is not paused.
        #expect(try await client.call("timer__echo", arguments: ["text": "ok"]).value == "ok")
        await client.close()
    }

    @Test func anAppsAboutIsListedAndReadThroughTheCatalog() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try registered()
        let client = try await ErgonCatalogClient.connect(command: ergon, environment: environment, clientName: "ergon-client-test")
        #expect(try await client.resources() == [
            ErgonResource(
                uri: "ergon://fake/about", name: "about", title: "About Fake", description: "[fake] What Fake is.",
                mimeType: "text/markdown")
        ])
        let page = try #require(try await client.readResource("ergon://fake/about").first)
        #expect(page.uri == "ergon://fake/about" && page.mimeType == "text/markdown")
        #expect(page.text?.contains("Echoes text for tests.") == true)
        await #expect {
            try await client.readResource("ergon://fake/secret")
        } throws: { error in
            guard case .refused(.unknownResource, _, _) = error as? ErgonClientError else { return false }
            return true
        }
        await client.close()
    }

    @Test func aListChangeIsObservedAfterAllowAndDeny() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try registered()
        let client = try await ErgonCatalogClient.connect(command: ergon, environment: environment, clientName: "ergon-client-test")
        var changes = client.listChanges.makeAsyncIterator()
        #expect(try await client.tools().count == 2)

        /// Waits for notifications until the list matches. One change can bring more than one.
        func listAfterChanges(_ expected: [String]) async throws -> [String] {
            var names: [String] = []
            while await changes.next() != nil {
                names = try await client.tools().map(\.name)
                if names == expected { break }
            }
            return names
        }

        try ergonCLI("deny", "fake")
        #expect(try await listAfterChanges([]) == [])

        try ergonCLI("allow", "fake")
        #expect(try await listAfterChanges(["fake__echo", "fake__extra"]) == ["fake__echo", "fake__extra"])  // Reads only.

        await client.close()
        while await changes.next() != nil {}  // The stream ends with the client.
    }
}
