import ErgonCatalog
import ErgonVerify
import Foundation
import Testing

/// `ergon catalog status` and `doctor`: one finding for each way a grant stops doing what the
/// user set, each with the code a client gets and a command that fixes it.
@Suite("Catalog status and doctor", .realFoldersUntouched)
struct DiagnosisTests {
    let catalog = TempCatalog()

    func binary(_ name: String) throws -> String {
        let folder = catalog.root.appending(path: "bin")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = folder.appending(path: name).path
        try Data("#!/bin/sh\n".utf8).write(to: URL(filePath: path))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        return path
    }

    func entry(_ id: String, _ binary: String, _ tools: [(String, Effect)], socket: String? = nil) -> AppEntry {
        AppEntry(
            id: id, name: id.capitalized, command: [binary, "mcp"],
            tools: tools.map { AppEntry.Tool(name: $0.0, effect: $0.1) },
            bundleID: socket == nil ? nil : "dev.ergon.\(id)", socket: socket)
    }

    func report() -> CatalogReport { CatalogReport.make(store: catalog.store, open: []) }

    @Test func aHealthyCatalogHasNoFindings() throws {
        defer { catalog.remove() }
        try catalog.register(entry("notes", try binary("notes"), [("look", .read), ("save", .write)]))
        try catalog.store.allow("notes", writes: true, client: "codex")
        try catalog.store.allow("notes")
        let report = report()
        #expect(report.findings.isEmpty && report.problems == 0)
        #expect(report.clients == ["*", "codex"])
        #expect(report.statusText() == """
            Catalog: \(catalog.store.directory.path(percentEncoded: false))

            notes  Notes  closed, 2 tools
              any client  1 read
              codex       1 read, 1 write

            Clients with grants: any client, codex
            No problems.

            """)
        #expect(report.doctorText().hasSuffix("No problems. Every grant serves what it says.\n"))
    }

    @Test func everyBrokenGrantIsFoundWithItsCodeAndFix() throws {
        defer { catalog.remove() }
        // moved: allowed at one path, registered now at another.
        let old = try binary("moved")
        try catalog.register(entry("moved", old, [("look", .read), ("save", .write)]))
        try catalog.store.allow("moved", writes: true, client: "codex")
        try catalog.register(entry("moved", try binary("moved-2"), [("look", .read), ("save", .write)]))
        // flipped: a read that became a write.
        let flipped = try binary("flipped")
        try catalog.register(entry("flipped", flipped, [("tag", .read)]))
        try catalog.store.allow("flipped", client: "cursor")
        try catalog.register(entry("flipped", flipped, [("tag", .write)]))
        // gone: allowed, then deleted.
        let gone = try binary("gone")
        try catalog.register(entry("gone", gone, [("look", .read)]))
        try catalog.store.allow("gone")
        try FileManager.default.removeItem(atPath: gone)
        // orphan: allowed, then its entry removed.
        try catalog.register(entry("orphan", try binary("orphan"), [("look", .read)]))
        try catalog.store.allow("orphan")
        try FileManager.default.removeItem(at: catalog.root.appending(path: "apps/orphan.json"))
        // opener: --launch grant, then a new socket.
        let opener = try binary("opener")
        try catalog.register(entry("opener", opener, [("save", .write)], socket: "/tmp/a.sock"))
        try catalog.store.allow("opener", writes: true, launch: true)
        try catalog.register(entry("opener", opener, [("save", .write)], socket: "/tmp/b.sock"))
        // paused and never-allowed: notes, not problems.
        try catalog.register(entry("napping", try binary("napping"), [("look", .read)]))
        try catalog.store.allow("napping", client: "claude-code")
        try catalog.store.setPaused(true, app: "napping", client: "claude-code")
        try catalog.register(entry("idle", try binary("idle"), [("save", .write)]))
        // damaged: not JSON.
        try Data("{".utf8).write(to: catalog.root.appending(path: "apps/broken.json"))

        let report = report()
        let rows = report.findings.map { [$0.severity.rawValue, $0.kind, $0.app ?? "-", $0.client ?? "-", $0.code ?? "-", $0.fix] }
        #expect(rows.contains(["problem", "command_changed", "moved", "codex", "command_changed", "ergon catalog allow moved --client codex --writes"]))
        #expect(rows.contains(["problem", "effect_changed", "flipped", "cursor", "effect_changed", "ergon catalog allow flipped --client cursor --only tag"]))
        #expect(rows.contains(["problem", "app_missing", "gone", "-", "app_missing", "Open Gone from its new place so it registers, then allow it again; or ergon catalog deny gone"]))
        #expect(rows.contains(["problem", "unregistered_grant", "orphan", "-", "unknown_tool", "ergon catalog deny orphan"]))
        #expect(rows.contains(["problem", "launch_changed", "opener", "*", "-", "ergon catalog allow opener --writes --launch"]))
        #expect(rows.contains(["note", "paused", "napping", "claude-code", "app_paused", "ergon catalog resume napping --client claude-code"]))
        #expect(rows.contains(["note", "not_allowed", "idle", "-", "unknown_tool", "ergon catalog allow idle --writes"]))
        let broken = try #require(report.findings.first { $0.kind == "entry_unreadable" })
        #expect(broken.fix.hasSuffix("rm \(catalog.root.appending(path: "apps/broken.json").path(percentEncoded: false))"))
        #expect(report.findings.count == 8 && report.problems == 6)

        let moved = try #require(report.apps.first { $0.id == "moved" })
        #expect(moved.grants.map(\.current) == [false] && moved.grants[0].reads.isEmpty)

        let text = report.doctorText()
        #expect(text.contains("problem: The grant for codex is for \(old) mcp"))
        #expect(text.contains("(clients get command_changed)\n  fix: ergon catalog allow moved --client codex --writes"))
        #expect(text.hasSuffix("6 problems, 2 notes.\n"))
        // Problems come before notes.
        let firstNote = try #require(text.range(of: "note: "))
        #expect(text.range(of: "problem: ", options: .backwards).map { $0.lowerBound < firstNote.lowerBound } == true)
        #expect(report.statusText().contains("6 problems and 2 notes. Run `ergon catalog doctor` for the fixes."))
        #expect(report.statusText().contains("  codex  allowed for another copy"))
        #expect(report.statusText().contains("  claude-code  1 read, paused"))
    }

    @Test func aDamagedAllowlistIsTheFirstProblem() throws {
        defer { catalog.remove() }
        try catalog.register(entry("notes", try binary("notes"), [("look", .read)]))
        try catalog.store.allow("notes")
        try Data("[]".utf8).write(to: catalog.root.appending(path: "allowed.json"))
        let report = report()
        #expect(report.findings.first?.kind == "allowlist_unreadable")
        #expect(report.findings.first?.code == CatalogServer.ErrorCode.allowlistUnreadable)
        #expect(report.findings.first?.fix.hasSuffix(".damaged && ergon catalog allow <app-id>") == true)
        #expect(report.apps.map(\.id) == ["notes"] && report.apps[0].grants.isEmpty)
    }

    @Test func theJSONFollowsTheDocumentedShape() throws {
        defer { catalog.remove() }
        try catalog.register(entry("notes", try binary("notes"), [("look", .read)]))
        try catalog.store.allow("notes", client: "codex")
        try catalog.store.setPaused(true, app: "notes", client: "codex")
        let status = try JSON.parse(report().statusJSON())
        #expect(Set(status.objectValue!.keys) == ["format", "catalog", "apps", "clients", "problems", "notes"])
        let app = try #require(status["apps"]?[0])
        #expect(Set(app.objectValue!.keys) == ["id", "name", "installed", "running", "tools", "grants"])
        #expect(app["grants"] == [[
            "client": "codex", "reads": ["look"], "writes": [], "paused": true, "current": true, "opensApp": false,
        ]])
        let doctor = try JSON.parse(report().doctorJSON())
        #expect(Set(doctor.objectValue!.keys) == ["format", "catalog", "ok", "findings"])
        #expect(doctor["ok"] == true)
        #expect(doctor["findings"] == [[
            "severity": "note", "kind": "paused", "app": "notes", "client": "codex", "tool": nil,
            "code": "app_paused", "message": "Notes is paused for codex.", "fix": "ergon catalog resume notes --client codex",
        ]])
    }
}
