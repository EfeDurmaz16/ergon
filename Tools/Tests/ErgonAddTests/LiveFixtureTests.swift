import Foundation
import Testing
@testable import ErgonAdd
import ErgonScan

// Fixtures/Live/Desk is a small SwiftPM app with every kind of live receiver a document app has:
// an NSDocument, an NSTextView subclass, a table in a view controller, a SwiftUI model that keeps
// its own selection, and a SwiftUI TextEditor. Its `--self-test` calls the generated tools.

private let deskSource = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/Live/Desk")
private let repositoryRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

/// The tools the fixture exposes: candidate, effect, and whether the write is pinned to the selection.
private let deskTools: [(id: String, effect: ErgonManifest.Action.Effect, pinned: Bool, changes: Bool)] = [
    ("Sources/Desk/PaperDocument.swift#PaperDocument.wordCount", .read, false, false),
    ("Sources/Desk/PaperDocument.swift#PaperDocument.appendSignature()", .write, false, false),
    ("Sources/Desk/PaperTextView.swift#PaperTextView.uppercaseSelection(_:)", .write, true, true),
    ("Sources/Desk/TasksViewController.swift#TasksViewController.selectedTaskTitles", .read, false, false),
    ("Sources/Desk/TasksViewController.swift#TasksViewController.completeSelectedTasks()", .write, true, false),
    ("Sources/Desk/Library.swift#Library.noteTitles", .read, false, false),
    ("Sources/Desk/Library.swift#Library.deleteSelectedNotes()", .write, true, false),
    ("Sources/Desk/Draft.swift#Draft.quoteSelection()", .write, true, true),
    ("Sources/Desk/MemoFile.swift#MemoFile.lineCount", .read, false, false),
    ("Sources/Desk/MemoFile.swift#MemoFile.removeEmptyLines()", .write, true, true),
    ("Sources/Desk/DeskDelegate.swift#DeskDelegate.openedFileCount", .read, false, false),
    ("Sources/Desk/DeskDelegate.swift#DeskDelegate.clearOpenedFiles()", .write, false, false),
]

/// A static facade over a global of the running app, added with `--needs-app`.
private let notesID = "Sources/Desk/DeskStatus.swift#DeskStatus.sessionNotes()"

/// An `@IBAction` exposed as the menu command it is, with no object looked up in generated code.
private let reverseID = "Sources/Desk/PaperTextView.swift#PaperTextView.reverseLines(_:)"

/// A copy of the Desk fixture in a temporary folder, next to a stub ergon checkout or the real one.
private struct Desk {
    let base: URL
    let root: URL
    let ergon: URL

    init(realErgon: Bool = false) throws {
        let fm = FileManager.default
        base = fm.temporaryDirectory.appendingPathComponent("ergon-desk-\(UUID().uuidString)")
        root = base.appendingPathComponent("Desk")
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        try fm.copyItem(at: deskSource, to: root)
        if realErgon {
            ergon = repositoryRoot
        } else {
            ergon = base.appendingPathComponent("ergon")
            try fm.createDirectory(at: ergon.appendingPathComponent("Sources/ErgonMCP"), withIntermediateDirectories: true)
        }
    }

    /// `ergon add` for every tool, each with `--receiver current`. Returns the generated actions file.
    func addAll() throws -> String {
        for tool in deskTools {
            let workspace = try Workspace(root: root.path)
            let manifest = try workspace.add(AddRequest(
                candidateID: tool.id, effect: tool.effect, ergonPath: ergon.path,
                // The scenarios check the duplicate rule, which a write without arguments
                // would otherwise not get.
                repeats: tool.effect == .write ? .window : nil,
                receiver: "current", context: tool.pinned ? "selection" : nil, showChanges: tool.changes ? true : nil,
                readContext: tool.id.contains("uppercaseSelection") || tool.id.contains("completeSelectedTasks") ? true : nil))
            try workspace.apply(try workspace.plan(manifest), manifest: manifest)
        }
        let workspace = try Workspace(root: root.path)
        let manifest = try workspace.add(AddRequest(candidateID: reverseID, effect: .write, ergonPath: ergon.path, repeats: .repeatable, receiver: "menu"))
        try workspace.apply(try workspace.plan(manifest), manifest: manifest)
        var notes = AddRequest(candidateID: notesID, effect: .read, ergonPath: ergon.path)
        notes.needsApp = true
        try add(notes)
        // A command named by its place in the menu, as a storyboard or SwiftUI `Commands` gives it.
        let byTitle = try Workspace(root: root.path)
        let titled = try byTitle.add(AddRequest(candidateID: "menu:Text > Make Uppercase", effect: .write, ergonPath: ergon.path, repeats: .repeatable))
        try byTitle.apply(try byTitle.plan(titled), manifest: titled)
        return try String(contentsOf: root.appendingPathComponent("Sources/Desk/ErgonActions.generated.swift"), encoding: .utf8)
    }

    func add(_ request: AddRequest) throws {
        let workspace = try Workspace(root: root.path)
        let manifest = try workspace.add(request)
        try workspace.apply(try workspace.plan(manifest), manifest: manifest)
    }

    func read(_ file: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: base) }
}

@Suite("Live receivers of a document app")
struct LiveFixtureTests {
    @Test func scanFindsEachKindOfReceiver() throws {
        let report = try ErgonScanner.scan(root: deskSource.path, options: ScanOptions(targetModule: "Desk"))
        func receiver(_ name: String) throws -> Receiver {
            try #require(report.candidates.first { $0.qualifiedName == name }, "missing \(name)").binding.receiver
        }
        // AppKit objects have no other way in.
        #expect(try receiver("PaperDocument.wordCount").strategies == [.liveObject])
        #expect(try receiver("PaperDocument.wordCount").liveBase == "NSDocument")
        #expect(try receiver("PaperTextView.uppercaseSelection").liveBase == "NSTextView")
        #expect(try receiver("TasksViewController.completeSelectedTasks").liveBase == "NSViewController")
        // The app delegate is the one the app has: a new one would be a second copy of its state.
        #expect(try receiver("DeskDelegate.clearOpenedFiles").strategies == [.liveObject])
        #expect(try receiver("DeskDelegate.clearOpenedFiles").liveBase == "NSApplicationDelegate")
        // A SwiftUI model can still be created, so that stays the default and the note says what to pass.
        let library = try receiver("Library.deleteSelectedNotes")
        #expect(library.strategies == [.defaultInit, .liveObject])
        #expect(library.liveBase == "Observable")
        #expect(library.caveat?.contains("--receiver current") == true)
    }

    @Test func everyReceiverGetsALookupAndPinnedWritesAreVerified() throws {
        let desk = try Desk()
        defer { desk.cleanUp() }
        let code = try desk.addAll()
        for type in ["PaperDocument", "PaperTextView", "TasksViewController", "Library", "Draft"] {
            #expect(code.contains("@MainActor static func current\(type)() throws -> \(type) {"), "\(type)")
            #expect(code.contains("ErgonLiveObject.current(\(type).self)"), "\(type)")
        }
        // A model is never created by a call that asked for the current one.
        #expect(!code.contains("Library().") && !code.contains("Draft()."))
        #expect(code.contains("No document is open in Desk. Open one first."))
        #expect(code.contains("Desk has no open window that shows a Library. Open one first."))
        #expect(code.contains(".ergonLive(model)"))
        #expect(code.components(separatedBy: ".pinned {").count - 1 == 5)
        // --read-context puts a read of the same receiver next to the write, and lists it as a read.
        #expect(code.contains("DynamicTool.liveContext(\n                \"uppercaseSelectionContext\","))
        #expect(code.contains(") { try ErgonActions.currentPaperTextView() }"))
        #expect(code.contains("\"completeSelectedTasksContext\", \"lineCount\""))
        // Every live write is a named undo step, measured inside the pin.
        #expect(code.contains(".registersUndo(as: \"Uppercase Selection\") { try ErgonActions.currentPaperTextView() }\n            .pinned {"))
        #expect(code.components(separatedBy: ".registersUndo(as: ").count - 1 == 7)
        // The one write without a selection pin is pinned to its document, and reads to nothing.
        #expect(code.components(separatedBy: ".pinnedToReceiver { try ErgonActions.currentPaperDocument() }").count - 1 == 1)
        #expect(code.components(separatedBy: "try ErgonPinnedContext.verify()").count - 1 == 7)
        // The entry is main.swift here: the marked lines go above the app's own.
        let main = try String(contentsOf: desk.root.appendingPathComponent("Sources/Desk/main.swift"), encoding: .utf8)
        #expect(main.contains("MCPServer.serveIfRequested(name: \"Desk\""))
    }

    @Test func aValueDocumentIsReadAndWrittenThroughItsBinding() throws {
        let report = try ErgonScanner.scan(root: deskSource.path, options: ScanOptions(targetModule: "Desk"))
        func receiver(_ name: String) throws -> Receiver {
            try #require(report.candidates.first { $0.qualifiedName == name }, "missing \(name)").binding.receiver
        }
        // A mutating member has no other receiver: anything else would change a copy and drop it.
        #expect(try receiver("MemoFile.removeEmptyLines").strategies == [.liveObject])
        #expect(try receiver("MemoFile.lineCount").strategies.last == .liveObject)
        #expect(try receiver("MemoFile.lineCount").liveBase == "FileDocument")

        let desk = try Desk()
        defer { desk.cleanUp() }
        let code = try desk.addAll()
        #expect(code.contains("@MainActor static func currentMemoFile() throws -> ErgonLiveValue<MemoFile> {"))
        #expect(code.contains("var receiver = box.value\n                    try ErgonPinnedContext.verify()\n                    receiver.removeEmptyLines()\n                    box.value = receiver"))
        // The prompt tries a value on a copy, and a text view on itself with every edit refused.
        #expect(code.contains("ActionPreview.changes(\"removeEmptyLines\", from: receiver, to: after, name: ErgonLiveObject.name(of: box))"))
        #expect(code.contains("return ActionPreview.changes(\"uppercaseSelection\", in: receiver) {\n                            receiver.uppercaseSelection(nil)"))
    }

    @Test func showChangesAndValueHooksAreRefusedWhereTheyCannotWork() throws {
        let desk = try Desk()
        defer { desk.cleanUp() }
        let workspace = try Workspace(root: desk.root.path)
        func refusal(_ request: AddRequest) -> String {
            do { _ = try workspace.add(request); return "" } catch { return "\(error)" }
        }
        let memo = "Sources/Desk/MemoFile.swift#MemoFile.removeEmptyLines()"
        #expect(refusal(AddRequest(candidateID: memo, effect: .write, ergonPath: desk.ergon.path, receiver: "hook")).contains("there is no object for a hook to return"))
        #expect(refusal(AddRequest(candidateID: memo, effect: .write, ergonPath: desk.ergon.path)).contains("--receiver current"))
        #expect(refusal(AddRequest(candidateID: deskTools[0].id, effect: .read, ergonPath: desk.ergon.path, receiver: "current", showChanges: true)).contains("--show-changes is for writes"))
        #expect(refusal(AddRequest(candidateID: "Sources/Desk/Draft.swift#Draft.quoteSelection()", effect: .write, ergonPath: desk.ergon.path, showChanges: true)).contains("--show-changes needs --receiver"))
        // A read of what a write is pinned to needs the pin.
        #expect(refusal(AddRequest(candidateID: deskTools[1].id, effect: .write, ergonPath: desk.ergon.path, receiver: "current", readContext: true)).contains("--read-context is for writes with --context selection"))
    }

    @Test func anActionAMenuItemSendsBindsAsThatMenuCommand() throws {
        let desk = try Desk()
        defer { desk.cleanUp() }
        let code = try desk.addAll()
        // No object is looked up: the app's responder chain has it.
        #expect(code.contains("DynamicTool.menuCommand(\n                \"reverseLines\", description:"))
        #expect(code.contains("action: \"reverseLines:\", title: \"Reverse Lines\""))
        // Reversing twice is the point, so the fixture adds it with --repeatable.
        #expect(code.contains(")\n            .repeatable()"))
        // A command named by its titles gets a tool name from the last one and says what it is.
        #expect(code.contains("\"makeUppercase\", description: \"Ask the user to run the menu command Text > Make Uppercase in Desk."))
        #expect(code.contains("path: [\"Text\", \"Make Uppercase\"]"))
        // An action bound to its object that is also a menu command follows the menu item's state.
        #expect(code.contains(".enabledLikeItsMenuItem(\"uppercaseSelection:\", title: \"Uppercase Selection\") { try ErgonActions.currentPaperTextView() }"))
        // A method no menu item can send gets no such rule.
        #expect(!code.contains(".enabledLikeItsMenuItem(\"appendSignature"))

        func refusal(_ request: AddRequest) -> String {
            do {
                let workspace = try Workspace(root: desk.root.path)
                _ = try workspace.add(request)
                return ""
            } catch { return "\(error)" }
        }
        #expect(refusal(AddRequest(candidateID: deskTools[1].id, effect: .write, ergonPath: desk.ergon.path, receiver: "menu", context: "none"))
            .contains("--receiver menu is for an action a menu item can send"))
        // As a read it is stopped twice: the effect gate sees it change text, and past the gate
        // a menu command has nothing to return.
        #expect(refusal(AddRequest(candidateID: reverseID, effect: .read, ergonPath: desk.ergon.path, receiver: "menu")).contains("add it with --write"))
        var accepted = AddRequest(candidateID: reverseID, effect: .read, ergonPath: desk.ergon.path, receiver: "menu")
        accepted.acceptEffect = true
        #expect(refusal(accepted).contains("Pass --write"))
        #expect(refusal(AddRequest(candidateID: reverseID, effect: .write, ergonPath: desk.ergon.path, receiver: "menu", context: "selection"))
            .contains("--receiver menu takes no --context"))
        #expect(refusal(AddRequest(candidateID: reverseID, effect: .write, ergonPath: desk.ergon.path, receiver: "front")).contains("takes current, hook, menu or none"))
        #expect(refusal(AddRequest(candidateID: "menu:Export", effect: .write, ergonPath: desk.ergon.path)).contains("named by its titles from the menu bar down"))
        #expect(refusal(AddRequest(candidateID: "menu:File > Export", effect: .read, ergonPath: desk.ergon.path)).contains("so it is a write"))
        #expect(refusal(AddRequest(candidateID: "menu:File > Export", effect: .write, ergonPath: desk.ergon.path, receiver: "current")).contains("Leave --receiver out"))
    }

    @Test func aReadMarkedAsNeedingTheAppMakesTheAppServeItLive() throws {
        let desk = try Desk()
        defer { desk.cleanUp() }
        // A read whose answer is the same in any process. The `mcp` process answers it by itself.
        try desk.add(AddRequest(candidateID: "Sources/Desk/DeskStatus.swift#DeskStatus.fileTypes()", effect: .read, ergonPath: desk.ergon.path))
        var actions = try desk.read("Sources/Desk/ErgonActions.generated.swift")
        #expect(!actions.contains(".runningAppOnly()") && !actions.contains("serveLiveAfterLaunch"))
        #expect(!(try desk.read("Sources/Desk/main.swift")).contains("liveSocket"))
        #expect(try #require(try Workspace(root: desk.root.path).loadManifest()).actions.first?.needsApp == nil)
        try Workspace(root: desk.root.path).apply(
            try Workspace(root: desk.root.path).plan(try Workspace(root: desk.root.path).remove(name: "fileTypes")),
            manifest: try Workspace(root: desk.root.path).remove(name: "fileTypes"))

        // A read of a global the running app fills. A plain add marks it: answered by the `mcp`
        // process it would come from a second, empty copy of that global, and look right.
        try desk.add(AddRequest(candidateID: notesID, effect: .read, ergonPath: desk.ergon.path))
        var manifest = try #require(try Workspace(root: desk.root.path).loadManifest())
        #expect(manifest.actions.first?.needsApp == true)
        actions = try desk.read("Sources/Desk/ErgonActions.generated.swift")
        #expect(actions.contains(".runningAppOnly()"))
        // The running app serves it, and `Desk mcp` relays to the running app.
        #expect(actions.contains("static func serveLiveAfterLaunch()"))
        let main = try desk.read("Sources/Desk/main.swift")
        #expect(main.contains(#"liveSocket: "Desk""#) && main.contains("ErgonActions.serveLiveAfterLaunch()"))

        // Adding it again without the flag keeps the mark, and --no-needs-app takes it away.
        try desk.add(AddRequest(candidateID: notesID, effect: .read, ergonPath: desk.ergon.path))
        manifest = try #require(try Workspace(root: desk.root.path).loadManifest())
        #expect(manifest.actions.first?.needsApp == true)
        var unmarked = AddRequest(candidateID: notesID, effect: .read, ergonPath: desk.ergon.path)
        unmarked.needsApp = false
        try desk.add(unmarked)
        manifest = try #require(try Workspace(root: desk.root.path).loadManifest())
        #expect(manifest.actions.first?.needsApp == nil)
        #expect(!(try desk.read("Sources/Desk/main.swift")).contains("liveSocket"))
        // The developer said no. Another plain add does not mark it again.
        try desk.add(AddRequest(candidateID: notesID, effect: .read, ergonPath: desk.ergon.path))
        #expect(try #require(try Workspace(root: desk.root.path).loadManifest()).actions.first?.needsApp == nil)
        var marked = AddRequest(candidateID: notesID, effect: .read, ergonPath: desk.ergon.path)
        marked.needsApp = true
        try desk.add(marked)
        #expect(try #require(try Workspace(root: desk.root.path).loadManifest()).actions.first?.needsApp == true)
    }

    @Test func aLiveReceiverNeedsTheAppWithoutSayingSo() throws {
        let desk = try Desk()
        defer { desk.cleanUp() }
        let count = "Sources/Desk/PaperDocument.swift#PaperDocument.wordCount"
        try desk.add(AddRequest(candidateID: count, effect: .read, ergonPath: desk.ergon.path, receiver: "current"))
        let manifest = try #require(try Workspace(root: desk.root.path).loadManifest())
        #expect(manifest.actions.first?.needsApp == nil && manifest.actions.first?.needsRunningApp == true)
        #expect(try desk.read("Sources/Desk/ErgonActions.generated.swift").contains(".runningAppOnly()"))
        #expect(try desk.read("Sources/Desk/main.swift").contains(#"liveSocket: "Desk""#))
        var off = AddRequest(candidateID: count, effect: .read, ergonPath: desk.ergon.path, receiver: "current")
        off.needsApp = false
        #expect { try desk.add(off) } throws: { "\($0)".contains("always needs the app") }
    }

    @Test func theGeneratedReadsNameIsCheckedAgainstTheOtherTools() throws {
        let desk = try Desk()
        defer { desk.cleanUp() }
        func add(_ request: AddRequest) throws {
            let workspace = try Workspace(root: desk.root.path)
            let manifest = try workspace.add(request)
            try workspace.apply(try workspace.plan(manifest), manifest: manifest)
        }
        func refusal(_ request: AddRequest) -> String {
            do { try add(request); return "" } catch { return "\(error)" }
        }
        let uppercase = "Sources/Desk/PaperTextView.swift#PaperTextView.uppercaseSelection(_:)"
        let complete = "Sources/Desk/TasksViewController.swift#TasksViewController.completeSelectedTasks()"
        // A tool already has the name the read would get.
        try add(AddRequest(candidateID: deskTools[0].id, name: "uppercaseSelectionContext", effect: .read, ergonPath: desk.ergon.path, receiver: "current"))
        #expect(refusal(AddRequest(candidateID: uppercase, effect: .write, ergonPath: desk.ergon.path, receiver: "current", context: "selection", readContext: true))
            .contains("--read-context would add a read named uppercaseSelectionContext"))
        // The other way round: a new tool asks for the name of a generated read.
        try add(AddRequest(candidateID: complete, effect: .write, ergonPath: desk.ergon.path, receiver: "current", context: "selection", readContext: true))
        #expect(refusal(AddRequest(candidateID: deskTools[3].id, name: "completeSelectedTasksContext", effect: .read, ergonPath: desk.ergon.path, receiver: "current"))
            .contains("already used by the read that --read-context generated for completeSelectedTasks"))
        // Adding the same write again is not a clash with itself.
        try add(AddRequest(candidateID: complete, effect: .write, ergonPath: desk.ergon.path, receiver: "current", context: "selection", readContext: true))
    }

    @Test func aModelWithoutTheFlagKeepsItsOldBinding() throws {
        let desk = try Desk()
        defer { desk.cleanUp() }
        let workspace = try Workspace(root: desk.root.path)
        let manifest = try workspace.add(AddRequest(candidateID: deskTools[5].id, effect: .read, ergonPath: desk.ergon.path))
        try workspace.apply(try workspace.plan(manifest), manifest: manifest)
        let code = try String(contentsOf: desk.root.appendingPathComponent("Sources/Desk/ErgonActions.generated.swift"), encoding: .utf8)
        // A collection read is paged, so the call sits inside `ResultPage.page`.
        #expect(code.contains("return ResultPage.page(Library().noteTitles, limit: pageLimit, offset: pageOffset)"))
    }
}

/// Builds the fixture against this checkout's ErgonMCP and runs its self-test, which calls each
/// generated tool as a client would, approves, and changes the app while the approval is open.
/// It takes a few minutes and creates invisible off-screen windows, so it runs only with
/// ERGON_LIVE_BUILD_TESTS=1 (CI sets it).
@Suite("Desk fixture builds and passes its self-test", .enabled(if: ProcessInfo.processInfo.environment["ERGON_LIVE_BUILD_TESTS"] == "1"))
struct LiveFixtureBuildTests {
    /// Desk is in Swift 6 language mode; the same tools in Swift 5 mode build too. Either way no
    /// generated file warns: the app's own code is the developer's, ours must be clean.
    @Test(arguments: [6, 5])
    func generatedToolsRunOnTheLiveObjects(languageMode: Int) throws {
        let desk = try Desk(realErgon: true)
        defer { desk.cleanUp() }
        if languageMode == 5 {
            let package = desk.root.appendingPathComponent("Package.swift")
            let text = try String(contentsOf: package, encoding: .utf8)
            try text.replacingOccurrences(of: "    ]\n)", with: "    ],\n    swiftLanguageModes: [.v5]\n)").write(to: package, atomically: true, encoding: .utf8)
            #expect(try String(contentsOf: package, encoding: .utf8).contains("swiftLanguageModes: [.v5]"))
        }
        _ = try desk.addAll()
        let build = try runWithDeadline("/usr/bin/swift", ["build", "--package-path", desk.root.path], timeout: 1200)
        let errors = build.output.split(separator: "\n").filter { $0.contains("error:") }.prefix(20)
        #expect(build.status == 0, "\(errors.joined(separator: "\n"))")
        let generated = build.output.split(separator: "\n").filter { $0.contains(".generated.swift:") && $0.contains("warning:") }
        #expect(generated.isEmpty, "\(generated.joined(separator: "\n"))")
        // A plain launch registers the app in the user's Ergon catalog and writes receipts. Both
        // go to this run's own folder, so the test leaves nothing on the machine it runs on.
        let test = try runWithDeadline(desk.root.appendingPathComponent(".build/debug/Desk").path, ["--self-test"], timeout: 120, environment: [
            "ERGON_CATALOG_DIR": desk.base.appendingPathComponent("catalog").path,
            "ERGON_RECEIPTS_DIR": desk.base.appendingPathComponent("receipts").path,
            // The job turns registration off for every run; this one checks it, in its own folder.
            "ERGON_CATALOG_REGISTER": "1",
        ])
        #expect(FileManager.default.fileExists(atPath: desk.base.appendingPathComponent("catalog/apps/desk.json").path), "the launch should register in the isolated catalog")
        #expect(test.status == 0 && test.output.contains("self-test passed"), "\(test.output.suffix(4000))")
        #expect(!test.output.contains("FAIL"))
        #expect(test.output.split(separator: "\n").filter { $0.hasPrefix("ok ") }.count == 59, "\(test.output)")
    }
}

extension LiveFixtureBuildTests {
    /// The first gap the compatibility sweep found: an integration with reads only never reached
    /// the running app, so a read of the app's memory was answered by the `mcp` process from a
    /// copy of its own.
    @Test func aReadsOnlyAppAnswersFromTheRunningAppOrNotAtAll() throws {
        let desk = try Desk(realErgon: true)
        defer { desk.cleanUp() }
        var notes = AddRequest(candidateID: notesID, effect: .read, ergonPath: desk.ergon.path)
        notes.needsApp = true
        try desk.add(notes)
        let build = try runWithDeadline("/usr/bin/swift", ["build", "--package-path", desk.root.path], timeout: 1200)
        try #require(build.status == 0, "\(build.output.suffix(4000))")
        let binary = desk.root.appendingPathComponent(".build/debug/Desk").path
        // Its own socket folder, catalog and receipts: nothing of this run reaches the machine's own.
        let scratch = URL(fileURLWithPath: "/tmp/ergon-live-\(UInt32.random(in: 0..<UInt32.max))")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let environment = [
            "ERGON_SOCKET_DIR": scratch.path,
            "ERGON_CATALOG_DIR": desk.base.appendingPathComponent("catalog").path,
            "ERGON_RECEIPTS_DIR": desk.base.appendingPathComponent("receipts").path,
        ]
        let request = [
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"test","version":"1"}}}"#,
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"sessionNotes","arguments":{}}}"#,
        ].joined(separator: "\n") + "\n"

        // The app is closed: the call is refused, and the tool's code did not run in this process.
        let closed = try runWithDeadline(binary, ["mcp"], timeout: 60, environment: environment, input: request)
        #expect(closed.output.contains(#""code":"app_not_running""#), "\(closed.output)")
        #expect(closed.output.contains("Open Desk and try again."))

        // The app is running, with nothing on screen: the same call is answered from its memory.
        let app = Process()
        app.executableURL = URL(fileURLWithPath: binary)
        app.arguments = ["--no-windows"]
        app.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        app.standardOutput = FileHandle.nullDevice
        app.standardError = FileHandle.nullDevice
        try app.run()
        defer {
            app.terminate()
            app.waitUntilExit()
        }
        // The socket is named for the app and its executable: Desk-<eight hex digits>.sock.
        let folder = scratch.appendingPathComponent("ergon-\(getuid())").path
        func sockets() -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasPrefix("Desk-") && $0.hasSuffix(".sock") }
        }
        let deadline = Date().addingTimeInterval(30)
        while sockets().isEmpty, Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
        try #require(sockets().count == 1 && sockets()[0].count == "Desk-01234567.sock".count, "the running app did not start its live server: \(sockets())")
        let open = try runWithDeadline(binary, ["mcp"], timeout: 60, environment: environment, input: request)
        #expect(open.output.contains("noted by the running app"), "\(open.output)")
        #expect(!open.output.contains("app_not_running"))

        // A second copy of the same app, as a release build beside a debug build would be. Its
        // relay does not answer from the first copy's memory, and says which copy is running.
        let copy = scratch.appendingPathComponent("copy/Desk").path
        try FileManager.default.createDirectory(atPath: scratch.appendingPathComponent("copy").path, withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: binary, toPath: copy)
        let other = try runWithDeadline(copy, ["mcp"], timeout: 60, environment: environment, input: request)
        #expect(other.output.contains(#""code":"app_not_running""#), "\(other.output)")
        #expect(!other.output.contains("noted by the running app"))
        #expect(other.output.contains("A different copy of Desk is running at ") && other.output.contains("/ergon-desk-"), "\(other.output)")
        #expect(other.output.contains("/copy/Desk, which is not open"), "\(other.output)")

        // SIGTERM ends the app without running its code. The socket file still goes, and the
        // app still ends by the signal, as it would without Ergon.
        app.terminate()
        app.waitUntilExit()
        #expect(app.terminationReason == .uncaughtSignal && app.terminationStatus == SIGTERM)
        #expect(sockets().isEmpty, "\(sockets())")
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).isEmpty)
    }
}

/// The approval test seam in generated code, checked on real builds: a debug build of the fixture
/// has it, a release build has no trace of it, so nothing can replace the prompt there.
@Suite("The approval test seam is not in a release build", .enabled(if: ProcessInfo.processInfo.environment["ERGON_LIVE_BUILD_TESTS"] == "1"))
struct ApprovalSeamBuildTests {
    @Test func aReleaseBuildHasNoSeamAndADebugBuildDoes() throws {
        let desk = try Desk(realErgon: true)
        defer { desk.cleanUp() }
        _ = try desk.addAll()
        func symbols(_ configuration: String) throws -> String {
            let build = try runWithDeadline(
                "/usr/bin/swift", ["build", "--package-path", desk.root.path, "-c", configuration], timeout: 1800)
            #expect(build.status == 0, "\(build.output.suffix(4000))")
            let binary = desk.root.appendingPathComponent(".build/\(configuration)/Desk").path
            return try runWithDeadline("/usr/bin/nm", [binary], timeout: 120).output
                + runWithDeadline("/usr/bin/strings", ["-a", binary], timeout: 120).output
        }
        #expect(try symbols("debug").contains("confirmWriteForTesting"))
        let release = try symbols("release")
        #expect(release.contains("startLive") || release.contains("serveLiveAfterLaunch"), "the release build has no live server to check")
        #expect(!release.contains("ForTesting"))
    }
}

extension LiveFixtureBuildTests {
    /// An app wired by hand, or generated before live serving existed, has an entry with no live
    /// socket. Its `mcp` process is all there is, and it is never the running app.
    @Test func anEntryWithoutALiveServerRefusesAToolThatNeedsTheApp() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("ergon-plain-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: base) }
        let sources = base.appendingPathComponent("Sources/Plain")
        try fm.createDirectory(at: sources, withIntermediateDirectories: true)
        try """
        // swift-tools-version: 6.1
        import PackageDescription
        let package = Package(
            name: "Plain", platforms: [.macOS(.v14)],
            dependencies: [.package(path: "\(repositoryRoot.path)")],
            targets: [.executableTarget(name: "Plain", dependencies: [.product(name: "ErgonMCP", package: "\(repositoryRoot.lastPathComponent)")])]
        )
        """.write(to: base.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        try """
        import ErgonMCP
        import Foundation

        // The body leaves a file behind, so the test can tell whether it ran.
        func tool(_ name: String) -> DynamicTool {
            DynamicTool(name: name, description: name, arguments: [], effect: .read, run: { _ in
                FileManager.default.createFile(atPath: ProcessInfo.processInfo.environment["PLAIN_RAN"]! + "-" + name, contents: nil)
                return name + " ran"
            })
        }
        MCPServer.serveIfRequested(name: "Plain", actions: [tool("memory").runningAppOnly(), tool("file")], reads: ["memory", "file"])
        """.write(to: sources.appendingPathComponent("main.swift"), atomically: true, encoding: .utf8)
        let build = try runWithDeadline("/usr/bin/swift", ["build", "--package-path", base.path], timeout: 1200)
        try #require(build.status == 0, "\(build.output.suffix(4000))")

        func line(_ id: Int, _ name: String) -> String {
            #"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{"name":"\#(name)","arguments":{}}}"#
        }
        let request = [
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"test","version":"1"}}}"#,
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#, line(2, "memory"), line(3, "file"),
        ].joined(separator: "\n") + "\n"
        let ran = base.appendingPathComponent("ran").path
        let result = try runWithDeadline(base.appendingPathComponent(".build/debug/Plain").path, ["mcp"], timeout: 60, environment: [
            "PLAIN_RAN": ran,
            "ERGON_CATALOG_DIR": base.appendingPathComponent("catalog").path,
            "ERGON_RECEIPTS_DIR": base.appendingPathComponent("receipts").path,
        ], input: request)
        #expect(result.output.contains(#""code":"app_not_running""#), "\(result.output)")
        #expect(result.output.contains("has no Ergon live server"))
        #expect(!fm.fileExists(atPath: ran + "-memory"), "the tool's body ran in the mcp process")
        // A tool without the mark is served as before.
        #expect(result.output.contains("file ran") && fm.fileExists(atPath: ran + "-file"), "\(result.output)")
    }
}

extension LiveFixtureBuildTests {
    /// A menu bar helper or an agent often has no NSApplication: it parks the main thread with
    /// `dispatchMain()`, and the main queue is then served by another thread.
    @Test func anAppThatParksItsMainThreadServesItsRelay() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("ergon-parked-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: base) }
        let sources = base.appendingPathComponent("Sources/Parked")
        try fm.createDirectory(at: sources, withIntermediateDirectories: true)
        try """
        // swift-tools-version: 6.1
        import PackageDescription
        let package = Package(
            name: "Parked", platforms: [.macOS(.v14)],
            dependencies: [.package(path: "\(repositoryRoot.path)")],
            targets: [.executableTarget(name: "Parked", dependencies: [.product(name: "ErgonMCP", package: "\(repositoryRoot.lastPathComponent)")])]
        )
        """.write(to: base.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        try """
        import Dispatch
        import ErgonMCP
        import Foundation

        let started = Date()
        let tools = [DynamicTool(name: "uptime", description: "How long the helper has run", arguments: [], effect: .read, run: { _ in
            "up since \\(Int(started.timeIntervalSince1970)) in process \\(getpid())"
        }).runningAppOnly()]
        MCPServer.serveIfRequested(name: "Parked", actions: tools, reads: ["uptime"], liveSocket: "Parked")
        let server = try MCPServer(
            name: "Parked", actions: tools, exposing: ["uptime"], allowingWrites: [],
            receiptsURL: URL(fileURLWithPath: ProcessInfo.processInfo.environment["PARKED_RECEIPTS"]!)) { _ in false }
        let live = try server.serveOverSocket(named: "Parked")
        // Never left running.
        DispatchQueue.global().asyncAfter(deadline: .now() + 60) { exit(0) }
        dispatchMain()
        """.write(to: sources.appendingPathComponent("main.swift"), atomically: true, encoding: .utf8)
        let build = try runWithDeadline("/usr/bin/swift", ["build", "--package-path", base.path], timeout: 1200)
        try #require(build.status == 0, "\(build.output.suffix(4000))")

        let scratch = URL(fileURLWithPath: "/tmp/ergon-parked-\(UInt32.random(in: 0..<UInt32.max))")
        try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: scratch) }
        let environment = [
            "ERGON_SOCKET_DIR": scratch.path, "PARKED_RECEIPTS": base.appendingPathComponent("receipts.jsonl").path,
            "ERGON_CATALOG_DIR": base.appendingPathComponent("catalog").path,
            "ERGON_RECEIPTS_DIR": base.appendingPathComponent("receipts").path,
        ]
        let binary = base.appendingPathComponent(".build/debug/Parked").path
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: binary)
        helper.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        try helper.run()
        defer {
            if helper.isRunning { helper.terminate() }
            helper.waitUntilExit()
        }
        let folder = scratch.appendingPathComponent("ergon-\(getuid())").path
        let deadline = Date().addingTimeInterval(30)
        while !((try? fm.contentsOfDirectory(atPath: folder)) ?? []).contains(where: { $0.hasSuffix(".sock") }), Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }

        let request = [
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"test","version":"1"}}}"#,
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"uptime","arguments":{}}}"#,
        ].joined(separator: "\n") + "\n"
        // Twice: the first connection is the one that used to end the helper.
        for round in 1...2 {
            let relay = try runWithDeadline(binary, ["mcp"], timeout: 60, environment: environment, input: request)
            #expect(relay.output.contains("in process \(helper.processIdentifier)"), "round \(round): \(relay.output)")
            #expect(helper.isRunning, "round \(round): the helper ended")
        }
    }
}

/// Runs a process with a deadline; one still running at the deadline is terminated.
func runWithDeadline(_ executable: String, _ arguments: [String], timeout: TimeInterval,
                 environment: [String: String] = [:], input: String? = nil) throws -> (status: Int32, output: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
    let log = FileManager.default.temporaryDirectory.appendingPathComponent("ergon-desk-\(UUID().uuidString).log")
    FileManager.default.createFile(atPath: log.path, contents: nil)
    let handle = try FileHandle(forWritingTo: log)
    defer { try? FileManager.default.removeItem(at: log) }
    process.standardOutput = handle
    process.standardError = handle
    let stdin = Pipe()
    process.standardInput = input == nil ? FileHandle.nullDevice : stdin
    try process.run()
    if let input {
        // Left open for a moment so the answer to the last line is written before the end of input.
        stdin.fileHandleForWriting.write(Data(input.utf8))
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { try? stdin.fileHandleForWriting.close() }
    }
    let deadline = Date().addingTimeInterval(timeout)
    while process.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.2) }
    if process.isRunning {
        process.terminate()
        process.waitUntilExit()
        return (-1, "timed out after \(Int(timeout)) s\n" + ((try? String(contentsOf: log, encoding: .utf8)) ?? ""))
    }
    try handle.close()
    return (process.terminationStatus, (try? String(contentsOf: log, encoding: .utf8)) ?? "")
}
