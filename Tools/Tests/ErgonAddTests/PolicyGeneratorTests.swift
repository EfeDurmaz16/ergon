import Foundation
import Testing
@testable import ErgonAdd
@testable import ErgonScan
import ErgonVerify

let logSwift = """
import Foundation

enum Log {
    /// Log minutes of work on a project.
    static func logTime(project: String, minutes: Int, note: String = "") throws -> Double { 0 }
}

"""

let logID = "Sources/Timesheet/Log.swift#Log.logTime(project:minutes:note:)"

extension Fixture {
    @discardableResult
    func add(_ request: AddRequest) throws -> [FileChange] {
        var request = request
        request.ergonPath = ergon.path
        let workspace = try self.workspace
        let manifest = try workspace.add(request)
        let changes = try workspace.plan(manifest)
        try workspace.apply(changes, manifest: manifest)
        return changes
    }

    func body(_ path: String) -> String? {
        read(path).map { String($0.drop { $0 != "\n" }.dropFirst()) }
    }
}

/// The generated files for a read plus a write with limits, a check and a preview. This is the
/// shape built and run against the real ErgonMCP in the Timesheet proof.
private let goldenWriteActions = #"""
// swiftlint:disable all
import ErgonMCP
import Foundation
#if canImport(AppKit)
import AppKit
#endif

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
            DynamicTool.approvalRequired(
                "logTime", description: "Log minutes of work on a project.",
                inputs: [
                    .input("project", String.self, limits: InputLimits(minLength: 1, maxLength: 40)),
                    .input("minutes", Int.self, limits: InputLimits(minimum: 1, maximum: 600)),
                    .input("note", String.self, optional: true),
                ],
                preview: { inputs in
                    // The runtime asks for a preview on the main thread. Anywhere else, use the plain one.
                    guard Thread.isMainThread, let custom = (ErgonActions.self as Any) as? ErgonPreviewLogTime.Type else { return ActionPreview(title: "logTime", detail: inputs.arguments.jsonString) }
                    return MainActor.assumeIsolated {
                        let make = { () throws -> ActionPreview in
                            let project: String = try inputs.required("project")
                            let minutes: Int = try inputs.required("minutes")
                            let note: String? = try inputs.optional("note")
                            return custom.previewLogTime(project: project, minutes: minutes, note: note)
                        }
                        return (try? make()) ?? ActionPreview(title: "logTime", detail: inputs.arguments.jsonString)
                    }
                },
                run: { @MainActor (inputs: ActionInputs) async throws -> Double in
                    let project: String = try inputs.required("project")
                    let minutes: Int = try inputs.required("minutes")
                    let note: String? = try inputs.optional("note")
                    switch (note, ()) {
                    case (.none, _):
                        do {
                            return try Log.logTime(project: project, minutes: minutes)
                        } catch {
                            throw ToolFailure.report(error)
                        }
                    case (let note?, _):
                        do {
                            return try Log.logTime(project: project, minutes: minutes, note: note)
                        } catch {
                            throw ToolFailure.report(error)
                        }
                    }
                }
            )
            .checked { @MainActor (inputs: ActionInputs) async throws in
                guard let check = (ErgonActions.self as Any) as? ErgonCheckLogTime.Type else { return }
                let project: String = try inputs.required("project")
                let minutes: Int = try inputs.required("minutes")
                let note: String? = try inputs.optional("note")
                try await check.checkLogTime(project: project, minutes: minutes, note: note)
            }
            .hook(.check, "ErgonCheckLogTime", found: (ErgonActions.self as Any) is ErgonCheckLogTime.Type)
            .hook(.preview, "ErgonPreviewLogTime", found: (ErgonActions.self as Any) is ErgonPreviewLogTime.Type)
        )
        return tools
    }

    static let reads: Set<String> = ["hoursLogged"]
    static let writes: Set<String> = ["logTime"]

    /// Runs `ErgonSetup.setUp()` when the app conforms `ErgonActions` to it, once, before the first request.
    @MainActor static func prepare() async throws {
        if let setup = (ErgonActions.self as Any) as? ErgonSetup.Type { try await setup.setUp() }
    }

    /// Whether AI access to Timesheet is paused. While it is, every tool call from every client fails
    /// with `paused` and nothing runs. The pause holds across launches until it is taken back.
    static var isAIPaused: Bool { AIPause.isPaused(app: "Timesheet") }

    /// Pauses or resumes AI access to Timesheet. Wire it to a menu item or a button in your app.
    static func setAIPaused(_ paused: Bool) throws { try AIPause.set(paused, app: "Timesheet") }

    /// The live server, kept while the app runs.
    @MainActor private static var live: LiveSocketServer?

    /// Serves these tools to `Timesheet mcp` from the running app once it has finished launching. Each
    /// write waits for Approve or Deny in a sheet on the app's front window. Call it before the app starts.
    /// Not main actor isolated, so top-level code in main.swift can call it in Swift 5 mode too.
    static func serveLiveAfterLaunch() {
        #if canImport(AppKit)
        _ = NotificationCenter.default.addObserver(
            forName: NSApplication.didFinishLaunchingNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { startLive() }
        }
        #endif
    }

    #if canImport(AppKit)
    #if DEBUG
    /// For this app's own tests: answers a write in place of the approval sheet. It exists only in a
    /// debug build. A release build has no such member, and in no build can anything outside the
    /// process (an environment variable, a launch argument, a file) set it.
    @MainActor static var confirmWriteForTesting: (@MainActor @Sendable (Approval) async -> Bool)?

    /// For this app's own tests: starts the live server now instead of when the app finishes launching.
    @MainActor static func startLiveForTesting() { startLive() }
    #endif

    @MainActor private static func confirmWrite(_ approval: Approval) async -> Bool {
        #if DEBUG
        if let answer = confirmWriteForTesting { return await answer(approval) }
        #endif
        return await WriteAlert.confirm(approval, attachedTo: NSApp.keyWindow)
    }

    @MainActor private static func startLive() {
        guard live == nil else { return }
        do {
            live = try MCPServer.serveOverSocket(
                name: "Timesheet", actions: all, reads: reads, writes: writes,
                confirmWrite: { await confirmWrite($0) })
        } catch {
            FileHandle.standardError.write(Data("ergon: the Timesheet live server did not start. \(error)\n".utf8))
        }
    }
    #endif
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

/// Optional check for `logTime` with its typed arguments, run before the approval sheet and again
/// after approval, before Timesheet's code. Conform in your own file:
///
///     extension ErgonActions: ErgonCheckLogTime {
///         static func checkLogTime(project: String, minutes: Int, note: String?) throws {
///             // throw InputRejected("Say what to change.") to refuse the call
///         }
///     }
///
/// The `InputRejected` text becomes the tool error. Any other error is reported without its text.
protocol ErgonCheckLogTime {
    @MainActor static func checkLogTime(project: String, minutes: Int, note: String?) async throws
}

/// Optional approval sheet text for `logTime`. Keep it pure: it runs before the user decides.
/// Conform in your own file:
///
///     extension ErgonActions: ErgonPreviewLogTime {
///         static func previewLogTime(project: String, minutes: Int, note: String?) -> ActionPreview {
///             ActionPreview(title: "...", detail: "...")
///         }
///     }
protocol ErgonPreviewLogTime {
    @MainActor static func previewLogTime(project: String, minutes: Int, note: String?) -> ActionPreview
}

"""#

private let goldenWriteEntry = #"""
// swiftlint:disable all
import ErgonMCP
#if canImport(AppKit)
import AppKit  // an AppDelegate's main() comes from AppKit
#endif

/// `Timesheet mcp` relays to the running app, which shows each write for approval. When the app is
/// closed, it serves the reads itself and each write fails with a message to open the app. Any other launch starts the app as before.
@main
enum ErgonEntry {
    @MainActor static func main() {
        MCPServer.serveIfRequested(
            name: "Timesheet", actions: ErgonActions.all, reads: ErgonActions.reads, writes: ErgonActions.writes,
            liveSocket: "Timesheet", whenAppIsClosed: .readsOnly,
            prepare: { try await ErgonActions.prepare() })
        ErgonActions.serveLiveAfterLaunch()
        TimesheetApp.main()
    }
}

"""#

@Suite("Input policy and writes")
struct PolicyGeneratorTests {
    private func writeFixture() throws -> Fixture {
        let fixture = try Fixture()
        try fixture.write("Sources/Timesheet/Log.swift", logSwift)
        try fixture.add(hoursID, .read)
        try fixture.add(AddRequest(candidateID: logID, effect: .write,
                                   limits: ["minutes=1...600", "project=1...40"], check: true, preview: true))
        return fixture
    }

    @Test func goldenOutputForAWriteWithPolicy() throws {
        let fixture = try writeFixture()
        defer { fixture.cleanUp() }
        let actions = try #require(fixture.read("Sources/Timesheet/ErgonActions.generated.swift"))
        #expect(stampState(actions) == .intact)
        #expect(fixture.body("Sources/Timesheet/ErgonActions.generated.swift") == goldenWriteActions)
        #expect(fixture.body("Sources/Timesheet/ErgonEntry.generated.swift") == goldenWriteEntry)
        let manifest = try #require(try fixture.workspace.loadManifest())
        let log = try #require(manifest.actions.first { $0.name == "logTime" })
        #expect(log.limits == ["minutes": .init(minimum: 1, maximum: 600), "project": .init(minLength: 1, maxLength: 40)])
        #expect(log.check == true && log.preview == true)
    }

    @Test func aHookAskedForButNeverWrittenIsAWarningUntilTheAppConforms() throws {
        let fixture = try writeFixture()
        defer { fixture.cleanUp() }
        let workspace = try fixture.workspace
        let manifest = try #require(try workspace.loadManifest())
        let warnings = workspace.missingHookWarnings(manifest)
        #expect(warnings.count == 2)
        #expect(warnings.first?.hasPrefix("logTime asks for ErgonCheckLogTime, but no Swift file") == true)
        #expect(warnings.last?.contains("ErgonPreviewLogTime") == true)
        try fixture.write("Sources/Timesheet/Hooks.swift", """
            extension ErgonActions: ErgonCheckLogTime, ErgonPreviewLogTime {}

            """)
        #expect(workspace.missingHookWarnings(manifest).isEmpty)
    }

    @Test func rerunIsIdempotentAndKeepsThePolicy() throws {
        let fixture = try writeFixture()
        defer { fixture.cleanUp() }
        // The same command again, a bare re-add, and `generate` change nothing.
        #expect(try fixture.add(AddRequest(candidateID: logID, effect: .write,
                                           limits: ["minutes=1...600", "project=1...40"], check: true, preview: true)).isEmpty)
        #expect(try fixture.add(AddRequest(candidateID: logID, effect: .write)).isEmpty)
        let workspace = try fixture.workspace
        #expect(try workspace.plan(try #require(try workspace.loadManifest())).isEmpty)

        // Turning the hooks off and dropping a limit is explicit.
        try fixture.add(AddRequest(candidateID: logID, effect: .write, limits: ["project=none"], check: false, preview: false))
        let actions = try #require(fixture.read("Sources/Timesheet/ErgonActions.generated.swift"))
        #expect(!actions.contains("ErgonCheckLogTime") && !actions.contains("ErgonPreviewLogTime"))
        #expect(actions.contains(#".input("project", String.self),"#))
        #expect(actions.contains(#"preview: { inputs in ActionPreview(title: "logTime", detail: inputs.arguments.jsonString) },"#))
    }

    @Test func strongApprovalAndRepeatRulesReachTheGeneratedTool() throws {
        let fixture = try writeFixture()
        defer { fixture.cleanUp() }
        try fixture.add(AddRequest(candidateID: logID, effect: .write, strong: true, repeats: .exactlyOnce))
        var manifest = try #require(try fixture.workspace.loadManifest())
        var log = try #require(manifest.actions.first { $0.name == "logTime" })
        #expect(log.strong == true && log.repeats == .exactlyOnce)
        var actions = try #require(fixture.read("Sources/Timesheet/ErgonActions.generated.swift"))
        #expect(actions.contains("\n            .requiringDeviceOwner()\n            .exactlyOnce()\n"))
        // A bare re-add keeps both.
        #expect(try fixture.add(AddRequest(candidateID: logID, effect: .write)).isEmpty)
        try fixture.add(AddRequest(candidateID: logID, effect: .write, repeats: .repeatable))
        manifest = try #require(try fixture.workspace.loadManifest())
        log = try #require(manifest.actions.first { $0.name == "logTime" })
        #expect(log.strong == true && log.repeats == .repeatable)
        actions = try #require(fixture.read("Sources/Timesheet/ErgonActions.generated.swift"))
        #expect(actions.contains(".repeatable()") && !actions.contains(".exactlyOnce()"))
        // Turning them off is explicit and restores the plain file and manifest.
        try fixture.add(AddRequest(candidateID: logID, effect: .write, strong: false, repeats: .window))
        #expect(fixture.body("Sources/Timesheet/ErgonActions.generated.swift") == goldenWriteActions)
        manifest = try #require(try fixture.workspace.loadManifest())
        log = try #require(manifest.actions.first { $0.name == "logTime" })
        #expect(log.strong == nil && log.repeats == nil)
    }

    /// "Move the front window left" or "restore": a command with no arguments has nothing in the
    /// call to tell a retry from a new request, so the 10 minute rule would refuse normal use.
    /// `ergon add` makes such a write repeatable unless the developer says otherwise. It still asks
    /// for approval every time.
    @Test func aWriteWithNoArgumentsIsRepeatableUnlessTheDeveloperSaysOtherwise() throws {
        let fixture = try writeFixture()
        defer { fixture.cleanUp() }
        try fixture.write("Sources/Timesheet/Window.swift", "enum Window {\n    /// Moves the front window to the left half.\n    static func moveLeft() {}\n}\n")
        let moveID = "Sources/Timesheet/Window.swift#Window.moveLeft()"
        try fixture.add(AddRequest(candidateID: moveID, effect: .write))
        func action(_ name: String) throws -> ErgonManifest.Action {
            let manifest = try #require(try fixture.workspace.loadManifest())
            return try #require(manifest.actions.first { $0.name == name })
        }
        #expect(try action("moveLeft").repeats == .repeatable && action("moveLeft").repeatsInferred == true)
        #expect(try #require(fixture.read("Sources/Timesheet/ErgonActions.generated.swift")).contains(".repeatable()"))
        // A write with arguments keeps the window.
        #expect(try action("logTime").repeats == nil && action("logTime").repeatsInferred == nil)
        // A bare re-add changes nothing, and the developer's own choice wins and is remembered.
        #expect(try fixture.add(AddRequest(candidateID: moveID, effect: .write)).isEmpty)
        try fixture.add(AddRequest(candidateID: moveID, effect: .write, repeats: .window))
        #expect(try action("moveLeft").repeats == nil && action("moveLeft").repeatsInferred == nil)
        #expect(try fixture.add(AddRequest(candidateID: moveID, effect: .write)).isEmpty)
        try fixture.add(AddRequest(candidateID: moveID, effect: .write, repeats: .repeatable))
        #expect(try action("moveLeft").repeats == .repeatable && action("moveLeft").repeatsInferred == nil)
    }

    /// The seam an app's own tests use to answer a write must not be a way around the prompt in a
    /// shipped app. In the generated file every mention of it is compiled only under DEBUG, the
    /// path outside DEBUG is the prompt, and nothing generated reads the environment or the launch
    /// arguments to decide.
    @Test func theApprovalTestSeamExistsOnlyUnderDEBUGAndNothingOutsideTheProcessSetsIt() throws {
        let fixture = try writeFixture()
        defer { fixture.cleanUp() }
        let actions = try #require(fixture.read("Sources/Timesheet/ErgonActions.generated.swift"))
        var depth: [Bool] = []  // one entry per open #if: is it a DEBUG block
        var releaseLines: [String] = []
        for line in actions.split(separator: "\n", omittingEmptySubsequences: false).map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if line.hasPrefix("#if ") { depth.append(line == "#if DEBUG"); continue }
            if line.hasPrefix("#else") || line.hasPrefix("#elseif") { depth[depth.count - 1] = false; continue }
            if line == "#endif" { depth.removeLast(); continue }
            if !depth.contains(true), !line.hasPrefix("//") { releaseLines.append(line) }
        }
        #expect(depth.isEmpty)
        let release = releaseLines.joined(separator: "\n")
        #expect(actions.contains("confirmWriteForTesting") && !release.contains("ForTesting"))
        #expect(release.contains("return await WriteAlert.confirm(approval, attachedTo: NSApp.keyWindow)"))
        #expect(release.contains("confirmWrite: { await confirmWrite($0) })"))
        for word in ["ProcessInfo", "getenv", "CommandLine", "UserDefaults", "environment"] {
            #expect(!release.contains(word), "generated code reads \(word)")
        }
    }

    /// An app sets its own call limits in ergon.json, and every generated server call gets them:
    /// the `mcp` entry and the live server in the running app. Without them the code says nothing
    /// and the standard applies.
    @Test func callLimitsFromErgonJSONReachEveryGeneratedServerCall() throws {
        let fixture = try writeFixture()
        defer { fixture.cleanUp() }
        let plain = try #require(fixture.read("Sources/Timesheet/ErgonActions.generated.swift"))
        #expect(!plain.contains("limits: CallLimits") && plain.contains(#"static func setAIPaused(_ paused: Bool) throws { try AIPause.set(paused, app: "Timesheet") }"#))

        try fixture.add(AddRequest(candidateID: logID, effect: .write, callLimits: "reads=120/1200"))
        var manifest = try #require(try fixture.workspace.loadManifest())
        #expect(manifest.callLimits == .init(reads: .init(burst: 120, perMinute: 1200), writes: nil))
        let argument = "limits: CallLimits(reads: CallLimits.Rate(burst: 120, perMinute: 1200), writes: CallLimits.standard.writes)"
        let actions = try #require(fixture.read("Sources/Timesheet/ErgonActions.generated.swift"))
        #expect(actions.contains(argument + ","), "the live server does not get the limits")
        let entries = try FileManager.default.subpathsOfDirectory(atPath: fixture.root.path)
            .filter { $0.hasSuffix(".swift") && !$0.contains(".build/") && !$0.hasSuffix("ErgonActions.generated.swift") }
            .compactMap { fixture.read($0) }.filter { $0.contains("MCPServer.serveIfRequested(") }
        #expect(!entries.isEmpty && entries.allSatisfy { $0.contains(", " + argument + ")") }, "the mcp entry does not get the limits")

        // The other side is added to it, and `standard` takes the app's numbers out again.
        try fixture.add(AddRequest(candidateID: logID, effect: .write, callLimits: "writes=2/10"))
        manifest = try #require(try fixture.workspace.loadManifest())
        #expect(manifest.callLimits == .init(reads: .init(burst: 120, perMinute: 1200), writes: .init(burst: 2, perMinute: 10)))
        try fixture.add(AddRequest(candidateID: logID, effect: .write, callLimits: "standard"))
        #expect(try #require(try fixture.workspace.loadManifest()).callLimits == nil)
        #expect(fixture.body("Sources/Timesheet/ErgonActions.generated.swift") == goldenWriteActions)
        for bad in ["reads=0/10", "reads=10", "calls=1/1", "reads=a/b", "writes=5/30;reads=1/1"] {
            #expect(throws: AddError.self) { try Workspace.callLimits(bad) }
        }
    }

    @Test func strongApprovalAndRepeatRulesAreForWritesOnly() throws {
        let fixture = try writeFixture()
        defer { fixture.cleanUp() }
        #expect(throws: AddError.self) { try fixture.add(AddRequest(candidateID: hoursID, effect: .read, strong: true)) }
        #expect(throws: AddError.self) { try fixture.add(AddRequest(candidateID: hoursID, effect: .read, repeats: .exactlyOnce)) }
        #expect(throws: AddError.self) { try fixture.add(AddRequest(candidateID: hoursID, effect: .read, repeats: .repeatable)) }
        // Turning a write into a read drops its write rules instead of keeping dead ones.
        try fixture.add(AddRequest(candidateID: logID, effect: .write, strong: true, repeats: .repeatable))
        try fixture.add(AddRequest(candidateID: logID, effect: .read, check: false, preview: false))
        let manifest = try #require(try fixture.workspace.loadManifest())
        let log = try #require(manifest.actions.first { $0.name == "logTime" })
        #expect(log.strong == nil && log.repeats == nil)
    }

    @Test func removingTheLastWriteGoesBackToTheReadEntry() throws {
        let fixture = try writeFixture()
        defer { fixture.cleanUp() }
        let workspace = try fixture.workspace
        let manifest = try workspace.remove(name: "logTime")
        try workspace.apply(try workspace.plan(manifest), manifest: manifest)
        let entry = try #require(fixture.read("Sources/Timesheet/ErgonEntry.generated.swift"))
        #expect(!entry.contains("liveSocket") && !entry.contains("serveLiveAfterLaunch"))
        let actions = try #require(fixture.read("Sources/Timesheet/ErgonActions.generated.swift"))
        #expect(!actions.contains("import AppKit") && !actions.contains("LiveSocketServer"))
    }

    @Test func mainSwiftGainsTheLiveLinesOnceAndLosesThemWithTheWrite() {
        let source = "import AppKit\n\nNSApplication.shared.run()\n"
        let live = editMainSwift(source, appName: "Notes", live: true)
        #expect(live.contains(#"writes: ErgonActions.writes, liveSocket: "Notes", whenAppIsClosed: .readsOnly, prepare: { try await ErgonActions.prepare() }) // ergon:entry"#))
        #expect(live.contains("ErgonActions.serveLiveAfterLaunch() // ergon:entry\n"))
        #expect(editMainSwift(live, appName: "Notes", live: true) == live)
        let readsOnly = editMainSwift(live, appName: "Notes", live: false)
        #expect(!readsOnly.contains("liveSocket") && !readsOnly.contains("serveLiveAfterLaunch"))
        #expect(editMainSwift(readsOnly, appName: nil) == source)
    }

    @Test func intentReadGetsItsLimitAndCheck() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.write("Sources/Timesheet/Pick.swift", pickIntentSwift)
        try fixture.add(AddRequest(candidateID: "Sources/Timesheet/Pick.swift#Pick", effect: .read,
                                   limits: ["number=1...", "label=a|b"], check: true))
        let actions = try #require(fixture.read("Sources/Timesheet/ErgonActions.generated.swift"))
        for line in [
            #"                    .input("number", Int.self, description: "number: Default: 1.", optional: true, limits: InputLimits(minimum: 1)),"#,
            #"                    .input("label", String.self, limits: InputLimits(allowed: ["a", "b"])),"#,
            "            .checked { @MainActor (inputs: ActionInputs) async throws in",
            "                guard let check = (ErgonActions.self as Any) as? ErgonCheckPick.Type else { return }",
            "                try await check.checkPick(selected: selected, number: number, label: label)",
            #"            .hook(.check, "ErgonCheckPick", found: (ErgonActions.self as Any) is ErgonCheckPick.Type)"#,
            "    @MainActor static func checkPick(selected: Bool?, number: Int?, label: String) async throws",
        ] {
            #expect(actions.contains(line + "\n"), "missing: \(line)")
        }
        #expect(!actions.contains("ErgonPreviewPick"))
    }

    /// Each ergon.json keyword is the InputLimits label of the same name, which ErgonCore renders
    /// back to that keyword (`allowed` is `enum`), so the file, the code and the schema agree.
    @Test func manifestKeywordsAreTheSchemaKeywords() throws {
        let limit = ErgonManifest.Limit(minimum: 1, maximum: 2.5, minLength: 0, maxLength: 9, maxItems: 3, allowed: ["x"])
        let encoded = String(decoding: try JSONEncoder().encode(limit), as: UTF8.self)
        guard case .object(let fields) = try JSON.parse(encoded) else { Issue.record("not an object"); return }
        #expect(Set(fields.keys) == ["minimum", "maximum", "minLength", "maxLength", "maxItems", "enum"])
        #expect(limitsLiteral(limit) == #"InputLimits(minimum: 1, maximum: 2.5, minLength: 0, maxLength: 9, maxItems: 3, allowed: ["x"])"#)
    }

    @Test func limitSpecsParseByInputType() throws {
        let inputs: [BoundInput] = [
            .init(name: "count", swiftLabel: nil, type: .integer(swift: "Int"), required: true),
            .init(name: "rate", swiftLabel: nil, type: .optional(.number(swift: "Double")), required: false),
            .init(name: "title", swiftLabel: nil, type: .string(swift: "String", format: nil), required: true),
            .init(name: "unit", swiftLabel: nil, type: .enumeration(name: "Unit", rawType: "string",
                                                                   cases: [.init(name: "hours", rawValue: "hours"), .init(name: "days", rawValue: "days")]), required: true),
            .init(name: "tags", swiftLabel: nil, type: .array(.string(swift: "String", format: nil)), required: true),
            .init(name: "flag", swiftLabel: nil, type: .boolean, required: true),
        ]
        func parse(_ item: String) throws -> ErgonManifest.Limit? { try parseLimit(item, inputs: inputs).1 }
        #expect(try parse("count=1...10") == .init(minimum: 1, maximum: 10))
        #expect(try parse("count=1...") == .init(minimum: 1))
        #expect(try parse("rate=...2.5") == .init(maximum: 2.5))
        #expect(try parse("title=1...80") == .init(minLength: 1, maxLength: 80))
        #expect(try parse("title=a|b") == .init(allowed: ["a", "b"]))
        #expect(try parse("unit=hours") == .init(allowed: ["hours"]))
        // `ergon list` prints each limit back in the syntax `--limit` takes.
        for spec in ["count=1...10", "count=1...", "rate=...2.5", "title=1...80", "title=a|b"] {
            let value = String(spec.split(separator: "=", maxSplits: 1)[1])
            let limit = try #require(try parse(spec))
            #expect(limitsSpec(limit) == value)
        }
        #expect(try parse("tags=...3") == .init(maxItems: 3))
        #expect(try parse("count=none") == nil)
        for bad in ["count=10...1", "count=1.5...", "count=a|b", "title=-1...", "unit=weeks", "unit=1...3",
                    "tags=1...3", "flag=1...", "missing=1...", "count", "count=...", "title=a|a"] {
            #expect(throws: AddError.self, "\(bad)") { try parse(bad) }
        }
    }

    @Test func previewIsOnlyForWritesAndALimitMustNameAnInput() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        #expect(throws: AddError.self) { try fixture.add(AddRequest(candidateID: hoursID, effect: .read, preview: true)) }
        #expect(throws: AddError.self) { try fixture.add(AddRequest(candidateID: hoursID, effect: .read, limits: ["rate=1..."])) }
    }

    // MARK: Reads that change something

    private static let cacheSwift = """
    import Foundation

    enum Cache {
        /// The number of cached rows. Also rewrites the cache file.
        static func rowCount() throws -> Int {
            try Data().write(to: URL(filePath: "/tmp/cache"))
            return 3
        }
    }

    """
    private static let cacheID = "Sources/Timesheet/Cache.swift#Cache.rowCount()"

    @Test func aReadThatWritesAFileIsRefusedUntilTheDeveloperAcceptsIt() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.write("Sources/Timesheet/Cache.swift", Self.cacheSwift)

        let refused = #expect(throws: AddError.self) { try fixture.add(AddRequest(candidateID: Self.cacheID, effect: .read)) }
        #expect(refused?.description.contains("fileSystemWrite") == true)
        #expect(refused?.description.contains("--accept-effect") == true)
        #expect(try fixture.workspace.loadManifest() == nil)

        // As a write it needs no acceptance, and records none.
        try fixture.add(AddRequest(candidateID: Self.cacheID, effect: .write))
        #expect(try fixture.workspace.loadManifest()?.actions.first?.acceptedEffects == nil)

        // A write turned into a read is asked again.
        #expect(throws: AddError.self) { try fixture.add(AddRequest(candidateID: Self.cacheID, effect: .read)) }
        var accept = AddRequest(candidateID: Self.cacheID, effect: .read)
        accept.acceptEffect = true
        try fixture.add(accept)
        #expect(try fixture.workspace.loadManifest()?.actions.first?.acceptedEffects == ["fileSystemWrite"])

        // Recording an example later does not ask again: nothing new appeared.
        try fixture.add(AddRequest(candidateID: Self.cacheID, effect: .read, example: .init(arguments: [:], expected: 3)))
        #expect(try fixture.workspace.loadManifest()?.actions.first?.acceptedEffects == ["fileSystemWrite"])
    }

    @Test func aNewSideEffectInAnAcceptedReadIsFlaggedAndRefusedAgain() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.write("Sources/Timesheet/Cache.swift", Self.cacheSwift)
        var accept = AddRequest(candidateID: Self.cacheID, effect: .read)
        accept.acceptEffect = true
        try fixture.add(accept)
        let workspace = try fixture.workspace
        var manifest = try #require(try workspace.loadManifest())
        #expect(EffectGate.findings(manifest, report: try workspace.scan(manifest)).isEmpty)

        // The function now also changes a default. The accepted list does not cover that.
        try fixture.write(
            "Sources/Timesheet/Cache.swift",
            Self.cacheSwift.replacingOccurrences(of: "return 3", with: "UserDefaults.standard.set(1, forKey: \"n\")\n        return 3"))
        manifest = try #require(try workspace.loadManifest())
        let findings = EffectGate.findings(manifest, report: try workspace.scan(manifest))
        #expect(findings.map(\.tool) == ["rowCount"])
        #expect(findings.first?.hints.map(\.code) == [.userDefaultsWrite])
        #expect(findings.first?.summary.contains("--write") == true)
        #expect(throws: AddError.self) { try fixture.add(AddRequest(candidateID: Self.cacheID, effect: .read)) }
    }

    @Test func aPlainReadNeedsNoAcceptance() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.add(AddRequest(candidateID: hoursID, effect: .read))
        let manifest = try #require(try fixture.workspace.loadManifest())
        #expect(manifest.actions.first?.acceptedEffects == nil)
        #expect(EffectGate.findings(manifest, report: try fixture.workspace.scan(manifest)).isEmpty)
    }

    // MARK: The about text

    @Test func theAboutTextReachesEveryGeneratedServerCall() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.write("Sources/Timesheet/Log.swift", logSwift)
        let entry = "Sources/Timesheet/ErgonEntry.generated.swift"
        let actions = "Sources/Timesheet/ErgonActions.generated.swift"

        // Without it, no generated line mentions it.
        try fixture.add(AddRequest(candidateID: hoursID, effect: .read))
        #expect(fixture.read(entry)?.contains("about") == false)
        #expect(try fixture.workspace.loadManifest()?.about == nil)

        // A read only: the one call in the entry carries it, escaped as a Swift string.
        var request = AddRequest(candidateID: hoursID, effect: .read)
        request.about = "  Tracks \"hours\"\n per project.  "
        try fixture.add(request)
        #expect(try fixture.workspace.loadManifest()?.about == #"Tracks "hours" per project."#)
        #expect(fixture.read(entry)?.contains(#"prepare: { try await ErgonActions.prepare() }, about: "Tracks \"hours\" per project.")"#) == true)

        // With a write, the relay call and the live server in the app carry the same text.
        try fixture.add(AddRequest(candidateID: logID, effect: .write))
        #expect(try fixture.workspace.loadManifest()?.about == #"Tracks "hours" per project."#, "a later add keeps it")
        #expect(fixture.read(entry)?.contains(#"prepare: { try await ErgonActions.prepare() }, about: "Tracks \"hours\" per project.")"#) == true)
        #expect(fixture.read(actions)?.contains(#"writes: writes, about: "Tracks \"hours\" per project.","#) == true)

        // Empty removes it from ergon.json and from every call.
        request.about = ""
        try fixture.add(request)
        #expect(try fixture.workspace.loadManifest()?.about == nil)
        #expect(fixture.read(entry)?.contains("about") == false)
        #expect(fixture.read(actions)?.contains("about:") == false)
    }

    @Test func theAboutTextMustBeShortPlainText() throws {
        #expect(try Workspace.aboutText(" a\n\tb ") == "a b")
        #expect(try Workspace.aboutText("   ") == nil)
        #expect(try Workspace.aboutText(String(repeating: "a", count: 2000))?.count == 2000)
        #expect(throws: AddError.self) { try Workspace.aboutText(String(repeating: "a", count: 2001)) }
        #expect(throws: AddError.self) { try Workspace.aboutText("hidden\u{202E}text") }
        #expect(throws: AddError.self) { try Workspace.aboutText("bell\u{0007}") }
        // main.swift apps get the same argument on their inserted line.
        let edited = editMainSwift("import AppKit\nrun()\n", appName: "Notes", about: "Keeps notes.")
        #expect(edited.contains(#"prepare: { try await ErgonActions.prepare() }, about: "Keeps notes.") "#))
        #expect(editMainSwift(edited, appName: "Notes") == editMainSwift("import AppKit\nrun()\n", appName: "Notes"))
    }
}
