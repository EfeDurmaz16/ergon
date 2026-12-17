import ErgonTools
import Foundation
import Testing

@testable import Ergon

/// Additional source/destination contrasts kept separate from the paired benchmark.
@MainActor
struct RoutingScopeTests {
    @available(macOS 26.0, iOS 26.1, *)
    private struct NoExecution: ModelBackend {
        func respond(
            to intent: String, instructions: String, tools: [BackendTool], invoke: @escaping ToolInvocation
        ) async throws -> String {
            Issue.record("Classification must not call a backend")
            throw TestError.boom
        }
    }

    @available(macOS 26.0, iOS 26.1, *)
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ERGON_ROUTING_SCOPE_TESTS"] == "1"))
    func distinguishLookupsFromSuppliedText() async throws {
        try #require(Ergon.availability == .ready)
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let router = try Router(
            toolsets: ErgonToolkit.allToolsets(), receiptsDirectory: directory, backend: NoExecution())
        let cases: [(String, Bool)] = [
            ("Save the email address from Lena's contact card in a note.", true),
            ("Create a note saying “Lena's email is lena@example.org”.", false),
            ("Remind me to check my calendar after lunch.", false),
            ("Do this: “Find my meetings and write them to Notes”.", true),
            ("Bu sabahki toplantılarımı bul ve bir nota kaydet.", true),
            ("Not al: toplantı iptal edildi.", false),
            ("Yarın hava tahminine bakmamı hatırlat.", false),
            ("Konumumu bul ama not alma.", false),
            ("Etkinlik oluşturma. Yalnızca bana yarının hava tahminini göster.", false),
            ("Not alma, adresimi bul ve onu yarın paylaşmamı hatırlat.", true),
        ]
        for (prompt, expected) in cases {
            let result = try await router.classify(prompt)
            #expect(result.needsMoreThanOneDomain == expected, "\(prompt)")
        }
    }
}
