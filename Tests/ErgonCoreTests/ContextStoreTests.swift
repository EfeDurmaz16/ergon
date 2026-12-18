#if canImport(CoreData)
import CoreData
import ErgonMCP
import Foundation
import Testing

// A stored record as the receiver of a write: a Core Data object here, and a SwiftData model takes
// the same path (Fixtures/Live/Pantry runs that one in a built app).

@MainActor
struct ContextStoreTests {
    /// An in-memory store with one entity, `Item(name)`.
    private func store(undo: Bool) throws -> NSManagedObjectContext {
        let name = NSAttributeDescription()
        name.name = "name"
        name.attributeType = .stringAttributeType
        name.isOptional = true
        let entity = NSEntityDescription()
        entity.name = "Item"
        entity.managedObjectClassName = NSStringFromClass(NSManagedObject.self)
        entity.properties = [name]
        let model = NSManagedObjectModel()
        model.entities = [entity]
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        try coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil)
        let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        context.undoManager = undo ? UndoManager() : nil
        return context
    }

    private func item(_ name: String, in context: NSManagedObjectContext) -> NSManagedObject {
        let item = NSEntityDescription.insertNewObject(forEntityName: "Item", into: context)
        item.setValue(name, forKey: "name")
        return item
    }

    @Test func anotherRecordIsSomethingElseNotAnotherDocument() throws {
        let context = try store(undo: false)
        let (bread, coffee) = (item("Bread", in: context), item("Coffee", in: context))
        let pinned = try #require(ErgonContextToken.receiver(bread))
        let change = ErgonContextChanged.between(pinned, and: ErgonContextToken.receiver(coffee))
        #expect(change?.cause == .object)
        #expect(change?.description.contains("document") == false)
        #expect(ErgonContextChanged.between(pinned, and: ErgonContextToken.receiver(bread)) == nil)
    }

    @Test func aRecordIsUndoneThroughItsContextAndOnlyWhenTheContextHasAnUndoManager() throws {
        let with = try store(undo: true)
        #expect(ErgonUndoStep.undoManager(for: item("Bread", in: with)) === with.undoManager)
        let without = try store(undo: false)
        #expect(ErgonUndoStep.undoManager(for: item("Bread", in: without)) == nil)
        #expect(ErgonUndoStep.note(for: item("Coffee", in: without), tool: "rename", actionName: "Rename") == "This cannot be undone.")
    }

    /// The selected record, which a click on another row changes.
    private final class Selection: @unchecked Sendable {
        var record: NSManagedObject?
    }

    @Test func anotherRowSelectedWhileAskingLeavesBothRecordsAlone() async throws {
        let context = try store(undo: false)
        let (bread, coffee) = (item("Bread", in: context), item("Coffee", in: context))
        let selection = Selection()
        selection.record = bread
        let tool = DynamicTool.approvalRequired(
            "rename", description: "Rename the selected item", inputs: [],
            preview: { _ in ActionPreview(title: "Rename", detail: "") },
            run: { @MainActor _ -> String in
                guard let record = selection.record else { throw InputRejected("none") }
                try ErgonPinnedContext.verify()
                record.setValue("renamed", forKey: "name")
                return "renamed"
            }
        ).pinnedToReceiver { selection.record }
        let server = try MCPServer(
            actions: [tool], exposing: [], allowingWrites: ["rename"],
            receiptsURL: URL.temporaryDirectory.appending(path: "ergon-store-\(UUID()).jsonl")
        ) { _ in
            await MainActor.run { selection.record = coffee }
            return true
        }
        _ = await server.handle(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#)
        _ = await server.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        let line = try #require(await server.handle(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"rename","arguments":{}}}"#))
        #expect(line.contains("context_changed") && line.contains("something else than what it was approved for"))
        #expect(bread.value(forKey: "name") as? String == "Bread" && coffee.value(forKey: "name") as? String == "Coffee")
    }
}
#endif
