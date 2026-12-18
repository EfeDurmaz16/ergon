import Foundation
import Testing

@testable import ErgonScan

/// Classes the running app keeps one of are never offered a receiver that creates another.
@Suite("Receivers the app owns")
struct OwnedReceiverTests {
    static let source = """
        import AppKit

        class AppDelegate: NSObject, NSApplicationDelegate {
            var paused = false
            func pauseState() -> Bool { paused }
        }

        final class PlayerCore {
            static func newPlayer() -> PlayerCore { PlayerCore() }
            func isPlaying() -> Bool { false }
        }

        final class SyncManager {
            func pending() -> Int { 0 }
        }

        final class Indexer {
            init() { try? FileManager.default.createDirectory(atPath: "/tmp/index", withIntermediateDirectories: true) }
            func size() -> Int { 0 }
        }

        final class SessionManager {
            static let shared = SessionManager()
            func count() -> Int { 0 }
        }

        final class Tally {
            var total = 0
            func value() -> Int { total }
        }

        struct Converter {
            func double(_ value: Int) -> Int { value * 2 }
        }
        """

    static let report = ErgonScanner.scan(sources: [SourceFile(path: "Sources/App/App.swift", text: source)])

    static func candidate(_ name: String) throws -> Candidate {
        try #require(report.candidates.first { $0.qualifiedName == name }, "\(name) is not a candidate")
    }

    @Test func theAppDelegateIsNotCreatedAgain() throws {
        let state = try Self.candidate("AppDelegate.pauseState")
        #expect(state.binding.status == .notBindable)
        let issue = try #require(state.binding.issues.first)
        #expect(issue.code == .needsReceiver)
        #expect(issue.message == "instance member needs the app's own AppDelegate: it is the app's delegate, so a tool call must not create another one")
        #expect(issue.suggestion == """
            extension AppDelegate {
                @MainActor static func pauseStateForTools() -> Bool? {
                    return (NSApp.delegate as? AppDelegate)?.pauseState()
                }
            }
            """)
    }

    @Test func aFactoryThatMakesANewOneIsNotAReceiver() throws {
        let playing = try Self.candidate("PlayerCore.isPlaying")
        #expect(playing.binding.receiver.strategies.isEmpty)
        #expect(playing.binding.issues.first?.message.contains("a core is normally one object the app keeps") == true)
        #expect(playing.binding.issues.first?.suggestion?.contains("let instance: PlayerCore = <#the PlayerCore the app keeps#>") == true)
    }

    @Test func managersAndInitsThatDoWorkAreNotCreated() throws {
        #expect(try Self.candidate("SyncManager.pending").binding.status == .notBindable)
        let size = try Self.candidate("Indexer.size")
        #expect(size.binding.issues.first?.message.contains("its init() does work (fileSystemWrite: FileManager.default.createDirectory)") == true)
    }

    @Test func aSharedInstanceIsStillTheReceiver() throws {
        let count = try Self.candidate("SessionManager.count")
        #expect(count.binding.status == .bindable)
        #expect(count.binding.receiver.strategies == [.sharedInstance])
    }

    @Test func plainClassesAndValuesKeepTheirInit() throws {
        #expect(try Self.candidate("Tally.value").binding.receiver.strategies.contains(.defaultInit))
        #expect(try Self.candidate("Converter.double").binding.status == .bindable)
    }
}
