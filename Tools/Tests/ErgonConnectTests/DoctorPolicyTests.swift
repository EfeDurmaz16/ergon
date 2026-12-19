import ErgonAdd
import ErgonCatalog
import Foundation
import Testing
@testable import ErgonConnect

/// The states that come from a choice someone made: the package source, the app's own access
/// switches, per-client catalog grants, write rules and live objects.
@Suite("Doctor policy states")
struct DoctorPolicyTests {
    @Test func namesALocalCheckoutAndAMissingOne() throws {
        let site = try Site()
        defer { site.remove() }
        try site.select()
        // The quickstart's own setup: said once, not counted as a problem.
        let hint = try #require(site.findings()["dependency_local_path"])
        #expect(hint.status == .ok && hint.detail.contains("ergon upgrade --ergon-url"))
        // With the CI job in the project it is a real problem: that job cannot build.
        try FileManager.default.createDirectory(at: site.project.appending(path: ".github/workflows"), withIntermediateDirectories: true)
        try site.write(".github/workflows/ergon.yml", "name: Ergon\n")
        let local = try #require(site.findings()["dependency_local_path"])
        #expect(local.status == .warning)
        #expect(local.fix == "ergon upgrade --ergon-url https://github.com/EfeDurmaz16/ergon.git --ergon-branch main")
        // The checkout is deleted or the project was cloned on another Mac: the app cannot build.
        try FileManager.default.removeItem(at: site.base.appending(path: "ergon"))
        #expect(site.findings()["dependency_checkout_missing"]?.status == .failure)
        #expect(site.findings()["dependency_local_path"] == nil)
    }

    @Test func namesEachAccessSwitch() throws {
        let site = try Site()
        defer { site.remove() }
        try site.select()
        #expect(site.findings()["access"]?.detail.contains("Never changed") == true)

        let folder = site.home.appending(path: "Library/Application Support/Timesheet/Ergon")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "access.json")
        func set(_ text: String) throws { try Data(text.utf8).write(to: file) }

        try set(#"{"enabled":true,"disabledActions":["logWork","goneTool"]}"#)
        let one = try #require(site.findings()["access_action_off"])
        #expect(one.status == .warning)
        // A name the app no longer exposes is not reported.
        #expect(one.detail.contains("logWork") && !one.detail.contains("goneTool"))

        try set(#"{"enabled":false}"#)
        #expect(site.findings()["access_off"]?.status == .failure)
        // The server treats a file it cannot read as everything off. Doctor must not call that fine.
        try set("{ not json")
        #expect(site.findings()["access_unreadable"]?.status == .failure)
        try set(#"{"enabled":true}"#)
        #expect(site.findings()["access"]?.status == .ok)
    }

    @Test func accessFileFollowsTheReceiptsFolderOverride() throws {
        let site = try Site()
        defer { site.remove() }
        try site.select()
        let folder = site.base.appending(path: "receipts")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"enabled":false}"#.utf8).write(to: folder.appending(path: "access.json"))
        var inputs = site.inputs
        #expect(!Doctor.run(inputs).contains { $0.id == "access_off" })
        inputs.environment = ClientEnvironment(home: site.home, variables: ["ERGON_RECEIPTS_DIR": folder.path(percentEncoded: false)])
        #expect(Doctor.run(inputs).contains { $0.id == "access_off" })
    }

    @Test func namesWhatEachClientGrantLeavesOut() throws {
        let site = try Site()
        defer { site.remove() }
        try site.select()
        try site.register()
        let store = CatalogStore(directory: site.catalog)

        // Only Codex was allowed: every other client gets nothing.
        try store.allow("timesheet", client: "codex")
        var found = site.findings()
        #expect(found["catalog_client_only"]?.detail.contains("codex only") == true)
        #expect(found["catalog_writes_not_allowed"]?.fix == "ergon catalog allow timesheet --writes")

        // Everyone gets reads and writes, but Codex keeps its older, reads-only grant.
        try store.allow("timesheet", writes: true)
        found = site.findings()
        #expect(found["catalog_client_only"] == nil)
        #expect(found["catalog_writes_not_allowed"] == nil)
        let narrower = try #require(found["catalog_client_narrower"])
        #expect(narrower.detail.contains("codex does not get logWork"))
        #expect(narrower.fix?.hasPrefix("ergon catalog allow timesheet --client codex --writes") == true)

        try store.deny("timesheet", client: "codex")
        try store.allow("timesheet", only: ["logWork"])
        found = site.findings()
        #expect(found["catalog_client_narrower"] == nil)
        #expect(found["catalog_tools_not_allowed"]?.detail.contains("hoursLogged") == true)
    }

    @Test func namesAWriteTheCatalogCannotOpenTheAppFor() throws {
        let site = try Site()
        defer { site.remove() }
        try site.select()
        // An app that registered a bundle and a socket can be opened for a write, if a grant says so.
        let apps = site.catalog.appending(path: "apps")
        try FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
        var entry = AppEntry(id: "timesheet", name: "Timesheet", command: [site.binary.path(percentEncoded: false), "mcp"],
                             tools: [.init(name: "hoursLogged", effect: .read), .init(name: "logWork", effect: .write)])
        entry.bundleID = "dev.example.Timesheet"
        entry.socket = "/tmp/x/Timesheet.sock"
        try JSONEncoder().encode(entry).write(to: apps.appending(path: "timesheet.json"))
        try #require(entry.launchTarget != nil)
        let store = CatalogStore(directory: site.catalog)

        try store.allow("timesheet", writes: true)
        #expect(site.findings()["catalog_no_launch"]?.fix?.hasPrefix("ergon catalog allow timesheet --writes --launch") == true)
        try store.allow("timesheet", writes: true, launch: true)
        #expect(site.findings()["catalog_no_launch"] == nil)
        // Reads only: nothing to open the app for.
        try store.allow("timesheet")
        #expect(site.findings()["catalog_no_launch"] == nil)
    }

    @Test func namesExamplesAndWriteRules() throws {
        let site = try Site()
        defer { site.remove() }
        try site.select()
        #expect(site.findings()["example_missing"]?.detail.hasPrefix("hoursLogged has no example") == true)
        #expect(site.findings()["write_rules"]?.detail.contains("logWork: asks in the app, a repeat within 10 minutes is refused") == true)
        #expect(site.findings()["call_limits"]?.detail.hasPrefix("reads 60 at once then 600 a minute, writes 5 at once then 30 a minute (the standard).") == true)

        let workspace = try Workspace(root: site.project.path(percentEncoded: false))
        var manifest = try #require(try workspace.loadManifest())
        let write = try #require(manifest.actions.firstIndex { $0.name == "logWork" })
        manifest.actions[write].repeats = .repeatable
        manifest.actions[write].strong = true
        try workspace.apply(try workspace.plan(manifest), manifest: manifest)
        try site.finish()

        var found = site.findings()
        #expect(found["example_missing"] == nil)
        #expect(found["write_repeatable"]?.status == .warning)
        #expect(found["write_rules"]?.detail.contains("then Touch ID or password, every approved call runs") == true)
        // Not asked (as in a test or a script): no claim either way.
        #expect(found["strong_unavailable"] == nil)
        site.deviceOwner = false
        found = site.findings()
        #expect(found["strong_unavailable"]?.status == .failure)
        site.deviceOwner = true
        #expect(site.findings()["strong_unavailable"] == nil)

        manifest = try #require(try workspace.loadManifest())
        manifest.actions[write].repeats = .exactlyOnce
        try workspace.apply(try workspace.plan(manifest), manifest: manifest)
        found = site.findings()
        #expect(found["write_repeatable"] == nil)
        #expect(found["write_rules"]?.detail.contains("the same arguments never run twice") == true)
    }

    @Test func namesMarksThatAreNotAddedOrCannotBeRead() throws {
        let site = try Site()
        defer { site.remove() }
        try site.select()
        // No mark in the project: nothing is said about marks.
        #expect(!Doctor.run(site.inputs).contains { $0.subject == "action marks" })

        let file = site.project.appending(path: "Sources/Timesheet/Timesheet.swift")
        var text = try String(contentsOf: file, encoding: .utf8)
        text = text.replacingOccurrences(of: "    /// Hours logged", with: "    // @ErgonAction(.read)\n    /// Hours logged")
        try text.write(to: file, atomically: true, encoding: .utf8)
        #expect(site.findings()["marks"]?.status == .ok)

        // The mark now says write, and ergon.json still has the read.
        try text.replacingOccurrences(of: "@ErgonAction(.read)", with: "@ErgonAction(.write)").write(to: file, atomically: true, encoding: .utf8)
        let pending = try #require(site.findings()["mark_not_added"])
        #expect(pending.fix == "ergon add --marked")
        #expect(pending.detail.contains("hoursLogged"))

        try text.replacingOccurrences(of: "@ErgonAction(.read)", with: "@ErgonAction(.raed)").write(to: file, atomically: true, encoding: .utf8)
        let invalid = try #require(site.findings()["mark_invalid"])
        #expect(invalid.detail.contains("Sources/Timesheet/Timesheet.swift:"))
    }

    @Test func anUnpinnedWriteOnALiveObjectIsAHintNotAWarning() throws {
        let site = try Site()
        defer { site.remove() }
        try site.select()
        let workspace = try Workspace(root: site.project.path(percentEncoded: false))
        var manifest = try #require(try workspace.loadManifest())
        let write = try #require(manifest.actions.firstIndex { $0.name == "logWork" })
        // "Add a note" on the open document: no selection is involved, so nothing is wrong.
        manifest.actions[write].receiver = .current
        var found = Doctor.checkActions(workspace, manifest: manifest, appOpen: true, inputs: site.inputs)
        let hint = try #require(found.first { $0.id == "write_not_pinned" })
        #expect(hint.status == .ok)
        #expect(hint.detail.contains("logWork") && hint.detail.contains("--context selection"))
        #expect(!found.contains { $0.subject == "write rules" && $0.status != .ok })

        manifest.actions[write].context = .selection
        found = Doctor.checkActions(workspace, manifest: manifest, appOpen: true, inputs: site.inputs)
        #expect(!found.contains { $0.id == "write_not_pinned" })
        #expect(found.first { $0.id == "write_rules" }?.detail.contains("pinned to the approved selection") == true)
    }
}
