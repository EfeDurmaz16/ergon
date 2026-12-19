import Foundation
import Testing
@testable import ErgonAdd
@testable import ErgonScan
import ErgonVerify

private let packageSwift = """
// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "Timesheet",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Timesheet")
    ]
)

"""

let appSwift = """
import SwiftUI

@main
struct TimesheetApp: App {
    var body: some Scene { WindowGroup { Text("x") } }
}

"""

private let timesheetSwift = """
import Foundation

struct Timesheet: Sendable {
    var minutes: [String: Int]

    static func load(from path: String = "x") -> Timesheet { Timesheet(minutes: ["Acme": 305]) }

    /// Hours logged on a project, rounded to a quarter hour.
    func hoursLogged(on project: String) -> Double {
        (Double(minutes[project] ?? 0) / 15).rounded() * 15 / 60
    }

    /// The billable amount for a project.
    func invoiceTotal(for project: String, hourlyRate: Int) -> Int {
        Int((hoursLogged(on: project) * Double(hourlyRate)).rounded())
    }

    func lastEdit(at date: Date) -> Bool { true }
}

"""

let hoursID = "Sources/Timesheet/Timesheet.swift#Timesheet.hoursLogged(on:)"
private let invoiceID = "Sources/Timesheet/Timesheet.swift#Timesheet.invoiceTotal(for:hourlyRate:)"

/// A throwaway SwiftPM app and a fake ergon checkout, both in a temporary folder.
struct Fixture {
    let base: URL
    let root: URL
    let ergon: URL

    /// `ergonFolder` is the checkout's folder name. SwiftPM derives a path dependency's identity
    /// from it, so tests use names other than `ergon`.
    init(ergonFolder: String = "ergon") throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("ergon-add-\(UUID().uuidString)")
        root = base.appendingPathComponent("Timesheet")
        ergon = base.appendingPathComponent(ergonFolder)
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("Sources/Timesheet"), withIntermediateDirectories: true)
        try fm.createDirectory(at: ergon.appendingPathComponent("Sources/ErgonMCP"), withIntermediateDirectories: true)
        // A minimal package with the real package and product names, enough for SwiftPM to resolve.
        try """
        // swift-tools-version: 6.0
        import PackageDescription
        let package = Package(name: "Ergon", products: [.library(name: "ErgonMCP", targets: ["ErgonMCP"])],
                              targets: [.target(name: "ErgonMCP")])

        """.write(to: ergon.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        try "public enum ErgonMCPStub {}\n".write(to: ergon.appendingPathComponent("Sources/ErgonMCP/Stub.swift"),
                                                   atomically: true, encoding: .utf8)
        try write("Package.swift", packageSwift)
        try write("Sources/Timesheet/App.swift", appSwift)
        try write("Sources/Timesheet/Timesheet.swift", timesheetSwift)
    }

    func write(_ path: String, _ text: String) throws {
        try text.write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8)
    }

    func read(_ path: String) -> String? { try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }

    var workspace: Workspace { get throws { try Workspace(root: root.path) } }

    /// `ergon add` without the printing.
    @discardableResult
    func add(_ id: String, _ effect: ErgonManifest.Action.Effect?) throws -> [FileChange] {
        let workspace = try self.workspace
        let manifest = try workspace.add(AddRequest(candidateID: id, effect: effect, ergonPath: ergon.path))
        let changes = try workspace.plan(manifest)
        try workspace.apply(changes, manifest: manifest)
        return changes
    }

    func cleanUp() { try? FileManager.default.removeItem(at: base) }
}

private let goldenActions = """
// swiftlint:disable all
import ErgonMCP
import Foundation

/// Actions selected in ergon.json, exposed by `Timesheet mcp`.
enum ErgonActions {
    static var all: [DynamicTool] {
        var tools: [DynamicTool] = []
        tools.append(
            DynamicTool.read(
                "hoursLogged", description: "Hours logged on a project, rounded to a quarter hour.",
                inputs: [
                    .input("project", String.self, description: "project: hours logged on project."),
                ],
                run: { @MainActor (inputs: ActionInputs) async throws -> Double in
                    let project: String = try inputs.required("project")
                    return Timesheet.load().hoursLogged(on: project)
                }
            )
        )
        tools.append(
            DynamicTool.read(
                "invoiceTotal", description: "The billable amount for a project.",
                inputs: [
                    .input("project", String.self, description: "project: invoice total for project."),
                    .input("hourlyRate", Int.self),
                ],
                run: { @MainActor (inputs: ActionInputs) async throws -> Int in
                    let project: String = try inputs.required("project")
                    let hourlyRate: Int = try inputs.required("hourlyRate")
                    return Timesheet.load().invoiceTotal(for: project, hourlyRate: hourlyRate)
                }
            )
        )
        return tools
    }

    static let reads: Set<String> = ["hoursLogged", "invoiceTotal"]
    static let writes: Set<String> = []

    /// Runs `ErgonSetup.setUp()` when the app conforms `ErgonActions` to it, once, before the first request.
    @MainActor static func prepare() async throws {
        if let setup = (ErgonActions.self as Any) as? ErgonSetup.Type { try await setup.setUp() }
    }

    /// Whether AI access to Timesheet is paused. While it is, every tool call from every client fails
    /// with `paused` and nothing runs. The pause holds across launches until it is taken back.
    static var isAIPaused: Bool { AIPause.isPaused(app: "Timesheet") }

    /// Pauses or resumes AI access to Timesheet. Wire it to a menu item or a button in your app.
    static func setAIPaused(_ paused: Bool) throws { try AIPause.set(paused, app: "Timesheet") }
}

/// Optional app setup for `Timesheet mcp`, such as loading a store the actions read. Conform in your own file:
///
///     extension ErgonActions: ErgonSetup {
///         static func setUp() async throws { try await Store.shared.load() }
///     }
///
/// If it throws, the server exits with the error on stderr before answering anything.
protocol ErgonSetup {
    @MainActor static func setUp() async throws
}

"""

@Suite("ergon add")
struct GeneratorTests {
    @Test func goldenOutputForTimesheet() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.add(hoursID, .read)
        try fixture.add(invoiceID, .read)

        let actions = try #require(fixture.read("Sources/Timesheet/ErgonActions.generated.swift"))
        #expect(stampState(actions) == .intact)
        #expect(String(actions.drop { $0 != "\n" }.dropFirst()) == goldenActions)

        let entry = try #require(fixture.read("Sources/Timesheet/ErgonEntry.generated.swift"))
        #expect(entry.contains("@main\nenum ErgonEntry"))
        #expect(entry.contains("TimesheetApp.main()"))
        #expect(entry.contains("name: \"Timesheet\", actions: ErgonActions.all, reads: ErgonActions.reads, writes: ErgonActions.writes,\n            prepare: { try await ErgonActions.prepare() })"))

        // The only edit to the developer's app file is the @main line.
        #expect(fixture.read("Sources/Timesheet/App.swift") == appSwift.replacingOccurrences(of: "@main\n", with: ""))
        let manifest = try #require(try fixture.workspace.loadManifest())
        let ergonPath = try #require(manifest.ergon.path)
        #expect(fixture.read("Package.swift") == packageSwift
            .replacingOccurrences(of: "    targets: [\n        .executableTarget(name: \"Timesheet\")", with: """
                dependencies: [
                    .package(name: "ergon", path: \(literal(ergonPath))),
                ],
                targets: [
                    .executableTarget(name: "Timesheet", dependencies: [.product(name: "ErgonMCP", package: "ergon")])
            """))
        #expect(manifest.actions.map(\.name) == ["hoursLogged", "invoiceTotal"])
        #expect(manifest.clientName == "timesheet")
        #expect(fixture.read("ergon.json")?.contains(#""clientName" : "timesheet""#) == true)
        #expect(manifest.entry == .init(style: .attribute, appType: "TimesheetApp", file: "Sources/Timesheet/App.swift"))
    }

    @Test func rerunChangesNothing() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.add(hoursID, .read)
        #expect(try fixture.add(hoursID, .read).isEmpty)
        let workspace = try fixture.workspace
        #expect(try workspace.plan(try #require(try workspace.loadManifest())).isEmpty)
    }

    /// A re-add that changes only the description must not rename a tool that has its own name.
    @Test func aReAddKeepsACustomName() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let workspace = try fixture.workspace
        var first = AddRequest(candidateID: hoursID, effect: .read, ergonPath: fixture.ergon.path)
        first.name = "logHours"
        var manifest = try workspace.add(first)
        try workspace.apply(try workspace.plan(manifest), manifest: manifest)
        var second = AddRequest(candidateID: hoursID, effect: .read)
        second.description = "Returns the hours logged for one project."
        manifest = try workspace.add(second)
        #expect(manifest.actions.map(\.name) == ["logHours"])
        #expect(manifest.actions.first?.description == "Returns the hours logged for one project.")
    }

    @Test func effectIsRequired() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        #expect(throws: AddError.self) { try fixture.add(hoursID, nil) }
        #expect(fixture.read("ergon.json") == nil)
    }

    @Test func handEditedFileIsRefused() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.add(hoursID, .read)
        let path = "Sources/Timesheet/ErgonActions.generated.swift"
        let original = try #require(fixture.read(path))
        try fixture.write(path, original.replacingOccurrences(of: "return tools", with: "return tools // mine"))
        let workspace = try fixture.workspace
        let manifest = try #require(try workspace.loadManifest())
        #expect { try workspace.plan(manifest) } throws: { ($0 as? AddError)?.description.contains("edited by hand") == true }
        let forced = try workspace.plan(manifest, force: true)
        #expect(forced.map(\.path) == [path])
        try workspace.apply(forced, manifest: manifest)
        #expect(fixture.read(path) == original)
    }

    @Test func foreignFileWithGeneratedNameIsRefused() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.write("Sources/Timesheet/ErgonActions.generated.swift", "// mine\n")
        #expect(throws: AddError.self) { try fixture.add(hoursID, .read) }
        #expect(fixture.read("Sources/Timesheet/ErgonActions.generated.swift") == "// mine\n")
    }

    @Test func changedSignatureNeedsConfirmation() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.add(hoursID, .read)
        try fixture.write("Sources/Timesheet/Timesheet.swift", timesheetSwift.replacingOccurrences(
            of: "func hoursLogged(on project: String) -> Double", with: "func hoursLogged(on project: String) -> Int"))
        let workspace = try fixture.workspace
        #expect { try workspace.plan(try #require(try workspace.loadManifest())) } throws: {
            ($0 as? AddError)?.description.contains("changed since it was added") == true
        }
    }

    @Test func notGeneratableIsReportedNotDropped() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.write("Sources/Timesheet/Rates.swift", """
        struct Rates {
            func total(by table: [String: Int]) -> Int { 0 }
        }

        """)
        #expect { try fixture.add("Sources/Timesheet/Rates.swift#Rates.total(by:)", .read) } throws: {
            ($0 as? AddError)?.description.contains("parameter table") == true
        }
    }

    @Test func legacyAppKitEntryIsFoundAndRestored() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let legacy = "import Cocoa\n\n@NSApplicationMain\nclass AppDelegate: NSObject, NSApplicationDelegate {}\n"
        try fixture.write("Sources/Timesheet/App.swift", legacy)
        try fixture.add(hoursID, .read)
        let manifest = try #require(try fixture.workspace.loadManifest())
        #expect(manifest.entry == .init(style: .attribute, appType: "AppDelegate", file: "Sources/Timesheet/App.swift",
                                        attribute: "NSApplicationMain"))
        #expect(fixture.read("Sources/Timesheet/App.swift") == "import Cocoa\n\nclass AppDelegate: NSObject, NSApplicationDelegate {}\n")
        #expect(fixture.read("Sources/Timesheet/ErgonEntry.generated.swift")?.contains("AppDelegate.main()") == true)
        let workspace = try fixture.workspace
        let removed = try workspace.remove(name: "hoursLogged")
        try workspace.apply(try workspace.plan(removed), manifest: removed)
        #expect(fixture.read("Sources/Timesheet/App.swift") == legacy)
    }

    @Test func optionalResultsAreNullable() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.write("Sources/Timesheet/Lookup.swift", """
        /// The project code for a client, if there is one.
        func projectCode(for client: String) -> String? { client == "Acme" ? "AC-1" : nil }

        /// Row of a project, if it is listed.
        func row(of project: String) -> Int? { nil }

        """)
        try fixture.add("Sources/Timesheet/Lookup.swift#projectCode(for:)", .read)
        try fixture.add("Sources/Timesheet/Lookup.swift#row(of:)", .read)
        let actions = try #require(fixture.read("Sources/Timesheet/ErgonActions.generated.swift"))
        #expect(actions.contains("async throws -> String? in\n                    let client: String = try inputs.required(\"client\")\n                    return projectCode(for: client)"))
        #expect(actions.contains("async throws -> Int? in"))
    }

    @Test func removingTheLastActionRestoresTheApp() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.add(hoursID, .read)
        let workspace = try fixture.workspace
        let manifest = try workspace.remove(name: "hoursLogged")
        try workspace.apply(try workspace.plan(manifest), manifest: manifest)
        #expect(fixture.read("Sources/Timesheet/App.swift") == appSwift)
        #expect(fixture.read("Sources/Timesheet/ErgonActions.generated.swift") == nil)
        #expect(fixture.read("Sources/Timesheet/ErgonEntry.generated.swift") == nil)
    }
}

@Suite("ergon add --ergon-branch")
struct BranchTests {
    @Test func swiftPMPackageFollowsTheBranch() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let workspace = try fixture.workspace
        let url = "https://github.com/EfeDurmaz16/ergon.git"
        let manifest = try workspace.add(AddRequest(candidateID: hoursID, effect: .read, ergonURL: url, ergonBranch: "main"))
        #expect(manifest.ergon == .remote(url: url, branch: "main") && manifest.ergon.from == nil)
        let changes = try workspace.plan(manifest)
        try workspace.apply(changes, manifest: manifest)
        let package = try #require(fixture.read("Package.swift"))
        #expect(package.contains(".package(url: \"\(url)\", branch: \"main\")") && !package.contains("from:"), "\(package)")
        #expect(try workspace.plan(try #require(try workspace.loadManifest())).isEmpty)
    }
}

@Suite("Source edits")
struct SourceEditTests {
    @Test func mainAttributeOnItsOwnLine() {
        let text = "import SwiftUI\n\n/// Docs.\n@main\nstruct A: App {}\n"
        let removed = removeMainAttribute(text, typeName: "A")
        #expect(removed == "import SwiftUI\n\n/// Docs.\nstruct A: App {}\n")
        #expect(removeMainAttribute(removed, typeName: "A") == removed)
        #expect(restoreMainAttribute(removed, typeName: "A") == text)
        #expect(restoreMainAttribute(text, typeName: "A") == text)
    }

    @Test func mainAttributeInline() {
        let text = "@main @MainActor struct A: App {}\n"
        #expect(removeMainAttribute(text, typeName: "A") == "@MainActor struct A: App {}\n")
        #expect(mainType(in: text) == "A")
    }

    @Test func legacyAppKitMainAttribute() {
        // Xcode's AppKit template before Swift 5.10. `@main` on the same delegate class is equivalent.
        let text = "import Cocoa\n\n@NSApplicationMain\nclass AppDelegate: NSObject, NSApplicationDelegate {}\n"
        #expect(mainType(in: text) == "AppDelegate")
        #expect(mainAttribute(in: text) == "NSApplicationMain")
        let removed = removeMainAttribute(text, typeName: "AppDelegate")
        #expect(removed == "import Cocoa\n\nclass AppDelegate: NSObject, NSApplicationDelegate {}\n")
        #expect(restoreMainAttribute(removed, typeName: "AppDelegate", attribute: "NSApplicationMain") == text)
    }

    @Test func mainSwiftInsertionIsIdempotent() {
        let text = "import AppKit\nimport Foundation\n\nlet app = NSApplication.shared\napp.run()\n"
        let edited = editMainSwift(text, appName: "Notes")
        #expect(edited.hasPrefix("import AppKit\nimport Foundation\nimport ErgonMCP // ergon:entry\nMCPServer.serveIfRequested(name: \"Notes\""))
        #expect(editMainSwift(edited, appName: "Notes") == edited)
        #expect(editMainSwift(edited, appName: nil) == text)
    }

    @Test func packageWithExistingDependencies() throws {
        let text = """
        let package = Package(
            name: "App",
            dependencies: [
                .package(url: "https://example.com/a.git", from: "1.0.0"),
            ],
            targets: [
                .executableTarget(
                    name: "App",
                    dependencies: [
                        .product(name: "A", package: "a"),
                    ]
                ),
            ]
        )
        """
        let dependency = ErgonManifest.Dependency(path: nil, url: "https://github.com/EfeDurmaz16/ergon.git", from: "0.1.0")
        let edited = try addErgonDependency(text, targetName: "App", dependency: dependency)
        #expect(edited.contains("""
                .package(url: "https://example.com/a.git", from: "1.0.0"),
                .package(url: "https://github.com/EfeDurmaz16/ergon.git", from: "0.1.0"),
            ],
        """))
        #expect(edited.contains("""
                        .product(name: "A", package: "a"),
                        .product(name: "ErgonMCP", package: "ergon"),
                    ]
        """))
        #expect(try addErgonDependency(edited, targetName: "App", dependency: dependency) == edited)
    }

    @Test func stampDetectsEdits() {
        let text = stamped("let x = 1\n")
        #expect(stampState(text) == .intact)
        #expect(stampState(text + "// more\n") == .edited)
        #expect(stampState("let x = 1\n") == .foreign)
    }

    @Test func literalsCannotBreakOut() {
        #expect(literal("a \"quoted\"\nline \\ \u{202E}") == "\"a \\\"quoted\\\"\\nline \\\\ \\u{202e}\"")
    }

    /// The app name comes from a target or folder name. It must never become code.
    @Test func appNameCannotBreakOutOfGeneratedCode() {
        let name = "Evil\"\n    static let pwned = 1 // \\("
        let generator = CodeGenerator(appName: name, targetModule: nil)
        let text = [generator.entryFile(appType: "EvilApp"), generator.entryFile(appType: "EvilApp", live: true),
                    generator.liveServer().joined(separator: "\n")].joined(separator: "\n")
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        #expect(!lines.contains { $0.hasPrefix("static let pwned") })
        #expect(!text.contains("Evil\""))
    }

    @Test func diffShowsRemovalsBeforeAdditions() {
        let diff = unifiedDiff(old: "a\nb\nc\n", new: "a\nB\nc\n", path: "f")
        #expect(diff == "--- a/f\n+++ b/f\n@@ -1,3 +1,3 @@\n a\n-b\n+B\n c\n")
        #expect(unifiedDiff(old: "same\n", new: "same\n", path: "f").isEmpty)
    }
}

@Suite("Client names and the ergon dependency")
struct NamingTests {
    @Test func clientNameIsKebabCase() {
        #expect(clientConfigName("NotesDemo") == "notes-demo")
        #expect(clientConfigName("Notes Demo") == "notes-demo")
        #expect(clientConfigName("Maccy") == "maccy")
        #expect(clientConfigName("MCPServer") == "mcp-server")
        #expect(clientConfigName("Timesheet2Go") == "timesheet2-go")
        #expect(clientConfigName("my_app") == "my_app")
        #expect(clientConfigName("Café.App") == "caf-app")
        #expect(clientConfigName("!!!") == "app")
        #expect(clientConfigName(String(repeating: "Ab", count: 40)).count <= 32)
    }

    @Test func olderManifestsGainTheClientName() throws {
        let text = #"{"version":1,"app":"NotesDemo","target":{"kind":"swiftpm","name":"NotesDemo","path":"Sources/NotesDemo"},"ergon":{"path":"/x/ergon-clients"},"actions":[]}"#
        let manifest = try ErgonManifest.decode(text)
        #expect(manifest.clientName == "notes-demo")
        #expect(manifest.ergon.identity == "ergon")
        #expect(manifest.receiptsFolder == "~/Library/Application Support/NotesDemo/Ergon")
    }

    @Test func olderPathDependencyIsRenamed() throws {
        let old = """
        let package = Package(
            name: "A",
            dependencies: [
                .package(path: "/x/ergon-clients"),
            ],
            targets: [
                .executableTarget(name: "A", dependencies: [.product(name: "ErgonMCP", package: "ergon-clients")]),
            ]
        )
        """
        let edited = try addErgonDependency(old, targetName: "A", dependency: .init(path: "/x/ergon-clients"))
        #expect(edited == old
            .replacingOccurrences(of: #".package(path: "/x/ergon-clients")"#, with: #".package(name: "ergon", path: "/x/ergon-clients")"#)
            .replacingOccurrences(of: #"package: "ergon-clients")"#, with: #"package: "ergon")"#))
        #expect(try addErgonDependency(edited, targetName: "A", dependency: .init(path: "/x/ergon-clients")) == edited)
    }

    /// SwiftPM itself must resolve `.product(package:)` against a checkout not named `ergon`.
    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/swift")))
    func dependencyResolvesWhateverTheCheckoutIsCalled() throws {
        let fixture = try Fixture(ergonFolder: "Ergon-Clients_copy")
        defer { fixture.cleanUp() }
        try fixture.add(hoursID, .read)
        #expect(fixture.read("Package.swift")?.contains(#".product(name: "ErgonMCP", package: "ergon")"#) == true)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/swift")
        process.arguments = ["package", "describe", "--type", "json"]
        process.currentDirectoryURL = fixture.root
        let errors = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        try process.run()
        let stderr = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        #expect(process.terminationStatus == 0, "\(stderr)")
        #expect(!stderr.contains("unknown package"))
    }
}

@Suite("ergon verify and ergon call planning")
struct VerifyPlanTests {
    private func manifest(_ actions: [ErgonManifest.Action]) -> ErgonManifest {
        ErgonManifest(version: 1, app: "Notes", clientName: "notes", target: .init(kind: .swiftpm, name: "Notes", path: "Sources/Notes"),
                      ergon: .init(path: "/x/ergon"), entry: nil, actions: actions)
    }

    private func action(_ name: String, _ effect: ErgonManifest.Action.Effect, _ example: ErgonManifest.VerifyExample?) -> ErgonManifest.Action {
        .init(id: "Sources/Notes/Store.swift#Store.\(name)()", name: name, effect: effect, description: "", snapshot: "", verify: example)
    }

    @Test func writesWithExamplesAreSkippedNotFailed() {
        let plan = VerifyPlan(manifest([
            action("count", .read, .init(arguments: [:], expected: 2)),
            action("delete", .write, .init(arguments: ["id": "a"], expected: "delete completed.")),
            action("pin", .write, nil),
            action("titles", .read, nil),
        ]))
        #expect(plan.cases == [VerifyCase(tool: "count", expected: 2)])
        #expect(plan.skippedWrites == ["delete"])
        #expect(plan.missingExamples == ["titles"])
        #expect(plan.notes.first == "Skipped write: delete. verify calls reads only, because a write needs in-app approval. `ergon verify --writes` checks what each write promises.")
        #expect(plan.reads == ["count", "titles"])
        #expect(plan.writes == [
            WriteExpectation(tool: "delete", arguments: ["id": "a"], expected: "delete completed."),
            WriteExpectation(tool: "pin"),
        ])
    }

    @Test func writeRulesInTheManifestReachThePlan() {
        var strong = action("wipe", .write, nil)
        strong.strong = true
        strong.repeats = .exactlyOnce
        var free = action("ping", .write, nil)
        free.repeats = .repeatable
        let plan = VerifyPlan(manifest([strong, free]))
        #expect(plan.writes == [
            WriteExpectation(tool: "wipe", strong: true, repeats: .exactlyOnce),
            WriteExpectation(tool: "ping", repeats: .repeatable),
        ])
    }

    @Test func recordCommandPastesBackAsTheSameJSON() throws {
        let read = action("search", .read, nil)
        let command = recordExampleCommand(read, arguments: ["query": "it's"], value: ["Bob's list", 5.25])
        #expect(command == #"ergon add 'Sources/Notes/Store.swift#Store.search()' --read --example '{"query":"it'\''s"}' --expect '["Bob'\''s list",5.25]'"#)
    }
}

/// Shaped like Maccy's `Get`: two defaulted parameters and an entity with URL fields.
let pickIntentSwift = """
import AppIntents

struct Pick: AppIntent {
    static let title: LocalizedStringResource = "Pick an entry"
    @Parameter(title: "Selected", default: true)
    var selected: Bool
    @Parameter(title: "Number", default: 1)
    var number: Int
    @Parameter(title: "Label")
    var label: String

    func perform() async throws -> some IntentResult & ReturnsValue<PickedEntity> { .result(value: PickedEntity()) }
}

struct PickedEntity: TransientAppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Entry")
    @Property(title: "File")
    var file: URL?
    @Property(title: "Text")
    var text: String?
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "Entry") }
}

"""

@Suite("App Intents")
struct IntentGenerationTests {
    @Test func readIntentWithSeveralParametersSetsEachOne() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.write("Sources/Timesheet/Pick.swift", pickIntentSwift)
        try fixture.add("Sources/Timesheet/Pick.swift#Pick", .read)
        let actions = try #require(fixture.read("Sources/Timesheet/ErgonActions.generated.swift"))
        for line in [
            "        tools += intent(\"pick\") {",
            "            guard Pick.authenticationPolicy == .alwaysAllowed, runsInBackground(Pick.self) else { throw ErgonError.generation(\"Only background intents without system authentication can run directly.\") }",
            "                    .input(\"selected\", Bool.self, description: \"selected: Default: true.\", optional: true),",
            "                    .input(\"number\", Int.self, description: \"number: Default: 1.\", optional: true),",
            "                    .input(\"label\", String.self),",
            "                    let intent = Pick()",
            "                    let selected: Bool? = try inputs.optional(\"selected\")",
            "                    if let selected { intent.selected = selected }",
            "                    let label: String = try inputs.required(\"label\")",
            "                    intent.label = label",
            "                    guard let value = try await intent.perform().value else { throw ErgonError.generation(\"The intent returned no value.\") }",
            "                    return ErgonPickedEntityOutput(value)",
            "    private static func runsInBackground<I: AppIntent>(_ type: I.Type) -> Bool {",
            "    let file: String?",
            "        file = value.file.map { field in ActionValue.text(field) }",
            "        .optional(\"file\", String.self),",
        ] {
            #expect(actions.contains(line + "\n"), "missing: \(line)")
        }
    }

    @Test func writeIntentWithSeveralParametersAsksForApproval() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.write("Sources/Timesheet/Pick.swift", pickIntentSwift)
        try fixture.add("Sources/Timesheet/Pick.swift#Pick", .write)
        let actions = try #require(fixture.read("Sources/Timesheet/ErgonActions.generated.swift"))
        for line in [
            "            return DynamicTool.approvalRequired(",
            "                    intent.label = label",
            "    static let writes: Set<String> = [\"pick\"]",
        ] {
            #expect(actions.contains(line + "\n"), "missing: \(line)")
        }
    }

    /// Only a default that reads the same anywhere is repeated in generated code.
    @Test func onlyLiteralDefaultsAreRepeatedAtTheCall() {
        for text in ["1", "-1.5", "1_000", "true", "false", "[]", "[:]", "\"km\"", "\"\"", ".name"] {
            #expect(CodeGenerator.literalDefault(text) == text, "\(text)")
        }
        for text in ["Library.defaultPrefix", "defaultPage", "Filter(text: \"\")", ".now()", "\"a\\(b)\"", "nil", "[1]", ".a.b", "1 + 1", "\"a\" + \"b\""] {
            #expect(CodeGenerator.literalDefault(text) == nil, "\(text)")
        }
    }
}
