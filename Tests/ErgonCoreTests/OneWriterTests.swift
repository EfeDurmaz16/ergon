import Foundation
import Testing

@testable import ErgonCore

@Suite("One writer per receipt log")
struct OneWriterTests {
    /// The store wrote at its own offset, so a second writer of the same file wrote over the
    /// first one's lines and the next open found a broken chain. One process was already held to
    /// one store per path. A hard link is the same file under another path, which is how a second
    /// process looks from here: it must be refused too.
    @Test func aSecondWriterOfTheSameFileIsRefused() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "ergon-one-writer-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = directory.appending(path: "receipts.jsonl")
        let first = try ReceiptStore(url: log)
        let other = directory.appending(path: "other.jsonl")
        try FileManager.default.linkItem(at: log, to: other)
        #expect(throws: ErgonError.self) { _ = try ReceiptStore(url: other) }
        _ = first
    }

    @Test func theLogOpensAgainOnceItsWriterIsGone() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "ergon-one-writer-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = directory.appending(path: "receipts.jsonl")
        do { _ = try ReceiptStore(url: log) }
        _ = try ReceiptStore(url: log)
    }
}
