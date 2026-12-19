import ErgonBarKit
import ErgonCatalog
@testable import ErgonLog
import Foundation
import Testing

/// A catalog and receipt folders under /tmp for one test. Nothing here reads the user's folders.
struct BarFixture {
    let root = FileManager.default.temporaryDirectory.appending(path: "ergon-bar-test-\(UUID())")
    var store: CatalogStore { CatalogStore(directory: root.appending(path: "Catalog")) }
    var open: Set<String> = []

    /// The receipt log `ReceiptStore` wrote for ErgonLogTests: 5 calls of an app called Notes.
    static let fixtureLog = URL(filePath: #filePath).deletingLastPathComponent()
        .appending(path: "../ErgonLogTests/Fixtures/receipts.jsonl").standardizedFileURL

    func receipts(_ app: String) -> URL { root.appending(path: "receipts/\(app)") }

    /// Registers an app whose executable exists, so it counts as installed.
    @discardableResult
    func register(_ id: String, reads: [String] = ["look"], writes: [String] = [], installed: Bool = true) throws -> AppEntry {
        let binary = root.appending(path: "bin/\(id)").path
        if installed {
            try FileManager.default.createDirectory(at: root.appending(path: "bin"), withIntermediateDirectories: true)
            try Data("#!/bin/sh\n".utf8).write(to: URL(filePath: binary))
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary)
        }
        let entry = AppEntry(
            id: id, name: id.capitalized, command: [binary, "mcp"],
            tools: reads.map { AppEntry.Tool(name: $0, effect: .read) } + writes.map { AppEntry.Tool(name: $0, effect: .write) })
        let apps = store.directory.appending(path: "apps")
        try FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
        try JSONEncoder().encode(entry).write(to: apps.appending(path: "\(id).json"))
        return entry
    }

    func bar(sharedReceipts: Bool = false) -> Bar {
        let root = root
        let open = open
        return Bar(
            store: store,
            receiptFolder: { entry in
                sharedReceipts ? root.appending(path: "receipts/shared") : root.appending(path: "receipts/\(entry.id)")
            },
            openExecutables: { open })
    }

    func addReceipts(to folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Self.fixtureLog, to: folder.appending(path: "receipts.jsonl"))
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

/// A chained log of denied writes to `save`, one second apart: "denied" is a denial, "expired"
/// carries the store's marker for a request nobody answered (`Receipt.expiredReason`).
func writeReceipts(_ outcomes: [String], to url: URL) throws {
    var previous = MirrorReceipt.genesisHash
    var data = Data()
    for (index, name) in outcomes.enumerated() {
        let outcome: MirrorReceipt.Outcome = name == "expired" ? .failure(MirrorReceipt.expiredReason) : .denied
        let receipt = MirrorReceipt(body: .init(
            id: UUID(), timestamp: Date(timeIntervalSince1970: 1_767_323_045 + Double(index)), intent: "", toolName: "save",
            argumentsJSON: "{}", idempotencyKey: "k\(index)", decision: .denied, outcome: outcome, latencyMS: 0, prevHash: previous))
        data.append(try MirrorReceipt.canonicalEncoder.encode(receipt))
        data.append(0x0A)
        previous = receipt.hash
    }
    try data.write(to: url)
}

@Suite("Menu bar model", .realFoldersUntouched)
struct BarTests {
    let fixture = BarFixture()

    @Test func showsEachAppWithWhoMayUseItAndWhoCouldBeAllowed() throws {
        defer { fixture.remove() }
        try fixture.register("notes", reads: ["look", "find"], writes: ["save"])
        try fixture.register("timer", installed: false)
        try fixture.store.allow("notes", client: "codex")
        try fixture.store.allow("notes", writes: true, client: "cursor")
        try fixture.store.allow("notes")
        try fixture.store.setPaused(true, app: "notes", client: "cursor")

        let snapshot = fixture.bar().snapshot()
        #expect(snapshot.problem == nil)
        #expect(snapshot.apps.map(\.id) == ["notes", "timer"])
        let notes = try #require(snapshot.apps.first)
        #expect(notes.state == "Closed" && notes.readCount == 2 && notes.writeCount == 1)
        #expect(notes.access.map(\.client.label) == ["Codex", "Cursor", "Any client"])
        #expect(notes.access.map(\.summary) == ["2 reads", "Paused", "2 reads"])
        #expect(notes.access[1].writes == ["save"] && notes.access[1].paused)
        #expect(notes.allowable.map(\.key) == ["claude-code", "claude-desktop", "gemini"])
        let timer = try #require(snapshot.apps.last)
        #expect(timer.state == "Missing" && timer.access.isEmpty)
    }

    @Test func anOpenAppAndAGrantForAnOlderCopyAreShownAsSuch() throws {
        defer { fixture.remove() }
        let old = try fixture.register("notes")
        try fixture.store.allow("notes", client: "codex")
        // The app registers again from another place: the grant stays for the old command.
        let moved = AppEntry(id: "notes", name: "Notes", command: [old.command[0] + "-2", "mcp"], tools: old.tools)
        try JSONEncoder().encode(moved).write(to: fixture.store.directory.appending(path: "apps/notes.json"))
        try Data("#!/bin/sh\n".utf8).write(to: URL(filePath: moved.command[0]))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: moved.command[0])
        var open = fixture
        open.open = [RunningApps.resolved(moved.command[0])]

        let notes = try #require(open.bar().snapshot().apps.first)
        #expect(notes.state == "Open")
        #expect(notes.access.first?.current == false)
        #expect(notes.access.first?.summary == "Allowed for an older copy")
        #expect(notes.access.first?.reads == [])

        // "Allow this copy" accepts the new command for Codex's grant and keeps it as it was:
        // paused stays paused, and no every-client grant appears.
        try fixture.store.setPaused(true, app: "notes", client: "codex")
        #expect(try open.bar().acceptCommand("notes", for: try #require(notes.access.first?.client)) == 1)
        let list = try fixture.store.allowList()
        #expect(list.apps.isEmpty)
        #expect(list.clients["codex"]?["notes"]?.command == moved.command)
        #expect(list.clients["codex"]?["notes"]?.isPaused == true)
        #expect(try #require(open.bar().snapshot().apps.first).access.first?.summary == "Paused")
    }

    @Test func allowRevokeAndPauseChangeOnlyAllowedJSONThroughTheStore() throws {
        defer { fixture.remove() }
        try fixture.register("notes", writes: ["save"])
        let bar = fixture.bar()
        let codex = try #require(BarClient.all(in: nil).first { $0.key == "codex" })

        try bar.allow("notes", for: codex, writes: false)
        #expect(try fixture.store.allowList().clients["codex"]?["notes"]?.tools == ["look": .read])
        try bar.allow("notes", for: .anyClient, writes: true)
        #expect(try fixture.store.allowList().apps["notes"]?.tools == ["look": .read, "save": .write])

        #expect(try bar.setPaused(true, app: "notes", for: codex))
        #expect(try fixture.store.allowList().clients["codex"]?["notes"]?.isPaused == true)
        // Allowing again replaces the grant, which resumes it.
        try bar.allow("notes", for: codex, writes: false)
        #expect(try fixture.store.allowList().clients["codex"]?["notes"]?.paused == nil)

        // Revoking "Any client" removes only that grant, not Codex's.
        #expect(try bar.revoke("notes", for: .anyClient))
        #expect(try fixture.store.allowList().apps.isEmpty)
        #expect(try fixture.store.allowList().clients["codex"]?["notes"] != nil)
        #expect(try bar.revoke("notes", for: codex))
        #expect(try !bar.revoke("notes", for: codex))
        #expect(try fixture.store.allowList() == AllowList())
        // The app's entry is never touched.
        #expect(fixture.store.entries().apps.map(\.id) == ["notes"])
    }

    @Test func aChangeTheStoreRefusesSaysWhy() throws {
        defer { fixture.remove() }
        try fixture.register("vault", reads: [], writes: ["lock"])
        let bar = fixture.bar()
        #expect(throws: CatalogError("vault registers only writes. Pass --writes to allow them.")) {
            try bar.allow("vault", for: .anyClient, writes: false)
        }
        #expect(throws: CatalogError.self) { try bar.setPaused(true, app: "vault", for: .anyClient) }
    }

    @Test func aDamagedAllowlistIsShownAndNothingIsServed() throws {
        defer { fixture.remove() }
        try fixture.register("notes")
        try Data("{".utf8).write(to: fixture.store.directory.appending(path: "allowed.json"))
        let snapshot = fixture.bar().snapshot()
        #expect(snapshot.apps.isEmpty)
        #expect(snapshot.problem?.hasPrefix("allowed.json cannot be read") == true)
    }

    /// A request nobody answered is shown apart from one the user denied: the store's marker
    /// (`Receipt.isExpired`) reaches the Bar as `expired`, in orange, and a denial stays grey.
    @Test func anExpiredRequestIsShownApartFromADenial() throws {
        defer { fixture.remove() }
        for result in LogEntry.Result.allCases {
            if case .other = BarActivity.Outcome(result) { Issue.record("\(result) is not shown as itself") }
        }
        try fixture.register("notes", writes: ["save"])
        let folder = fixture.receipts("notes")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try writeReceipts(["denied", "expired"], to: folder.appending(path: "receipts.jsonl"))

        let activity = fixture.bar().snapshot().activity
        #expect(activity.map(\.outcome) == [.expired, .denied])
        #expect(activity.map(\.outcome.label) == ["expired, not answered", "denied"])
        #expect(activity.map(\.outcome.tone) == [.attention, .quiet])
        #expect(BarActivity.Outcome(rawValue: "notRun").label == "not run")
        #expect(BarActivity.Outcome(rawValue: "someday").label == "someday")
        #expect(LogEntry.Result(rawValue: "expired") != nil)
    }

    @Test func recentActivityIsNewestFirstAndNamesTheApp() throws {
        defer { fixture.remove() }
        try fixture.register("notes")
        try fixture.addReceipts(to: fixture.receipts("notes"))
        let activity = fixture.bar().snapshot(activityLimit: 3).activity
        #expect(activity.map { "\($0.app ?? "-") \($0.tool) \($0.result.label)" } == [
            "Notes saveNote interrupted", "Notes saveNote denied", "Notes saveNote approved",
        ])
        #expect(activity.map(\.write) == [true, true, true])
        let all = fixture.bar().snapshot(activityLimit: 20).activity
        #expect(all.count == 5 && all.compactMap(\.client) == ["Codex"])
    }

    /// With ERGON_RECEIPTS_DIR every app writes one folder: it is read once, and no receipt is
    /// credited to the wrong app.
    @Test func aSharedReceiptsFolderIsReadOnceWithoutAppNames() throws {
        defer { fixture.remove() }
        try fixture.register("notes")
        try fixture.register("timer")
        try fixture.addReceipts(to: fixture.root.appending(path: "receipts/shared"))
        let activity = fixture.bar(sharedReceipts: true).snapshot(activityLimit: 20).activity
        #expect(activity.count == 5)
        #expect(activity.allSatisfy { $0.app == nil })
    }

    @Test func receiptClientNamesReadAsTheirLabels() {
        #expect(BarClient.label(forClientName: "codex-mcp-client") == "Codex")
        #expect(BarClient.label(forClientName: "claude-ai") == "Claude Desktop")
        #expect(BarClient.label(forClientName: "cursor-vscode") == "Cursor")
        #expect(BarClient.label(forClientName: "zed") == "zed")
        var list = AllowList()
        list.clients["zed"] = [:]
        #expect(BarClient.all(in: list).map(\.key) == ["claude-code", "claude-desktop", "codex", "cursor", "gemini", "zed", "*"])
    }
}
