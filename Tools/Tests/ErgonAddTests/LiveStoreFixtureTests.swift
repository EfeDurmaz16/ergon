import Foundation
import Testing
@testable import ErgonAdd
import ErgonScan

// Fixtures/Live/Pantry is the common Mac app that is not document based: one SwiftData store, a
// list, a selection. Its window's model is a live receiver like any other. A stored record is
// not: no window shows just one, so the app's hook returns the selected one and the write is
// pinned to it.

private let pantrySource = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/Live/Pantry")
private let repositoryRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private let namesID = "Sources/Pantry/Shopping.swift#Shopping.selectedItemNames"
private let deleteID = "Sources/Pantry/Shopping.swift#Shopping.deleteSelectedItems()"
private let markID = "Sources/Pantry/Item.swift#Item.markBought()"

/// A copy of the Pantry fixture in a temporary folder, next to a stub ergon checkout or the real one.
private struct Pantry {
    let base: URL
    let root: URL
    let ergon: URL

    init(realErgon: Bool = false) throws {
        let fm = FileManager.default
        base = fm.temporaryDirectory.appendingPathComponent("ergon-pantry-\(UUID().uuidString)")
        root = base.appendingPathComponent("Pantry")
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        try fm.copyItem(at: pantrySource, to: root)
        if realErgon {
            ergon = repositoryRoot
        } else {
            ergon = base.appendingPathComponent("ergon")
            try fm.createDirectory(at: ergon.appendingPathComponent("Sources/ErgonMCP"), withIntermediateDirectories: true)
        }
    }

    func add(_ request: AddRequest) throws {
        let workspace = try Workspace(root: root.path)
        let manifest = try workspace.add(request)
        try workspace.apply(try workspace.plan(manifest), manifest: manifest)
    }

    func refusal(_ request: AddRequest) -> String {
        do {
            try add(request)
            return ""
        } catch {
            return "\(error)"
        }
    }

    /// The three tools: a read and a pinned write on the window's model, and a write on the record
    /// the app's hook returns. Returns the generated actions file.
    func addAll() throws -> String {
        try add(AddRequest(candidateID: namesID, effect: .read, ergonPath: ergon.path, receiver: "current"))
        try add(AddRequest(candidateID: deleteID, effect: .write, ergonPath: ergon.path, receiver: "current", context: "selection", readContext: true))
        try add(AddRequest(candidateID: markID, effect: .write, ergonPath: ergon.path, receiver: "hook"))
        return try String(contentsOf: root.appendingPathComponent("Sources/Pantry/ErgonActions.generated.swift"), encoding: .utf8)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: base) }
}

@Suite("Live receivers of an app with a store")
struct LiveStoreFixtureTests {
    @Test func aStoredRecordIsALiveReceiverOnlyTheAppCanFind() throws {
        let report = try ErgonScanner.scan(root: pantrySource.path, options: ScanOptions(targetModule: "Pantry"))
        let record = try #require(report.candidates.first { $0.qualifiedName == "Item.markBought" }).binding.receiver
        // A new Item would be a row nobody asked for, so `init` is not a way in.
        #expect(record.strategies == [.liveObject])
        #expect(record.liveBase == "PersistentModel")
        #expect(record.caveat?.contains("--receiver hook") == true)
        let model = try #require(report.candidates.first { $0.qualifiedName == "Shopping.deleteSelectedItems" }).binding.receiver
        #expect(model.liveBase == "Observable")
    }

    @Test func aRecordHasNoWindowAndNoSelectionOfItsOwn() throws {
        let pantry = try Pantry()
        defer { pantry.cleanUp() }
        #expect(pantry.refusal(AddRequest(candidateID: markID, effect: .write, ergonPath: pantry.ergon.path)).contains("--receiver hook"))
        #expect(pantry.refusal(AddRequest(candidateID: markID, effect: .write, ergonPath: pantry.ergon.path, receiver: "current"))
            .contains("no window shows just one of them. Pass --receiver hook"))
        #expect(pantry.refusal(AddRequest(candidateID: markID, effect: .write, ergonPath: pantry.ergon.path, receiver: "hook", context: "selection"))
            .contains("still pinned to the record your hook returned"))
    }

    @Test func theRecordWriteIsPinnedToTheRecordTheHookReturned() throws {
        let pantry = try Pantry()
        defer { pantry.cleanUp() }
        let code = try pantry.addAll()
        #expect(code.contains("@MainActor static func receiverItem() -> Item?"))
        #expect(code.contains("No Item is selected in Pantry. Select one first."))
        // Pinned to the object, with undo named after the action.
        #expect(code.contains(".registersUndo(as: \"Mark Bought\")"))
        #expect(code.contains(".pinnedToReceiver"))
        // The list write is pinned to the model's selection and has a read next to it.
        #expect(code.contains(".registersUndo(as: \"Delete Selected Items\")"))
        #expect(code.contains("DynamicTool.liveContext(") && code.contains("\"deleteSelectedItemsContext\", description:"))
    }
}

/// Builds the fixture against this checkout's ErgonMCP and runs its self-test against an in-memory
/// SwiftData store and an invisible off-screen window. Runs only with ERGON_LIVE_BUILD_TESTS=1.
@Suite("Pantry fixture builds and passes its self-test", .enabled(if: ProcessInfo.processInfo.environment["ERGON_LIVE_BUILD_TESTS"] == "1"))
struct LiveStoreFixtureBuildTests {
    @Test func generatedToolsRunOnTheStore() throws {
        let pantry = try Pantry(realErgon: true)
        defer { pantry.cleanUp() }
        _ = try pantry.addAll()
        let build = try runWithDeadline("/usr/bin/swift", ["build", "--package-path", pantry.root.path], timeout: 1200)
        #expect(build.status == 0, "\(build.output.suffix(4000))")
        // The catalog entry and the receipts of this launch go to this run's own folder.
        let test = try runWithDeadline(pantry.root.appendingPathComponent(".build/debug/Pantry").path, ["--self-test"], timeout: 120, environment: [
            "ERGON_CATALOG_DIR": pantry.base.appendingPathComponent("catalog").path,
            "ERGON_RECEIPTS_DIR": pantry.base.appendingPathComponent("receipts").path,
        ])
        #expect(FileManager.default.fileExists(atPath: pantry.base.appendingPathComponent("catalog/apps/pantry.json").path), "the launch should register in the isolated catalog")
        #expect(test.status == 0 && test.output.contains("self-test passed"), "\(test.output.suffix(4000))")
        #expect(!test.output.contains("FAIL"))
        #expect(test.output.split(separator: "\n").filter { $0.hasPrefix("ok ") }.count == 19, "\(test.output)")
    }
}
