import Foundation
import Testing
@testable import ErgonAdd
import ErgonScan

// Fixture projects in Fixtures/Xcode were written by tuist/XcodeProj 9.17.8 and build with
// `xcodebuild` unchanged: Plain (one SwiftUI app), Multi (two apps and a test bundle) and
// Packages (an AppKit app with @NSApplicationMain and an existing local package).
// Golden diffs live next to them as <Fixture>.add.diff. Set ERGON_UPDATE_GOLDEN=1 to rewrite them.

private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/Xcode")
private let repositoryRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

/// A copy of one fixture project next to a stub ergon checkout, in a temporary folder.
struct XcodeFixture {
    let base: URL
    let root: URL
    let ergon: URL

    init(_ name: String, realErgon: Bool = false) throws {
        let fm = FileManager.default
        base = fm.temporaryDirectory.appendingPathComponent("ergon-xcode-\(UUID().uuidString)")
        root = base.appendingPathComponent(name)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        try fm.copyItem(at: fixtures.appendingPathComponent(name), to: root)
        if realErgon {
            ergon = repositoryRoot
        } else {
            ergon = base.appendingPathComponent("ergon")
            try fm.createDirectory(at: ergon.appendingPathComponent("Sources/ErgonMCP"), withIntermediateDirectories: true)
        }
    }

    var workspace: Workspace { get throws { try Workspace(root: root.path) } }

    func read(_ path: String) -> String? { try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }
    func write(_ path: String, _ text: String) throws {
        try text.write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8)
    }

    func plan(_ id: String, target: String? = nil) throws -> (ErgonManifest, [FileChange]) {
        let workspace = try self.workspace
        let manifest = try workspace.add(AddRequest(candidateID: id, effect: .read, target: target, ergonPath: ergon.path))
        return (manifest, try workspace.plan(manifest))
    }

    @discardableResult
    func add(_ id: String, target: String? = nil) throws -> [FileChange] {
        let (manifest, changes) = try plan(id, target: target)
        try workspace.apply(changes, manifest: manifest)
        return changes
    }

    func remove(_ name: String) throws {
        let workspace = try self.workspace
        let manifest = try workspace.remove(name: name)
        try workspace.apply(try workspace.plan(manifest), manifest: manifest)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: base) }
}

/// Compares the project.pbxproj diff of `changes` with Fixtures/Xcode/<golden>.
private func expectGolden(_ changes: [FileChange], project: String, golden: String) throws {
    let change = try #require(changes.first { $0.path == project + "/project.pbxproj" })
    let url = fixtures.appendingPathComponent(golden)
    if ProcessInfo.processInfo.environment["ERGON_UPDATE_GOLDEN"] == "1" {
        try change.diff.write(to: url, atomically: true, encoding: .utf8)
    }
    let expected = try String(contentsOf: url, encoding: .utf8)
    #expect(change.diff == expected)
}

private let greetingID = "Plain/Greeting.swift#greeting(for:)"
private let wordsID = "Editor/Words.swift#wordCount(of:)"
private let titleID = "Notes/Titles.swift#title(of:)"

@Suite("ergon add on Xcode projects")
struct XcodeProjectTests {
    @Test func plainAppGetsThePackageTheProductAndTheGeneratedFiles() throws {
        let fixture = try XcodeFixture("Plain")
        defer { fixture.cleanUp() }
        let changes = try fixture.add(greetingID)
        try expectGolden(changes, project: "Plain.xcodeproj", golden: "Plain.add.diff")
        #expect(Set(changes.map(\.path)) == ["Plain/ErgonActions.generated.swift", "Plain/ErgonEntry.generated.swift",
                                             "Plain/PlainApp.swift", "Plain.xcodeproj/project.pbxproj", "ergon.json"])
        let workspace = try fixture.workspace
        let manifest = try #require(try workspace.loadManifest())
        #expect(manifest.target == .init(kind: .xcode, name: "Plain", path: "Plain", project: "Plain.xcodeproj", product: "Plain"))
        #expect(manifest.app == "Plain")
        let edited = try #require(fixture.read("Plain.xcodeproj/project.pbxproj"))
        #expect(edited.contains("relativePath = ../ergon;"))
        #expect(edited.contains("ErgonEntry.generated.swift in Sources"))
        #expect(workspace.xcodeBinary(manifest) == workspace.root + "/.build/xcode/Debug/Plain.app/Contents/MacOS/Plain")
    }

    @Test func addingAgainChangesNothing() throws {
        let fixture = try XcodeFixture("Plain")
        defer { fixture.cleanUp() }
        try fixture.add(greetingID)
        #expect(try fixture.add(greetingID).isEmpty)
        let workspace = try fixture.workspace
        #expect(try workspace.plan(try #require(try workspace.loadManifest())).isEmpty)
    }

    @Test func dryRunPlansTheDiffAndWritesNothing() throws {
        let fixture = try XcodeFixture("Plain")
        defer { fixture.cleanUp() }
        let original = fixture.read("Plain.xcodeproj/project.pbxproj")
        let (_, changes) = try fixture.plan(greetingID)
        let project = try #require(changes.first { $0.path == "Plain.xcodeproj/project.pbxproj" })
        #expect(project.diff.contains("ErgonMCP in Frameworks"))
        // Only additions: nothing the developer wrote is rewritten.
        #expect(!project.diff.split(separator: "\n").contains { $0.hasPrefix("-") && !$0.hasPrefix("---") })
        #expect(fixture.read("Plain.xcodeproj/project.pbxproj") == original)
        #expect(fixture.read("ergon.json") == nil)
    }

    @Test(arguments: [("Plain", greetingID, "greeting", nil as String?), ("Multi", wordsID, "wordCount", "Editor"),
                      ("Packages", titleID, "title", nil)])
    func removingTheLastActionRestoresTheProject(name: String, id: String, tool: String, target: String?) throws {
        let fixture = try XcodeFixture(name)
        defer { fixture.cleanUp() }
        let project = try #require(try FileManager.default.contentsOfDirectory(atPath: fixture.root.path).first { $0.hasSuffix(".xcodeproj") })
        let before = fixture.read(project + "/project.pbxproj")
        try fixture.add(id, target: target)
        let folder = try #require(try fixture.workspace.loadManifest()).target.path
        try fixture.remove(tool)
        #expect(fixture.read(project + "/project.pbxproj") == before)
        #expect(fixture.read(folder + "/ErgonActions.generated.swift") == nil)
        #expect(fixture.read(folder + "/ErgonEntry.generated.swift") == nil)
    }

    @Test func severalAppTargetsNeedTarget() throws {
        let fixture = try XcodeFixture("Multi")
        defer { fixture.cleanUp() }
        #expect { try fixture.plan(wordsID) } throws: {
            ($0 as? AddError)?.description == "Pass --target <name>. App targets in Multi.xcodeproj: Editor, Viewer"
        }
        #expect { try fixture.plan(wordsID, target: "EditorTests") } throws: {
            ($0 as? AddError)?.description.contains("no app target named EditorTests") == true
        }
        let changes = try fixture.add(wordsID, target: "Editor")
        try expectGolden(changes, project: "Multi.xcodeproj", golden: "Multi.add.diff")
        let manifest = try #require(try fixture.workspace.loadManifest())
        #expect(manifest.target.name == "Editor" && manifest.entry?.file == "Editor/EditorApp.swift")
    }

    @Test func existingLocalPackagesAndLegacyEntryAreKept() throws {
        let fixture = try XcodeFixture("Packages")
        defer { fixture.cleanUp() }
        let changes = try fixture.add(titleID)
        try expectGolden(changes, project: "Notes.xcodeproj", golden: "Packages.add.diff")
        let edited = try #require(fixture.read("Notes.xcodeproj/project.pbxproj"))
        #expect(edited.contains("relativePath = Packages/NotesKit;") && edited.contains("productName = NotesKit;"))
        #expect(fixture.read("Notes/AppDelegate.swift") == "import Cocoa\n\nclass AppDelegate: NSObject, NSApplicationDelegate {}\n")
        #expect(fixture.read("Notes/ErgonEntry.generated.swift")?.contains("AppDelegate.main()") == true)
    }

    @Test func handEditsToTheProjectSurviveAndAreNotUndone() throws {
        let fixture = try XcodeFixture("Plain")
        defer { fixture.cleanUp() }
        try fixture.add(greetingID)
        let path = "Plain.xcodeproj/project.pbxproj"
        // The developer changes a build setting in Xcode after ergon ran.
        let edited = try #require(fixture.read(path)).replacingOccurrences(of: "SWIFT_VERSION = 5.0;", with: "SWIFT_VERSION = 6.0;")
        try fixture.write(path, edited)
        #expect(try fixture.add(greetingID).isEmpty)
        #expect(fixture.read(path) == edited)
        // The developer unlinks ErgonMCP by hand; the next plan puts back only that line.
        let unlinked = edited.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.contains("ErgonMCP in Frameworks */,") }.joined(separator: "\n")
        try fixture.write(path, unlinked)
        let workspace = try fixture.workspace
        let changes = try workspace.plan(try #require(try workspace.loadManifest()))
        #expect(changes.map(\.path) == [path])
        let body = changes[0].diff.split(separator: "\n").filter { !$0.hasPrefix("+++") && !$0.hasPrefix("---") }
        #expect(body.filter { $0.hasPrefix("+") }.count == 1 && !body.contains { $0.hasPrefix("-") }, "\(changes[0].diff)")
    }

    @Test func oldDeploymentTargetIsRefusedBeforeAnythingIsWritten() throws {
        let fixture = try XcodeFixture("Plain")
        defer { fixture.cleanUp() }
        let path = "Plain.xcodeproj/project.pbxproj"
        try fixture.write(path, try #require(fixture.read(path)).replacingOccurrences(
            of: "MACOSX_DEPLOYMENT_TARGET = 14.0;", with: "MACOSX_DEPLOYMENT_TARGET = 10.13;"))
        #expect { try fixture.plan(greetingID) } throws: {
            ($0 as? AddError)?.description.contains("deploys to macOS 10.13 (MACOSX_DEPLOYMENT_TARGET), and ErgonMCP needs macOS 14.0") == true
        }
        #expect(fixture.read("ergon.json") == nil)
    }

    @Test func nonMacTargetIsRefused() throws {
        let fixture = try XcodeFixture("Plain")
        defer { fixture.cleanUp() }
        let path = "Plain.xcodeproj/project.pbxproj"
        try fixture.write(path, try #require(fixture.read(path)).replacingOccurrences(of: "SDKROOT = macosx;", with: "SDKROOT = iphoneos;"))
        #expect { try fixture.plan(greetingID) } throws: { ($0 as? AddError)?.description.contains("builds for iphoneos") == true }
    }

    @Test func twoProjectsAreRefused() throws {
        let fixture = try XcodeFixture("Plain")
        defer { fixture.cleanUp() }
        try FileManager.default.copyItem(at: fixture.root.appendingPathComponent("Plain.xcodeproj"),
                                         to: fixture.root.appendingPathComponent("Other.xcodeproj"))
        #expect { try fixture.plan(greetingID) } throws: {
            ($0 as? AddError)?.description.contains("Found Other.xcodeproj, Plain.xcodeproj") == true
        }
    }

    @Test func unreadableProjectIsRefused() throws {
        let fixture = try XcodeFixture("Plain")
        defer { fixture.cleanUp() }
        try fixture.write("Plain.xcodeproj/project.pbxproj", "{ this is not a project")
        #expect { try fixture.plan(greetingID) } throws: { ($0 as? AddError)?.description.contains("could not be read") == true }
    }

    @Test func relativePathsAndVersions() {
        #expect(relative("/a/b/ergon", to: "/a/c/app") == "../../b/ergon")
        #expect(relative("/a/app/Packages/X", to: "/a/app") == "Packages/X")
        #expect(relative("/a/app", to: "/a/app") == ".")
        #expect(versionLess("10.13", "14.0") && !versionLess("14.0", "14") && versionLess("14", "14.1"))
    }
}

/// Builds each fixture with the real ErgonMCP and asks the binary for its tools. Needs Xcode and
/// takes a few minutes, so it runs only with ERGON_XCODEBUILD_TESTS=1 (CI sets it).
@Suite("xcodebuild on Xcode fixtures", .enabled(if: ProcessInfo.processInfo.environment["ERGON_XCODEBUILD_TESTS"] == "1"))
struct XcodeBuildTests {
    @Test(arguments: [("Plain", greetingID, "greeting", nil as String?), ("Multi", wordsID, "wordCount", "Editor"),
                      ("Packages", titleID, "title", nil)])
    func generatedProjectBuildsAndServesItsTool(name: String, id: String, tool: String, target: String?) throws {
        let fixture = try XcodeFixture(name, realErgon: true)
        defer { fixture.cleanUp() }
        try fixture.add(id, target: target)
        let workspace = try fixture.workspace
        let manifest = try #require(try workspace.loadManifest())
        let command = try #require(workspace.xcodeBuildCommand(manifest))
        // Unsigned: fixtures have no team, and the check runs the binary from the build folder.
        let build = try run("/bin/sh", ["-c", command + " CODE_SIGNING_ALLOWED=NO"], timeout: 900)
        #expect(build.status == 0, "\(build.output.suffix(4000))")
        let binary = try #require(workspace.xcodeBinary(manifest))
        let check = try run(binary, ["mcp", "--check"], timeout: 30, environment: ["ERGON_LOCAL": "1"])
        #expect(check.status == 0 && check.output.contains("\(tool)\tread"), "\(check.output)")
    }

    /// Runs a process with a deadline; a process still running at the deadline is terminated.
    private func run(_ executable: String, _ arguments: [String], timeout: TimeInterval,
                     environment: [String: String] = [:]) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("ergon-xcodebuild-\(UUID().uuidString).log")
        FileManager.default.createFile(atPath: output.path, contents: nil)
        let handle = try FileHandle(forWritingTo: output)
        defer { try? FileManager.default.removeItem(at: output) }
        process.standardOutput = handle
        process.standardError = handle
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.2) }
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
        try handle.close()
        return (process.terminationStatus, (try? String(contentsOf: output, encoding: .utf8)) ?? "")
    }
}
