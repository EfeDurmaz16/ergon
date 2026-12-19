import Foundation
import Testing

@testable import ErgonAccess
@testable import ErgonCore
@testable import ErgonMCP

/// A throwaway home folder with the clients a test asks for.
private struct Sandbox {
    let home = FileManager.default.temporaryDirectory.appending(path: "ergon-access-\(UUID())")
    let executable = "/Applications/Timesheet.app/Contents/MacOS/Timesheet"
    var receipts: URL { home.appending(path: "Library/Application Support/Timesheet/Ergon") }

    init(installed: [AIClient] = AIClient.allCases) throws {
        for client in installed {
            try FileManager.default.createDirectory(at: store.location(client).folder, withIntermediateDirectories: true)
        }
    }

    var store: ClientConfigStore {
        ClientConfigStore(appName: "Timesheet", executable: executable, home: home, environment: [:])
    }

    func write(_ text: String, _ client: AIClient) throws {
        try Data(text.utf8).write(to: store.location(client).file)
    }

    func read(_ client: AIClient) throws -> String {
        try String(contentsOf: store.location(client).file, encoding: .utf8)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: home) }
}

struct ClientConfigStoreTests {
    @Test func statusTellsApartEveryStateTheUserCanBeIn() throws {
        let sandbox = try Sandbox(installed: [.codex, .claudeDesktop, .claudeCode])
        defer { sandbox.cleanUp() }
        let store = sandbox.store
        #expect(store.status(.cursor) == .notInstalled)
        #expect(store.status(.codex) == .notAdded)

        try sandbox.write("[mcp_servers.ts]\ncommand = \"\(sandbox.executable)\"\nargs = [\"mcp\"]\n", .codex)
        #expect(store.status(.codex) == .added(name: "ts"))

        try sandbox.write(#"{"mcpServers":{"timesheet":{"command":"/old/Timesheet","args":["mcp"]}}}"#, .claudeDesktop)
        #expect(store.status(.claudeDesktop) == .outdated(name: "timesheet"))

        try sandbox.write("{broken", .claudeCode)
        #expect(store.status(.claudeCode) == .unreadable(".claude.json is not valid JSON, so this panel will not change it. Fix the file, or use Copy Setup and add the text yourself."))

        // The same command with other arguments is some other use of the binary, not this server.
        try sandbox.write(#"{"mcpServers":{"x":{"command":"\#(sandbox.executable)","args":["serve"]}}}"#, .claudeCode)
        #expect(store.status(.claudeCode) == .notAdded)
    }

    @Test func addingKeepsABackupThePermissionsAndTheSymlinkAndIsSafeToRepeat() throws {
        let sandbox = try Sandbox(installed: [.claudeDesktop])
        defer { sandbox.cleanUp() }
        var store = sandbox.store
        store.now = { Date(timeIntervalSince1970: 0) }
        // The config lives in a dotfiles folder and is linked into place.
        let link = store.location(.claudeDesktop).file
        let target = sandbox.home.appending(path: "dotfiles.json")
        let original = #"{"mcpServers":{"other":{"command":"other"}}}"#
        try Data(original.utf8).write(to: target)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        let backup = try #require(try store.add(.claudeDesktop))
        #expect(try String(contentsOf: backup, encoding: .utf8) == original)
        #expect(store.status(.claudeDesktop) == .added(name: "timesheet"))
        #expect(try JSONEdit.servers(in: sandbox.read(.claudeDesktop)).keys.sorted() == ["other", "timesheet"])
        let attributes = try FileManager.default.attributesOfItem(atPath: link.path)
        #expect(attributes[.type] as? FileAttributeType == .typeSymbolicLink)
        #expect(try FileManager.default.attributesOfItem(atPath: target.path)[.posixPermissions] as? Int == 0o600)

        // A second add changes nothing and makes no second backup.
        #expect(try store.add(.claudeDesktop) == nil)

        try store.remove(.claudeDesktop)
        #expect(try sandbox.read(.claudeDesktop) == original)
    }

    @Test func addingCreatesTheConfigWhenTheClientHasNoneAndRepointsAnOutdatedEntry() throws {
        let sandbox = try Sandbox(installed: [.codex, .cursor])
        defer { sandbox.cleanUp() }
        let store = sandbox.store
        #expect(try store.add(.cursor) == nil)
        #expect(store.status(.cursor) == .added(name: "timesheet"))

        try sandbox.write("[mcp_servers.timesheet]\ncommand = \"/old/Timesheet\"\nargs = [\"mcp\"]\n", .codex)
        #expect(store.status(.codex) == .outdated(name: "timesheet"))
        try store.add(.codex)
        #expect(store.status(.codex) == .added(name: "timesheet"))
        let codex = try sandbox.read(.codex)
        #expect(TOMLEdit.servers(in: codex).count == 1)
    }

    @Test func aFileThatCannotBeEditedSafelyIsLeftUntouched() throws {
        let sandbox = try Sandbox(installed: [.codex, .claudeDesktop, .claudeCode])
        defer { sandbox.cleanUp() }
        var store = sandbox.store
        try sandbox.write("{broken", .claudeDesktop)
        try sandbox.write("mcp_servers = {}\n", .codex)
        #expect(throws: ClientConfigStore.Failure.self) { try store.add(.claudeDesktop) }
        #expect(throws: ClientConfigStore.Failure.self) { try store.add(.codex) }
        // Claude Code rewrites its own file, and a sandboxed app cannot reach any of them.
        #expect(throws: ClientConfigStore.Failure.self) { try store.add(.claudeCode) }
        store.sandboxed = true
        try sandbox.write("{}", .claudeDesktop)
        #expect(throws: ClientConfigStore.Failure.self) { try store.add(.claudeDesktop) }

        #expect(try sandbox.read(.claudeDesktop) == "{}")
        #expect(try sandbox.read(.codex) == "mcp_servers = {}\n")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: store.location(.codex).folder.path)
        #expect(leftovers == ["config.toml"])
    }

    @Test func theEntryNameMatchesTheCLIRule() {
        // Same cases as clientConfigName in Tools/Tests/ErgonAddTests/GeneratorTests.swift.
        let cases = [
            "NotesDemo": "notes-demo", "Notes Demo": "notes-demo", "Maccy": "maccy", "MCPServer": "mcp-server",
            "Timesheet2Go": "timesheet2-go", "my_app": "my_app", "Café.App": "caf-app", "!!!": "app",
        ]
        for (app, name) in cases { #expect(ClientConfigStore.entryName(for: app) == name) }
        #expect(ClientConfigStore.entryName(for: String(repeating: "Ab", count: 40)).count <= 32)
    }
}

@MainActor
struct AccessModelTests {
    private func runtime(_ directory: URL) throws -> ActionRuntime {
        try ActionRuntime(
            actions: [
                DynamicTool(name: "invoiceTotal", description: "Total", arguments: [], effect: .read) { _ in "secret-result" },
                DynamicTool(name: "logWork", description: "Log", arguments: [], effect: .irreversible) { _ in "logged" },
            ], receiptsURL: directory.appending(path: "receipts.jsonl"), content: .full)
    }

    @available(macOS 14, *)
    private func model(_ sandbox: Sandbox, catalog: URL? = nil) -> AccessModel {
        AccessModel(
            appName: "Timesheet",
            actions: [("logWork", "Log time on a project", true), ("invoiceTotal", "Invoice total", false)],
            directory: sandbox.receipts, store: sandbox.store, catalogDirectory: catalog)
    }

    @available(macOS 14, *)
    @Test func theSwitchesAreWhatAServerReads() throws {
        let sandbox = try Sandbox()
        defer { sandbox.cleanUp() }
        let model = model(sandbox)
        model.refresh()
        #expect(model.isEnabled && model.actions.map(\.name) == ["invoiceTotal", "logWork"])
        #expect(model.actions.map(\.isOn) == [true, true])

        model.setAction("logWork", on: false)
        #expect(model.actions.map(\.isOn) == [true, false])
        #expect(AccessSettings.load(from: sandbox.receipts) == AccessSettings(disabledActions: ["logWork"]))

        model.setEnabled(false)
        #expect(!model.isEnabled)
        #expect(!AccessSettings.load(from: sandbox.receipts).allows("invoiceTotal"))

        // Another window, or a second copy of the pane, sees the same thing.
        let second = self.model(sandbox)
        second.refresh()
        #expect(!second.isEnabled && second.actions.map(\.isOn) == [true, false])

        model.setEnabled(true)
        model.setAction("logWork", on: true)
        #expect(AccessSettings.load(from: sandbox.receipts) == AccessSettings())
        #expect(model.problem == nil)
    }

    @available(macOS 14, *)
    @Test func thePaneAndTheServerLookInTheSameFolder() throws {
        let override = FileManager.default.temporaryDirectory.appending(path: "ergon-access-dir-\(UUID())")
        defer { try? FileManager.default.removeItem(at: override) }
        let receipts = try MCPServer.receiptsURL(for: "Time sheet!", in: override)
        #expect(AccessSettings.directory(for: "Time sheet!", override: override).path == receipts.deletingLastPathComponent().path)
        // Without an override both fold the name the same way. Compared as text: nothing is created.
        let folder = AccessSettings.directory(for: "Time sheet!", environment: [:], testRun: false)
        #expect(folder.path.hasSuffix("/Library/Application Support/Timesheet/Ergon"))
        // In a test process the default is never the developer's own folder.
        let inTest = AccessSettings.directory(for: "Time sheet!", environment: [:])
        #expect(inTest.path == TestFolders.root.appending(path: "Timesheet/Ergon").path)
        #expect(AccessSettings.directory(for: "x", environment: ["ERGON_RECEIPTS_DIR": "/tmp/r"]).path == "/tmp/r")
    }

    @available(macOS 14, *)
    @Test func activityShowsWhatHappenedNewestFirstWithoutThePendingMarker() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.cleanUp() }
        do {
            let runtime = try runtime(sandbox.receipts)
            _ = try await ReceiptClient.$name.withValue("codex-mcp-client") {
                try await runtime.invoke(named: "invoiceTotal", argumentsJSON: "{}")
            }
            try await runtime.approve(try await runtime.stage(named: "logWork", argumentsJSON: #"{"n":1}"#).id)
            try await runtime.deny(try await runtime.stage(named: "logWork", argumentsJSON: #"{"n":2}"#).id)
        }
        // A second server for the same app writes its own file. A write it approved never finished.
        let other = try ReceiptStore(url: sandbox.receipts.appending(path: "receipts-123.jsonl"))
        _ = try await other.reserve(intent: "", toolName: "logWork", argumentsJSON: "{}", idempotencyKey: "k")

        let model = model(sandbox)
        model.refresh()
        // Receipts carry whole seconds, so within one log the order of the file breaks ties.
        let own = model.activity.filter { $0.result != .interrupted }
        #expect(own.map(\.result) == [.denied, .approved, .read])
        #expect(own.map(\.isWrite) == [true, true, false])
        #expect(own.map(\.tool) == ["logWork", "logWork", "invoiceTotal"])
        // Only the call that came with a client name shows one.
        #expect(own.map(\.client) == [nil, nil, "codex-mcp-client"])
        #expect(model.activity.count == 4 && model.activity.contains { $0.result == .interrupted && $0.isWrite })
    }

    @available(macOS 14, *)
    @Test func addingAClientReportsTheBackupAndAFailureReportsWhy() throws {
        let sandbox = try Sandbox(installed: [.cursor, .claudeDesktop])
        defer { sandbox.cleanUp() }
        try sandbox.write("{}", .cursor)
        try sandbox.write("{broken", .claudeDesktop)
        let model = model(sandbox)
        model.refresh()
        #expect(model.clients.map(\.status) == [.notInstalled, .unreadable("claude_desktop_config.json is not valid JSON, so this panel will not change it. Fix the file, or use Copy Setup and add the text yourself."), .notInstalled, .notAdded])

        model.add(.cursor)
        #expect(model.clients.last?.status == .added(name: "timesheet"))
        #expect(model.note?.contains("mcp.json.ergon-backup-") == true && model.problem == nil)

        model.add(.claudeDesktop)
        #expect(model.problem == "claude_desktop_config.json could not be changed safely, so it was left as it is. Use Copy Setup and add the text yourself.")

        model.remove(.cursor)
        #expect(model.clients.last?.status == .notAdded && model.problem == nil)
    }

    @available(macOS 14, *)
    @Test func aPaneNobodyEverConnectedToSaysHowToStartUntilSomethingConnects() async throws {
        let sandbox = try Sandbox(installed: [.cursor])
        defer { sandbox.cleanUp() }
        try sandbox.write("{}", .cursor)
        let model = model(sandbox)
        model.refresh()
        #expect(model.neverConnected && model.histories.isEmpty && model.activityProblem == nil && !model.settingsUnreadable)

        model.add(.cursor)
        #expect(!model.neverConnected)
        model.remove(.cursor)
        #expect(model.neverConnected)
        // Removing the entry does not cut a connection that is already open, and the pane says so.
        #expect(model.note?.contains("can still reach Timesheet until you quit it") == true)

        // An AI app that reached it another way, such as a hand-written entry, also counts.
        _ = try await runtime(sandbox.receipts).invoke(named: "invoiceTotal", argumentsJSON: "{}")
        model.refresh()
        #expect(!model.neverConnected)
    }

    @available(macOS 14, *)
    @Test func eachAIAppGetsItsOwnHistoryWithCountsAndTheLatestFirst() {
        func item(_ second: Int, _ result: ActivityItem.Result, _ client: String?) -> ActivityItem {
            ActivityItem(
                id: UUID(), time: Date(timeIntervalSince1970: Double(second)), tool: "logWork", isWrite: result != .read,
                result: result, client: client)
        }
        // Newest first, as the log reader gives them.
        var items = [item(900, .denied, "Codex"), item(800, .read, nil), item(700, .approved, "Codex"), item(600, .failed, "Codex")]
        items += (0..<30).map { item(500 - $0, .read, "Cursor") }
        let histories = ActivityLog.histories(items)
        #expect(histories.map(\.client) == ["Codex", nil, "Cursor"])
        #expect(histories[0].summary == "1 change, 1 denied, 1 not completed")
        #expect(histories[0].last == Date(timeIntervalSince1970: 900))
        #expect(histories[1].summary == "1 read")
        // The counts cover everything read; the rows are capped.
        #expect(histories[2].summary == "30 reads" && histories[2].items.count == ClientHistory.itemLimit)
        #expect(histories[2].items.first?.time == Date(timeIntervalSince1970: 500))
        #expect(AccessModel.historyName(nil) == "AI apps that gave no name")
        #expect(AccessModel.spoken(items[0]) == "Log Work, denied by you, asked by Codex")
        #expect(AccessModel.spoken(items[1]) == "Log Work, read")
    }

    @available(macOS 14, *)
    @Test func aLogOrSettingsFileThatCannotBeReadIsSaidNotHidden() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.cleanUp() }
        _ = try await runtime(sandbox.receipts).invoke(named: "invoiceTotal", argumentsJSON: "{}")
        let log = sandbox.receipts.appending(path: "receipts.jsonl")
        let handle = try FileHandle(forWritingTo: log)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("not a receipt\n".utf8))
        try handle.close()
        let model = model(sandbox)
        model.refresh()
        #expect(model.activity.count == 1)
        #expect(model.activityProblem == "1 entry in the activity log cannot be read and is not shown.")

        // A log that cannot be opened at all.
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: log.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: log.path) }
        model.refresh()
        #expect(model.activity.isEmpty && model.activityProblem?.hasPrefix("The activity log cannot be opened") == true)

        // Saved switches that do not decode mean off for every server, and the pane says why.
        try Data("{".utf8).write(to: sandbox.receipts.appending(path: AccessSettings.fileName))
        model.refresh()
        #expect(model.settingsUnreadable && !model.isEnabled)
        model.setEnabled(true)
        #expect(!model.settingsUnreadable && model.isEnabled)
    }

    @available(macOS 14, *)
    @Test func toolNamesReadAsWords() {
        #expect(AccessModel.title("logWork") == "Log Work")
        #expect(AccessModel.title("invoiceTotal2024") == "Invoice Total2024")
        #expect(AccessModel.title("getHTTPStatus") == "Get HTTP Status")
        #expect(AccessModel.title("maccy__get_clipboard-item") == "Maccy Get Clipboard Item")
    }

    #if os(macOS)
    /// Lays the pane out with real data and draws it off screen. Set ERGON_ACCESS_SNAPSHOT to a
    /// folder to keep the images, for the docs.
    @available(macOS 14, *)
    @Test func thePaneDrawsOffScreenWithEveryKindOfRow() async throws {
        let sandbox = try Sandbox(installed: [.codex, .claudeDesktop, .claudeCode])
        defer { sandbox.cleanUp() }
        try sandbox.write("[mcp_servers.timesheet]\ncommand = \"\(sandbox.executable)\"\nargs = [\"mcp\"]\n", .codex)
        do {
            let runtime = try runtime(sandbox.receipts)
            try await ReceiptClient.$name.withValue("codex-mcp-client") {
                _ = try await runtime.invoke(named: "invoiceTotal", argumentsJSON: "{}")
                try await runtime.approve(try await runtime.stage(named: "logWork", argumentsJSON: "{}").id)
            }
            try await runtime.deny(try await runtime.stage(named: "logWork", argumentsJSON: #"{"n":2}"#).id)
        }
        let catalog = sandbox.home.appending(path: "Catalog")
        let command = [sandbox.executable, "mcp"]
        try CatalogEntry(
            name: "Timesheet", command: command,
            tools: [.init(name: "invoiceTotal", effect: "read", description: ""), .init(name: "logWork", effect: "write", description: "")],
            bundleID: "com.example.Timesheet", appPath: "/Applications/Timesheet.app", socket: "/tmp/timesheet.sock"
        ).register(in: catalog)
        let launch = ["bundleID": "com.example.Timesheet", "appPath": "/Applications/Timesheet.app", "socket": "/tmp/timesheet.sock"]
        let grants: [String: Any] = [
            "format": 1,
            "apps": ["timesheet": ["command": command, "tools": ["invoiceTotal": "read", "logWork": "write"], "launch": launch]],
            "clients": ["codex": ["timesheet": ["command": command, "tools": ["invoiceTotal": "read"]]]],
        ]
        try JSONSerialization.data(withJSONObject: grants).write(to: catalog.appending(path: "allowed.json"))
        let model = model(sandbox, catalog: catalog)
        model.refresh()
        #expect(model.catalog.grants.map(\.tools) == [["invoiceTotal", "logWork"], ["invoiceTotal"]])
        #expect(model.histories.map(\.client) == [nil, "codex-mcp-client"])
        let view = ErgonAccessView(model: model, live: false)
        let size = PaneSnapshot.host(view).fittingSize
        #expect(size.width >= 480 && size.height >= 560)
        let light = try #require(PaneSnapshot.png(view))
        #expect(light.count > 10_000)
        // scripts/render-doc-images.sh sets this to docs/images.
        if let folder = ProcessInfo.processInfo.environment["ERGON_DOC_IMAGES"] {
            try PaneSnapshot.png(view, height: 1100)?.write(to: URL(filePath: folder).appending(path: "access-pane.png"))
            let open = ErgonAccessView(model: model, live: false, expanded: ["codex-mcp-client"])
            try PaneSnapshot.png(open, height: 1240)?.write(to: URL(filePath: folder).appending(path: "access-history.png"))
        }
        if let folder = ProcessInfo.processInfo.environment["ERGON_ACCESS_SNAPSHOT"] {
            try PaneSnapshot.png(view, height: 1100)?.write(to: URL(filePath: folder).appending(path: "access-light.png"))
            try ErgonLocalization.$scoped.withValue("tr") {
                try PaneSnapshot.png(view, height: 1100)?.write(to: URL(filePath: folder).appending(path: "access-light-tr.png"))
            }
            try PaneSnapshot.png(view, appearance: .darkAqua, height: 960)?.write(to: URL(filePath: folder).appending(path: "access-dark.png"))
            // The longest texts at once: a config that cannot be read, the note after Copy Setup,
            // Turkish, increased contrast.
            try sandbox.write("{", .claudeDesktop)
            model.refresh()
            model.copiedSetup(.claudeDesktop)
            try ErgonLocalization.$scoped.withValue("tr") {
                try PaneSnapshot.png(view, appearance: .accessibilityHighContrastAqua, height: 1240)?.write(
                    to: URL(filePath: folder).appending(path: "access-contrast-tr.png"))
            }
            model.setEnabled(false)
            try PaneSnapshot.png(ErgonAccessView(model: model, live: false))?.write(
                to: URL(filePath: folder).appending(path: "access-off.png"))
        }
    }
    #endif

    /// An ending that is not plain says what it means and where to check; a plain one says nothing.
    @Test func anUnclearEndingExplainsItselfAndAPlainOneDoesNot() {
        #expect(AccessModel.explained(.read, app: "Timesheet") == nil)
        #expect(AccessModel.explained(.denied, app: "Timesheet") == nil)
        let interrupted = AccessModel.explained(.interrupted, app: "Timesheet")
        #expect(interrupted == "You approved it, and Timesheet quit before it finished. Check in Timesheet whether the change was made. It will not run again on its own.")
        #expect(AccessModel.explained(.notRun, app: "Timesheet")?.hasSuffix("Nothing changed.") == true)
    }

    /// Copying puts nothing on screen by itself, so the pane says it happened and what to do with it.
    @available(macOS 14, *)
    @Test func copyingTheSetupTextSaysWhereItGoes() throws {
        let sandbox = try Sandbox(installed: [.codex, .claudeCode])
        defer { sandbox.cleanUp() }
        let model = model(sandbox)
        model.copiedSetup(.codex)
        #expect(model.note == "Copied. Paste it into ~/.codex/config.toml, then restart Codex.")
        model.copiedSetup(.claudeCode)
        #expect(model.note == "Copied. Run it in Terminal, then restart Claude Code.")
    }

    /// A request nobody answered is its own row: not a denial by the user, and not a failure.
    @Test func aRequestNobodyAnsweredIsShownAsExpiredNotDenied() throws {
        func receipt(_ outcome: String) throws -> Receipt {
            let json = #"{"id":"\#(UUID().uuidString)","timestamp":"2026-12-19T10:00:00Z","intent":"","toolName":"logWork","argumentsJSON":"{}","decision":"denied","outcome":\#(outcome),"latencyMS":0,"prevHash":""}"#
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return Receipt(body: try decoder.decode(Receipt.Body.self, from: Data(json.utf8)))
        }
        let receipts = [try receipt(#"{"failure":{"_0":"ergon:expired"}}"#), try receipt(#"{"denied":{}}"#)]
        #expect(ActivityLog.summarize(receipts).map(\.result) == [.expired, .denied])
        #expect(AccessModel.explained(.expired, app: "Timesheet") == "Nobody answered in time. Nothing ran.")
    }
}
