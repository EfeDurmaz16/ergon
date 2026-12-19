import ErgonAdd
import ErgonCatalog
import Foundation
import Testing
@testable import ErgonConnect

/// A throwaway Swift package app with one read and one write selected, a fake home, a
/// catalog folder and a temporary folder for the live socket. No real tool is started:
/// the runner is a closure the test supplies.
final class Site: @unchecked Sendable {
    let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appending(path: "ergon-doctor-\(UUID().uuidString)", directoryHint: .isDirectory)
    var project: URL { base.appending(path: "Timesheet", directoryHint: .isDirectory) }
    var home: URL { base.appending(path: "home", directoryHint: .isDirectory) }
    var catalog: URL { base.appending(path: "catalog", directoryHint: .isDirectory) }
    var tmp: URL { base.appending(path: "tmp", directoryHint: .isDirectory) }
    var bin: URL { base.appending(path: "bin", directoryHint: .isDirectory) }
    var binary: URL { bin.appending(path: "Timesheet") }
    var ergon: URL { base.appending(path: "installed/ergon") }

    /// What `mcp --check` answers. nil stands for a hang that was killed.
    var check: ProcessOutput? = ProcessOutput(status: 0, stdout: "hoursLogged\tread\nlogWork\twrite\n")
    var swift: ProcessOutput? = ProcessOutput(status: 0, stdout: "Apple Swift version 6.4\nTarget: arm64\n")

    init() throws {
        let files = FileManager.default
        for folder in [project.appending(path: "Sources/Timesheet"), home, catalog, tmp, bin, ergon.deletingLastPathComponent(),
                       base.appending(path: "ergon/Sources/ErgonMCP")] {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try """
        // swift-tools-version: 6.0
        import PackageDescription
        let package = Package(name: "Ergon", products: [.library(name: "ErgonMCP", targets: ["ErgonMCP"])],
                              targets: [.target(name: "ErgonMCP")])

        """.write(to: base.appending(path: "ergon/Package.swift"), atomically: true, encoding: .utf8)
        try "public enum Stub {}\n".write(to: base.appending(path: "ergon/Sources/ErgonMCP/Stub.swift"), atomically: true, encoding: .utf8)
        try executable(ergon)
    }

    func executable(_ url: URL) throws {
        try "#!/bin/sh\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path(percentEncoded: false))
    }

    func write(_ path: String, _ text: String) throws {
        try text.write(to: project.appending(path: path), atomically: true, encoding: .utf8)
    }

    func package() throws {
        try write("Package.swift", """
            // swift-tools-version: 6.1
            import PackageDescription

            let package = Package(
                name: "Timesheet",
                platforms: [.macOS(.v14)],
                targets: [
                    .executableTarget(name: "Timesheet")
                ]
            )

            """)
        try write("Sources/Timesheet/App.swift", """
            import SwiftUI

            @main
            struct TimesheetApp: App {
                var body: some Scene { WindowGroup { Text("x") } }
            }

            """)
        try write("Sources/Timesheet/Timesheet.swift", """
            import Foundation

            struct Timesheet: Sendable {
                var minutes: [String: Int]

                static func load(from path: String = "x") -> Timesheet { Timesheet(minutes: ["Acme": 305]) }

                /// Hours logged on a project.
                func hoursLogged(on project: String) -> Double { Double(minutes[project] ?? 0) / 60 }

                /// Log minutes on a project.
                func logWork(on project: String, minutes: Int) -> Int { minutes }
            }

            """)
    }

    /// `ergon add` for the read and the write, then a built app.
    func select() throws {
        try package()
        let workspace = try Workspace(root: project.path(percentEncoded: false))
        for (id, effect) in [("hoursLogged(on:)", ErgonManifest.Action.Effect.read), ("logWork(on:minutes:)", .write)] {
            let manifest = try workspace.add(AddRequest(
                candidateID: "Sources/Timesheet/Timesheet.swift#Timesheet." + id, effect: effect,
                ergonPath: base.appending(path: "ergon").path(percentEncoded: false)))
            try workspace.apply(try workspace.plan(manifest), manifest: manifest)
        }
        try executable(binary)
    }

    /// The project as it is once it is ready for CI: the read has an example and the Ergon
    /// package comes from the repository, not from a folder on this Mac.
    func finish() throws {
        let workspace = try Workspace(root: project.path(percentEncoded: false))
        var manifest = try #require(try workspace.loadManifest())
        let read = try #require(manifest.actions.firstIndex { $0.name == "hoursLogged" })
        manifest.actions[read].verify = .init(arguments: .object(["project": .string("Acme")]), expected: .double(5.083333333333333))
        try workspace.apply(try workspace.plan(manifest), manifest: manifest)
        let upgrade = try workspace.upgrade(to: .remote(url: "https://github.com/EfeDurmaz16/ergon.git", branch: "main"))
        try workspace.apply(upgrade.changes, manifest: upgrade.manifest)
    }

    /// Whether this Mac can ask for Touch ID or a password, as a test sets it. nil: not asked.
    var deviceOwner: Bool?

    var socketListens = true
    var socketOwner: String?
    var inputs: DoctorInputs {
        var owner: (@Sendable () -> Bool)?
        if let value = deviceOwner { owner = { value } }
        var inputs = DoctorInputs(
            project: project.path(percentEncoded: false), environment: ClientEnvironment(home: home),
            ergon: ergon.path(percentEncoded: false), ergonVersion: "ergon 0.1.0", binary: nil, catalog: catalog,
            temporaryDirectory: tmp.path(percentEncoded: false), userID: getuid(),
            run: { [self] executable, arguments, _ in
                if arguments == ["swift", "--version"] { return swift }
                if arguments.starts(with: ["swift", "build", "--show-bin-path"]) {
                    return ProcessOutput(status: 0, stdout: bin.path(percentEncoded: false).dropLast() + "\n")
                }
                if arguments == ["mcp", "--check"], executable == binary.path(percentEncoded: false) { return check }
                return nil
            }, deviceOwnerAvailable: owner)
        // Tests put a plain file where the socket is; whether anything listens is the test's to say.
        let (listens, behind) = (socketListens, socketOwner)
        inputs.socketAccepts = { _ in listens }
        inputs.socketOwner = { _ in behind }
        return inputs
    }

    func findings() -> [String: Finding] {
        let all = Doctor.run(inputs)
        // Every state doctor names is in the documented list.
        for finding in all where finding.status != .ok { #expect(Doctor.knownIDs.contains(finding.id), "\(finding.id)") }
        for finding in all where finding.status == .failure || finding.status == .warning { #expect(finding.fix != nil, "\(finding.id)") }
        return Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func config(_ client: Client, _ text: String) throws {
        let file = ClientEnvironment(home: home).configFile(for: client)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
    }

    func register(command: [String]? = nil) throws {
        let apps = catalog.appending(path: "apps")
        try FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
        let entry = AppEntry(id: "timesheet", name: "Timesheet", command: command ?? [binary.path(percentEncoded: false), "mcp"],
                             tools: [.init(name: "hoursLogged", effect: .read), .init(name: "logWork", effect: .write)])
        try JSONEncoder().encode(entry).write(to: apps.appending(path: "timesheet.json"))
    }

    func remove() { try? FileManager.default.removeItem(at: base) }
}

@Suite("Doctor")
struct DoctorTests {
    @Test func aHealthyProjectHasNoFailures() throws {
        let site = try Site()
        defer { site.remove() }
        try site.select()
        try site.finish()
        try site.register()
        _ = try CatalogStore(directory: site.catalog).allow("timesheet", writes: true)
        let socketFolder = site.tmp.appending(path: "ergon-\(getuid())")
        try FileManager.default.createDirectory(at: socketFolder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try Data().write(to: socketFolder.appending(path: "Timesheet-0a1b2c3d.sock"))
        for client in Client.allCases {
            _ = try Connector.apply(Connector.plan(client, entry: .catalog(ergon: site.ergon.path(percentEncoded: false)),
                                                   environment: ClientEnvironment(home: site.home), codexLiveList: true))
        }
        let all = Doctor.run(site.inputs)
        #expect(all.allSatisfy { $0.status == .ok }, "\(all.filter { $0.status != .ok })")
        #expect(all.map(\.id) == ["swift", "ergon", "project", "manifest", "generated", "dependency", "app", "mcp_check", "live_app",
                                  "access", "call_limits", "write_rules", "catalog", "client", "client", "client", "client", "client"])
        #expect(Doctor.render(all).hasSuffix("Everything checked is fine."))
    }

    /// Below macOS 14 the access pane cannot be shown as it is. At 14 nothing is said (the test above).
    @Test func namesADeploymentTargetBelowThePane() throws {
        let site = try Site()
        defer { site.remove() }
        try site.select()
        let package = site.project.appending(path: "Package.swift")
        let text = try String(contentsOf: package, encoding: .utf8)
        try text.replacingOccurrences(of: ".macOS(.v14)", with: ".macOS(.v13)").write(to: package, atomically: true, encoding: .utf8)
        let workspace = try Workspace(root: site.project.path(percentEncoded: false))
        let manifest = try #require(try workspace.loadManifest())
        let found = Doctor.checkDeployment(workspace, manifest: manifest)
        #expect(found.map(\.id) == ["deployment_below_pane"] && found.first?.status == .warning)
        #expect(found.first?.detail == "The access pane needs macOS 14; show it inside if #available(macOS 14, *). macOS 13 support was built and verified on macOS 27.2 only.")
        #expect(Doctor.knownIDs.contains("deployment_below_pane"))
        try text.write(to: package, atomically: true, encoding: .utf8)
        #expect(Doctor.checkDeployment(workspace, manifest: manifest).isEmpty)
    }

    @Test func namesAReadWhoseFunctionChangesSomething() throws {
        let site = try Site()
        defer { site.remove() }
        try site.select()
        #expect(site.findings()["read_with_effect"] == nil)

        // The read's function now also writes a default. Its signature, and so its snapshot, is the same.
        let file = site.project.appending(path: "Sources/Timesheet/Timesheet.swift")
        let source = try String(contentsOf: file, encoding: .utf8)
        try source.replacingOccurrences(
            of: "{ Double(minutes[project] ?? 0) / 60 }",
            with: "{ UserDefaults.standard.set(project, forKey: \"last\"); return Double(minutes[project] ?? 0) / 60 }"
        ).write(to: file, atomically: true, encoding: .utf8)
        let finding = try #require(site.findings()["read_with_effect"])
        #expect(finding.status == .warning)
        #expect(finding.subject == "hoursLogged")
        #expect(finding.detail.contains("userDefaultsWrite"))
        #expect(finding.fix?.hasSuffix("--write") == true)
    }

    @Test func namesAMissingToolchainProjectAndManifest() throws {
        let site = try Site()
        defer { site.remove() }
        site.swift = nil
        var found = site.findings()
        #expect(found["swift_missing"]?.status == .failure)
        #expect(found["no_project"]?.status == .failure)
        #expect(found["catalog_empty"]?.status == .warning)
        #expect(found["client_not_installed"]?.status == .skipped)

        try site.package()
        found = site.findings()
        #expect(found["no_project"] == nil)
        #expect(found["no_manifest"]?.status == .warning)
        #expect(found["no_manifest"]?.fix?.contains("ergon add") == true)

        try site.write("ergon.json", "{ not json")
        #expect(site.findings()["manifest_invalid"]?.status == .failure)

        var inputs = site.inputs
        inputs.project = site.base.appending(path: "nowhere").path(percentEncoded: false)
        #expect(Doctor.run(inputs).contains { $0.id == "no_project" })
        inputs.ergon = "/Users/me/ergon/Tools/.build/debug/ergon"
        #expect(Doctor.run(inputs).contains { $0.id == "ergon_in_build_folder" && $0.status == .warning })
    }

    @Test func namesStaleGeneratedFilesAndAnUnbuiltApp() throws {
        let site = try Site()
        defer { site.remove() }
        try site.select()
        try FileManager.default.removeItem(at: site.binary)
        var found = site.findings()
        #expect(found["generated"]?.status == .ok)
        #expect(found["app_not_built"]?.fix?.hasPrefix("swift build") == true)

        // Someone deleted a generated file.
        try FileManager.default.removeItem(at: site.project.appending(path: "Sources/Timesheet/\(Workspace.actionsFile)"))
        found = site.findings()
        #expect(found["generated_stale"]?.status == .failure)
        #expect(found["generated_stale"]?.fix == "ergon generate")

        // The function the manifest points at changed its signature.
        let source = site.project.appending(path: "Sources/Timesheet/Timesheet.swift")
        let text = try String(contentsOf: source, encoding: .utf8)
        try text.replacingOccurrences(of: "func hoursLogged(on project: String) -> Double", with: "func hoursLogged(on project: String) -> Int")
            .replacingOccurrences(of: "Double(minutes[project] ?? 0) / 60", with: "0")
            .write(to: source, atomically: true, encoding: .utf8)
        #expect(site.findings()["generated_refused"]?.status == .failure)
    }

    @Test func namesWhatTheBuiltAppAnswers() throws {
        let site = try Site()
        defer { site.remove() }
        try site.select()
        #expect(site.findings()["mcp_check"]?.status == .ok)

        site.check = nil
        #expect(site.findings()["mcp_check_timeout"]?.status == .failure)

        site.check = ProcessOutput(status: 65, stderr: "warning: ergon.json asks for ErgonCheckLogWork but ErgonActions does not conform.\n")
        #expect(site.findings()["hook_missing"]?.detail.contains("ErgonCheckLogWork") == true)
        #expect(site.findings()["hook_missing"]?.status == .failure)

        site.check = ProcessOutput(status: 1, stderr: "note\nCannot start: duplicate tool name\n")
        #expect(site.findings()["mcp_check_failed"]?.detail == "Cannot start: duplicate tool name")

        // Built before logWork was added, and hoursLogged was a write then.
        site.check = ProcessOutput(status: 0, stdout: "hoursLogged\twrite\noldTool\tread\n")
        let mismatch = try #require(site.findings()["tools_mismatch"])
        #expect(mismatch.detail.contains("not in the build: logWork"))
        #expect(mismatch.detail.contains("only in the build: oldTool"))
        #expect(mismatch.detail.contains("read/write differs: hoursLogged"))
        #expect(mismatch.fix == "Rebuild the app.")

        // A missing preview only warns: the sheet falls back to the tool name.
        site.check = ProcessOutput(status: 0, stdout: "hoursLogged\tread\nlogWork\twrite\n", stderr: "warning: no ErgonPreviewLogWork\n")
        #expect(site.findings()["hook_missing"]?.status == .warning)

        // An Xcode app's build folder is not guessable.
        var manifest = try #require(try Workspace(root: site.project.path(percentEncoded: false)).loadManifest())
        manifest.target.kind = .xcode
        manifest.target.name = nil
        try site.write("ergon.json", try manifest.encoded())
        #expect(site.findings()["app_binary_unknown"]?.status == .skipped)
        var inputs = site.inputs
        inputs.binary = site.binary.path(percentEncoded: false)
        #expect(Doctor.run(inputs).contains { $0.id == "app" && $0.status == .ok })
    }

    @Test func namesTheLiveAppState() throws {
        let site = try Site()
        defer { site.remove() }
        try site.select()
        #expect(site.findings()["app_not_running"]?.status == .warning)
        let folder = site.tmp.appending(path: "ergon-\(getuid())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o755])
        let unsafe = try #require(site.findings()["socket_folder_unsafe"])
        #expect(unsafe.status == .failure)
        #expect(unsafe.fix == "chmod 700 \(folder.path(percentEncoded: false))")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path(percentEncoded: false))
        #expect(site.findings()["app_not_running"]?.detail.contains("not open") == true)
        try Data().write(to: folder.appending(path: "Timesheet-0a1b2c3d.sock"))
        #expect(site.findings()["live_app"]?.status == .ok)
    }

    /// A socket file is not an open app, and an open app of the same name may be another build.
    @Test func aStaleSocketOrAnotherBuildIsNotThisAppRunning() throws {
        var site = try Site()
        defer { site.remove() }
        try site.select()
        let folder = site.tmp.appending(path: "ergon-\(getuid())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let socket = folder.appending(path: "Timesheet-0a1b2c3d.sock")
        try Data().write(to: socket)
        site.socketListens = false
        let stale = try #require(site.findings()["socket_stale"])
        #expect(stale.status == .warning && stale.detail.contains("nothing listens") && site.findings()["live_app"] == nil)
        // The real probe says the same of a plain file, and names nobody behind it.
        #expect(!AppLauncher.socketAccepts(socket.path(percentEncoded: false)))
        #expect(SocketOwner.executable(socket.path(percentEncoded: false)) == nil)
        site.socketListens = true
        site.socketOwner = "/Other/Timesheet"
        let other = try #require(site.findings()["live_app_other_build"])
        #expect(other.status == .warning && other.detail.contains("/Other/Timesheet") && site.findings()["live_app"] == nil)
        site.socketOwner = site.binary.path(percentEncoded: false)
        #expect(site.findings()["live_app"]?.status == .ok)
    }

    @Test func namesEachCatalogState() throws {
        let site = try Site()
        defer { site.remove() }
        try site.select()
        let not = try #require(site.findings()["catalog_not_registered"])
        #expect(not.fix == "ergon catalog register \(site.binary.path(percentEncoded: false))")
        try site.register()
        #expect(site.findings()["catalog_not_allowed"]?.fix == "ergon catalog allow timesheet")
        let store = CatalogStore(directory: site.catalog)
        _ = try store.allow("timesheet")
        #expect(site.findings()["catalog"]?.detail == "timesheet allowed: 1 of 2 tool(s)")
        #expect(site.findings()["catalog_paused"] == nil)
        try store.setPaused(true, app: "timesheet")
        #expect(site.findings()["catalog_paused"]?.fix == "ergon catalog resume timesheet")
        try store.setPaused(false, app: "timesheet")
        try site.register(command: ["/Applications/Other/Timesheet", "mcp"])
        #expect(site.findings()["catalog_command_changed"]?.status == .warning)
        #expect(site.findings()["catalog_command_changed"]?.fix == "ergon catalog accept timesheet")
        try "nope".write(to: site.catalog.appending(path: "apps/broken.json"), atomically: true, encoding: .utf8)
        #expect(site.findings()["catalog_entry_invalid"]?.status == .warning)
        try "{ nope".write(to: site.catalog.appending(path: "allowed.json"), atomically: true, encoding: .utf8)
        #expect(site.findings()["catalog_unreadable"]?.status == .failure)
    }

    @Test func namesEachClientState() throws {
        let site = try Site()
        defer { site.remove() }
        try site.select()
        let ergon = site.ergon.path(percentEncoded: false)
        let binary = site.binary.path(percentEncoded: false)

        try site.config(.cursor, "{ broken")
        try site.config(.claudeDesktop, "{\"mcpServers\": {\"other\": {\"command\": \"x\"}}}")
        try site.config(.codex, "[mcp_servers.ergon]\ncommand = \"/gone/ergon\"\nargs = [\"catalog\", \"mcp\"]\n")
        try site.config(.claudeCode, "{\"mcpServers\": {\"timesheet\": {\"command\": \"\(ergon)\", \"args\": [\"mcp\"]}}}")
        let byClient = Dictionary(Doctor.run(site.inputs).filter { Client.allCases.map(\.displayName).contains($0.subject) }.map { ($0.subject, $0) },
                                  uniquingKeysWith: { first, _ in first })
        #expect(byClient["Cursor"]?.id == "client_config_invalid")
        #expect(byClient["Claude Desktop"]?.id == "client_entry_missing")
        #expect(byClient["Claude Desktop"]?.fix == "ergon connect claude-desktop")
        #expect(byClient["Codex"]?.id == "client_entry_broken")
        #expect(byClient["Codex"]?.detail.contains("/gone/ergon") == true)
        // A per-app entry that starts something other than the build doctor just checked.
        #expect(byClient["Claude Code"]?.id == "client_entry_other_build")
        #expect(byClient["Claude Code"]?.fix == "ergon connect claude-code --per-app")

        try site.config(.claudeCode, "{\"mcpServers\": {\"timesheet\": {\"command\": \"\(binary)\", \"args\": [\"mcp\"]}}}")
        try site.config(.codex, "[mcp_servers.ergon]\ncommand = \"\(ergon)\"\nargs = [\"catalog\", \"mcp\"]\n")
        let fixed = Doctor.run(site.inputs)
        #expect(fixed.first { $0.subject == "Claude Code" }?.detail == "Entry \"timesheet\"")
        // Codex ships the live list off, so doctor says why a new app would not show up. Not a fault.
        let codex = try #require(fixed.first { $0.subject == "Codex" })
        #expect(codex.status == .ok)
        #expect(codex.detail.hasPrefix("Entry \"ergon\" (catalog). An open session does not see a newly allowed app"))
        _ = try Connector.apply(Connector.plan(.codex, entry: .catalog(ergon: ergon), environment: ClientEnvironment(home: site.home), codexLiveList: true))
        #expect(Doctor.run(site.inputs).first { $0.subject == "Codex" }?.detail == "Entry \"ergon\" (catalog)")
    }

    @Test func theDocumentationListsEveryName() throws {
        let doc = URL(filePath: #filePath).appending(path: "../../../../docs/connect.md").standardizedFileURL
        let text = try String(contentsOf: doc, encoding: .utf8)
        for id in Doctor.knownIDs { #expect(text.contains("| `\(id)` |"), "docs/connect.md does not list \(id)") }
    }

    @Test func rendersEachProblemWithItsNameAndFix() {
        let text = Doctor.render([
            Finding("swift", .ok, "swift", "Apple Swift version 6.4"),
            Finding("generated_stale", .failure, "generated files", "Out of date: A.swift", fix: "ergon generate"),
            Finding("client_not_installed", .skipped, "Cursor", "Not found on this Mac."),
        ])
        #expect(text == """
            ok    swift            Apple Swift version 6.4
            FAIL  generated files  Out of date: A.swift  [generated_stale]
                                   Fix: ergon generate
            skip  Cursor           Not found on this Mac.  [client_not_installed]

            1 failure(s), 0 warning(s).
            """)
    }
}
