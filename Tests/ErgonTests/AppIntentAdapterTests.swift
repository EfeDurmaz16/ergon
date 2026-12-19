import AppIntents
import Ergon
import Foundation
import Testing

@MainActor
struct AppIntentAdapterTests {
    @available(macOS 26.0, iOS 26.1, *)
    private struct WordCount: AppIntent {
        static let title: LocalizedStringResource = "Count Words"
        @Parameter(title: "Text") var text: String
        func perform() async throws -> some IntentResult & ReturnsValue<Int> {
            .result(value: text.split(whereSeparator: \.isWhitespace).count)
        }
    }

    @available(macOS 26.0, iOS 26.1, *)
    private struct Ping: AppIntent {
        static let title: LocalizedStringResource = "Ping"
        func perform() async throws -> some IntentResult & ReturnsValue<String> { .result(value: "pong") }
    }

    @available(macOS 26.0, iOS 26.1, *)
    private struct Protected: AppIntent {
        static let title: LocalizedStringResource = "Protected"
        static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
        func perform() async throws -> some IntentResult & ReturnsValue<String> { .result(value: "private") }
    }

    @available(macOS 26.0, iOS 26.1, *)
    private struct Interactive: AppIntent {
        static let title: LocalizedStringResource = "Show UI"
        static let supportedModes: IntentModes = .foreground
        func perform() async throws -> some IntentResult & ReturnsValue<String> { .result(value: "foreground") }
    }

    @available(macOS 26.0, iOS 26.1, *)
    @Test func refusesIntentsThatNeedSystemChecksOrUI() {
        #expect(throws: ErgonError.self) {
            try AppIntentAdapter.read(Protected.self, name: "private", description: "Auth", authorize: { true })
        }
        #expect(throws: ErgonError.self) {
            try AppIntentAdapter.read(Interactive.self, name: "show", description: "UI", authorize: { true })
        }
    }

    @available(macOS 26.0, iOS 26.1, *)
    @Test func resolvesTypedReadsAndRejectsUnauthorizedInputBeforeBinding() async throws {
        let log = temporaryLogURL()
        defer { try? FileManager.default.removeItem(at: log.deletingLastPathComponent()) }
        let words = try AppIntentAdapter.read(
            WordCount.self, name: "countWords", description: "Count words.", argument: "text",
            authorize: { (input: String) in input != "blocked" },
            bind: { intent, text in
                #expect(text != "blocked")
                intent.text = text
            })
        let ping = try AppIntentAdapter.read(Ping.self, name: "ping", description: "Ping", authorize: { true })
        let tools = Toolset(name: "demo", description: "Demo", dynamicTools: [words, ping])
        let engine = try Ergon.localWorkflow(
            toolsets: [tools], allowing: ["countWords", "ping"], receiptsURL: log)
        #expect(try await engine.invokeTool(named: "ping", argumentsJSON: "{}") == "pong")
        #expect(try await engine.invokeTool(named: "countWords", argumentsJSON: #"{"text":"iki kelime"}"#) == "2")
        await #expect(throws: ErgonError.self) {
            try await engine.invokeTool(named: "countWords", argumentsJSON: #"{"text":"blocked"}"#)
        }
        #expect(try await engine.invokeTool(named: "countWords", argumentsJSON: #"{"text":"bir"}"#) == "1")
    }

    @available(macOS 26.0, iOS 26.1, *)
    private actor Store {
        var values: [String] = []
        func save(_ value: String) { values.append(value) }
    }

    @available(macOS 26.0, iOS 26.1, *)
    private struct Save: AppIntent {
        static let title: LocalizedStringResource = "Save"
        @Parameter(title: "Value") var value: String
        var store: Store?
        struct Message: ReturnsValue {
            let value: String?
        }
        func perform() async throws -> Message {
            await store?.save(value)
            return Message(value: value == "silent" ? nil : "saved")
        }
    }

    @available(macOS 26.0, iOS 26.1, *)
    @Test func approvalAndCurrentHostAuthorizationAreBothRequired() async throws {
        let log = temporaryLogURL()
        defer { try? FileManager.default.removeItem(at: log.deletingLastPathComponent()) }
        let store = Store()
        let tool = try AppIntentAdapter.approvalRequired(
            Save.self, name: "save", description: "Save a value.", argument: "value",
            preview: { ActionPreview(title: "Save", detail: $0) }, authorize: { $0 != "blocked" },
            bind: { intent, input in
                intent.store = store
                intent.value = input
            })
        let engine = try Ergon(tools: [], dynamicTools: [tool], receiptsURL: log)
        for value in ["decline", "blocked", "allow"] {
            _ = try await engine.invokeTool(named: "save", argumentsJSON: #"{"value":"\#(value)"}"#)
            let pending = try #require(engine.pendingApprovals.first)
            #expect(pending.preview.detail == value)
            #expect(await store.values.isEmpty)
            if value == "decline" {
                try await engine.deny(pending.id)
            } else {
                let receipt = try await engine.approve(pending.id)
                if value == "allow" {
                    #expect(receipt.outcome == .success("saved"))
                } else if case .failure = receipt.outcome {
                    #expect(await store.values.isEmpty)
                } else {
                    Issue.record("Authorization failure did not block the action.")
                }
            }
        }
        for _ in 0..<2 {
            _ = try await engine.invokeTool(named: "save", argumentsJSON: #"{"value":"silent"}"#)
            let pending = try #require(engine.pendingApprovals.first)
            let receipt = try await engine.approve(pending.id)
            #expect(receipt.outcome == .success("Intent completed without a result."))
        }
        #expect(await store.values == ["allow", "silent"])
    }
}
