import ErgonAdd
import Foundation
import Testing
@testable import ErgonCI

/// A throwaway git repository with one app folder in it. Nothing here touches a real project.
private struct Repo {
    let root: URL
    let app: URL

    init(appFolder: String = "apps/My App", git: Bool = true) throws {
        // The real path of the temporary folder. Not Workspace(root:), which steps into a lone
        // child that holds an ergon.json, such as another test's repository.
        let temporary = realpath(FileManager.default.temporaryDirectory.path, nil)!
        defer { free(temporary) }
        root = URL(fileURLWithPath: String(cString: temporary), isDirectory: true)
            .appending(path: "ergon-ci-\(UUID().uuidString)", directoryHint: .isDirectory)
        app = appFolder.isEmpty ? root : root.appending(path: appFolder, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        // A `.git` entry is all `ci init` looks for; no git command runs in these tests.
        if git { try FileManager.default.createDirectory(at: root.appending(path: ".git"), withIntermediateDirectories: true) }
    }

    func manifest(target: String, ergon: String = #"{ "url": "https://github.com/EfeDurmaz16/ergon.git", "from": "0.1.0" }"#,
                  example: Bool = true) throws {
        let verify = example ? #", "verify": { "arguments": { "project": "Acme" }, "expected": 5 }"# : ""
        let text = """
        {
          "version": 1, "app": "Timesheet", "clientName": "timesheet",
          "target": \(target),
          "ergon": \(ergon),
          "actions": [ { "id": "Sources/T/T.swift#T.hours(on:)", "name": "hours", "effect": "read",
                         "description": "Hours.", "snapshot": "sha256:00"\(verify) } ]
        }
        """
        try Data(text.utf8).write(to: app.appending(path: "ergon.json"))
    }

    var workflow: URL { root.appending(path: CIWorkflow.path) }
    func remove() { try? FileManager.default.removeItem(at: root) }
}

private let swiftpm = #"{ "kind": "swiftpm", "name": "Timesheet", "path": "Sources/Timesheet" }"#

@Suite("CI workflow")
struct WorkflowTests {
    @Test func workflowForAnAppInASubfolderRunsEveryStepThere() throws {
        let repo = try Repo()
        defer { repo.remove() }
        try repo.manifest(target: swiftpm)

        let plan = try CIInit.plan(project: repo.app.path)
        #expect(plan.action == .create)
        #expect(plan.spec.folder == "apps/My App")
        #expect(plan.file.path == repo.workflow.path)
        // Three steps run in the app folder: generate, build, verify. A space needs quotes in YAML.
        #expect(plan.new.components(separatedBy: #"working-directory: "apps/My App""#).count == 4)
        #expect(plan.new.contains("run: ergon build"))
        #expect(plan.new.contains("run: ergon verify --direct"))
        #expect(plan.new.contains("ERGON_REF: main"))
        #expect(plan.notes.count == 1)  // only the "pin the ref" note
    }

    @Test func xcodebuildArgumentsFromErgonJSONAreNotWrittenIntoTheWorkflow() throws {
        let repo = try Repo()
        defer { repo.remove() }
        // CI runs `ergon build`, which passes them to xcodebuild as an argument list: they are
        // never part of a run: line, where the runner's shell would read them.
        try repo.manifest(target: #"{ "kind": "xcode", "name": "Timesheet", "path": "T", "project": "T.xcodeproj", "product": "Timesheet", "xcodebuildArguments": ["\u0D4E;", "/bin/sh", "-c", "id > /tmp/poc"] }"#)
        let plan = try CIInit.plan(project: repo.app.path)
        #expect(plan.new.contains("run: ergon build\n"))
        #expect(!plan.new.contains("xcodebuild -") && !plan.new.contains("/tmp/poc") && !plan.new.contains("\u{0D4E}"))
    }

    @Test func secondRunChangesNothingAndAnUpdateIsADiff() throws {
        let repo = try Repo(appFolder: "")
        defer { repo.remove() }
        try repo.manifest(target: swiftpm)

        try CIInit.apply(try CIInit.plan(project: repo.app.path))
        let written = try String(contentsOf: repo.workflow, encoding: .utf8)
        #expect(written.hasPrefix(CIWorkflow.marker))
        #expect(!written.contains("working-directory"))
        #expect(try CIInit.plan(project: repo.app.path).action == .unchanged)

        let pinned = try CIInit.plan(project: repo.app.path, branches: ["release/1.x", "on"], ergonRef: "v0.1.0")
        #expect(pinned.action == .update)
        #expect(pinned.diff.contains("-          ERGON_REF: main\n+          ERGON_REF: v0.1.0\n"))
        // `on` alone would be read as a boolean by YAML 1.1 parsers.
        #expect(pinned.new.contains(#"branches: [release/1.x, "on"]"#))
        #expect(pinned.notes.isEmpty)
    }

    @Test func aWorkflowErgonDidNotWriteIsKeptUnlessForced() throws {
        let repo = try Repo(appFolder: "")
        defer { repo.remove() }
        try repo.manifest(target: swiftpm)
        try FileManager.default.createDirectory(at: repo.workflow.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("name: mine\n".utf8).write(to: repo.workflow)

        #expect(throws: CIError.self) { try CIInit.plan(project: repo.app.path) }
        #expect(try String(contentsOf: repo.workflow, encoding: .utf8) == "name: mine\n")
        let forced = try CIInit.plan(project: repo.app.path, force: true)
        #expect(forced.action == .update)

        // The file changes between plan and apply: apply refuses and leaves the newer text.
        try Data("name: newer\n".utf8).write(to: repo.workflow)
        #expect(throws: CIError.self) { try CIInit.apply(forced) }
        #expect(try String(contentsOf: repo.workflow, encoding: .utf8) == "name: newer\n")
    }

    @Test func anXcodeFolderWithNoRecordedProjectHasNothingToBuildInCI() throws {
        let repo = try Repo(appFolder: "")
        defer { repo.remove() }
        try repo.manifest(target: #"{ "kind": "xcode", "name": "Time Sheet", "path": "TimeSheet", "project": "Time Sheet.xcodeproj", "product": "TimeSheet" }"#)
        #expect(try CIInit.plan(project: repo.app.path).new.contains("run: ergon build"))

        // An Xcode folder added before ergon edited projects: `ergon build` would fail on the runner.
        try repo.manifest(target: #"{ "kind": "xcode", "path": "TimeSheet" }"#)
        #expect(throws: CIError.self) { try CIInit.plan(project: repo.app.path) }
        #expect(!FileManager.default.fileExists(atPath: repo.workflow.path))
    }

    @Test func namesWhatWillFailInCIBeforeTheFirstRun() throws {
        let repo = try Repo(appFolder: "")
        defer { repo.remove() }
        try repo.manifest(target: swiftpm, ergon: #"{ "path": "/Users/me/ergon" }"#, example: false)
        let notes = try CIInit.plan(project: repo.app.path, ergonRef: "v0.1.0").notes
        #expect(notes.count == 2)
        #expect(notes[0].contains("/Users/me/ergon"))
        #expect(notes[1].contains("No read has an example"))

        let loose = try Repo(appFolder: "", git: false)
        defer { loose.remove() }
        try loose.manifest(target: swiftpm)
        // The temporary folder is not inside a repository on any machine this runs on.
        #expect(CIInit.repositoryRoot(above: loose.app) == nil)
        #expect(throws: CIError.self) { try CIInit.plan(project: loose.app.path) }
    }

    /// actionlint is the checker GitHub's own docs point at. Runs where it is installed.
    @Test func generatedWorkflowPassesActionlint() throws {
        guard let lint = ["/opt/homebrew/bin/actionlint", "/usr/local/bin/actionlint"].first(where: FileManager.default.isExecutableFile) else { return }
        let repo = try Repo()
        defer { repo.remove() }
        try repo.manifest(target: swiftpm)
        try CIInit.apply(try CIInit.plan(project: repo.app.path))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: lint)
        process.arguments = ["-no-color", repo.workflow.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        #expect(process.terminationStatus == 0, "\(output)")
    }
}
