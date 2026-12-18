import AppIntents
import Foundation
import Testing

@testable import ErgonCore

@Suite("Thrown errors", .serialized)
struct ToolFailureTests {
    enum Plain: Error { case projectNotFound, invalidURL, quota(limit: Int), denied }
    enum Spoken: LocalizedError {
        case locked(String)
        case silent
        var errorDescription: String? {
            switch self {
            case .locked(let name): return "The timesheet \(name) is locked.\nUnlock it in Settings."
            case .silent: return nil
            }
        }
    }
    struct Opaque: Error { let secret = "/Users/me/private.db" }
    struct SpokenStruct: LocalizedError { var errorDescription: String? { "Sign in first." } }
    enum Described: Error, CustomStringConvertible {
        case broken
        var description: String { "disk at /Users/me is broken" }
    }
    struct IntentSaid: Error, CustomLocalizedStringResourceConvertible {
        var localizedStringResource: LocalizedStringResource { "No note is selected." }
    }

    private func failure(_ error: any Error) -> ToolFailure? { ToolFailure.report(error) as? ToolFailure }

    @Test func anEnumCaseBecomesTheCode() {
        #expect(failure(Plain.projectNotFound) == ToolFailure(code: "project_not_found", reason: "The tool failed: project not found."))
        #expect(failure(Plain.invalidURL)?.code == "invalid_url")
        // The payload is never sent.
        #expect(failure(Plain.quota(limit: 9)) == ToolFailure(code: "quota", reason: "The tool failed: quota."))
        // A case named like one of the runtime's own codes cannot pass for it.
        #expect(failure(Plain.denied) == ToolFailure(code: "app_denied", reason: "The tool failed: denied."))
    }

    @Test func aSentenceWrittenForPeopleIsKept() {
        #expect(failure(Spoken.locked("Acme")) == ToolFailure(code: "locked", reason: "The timesheet Acme is locked."))
        #expect(failure(SpokenStruct()) == ToolFailure(code: "tool_failed", reason: "Sign in first."))
        #expect(failure(IntentSaid()) == ToolFailure(code: "tool_failed", reason: "No note is selected."))
        // No sentence: the case name still gives a code.
        #expect(failure(Spoken.silent) == ToolFailure(code: "silent", reason: "The tool failed: silent."))
    }

    /// One switch per app keeps its own sentences in the app. Codes still go out.
    @Test func theSwitchKeepsTheAppsSentencesIn() {
        ToolFailure.sendsErrorDescriptions = false
        defer { ToolFailure.sendsErrorDescriptions = true }
        #expect(failure(Spoken.locked("Acme")) == ToolFailure(code: "locked", reason: "The tool failed: locked."))
        #expect(ToolFailure.report(SpokenStruct()) is SpokenStruct)
        #expect(ToolFailure.report(IntentSaid()) is IntentSaid)
        #expect(failure(CocoaError(.fileNoSuchFile))?.reason == "The file does not exist.")
    }

    @Test func systemErrorsGetAFixedSentenceWithoutThePath() {
        let missing = CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: "/Users/me/private.db"])
        #expect(failure(missing) == ToolFailure(code: "file_not_found", reason: "The file does not exist."))
        #expect(failure(CocoaError(.fileWriteNoPermission))?.code == "permission_denied")
        #expect(failure(URLError(.notConnectedToInternet)) == ToolFailure(code: "offline", reason: "The Mac is not connected to the internet."))
        #expect(failure(URLError(.timedOut))?.code == "timeout")
        // The same error as Foundation throws it.
        do {
            _ = try String(contentsOf: URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)/x.txt"), encoding: .utf8)
        } catch {
            #expect(failure(error)?.code == "file_not_found")
        }
    }

    @Test func anythingElseStaysHidden() {
        #expect(ToolFailure.report(Opaque()) is Opaque)
        // A printed description is not a case name, and may hold private text.
        #expect(ToolFailure.report(Described.broken) is Described)
        #expect(ToolFailure.report(NSError(domain: "com.example", code: 7, userInfo: [NSLocalizedDescriptionKey: "secret"])) is NSError)
        #expect(ToolFailure.report(CocoaError(.coderInvalidValue)) is CocoaError)
    }

    @Test func refusalsAndRuntimeErrorsPassThrough() {
        #expect(ToolFailure.report(InputRejected("Pick a project.")) as? InputRejected == InputRejected("Pick a project."))
        #expect(ToolFailure.report(CancellationError()) is CancellationError)
        #expect(ToolFailure.report(ErgonError.generation("x")) is ErgonError)
    }

    /// Every code is one the server sends as written, and none is a code the runtime owns.
    @Test func codesAreWellFormed() {
        for error in [Plain.projectNotFound, Plain.invalidURL, Plain.denied, Spoken.locked("a"), CocoaError(.fileNoSuchFile), URLError(.timedOut)] as [any Error] {
            let made = failure(error)
            #expect(made != nil)
            #expect(made.map { $0.safeCode == $0.code } == true)
            #expect(made.map { !ToolFailure.reserved.contains($0.code) } == true)
        }
        #expect(ToolFailure.snakeCase("HTTPServerDown2Times") == "http_server_down2_times")
    }
}
