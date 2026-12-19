import Foundation
import Testing
@testable import ErgonAdd

// Fixtures/Shapes holds four small apps, each one pattern found in a large open source Mac app
// (docs/reports/recipes): Gauges keeps its objects in a file-scope global and mirrors values in a
// shared store, Tiler is driven by a notification bus behind a URL handler, Paneld has its own
// command server and CLI with the logic in a library module, and Feeds has a main-actor singleton
// with callback APIs and records found by id. Each has a hand-written `<App>Answers` facade of
// static functions. The test adds the facade, builds the app, launches it with nothing on screen
// and calls the tools through `<App> mcp`, so the answers come from the running app.

private let shapesSource = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/Shapes")
private let ergonCheckout = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

struct ShapeTool: Sendable {
    var id: String
    var effect: ErgonManifest.Action.Effect
    var limits: [String] = []
}

/// One `tools/call` and what its text must contain.
struct ShapeCall: Sendable {
    var tool: String
    var arguments = "{}"
    var contains: [String]
    var isError = false
}

struct FacadeShape: Sendable, CustomTestStringConvertible {
    var name: String
    var isXcode = false
    var target: String?
    var tools: [ShapeTool]
    /// Launch arguments after `--hidden`. They set state only the launched app has.
    var launch: [String]
    var calls: [ShapeCall]
    /// The approvals the app must have been asked for, in order.
    var asked: [String]

    var testDescription: String { name }
}

private let facadeShapes: [FacadeShape] = [
    FacadeShape(
        name: "Gauges", isXcode: true,
        tools: [
            ShapeTool(id: "Gauges/GaugesApp.swift#GaugesAnswers.usageNow()", effect: .read),
            ShapeTool(id: "Gauges/GaugesApp.swift#GaugesAnswers.topProcesses()", effect: .read),
            ShapeTool(id: "Gauges/GaugesApp.swift#GaugesAnswers.moduleStates()", effect: .read),
            ShapeTool(id: "Gauges/GaugesApp.swift#GaugesAnswers.setModule(module:state:)", effect: .write),
        ],
        launch: ["--load", "37"],
        calls: [
            // Memory is off at launch, so there is no value yet. A second process would say the same
            // of Load; the running app has measured it.
            ShapeCall(tool: "usageNow", contains: ["has not measured this yet"], isError: true),
            ShapeCall(tool: "topProcesses", contains: [#""name":"indexer""#, #""loadPercent":18.5"#]),
            ShapeCall(tool: "moduleStates", contains: [#""enabled":false"#]),
            ShapeCall(tool: "setModule", arguments: #"{"module":"Memory","state":true}"#, contains: ["Asked Gauges to handle toggleModule."]),
            ShapeCall(tool: "usageNow", contains: [#""loadPercent":37"#, #""memoryPercent":37.5"#]),
            ShapeCall(tool: "setModule", arguments: #"{"module":"Disk","state":true}"#, contains: ["has no module with that name"], isError: true),
        ],
        asked: ["setModule", "setModule"]),
    FacadeShape(
        name: "Tiler",
        tools: [
            ShapeTool(id: "Sources/Tiler/TilerAnswers.swift#TilerAnswers.placements()", effect: .read),
            ShapeTool(id: "Sources/Tiler/TilerAnswers.swift#TilerAnswers.frontWindow()", effect: .read),
            ShapeTool(id: "Sources/Tiler/TilerAnswers.swift#TilerAnswers.placeFrontWindow(_:)", effect: .write, limits: ["name=leftHalf|rightHalf|fill|restore"]),
            ShapeTool(id: "Sources/Tiler/TilerAnswers.swift#TilerAnswers.restoreFrontWindow()", effect: .write),
        ],
        launch: [],
        calls: [
            ShapeCall(tool: "placements", contains: [#"["leftHalf","rightHalf","fill","restore"]"#]),
            ShapeCall(tool: "placeFrontWindow", arguments: #"{"name":"leftHalf"}"#, contains: ["Asked Tiler to run leftHalf"]),
            // The write only posted a notification. The read is how a client sees that it happened.
            ShapeCall(tool: "frontWindow", contains: [#""frame":"0,0,800,1000""#, #""lastPlacement":"leftHalf""#]),
            ShapeCall(tool: "restoreFrontWindow", contains: ["Asked Tiler to run restore."]),
            ShapeCall(tool: "frontWindow", contains: [#""frame":"100,100,800,600""#, #""lastPlacement":"restore""#]),
            // Not one of the allowed values: refused from the schema, and nobody is asked.
            ShapeCall(tool: "placeFrontWindow", arguments: #"{"name":"sideways"}"#, contains: ["name"], isError: true),
        ],
        asked: ["placeFrontWindow", "restoreFrontWindow"]),
    FacadeShape(
        name: "Paneld", target: "Paneld",
        tools: [
            ShapeTool(id: "Sources/PanelCore/PaneldAnswers.swift#PaneldAnswers.listPanes()", effect: .read),
            ShapeTool(id: "Sources/PanelCore/PaneldAnswers.swift#PaneldAnswers.focused()", effect: .read),
            ShapeTool(id: "Sources/PanelCore/PaneldAnswers.swift#PaneldAnswers.focusWorkspace(name:)", effect: .write),
            ShapeTool(id: "Sources/PanelCore/PaneldAnswers.swift#PaneldAnswers.focusPane(paneId:)", effect: .write),
        ],
        launch: ["--panes", "3"],
        calls: [
            ShapeCall(tool: "listPanes", contains: [#"{"app":"App 3","id":103,"workspace":"1"}"#]),
            ShapeCall(tool: "focused", contains: ["workspace 1 pane none"]),
            ShapeCall(tool: "focusPane", arguments: #"{"paneId":102}"#, contains: []),
            ShapeCall(tool: "focused", contains: ["workspace 2 pane 102"]),
            ShapeCall(tool: "focusWorkspace", arguments: #"{"name":"9"}"#, contains: ["No workspace named 9."], isError: true),
        ],
        asked: ["focusPane", "focusWorkspace"]),
    FacadeShape(
        name: "Feeds",
        tools: [
            ShapeTool(id: "Sources/Feeds/FeedsAnswers.swift#FeedsAnswers.unreadEntries(accountID:limit:)", effect: .read),
            ShapeTool(id: "Sources/Feeds/FeedsAnswers.swift#FeedsAnswers.markAsRead(accountID:entryIDs:read:)", effect: .write),
            ShapeTool(id: "Sources/Feeds/FeedsAnswers.swift#FeedsAnswers.addFeed(accountID:address:)", effect: .write),
        ],
        launch: ["--unread", "7"],
        calls: [
            // A second process would have three entries. Seven is the running app.
            ShapeCall(tool: "unreadEntries", arguments: #"{"accountID":"onMyMac","limit":1}"#, contains: [#""entryID":"entry-7""#, #""feed":"Example News""#]),
            ShapeCall(tool: "markAsRead", arguments: #"{"accountID":"onMyMac","entryIDs":["entry-7"],"read":true}"#, contains: ["Marked as read."]),
            ShapeCall(tool: "unreadEntries", arguments: #"{"accountID":"onMyMac","limit":1}"#, contains: [#""entryID":"entry-6""#]),
            ShapeCall(tool: "addFeed", arguments: #"{"accountID":"onMyMac","address":"https://example.org/a.xml"}"#, contains: ["Added example.org."]),
            ShapeCall(tool: "addFeed", arguments: #"{"accountID":"onMyMac","address":"https://example.org/page.html"}"#, contains: ["is not a feed."], isError: true),
            ShapeCall(tool: "addFeed", arguments: #"{"accountID":"nowhere","address":"https://example.org/b.xml"}"#, contains: ["has no such account"], isError: true),
        ],
        asked: ["markAsRead", "addFeed", "addFeed", "addFeed"]),
]

/// The running fixture app and the `mcp` relay that talks to it.
private final class LiveApp {
    let app = Process()
    let relay = Process()
    private let appOutput = Pipe()
    private let relayInput = Pipe()
    private let relayOutput = Pipe()
    private var buffered = Data()
    private var nextID = 0

    /// Launches `binary --hidden`, waits for its "ready" line, then starts `binary mcp`.
    init(binary: String, launch: [String], environment: [String: String]) throws {
        let all = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        app.executableURL = URL(fileURLWithPath: binary)
        app.arguments = ["--hidden"] + launch
        app.environment = all
        app.standardOutput = appOutput
        app.standardError = FileHandle.nullDevice
        app.standardInput = FileHandle.nullDevice
        try app.run()
        guard try line(from: appOutput) == "ready" else { throw Failure("the app did not say ready") }
        relay.executableURL = URL(fileURLWithPath: binary)
        relay.arguments = ["mcp"]
        relay.environment = all
        relay.standardInput = relayInput
        relay.standardOutput = relayOutput
        relay.standardError = FileHandle.nullDevice
        try relay.run()
        _ = try request("initialize", #"{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"shape-test","version":"0"}}"#)
        try send(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
    }

    struct Failure: Error, CustomStringConvertible {
        var description: String
        init(_ description: String) { self.description = description }
    }

    private func line(from pipe: Pipe) throws -> String {
        while true {
            if let end = buffered.firstIndex(of: 0x0A) {
                let text = String(decoding: buffered[buffered.startIndex..<end], as: UTF8.self)
                buffered = Data(buffered[buffered.index(after: end)...])
                return text
            }
            let more = pipe.fileHandleForReading.availableData
            guard !more.isEmpty else { throw Failure("the process closed its output") }
            buffered.append(more)
        }
    }

    private func send(_ text: String) throws {
        try relayInput.fileHandleForWriting.write(contentsOf: Data((text + "\n").utf8))
    }

    private func request(_ method: String, _ params: String) throws -> [String: Any] {
        nextID += 1
        buffered = Data()
        try send(#"{"jsonrpc":"2.0","id":\#(nextID),"method":"\#(method)","params":\#(params)}"#)
        let answer = try line(from: relayOutput)
        guard let object = try JSONSerialization.jsonObject(with: Data(answer.utf8)) as? [String: Any],
              let result = object["result"] as? [String: Any] else { throw Failure("no result in \(answer)") }
        return result
    }

    /// One `tools/call`: the text of the answer and whether it is an error.
    func call(_ tool: String, _ arguments: String) throws -> (text: String, isError: Bool) {
        let result = try request("tools/call", #"{"name":"\#(tool)","arguments":\#(arguments)}"#)
        let text = ((result["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        return (text, result["isError"] as? Bool ?? false)
    }

    /// Stops both processes and returns what the app printed after "ready": one line per approval.
    func stop() -> [String] {
        try? relayInput.fileHandleForWriting.close()
        relay.waitUntilExit()
        app.terminate()
        app.waitUntilExit()
        let rest = appOutput.fileHandleForReading.readDataToEndOfFile()
        return String(decoding: rest, as: UTF8.self).split(separator: "\n").map(String.init)
    }

    deinit {
        if relay.isRunning { relay.terminate() }
        if app.isRunning { app.terminate() }
    }
}

/// Builds each fixture against this checkout's ErgonMCP and runs it with no window, no menu bar
/// item and no Dock icon. It takes a few minutes, so it runs only with ERGON_SHAPE_TESTS=1 (CI sets it).
@Suite("Facade shapes answer from the running app", .serialized, .enabled(if: ProcessInfo.processInfo.environment["ERGON_SHAPE_TESTS"] == "1"))
struct ShapeFixtureTests {
    @Test(.timeLimit(.minutes(30)), arguments: facadeShapes)
    func toolsRunInTheLaunchedApp(shape: FacadeShape) throws {
        let fm = FileManager.default
        // Short, because the live socket sits under TMPDIR and a socket path has about 100 characters.
        let base = URL(fileURLWithPath: "/tmp/ergon-shape-\(UUID().uuidString.prefix(8))")
        let root = base.appendingPathComponent(shape.name)
        try fm.createDirectory(at: base.appendingPathComponent("t"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        try fm.copyItem(at: shapesSource.appendingPathComponent(shape.name), to: root)

        for tool in shape.tools {
            let workspace = try Workspace(root: root.path)
            var request = AddRequest(
                candidateID: tool.id, effect: tool.effect, target: shape.target, ergonPath: ergonCheckout.path,
                limits: tool.limits, repeats: tool.effect == .write ? .repeatable : nil)
            // Every read here answers from what only the running app has.
            if tool.effect == .read { request.needsApp = true }
            let manifest = try workspace.add(request)
            try workspace.apply(try workspace.plan(manifest), manifest: manifest)
        }
        let workspace = try Workspace(root: root.path)
        let manifest = try #require(try workspace.loadManifest())

        let binary: String
        if shape.isXcode {
            // The Xcode build folder defaults to the developer's caches. Keep it with the test's own files.
            setenv("ERGON_BUILD_CACHE", base.appendingPathComponent("build").path, 1)
            defer { unsetenv("ERGON_BUILD_CACHE") }
            let command = try #require(workspace.xcodeBuildCommand(manifest))
            let build = try runWithDeadline("/bin/sh", ["-c", command.contains("CODE_SIGNING_ALLOWED=NO") ? command : command + " CODE_SIGNING_ALLOWED=NO"], timeout: 1200)
            #expect(build.status == 0, "\(build.output.suffix(4000))")
            binary = try #require(workspace.xcodeBinary(manifest))
        } else {
            let build = try runWithDeadline("/usr/bin/swift", ["build", "--package-path", root.path], timeout: 1200)
            #expect(build.status == 0, "\(build.output.suffix(4000))")
            let path = try runWithDeadline("/usr/bin/swift", ["build", "--package-path", root.path, "--show-bin-path"], timeout: 120)
            binary = path.output.trimmingCharacters(in: .whitespacesAndNewlines) + "/" + shape.name
        }

        // Nothing here may reach the developer's catalog, receipts or a real app's socket.
        let environment = [
            "ERGON_CATALOG_DIR": base.appendingPathComponent("catalog").path,
            "ERGON_RECEIPTS_DIR": base.appendingPathComponent("receipts").path, "ERGON_CATALOG_REGISTER": "0",
            "TMPDIR": base.appendingPathComponent("t").path + "/", "ERGON_SOCKET_DIR": base.appendingPathComponent("t").path + "/", "PANELD_SOCKET": base.appendingPathComponent("t/paneld.sock").path,
        ]
        let live = try LiveApp(binary: binary, launch: shape.launch, environment: environment)
        for call in shape.calls {
            let answer = try live.call(call.tool, call.arguments)
            #expect(answer.isError == call.isError, "\(call.tool) \(call.arguments): \(answer.text)")
            for part in call.contains {
                #expect(answer.text.contains(part), "\(call.tool) \(call.arguments): \(answer.text)")
            }
        }
        if shape.name == "Paneld" {
            // The app's own command line client reaches the same process and sees what the tools did.
            let ctl = try runWithDeadline(URL(fileURLWithPath: binary).deletingLastPathComponent().appendingPathComponent("panelctl").path, ["focused"], timeout: 30, environment: environment)
            #expect(ctl.status == 0 && ctl.output.contains("workspace 2 pane 102"), "\(ctl.output)")
        }
        let asked = live.stop().filter { $0.hasPrefix("asked ") }.map { String($0.split(separator: " ")[1]) }
        #expect(asked == shape.asked)
    }

    /// The hidden run answers approvals in code, so it must not exist outside a debug build.
    @Test(.timeLimit(.minutes(15)), arguments: ["Tiler", "Paneld", "Feeds"])
    func releaseBuildHasNoHiddenMode(name: String) throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("ergon-shape-release-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: base) }
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        let root = base.appendingPathComponent(name)
        try fm.copyItem(at: shapesSource.appendingPathComponent(name), to: root)
        // As committed, before `ergon add`: in release nothing in the app needs Ergon, so it builds alone.
        let build = try runWithDeadline("/usr/bin/swift", ["build", "-c", "release", "--package-path", root.path], timeout: 600)
        #expect(build.status == 0, "\(build.output.suffix(4000))")
        let path = try runWithDeadline("/usr/bin/swift", ["build", "-c", "release", "--package-path", root.path, "--show-bin-path"], timeout: 120)
        let binary = try Data(contentsOf: URL(fileURLWithPath: path.output.trimmingCharacters(in: .whitespacesAndNewlines) + "/" + name))
        for word in ["--hidden", "--deny", "answered ", "confirmWriteForTesting", "startLiveForTesting"] {
            #expect(binary.range(of: Data(word.utf8)) == nil, "\(name) release binary contains \(word)")
        }
    }

    /// Gauges is an Xcode project: only its Debug configuration defines DEBUG, and every use of the
    /// hidden run is inside `#if DEBUG`.
    @Test func xcodeFixtureKeepsTheHiddenModeInDebug() throws {
        let gauges = shapesSource.appendingPathComponent("Gauges")
        let project = try String(contentsOf: gauges.appendingPathComponent("Gauges.xcodeproj/project.pbxproj"), encoding: .utf8)
        let configurations = project.components(separatedBy: "isa = XCBuildConfiguration;").dropFirst()
        let withDebug = configurations.filter { $0.contains("SWIFT_ACTIVE_COMPILATION_CONDITIONS") }
        #expect(withDebug.count == 1 && withDebug.allSatisfy { $0.contains("name = Debug;") })
        let app = try String(contentsOf: gauges.appendingPathComponent("Gauges/GaugesApp.swift"), encoding: .utf8)
        let mention = try #require(app.range(of: "ErgonActions.confirmWriteForTesting"))
        let before = app[..<mention.lowerBound]
        #expect(before.components(separatedBy: "#if DEBUG").count == before.components(separatedBy: "#endif").count + 1)
    }
}
