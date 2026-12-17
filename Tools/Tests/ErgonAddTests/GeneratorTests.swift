import Foundation
import Testing
@testable import ErgonAdd
@testable import ErgonScan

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

private let appSwift = """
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

private let hoursID = "Sources/Timesheet/Timesheet.swift#Timesheet.hoursLogged(on:)"
private let invoiceID = "Sources/Timesheet/Timesheet.swift#Timesheet.invoiceTotal(for:hourlyRate:)"

/// A throwaway SwiftPM app and a fake ergon checkout, both in a temporary folder.
private struct Fixture {
    let base: URL
    let root: URL
    let ergon: URL

    init() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("ergon-add-\(UUID().uuidString)")
        root = base.appendingPathComponent("Timesheet")
        ergon = base.appendingPathComponent("ergon")
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("Sources/Timesheet"), withIntermediateDirectories: true)
        try fm.createDirectory(at: ergon.appendingPathComponent("Sources/ErgonMCP"), withIntermediateDirectories: true)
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
                    .input("project", String.self),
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
                    .input("project", String.self),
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
        #expect(entry.contains("name: \"Timesheet\", actions: ErgonActions.all, reads: ErgonActions.reads, writes: ErgonActions.writes"))

        // The only edit to the developer's app file is the @main line.
        #expect(fixture.read("Sources/Timesheet/App.swift") == appSwift.replacingOccurrences(of: "@main\n", with: ""))
        let manifest = try #require(try fixture.workspace.loadManifest())
        let ergonPath = try #require(manifest.ergon.path)
        #expect(fixture.read("Package.swift") == packageSwift
            .replacingOccurrences(of: "    targets: [\n        .executableTarget(name: \"Timesheet\")", with: """
                dependencies: [
                    .package(path: \(literal(ergonPath))),
                ],
                targets: [
                    .executableTarget(name: "Timesheet", dependencies: [.product(name: "ErgonMCP", package: "ergon")])
            """))
        #expect(manifest.actions.map(\.name) == ["hoursLogged", "invoiceTotal"])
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
        let id = "Sources/Timesheet/Timesheet.swift#Timesheet.lastEdit(at:)"
        #expect { try fixture.add(id, .read) } throws: {
            ($0 as? AddError)?.description.contains("parameter date is string(date-time)") == true
        }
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

    @Test func diffShowsRemovalsBeforeAdditions() {
        let diff = unifiedDiff(old: "a\nb\nc\n", new: "a\nB\nc\n", path: "f")
        #expect(diff == "--- a/f\n+++ b/f\n@@ -1,3 +1,3 @@\n a\n-b\n+B\n c\n")
        #expect(unifiedDiff(old: "same\n", new: "same\n", path: "f").isEmpty)
    }
}
