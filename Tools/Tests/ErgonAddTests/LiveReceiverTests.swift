import Foundation
import Testing
@testable import ErgonAdd
@testable import ErgonScan

private let editorSwift = """
import AppKit

final class Editor: NSTextView {
    /// Sort the selected lines.
    @IBAction func sortLines(_ sender: Any?) {}

    /// The number of words in the document.
    var wordCount: Int { 0 }
}

final class Screen: UIViewController {
    func refresh() {}
}

"""

private let sortID = "Sources/Timesheet/Editor.swift#Editor.sortLines(_:)"
private let countID = "Sources/Timesheet/Editor.swift#Editor.wordCount"
private let refreshID = "Sources/Timesheet/Editor.swift#Screen.refresh()"

private extension Fixture {
    static func withEditor() throws -> Fixture {
        let fixture = try Fixture()
        try fixture.write("Sources/Timesheet/Editor.swift", editorSwift)
        return fixture
    }

    @discardableResult
    func live(_ request: AddRequest) throws -> String {
        var request = request
        request.ergonPath = ergon.path
        let workspace = try self.workspace
        let manifest = try workspace.add(request)
        try workspace.apply(try workspace.plan(manifest), manifest: manifest)
        return try #require(read("Sources/Timesheet/ErgonActions.generated.swift"))
    }

    func refusal(_ request: AddRequest) -> String {
        do { try live(request); return "" } catch { return "\(error)" }
    }
}

@Suite("ergon add --receiver")
struct LiveReceiverTests {
    @Test func currentFindsTheObjectOnEveryCallAndPassesNilForTheSender() throws {
        let fixture = try Fixture.withEditor()
        defer { fixture.cleanUp() }
        let code = try fixture.live(AddRequest(candidateID: sortID, effect: .write, receiver: "current"))
        #expect(code.contains("@MainActor static func currentEditor() throws -> Editor {"))
        #expect(code.contains("guard let object = ErgonLiveObject.current(Editor.self) else { throw InputRejected(\"No document is open in Timesheet. Open one first.\") }"))
        #expect(code.contains("let receiver = try ErgonActions.currentEditor()"))
        #expect(code.contains("receiver.sortLines(nil)"))
        // No selection pin, but the write still has to land on the object it was approved for.
        #expect(!code.contains(".pinned {") && code.contains(".pinnedToReceiver { try ErgonActions.currentEditor() }"))
        #expect(!code.contains(" Editor()"))
    }

    @Test func selectionContextPinsTheWriteAndVerifiesInsideTheHandler() throws {
        let fixture = try Fixture.withEditor()
        defer { fixture.cleanUp() }
        let code = try fixture.live(AddRequest(candidateID: sortID, effect: .write, receiver: "current", context: "selection"))
        #expect(code.contains(".pinned { ErgonContextToken.selection(of: try ErgonActions.currentEditor()) }"))
        let verify = try #require(code.range(of: "try ErgonPinnedContext.verify()"))
        let call = try #require(code.range(of: "receiver.sortLines(nil)"))
        #expect(verify.lowerBound < call.lowerBound)
    }

    @Test func hookAsksTheAppForTheObject() throws {
        let fixture = try Fixture.withEditor()
        defer { fixture.cleanUp() }
        let code = try fixture.live(AddRequest(candidateID: refreshID, effect: .write, receiver: "hook"))
        #expect(code.contains("protocol ErgonReceiverScreen {"))
        #expect(code.contains("@MainActor static func receiverScreen() -> Screen?"))
        #expect(code.contains("(ErgonActions.self as Any) as? ErgonReceiverScreen.Type"))
        #expect(code.contains(".hook(.receiver, \"ErgonReceiverScreen\", found: (ErgonActions.self as Any) is ErgonReceiverScreen.Type)"))
        #expect(!code.contains("ErgonLiveObject"))
    }

    @Test func checkAndPreviewHooksReceiveTheObject() throws {
        let fixture = try Fixture.withEditor()
        defer { fixture.cleanUp() }
        let code = try fixture.live(AddRequest(candidateID: sortID, effect: .write, check: true, preview: true,
                                              receiver: "current", context: "selection"))
        #expect(code.contains("static func checkSortLines(receiver: Editor) throws"))
        #expect(code.contains("static func previewSortLines(receiver: Editor) -> ActionPreview"))
        // Pinning wraps first, so the app's check runs before the comparison and both run again after approval.
        let pinned = try #require(code.range(of: ".pinned {"))
        let checked = try #require(code.range(of: ".checked {"))
        #expect(pinned.lowerBound < checked.lowerBound)
    }

    @Test func readOfALiveProperty() throws {
        let fixture = try Fixture.withEditor()
        defer { fixture.cleanUp() }
        let code = try fixture.live(AddRequest(candidateID: countID, effect: .read, receiver: "current"))
        #expect(code.contains("return receiver.wordCount"))
        #expect(!code.contains("ErgonPinnedContext"))
    }

    @Test func theChoiceIsKeptInTheManifestAndDroppedWithNone() throws {
        let fixture = try Fixture.withEditor()
        defer { fixture.cleanUp() }
        try fixture.live(AddRequest(candidateID: sortID, effect: .write, receiver: "current", context: "selection"))
        // A rerun without the flags keeps both.
        let again = try fixture.live(AddRequest(candidateID: sortID, effect: .write))
        #expect(again.contains(".pinned {"))
        let action = try #require(try fixture.workspace.loadManifest()?.actions.first)
        #expect(action.receiver == .current)
        #expect(action.context == .selection)
        let unpinned = try fixture.live(AddRequest(candidateID: sortID, effect: .write, context: "none"))
        #expect(!unpinned.contains(".pinned {"))
        #expect(unpinned.contains("currentEditor()"))
    }

    @Test func refusalsSayWhatToPass() throws {
        let fixture = try Fixture.withEditor()
        defer { fixture.cleanUp() }
        #expect(fixture.refusal(AddRequest(candidateID: sortID, effect: .write)).contains("Pass --receiver current"))
        #expect(fixture.refusal(AddRequest(candidateID: hoursID, effect: .read, receiver: "current")).contains("Timesheet is not one"))
        #expect(fixture.refusal(AddRequest(candidateID: countID, effect: .read, receiver: "current", context: "selection")).contains("--context is for writes"))
        #expect(fixture.refusal(AddRequest(candidateID: refreshID, effect: .write, receiver: "current")).contains("Pass --receiver hook"))
        #expect(fixture.refusal(AddRequest(candidateID: sortID, effect: .write, receiver: "front")).contains("--receiver takes current, hook, menu or none"))
        #expect(fixture.refusal(AddRequest(candidateID: sortID, effect: .write, receiver: "current", context: "window")).contains("--context takes selection or none"))
        #expect(fixture.read("ergon.json") == nil)
    }
}
