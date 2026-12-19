import Foundation
import Testing
@testable import ErgonAdd
import ErgonScan

// Fixtures/Live/Panes is a SwiftUI app with the real app lifecycle: a WindowGroup whose windows
// each hold an `@Observable` model in `@State` and an `ObservableObject` in `@StateObject`, both
// published as focused values for a menu command. The fixture never mentions Ergon:
// `ergon add --receiver current` puts `.ergonLive` where the view publishes its focused values.

private let panesSource = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/Live/Panes")
private let repositoryRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private struct Panes {
    let base: URL
    let root: URL
    let ergon: URL
    static let view = "Sources/Panes/PanesApp.swift"

    init(realErgon: Bool = false) throws {
        let fm = FileManager.default
        base = fm.temporaryDirectory.appendingPathComponent("ergon-panes-\(UUID().uuidString)")
        root = base.appendingPathComponent("Panes")
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        try fm.copyItem(at: panesSource, to: root)
        if realErgon {
            ergon = repositoryRoot
        } else {
            ergon = base.appendingPathComponent("ergon")
            try fm.createDirectory(at: ergon.appendingPathComponent("Sources/ErgonMCP"), withIntermediateDirectories: true)
        }
    }

    func add(_ id: String, _ effect: ErgonManifest.Action.Effect, receiver: String? = "current") throws {
        let workspace = try Workspace(root: root.path)
        let manifest = try workspace.add(AddRequest(
            candidateID: id, effect: effect, ergonPath: ergon.path, repeats: effect == .write ? .repeatable : nil, receiver: receiver))
        try workspace.apply(try workspace.plan(manifest), manifest: manifest)
    }

    func remove(_ name: String) throws {
        let workspace = try Workspace(root: root.path)
        let manifest = try workspace.remove(name: name)
        try workspace.apply(try workspace.plan(manifest), manifest: manifest)
    }

    func addAll() throws {
        try add("Sources/Panes/Board.swift#Board.cardTitles", .read)
        try add("Sources/Panes/Board.swift#Board.addCard(title:)", .write)
        try add("Sources/Panes/Board.swift#ActivityLog.entryCount", .read)
        try add("Sources/Panes/Board.swift#ActivityLog.addEntry(text:)", .write)
        try add("menu:Cards > Add Sample Card", .write, receiver: nil)
    }

    var view: String { (try? String(contentsOf: root.appendingPathComponent(Self.view), encoding: .utf8)) ?? "" }
    func cleanUp() { try? FileManager.default.removeItem(at: base) }
}

@Suite("SwiftUI scenes: each window's model, found where the view publishes its focused values")
struct SwiftUIScenesTests {
    @Test func aFocusedValueSiteIsWhereTheModelIsAttached() throws {
        let source = """
            import SwiftUI

            struct BoardView: View {
                @State private var board = Board()
                @StateObject private var log = ActivityLog()
                @Binding var draft: Draft
                let title: String

                var body: some View {
                    List(board.cards, id: \\.self) { Text($0) }
                        .focusedSceneValue(\\.board, board).padding()
                        .focusedSceneObject(self.log)
                        .focusedValue(\\.title, title)
                        .focusedValue(\\.other, makeOther())
                }
            }
            """
        let sites = LiveSites.find(in: source)
        #expect(sites.map(\.modifier) == ["focusedSceneValue", "focusedSceneObject", "focusedValue"])
        #expect(sites.map(\.type) == ["Board", "ActivityLog", "String"])
        #expect(sites.map(\.view) == ["BoardView", "BoardView", "BoardView"])

        let edited = try #require(LiveSites.attach(["Board", "ActivityLog"], in: source))
        // On the same line, in a comment that cannot swallow the rest of the chain.
        #expect(edited.contains(".focusedSceneValue(\\.board, board).ergonLive(board) /* ergon:live */.padding()"))
        #expect(edited.contains(".focusedSceneObject(self.log).ergonLive(self.log) /* ergon:live */"))
        #expect(edited.contains("import SwiftUI\nimport ErgonMCP // ergon:live\n"))
        // A value that is no model of a tool is left alone.
        #expect(edited.contains(".focusedValue(\\.title, title)\n"))
        // Again changes nothing, and taking the types away gives the source back byte for byte.
        #expect(LiveSites.attach(["Board", "ActivityLog"], in: edited) == nil)
        #expect(LiveSites.attach([], in: edited) == source)
        let onlyBoard = try #require(LiveSites.attach(["Board"], in: edited))
        #expect(onlyBoard.contains(".ergonLive(board)") && !onlyBoard.contains(".ergonLive(self.log)"))
    }

    @Test func aModelTheViewAlreadyAttachesIsNotAttachedTwice() {
        let source = """
            import ErgonMCP
            import SwiftUI

            struct BoardView: View {
                @State private var board = Board()
                var body: some View {
                    Text("x").focusedSceneValue(\\.board, board).ergonLive(board)
                }
            }
            """
        #expect(LiveSites.attach(["Board"], in: source) == nil)
    }

    @Test func addPutsTheModifierInAndRemoveTakesItOut() throws {
        let panes = try Panes()
        defer { panes.cleanUp() }
        let original = panes.view
        #expect(!original.contains("ergon"), "the fixture is a plain SwiftUI app")

        try panes.addAll()
        #expect(panes.view.contains(".focusedSceneValue(\\.board, board).ergonLive(board) /* ergon:live */"))
        #expect(panes.view.contains(".focusedSceneObject(log).ergonLive(log) /* ergon:live */"))
        #expect(panes.view.contains("import ErgonMCP // ergon:live"))

        // The log's tools go: its modifier goes, the board's stays.
        try panes.remove("entryCount")
        #expect(panes.view.contains(".ergonLive(log)"), "addEntry still needs it")
        try panes.remove("addEntry")
        #expect(!panes.view.contains(".ergonLive(log)") && panes.view.contains(".ergonLive(board)"))

        try panes.remove("cardTitles")
        try panes.remove("addCard")
        try panes.remove("addSampleCard")
        #expect(panes.view == original)
    }

    @Test func aViewThatPublishesNothingIsNamed() throws {
        let panes = try Panes()
        defer { panes.cleanUp() }
        let file = panes.root.appendingPathComponent(Panes.view)
        let plain = panes.view.split(separator: "\n", omittingEmptySubsequences: false).filter { !$0.contains("focusedScene") }.joined(separator: "\n")
        try plain.write(to: file, atomically: true, encoding: .utf8)
        let workspace = try Workspace(root: panes.root.path)
        let manifest = try workspace.add(AddRequest(
            candidateID: "Sources/Panes/Board.swift#Board.cardTitles", effect: .read, ergonPath: panes.ergon.path, receiver: "current"))
        let lines = try workspace.unattachedLiveModels(manifest)
        #expect(lines.count == 1)
        #expect(lines.first?.contains("Add `.ergonLive(board)` to the body of BoardView, which holds it at Sources/Panes/PanesApp.swift:13") == true, "\(lines)")
        try workspace.apply(try workspace.plan(manifest), manifest: manifest)
        #expect(panes.view == plain, "nothing to attach to, so the view is not touched")

        // With the focused values back, the edit covers it and there is nothing to say.
        let whole = try Panes()
        defer { whole.cleanUp() }
        let other = try Workspace(root: whole.root.path)
        let covered = try other.add(AddRequest(
            candidateID: "Sources/Panes/Board.swift#Board.cardTitles", effect: .read, ergonPath: whole.ergon.path, receiver: "current"))
        #expect(try other.unattachedLiveModels(covered).isEmpty)
    }

    @Test func aReceiverThatIsNotCurrentChangesNoView() throws {
        let panes = try Panes()
        defer { panes.cleanUp() }
        let original = panes.view
        // A new Board for every call: the developer's choice, and no window is involved.
        try panes.add("Sources/Panes/Board.swift#Board.cardTitles", .read, receiver: "none")
        #expect(panes.view == original)
    }
}

@Suite("Panes fixture builds and passes its self-test", .enabled(if: ProcessInfo.processInfo.environment["ERGON_LIVE_BUILD_TESTS"] == "1"))
struct SwiftUIScenesBuildTests {
    @Test func twoWindowsOfARealSwiftUIAppEachAnswerWithTheirOwnModel() throws {
        let panes = try Panes(realErgon: true)
        defer { panes.cleanUp() }
        try panes.addAll()
        let build = try runWithDeadline("/usr/bin/swift", ["build", "--package-path", panes.root.path], timeout: 1200)
        try #require(build.status == 0, "\(build.output.suffix(4000))")
        let test = try runWithDeadline(panes.root.appendingPathComponent(".build/debug/Panes").path, ["--self-test"], timeout: 150, environment: [
            "ERGON_CATALOG_DIR": panes.base.appendingPathComponent("catalog").path,
            "ERGON_RECEIPTS_DIR": panes.base.appendingPathComponent("receipts").path,
            "ERGON_SOCKET_DIR": panes.base.path,
        ])
        #expect(test.status == 0 && test.output.contains("self-test passed"), "\(test.output.suffix(4000))")
        #expect(!test.output.contains("FAIL"))
        #expect(test.output.split(separator: "\n").filter { $0.hasPrefix("ok ") }.count == 15, "\(test.output)")
    }
}
