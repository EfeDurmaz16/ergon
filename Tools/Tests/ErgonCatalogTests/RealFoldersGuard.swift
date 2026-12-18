import Foundation
import Testing

/// Fails a test that changes the developer's own Ergon folders: anything in the real catalog,
/// `~/Library/Application Support/Ergon/Catalog`, or a new `<app>/Ergon` receipts folder under
/// `~/Library/Application Support`. Tests use temporary folders, and set `ERGON_CATALOG_DIR`,
/// `ERGON_RECEIPTS_DIR` and `ERGON_CATALOG_REGISTER=0` for any app or `ergon` they start.
///
/// The check compares the folders before and after each test, so an Ergon app the developer runs
/// at the same moment could trip it; rerun before you suspect the test.
struct RealFoldersUntouched: SuiteTrait, TestTrait, TestScoping {
    var isRecursive: Bool { true }

    static var support: URL {
        URL(filePath: NSHomeDirectory()).appending(path: "Library/Application Support", directoryHint: .isDirectory)
    }

    struct Snapshot: Equatable {
        var catalog: [String] = []
        var receiptFolders: Set<String> = []
    }

    static func snapshot() -> Snapshot {
        let manager = FileManager.default
        var shot = Snapshot()
        let catalog = support.appending(path: "Ergon/Catalog").path
        if let walker = manager.enumerator(atPath: catalog) {
            while let item = walker.nextObject() as? String {
                let attributes = (try? manager.attributesOfItem(atPath: catalog + "/" + item)) ?? [:]
                let size = (attributes[.size] as? NSNumber)?.int64Value ?? -1
                let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? -1
                shot.catalog.append("\(item) \(size) \(modified)")
            }
        }
        shot.catalog.sort()
        for name in (try? manager.contentsOfDirectory(atPath: support.path)) ?? []
        where manager.fileExists(atPath: support.path + "/" + name + "/Ergon") {
            shot.receiptFolders.insert(name)
        }
        return shot
    }

    func provideScope(
        for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void
    ) async throws {
        let before = Self.snapshot()
        try await function()
        let after = Self.snapshot()
        if before.catalog != after.catalog {
            Issue.record("The test changed the real catalog folder: \(Set(after.catalog).symmetricDifference(before.catalog).sorted())")
        }
        let created = after.receiptFolders.subtracting(before.receiptFolders)
        if !created.isEmpty {
            Issue.record("The test created real receipts folders: \(created.sorted().map { "\($0)/Ergon" })")
        }
    }
}

extension Trait where Self == RealFoldersUntouched {
    /// See `RealFoldersUntouched`.
    static var realFoldersUntouched: Self { Self() }
}
