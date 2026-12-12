import ErgonTools
import Foundation
import Testing

@testable import Ergon

/// A non-nil backend enables the second local question in Router.classify.
private struct UnreachableBackend: ModelBackend {
    func respond(
        to intent: String, instructions: String, tools: [BackendTool],
        invoke: @escaping ToolInvocation
    ) async throws -> String {
        Issue.record("Classification must never ask the backend to respond")
        throw TestError.boom
    }
}

private struct RoutingMetrics {
    var skipped = 0
    var errors = 0
    var singles = 0
    var correctDomain = 0
    var unnecessary = 0
    var missed = 0
    private var latencies: [Duration] = []

    var measured: Int { latencies.count }
    var multi: Int { measured - singles }
    var total: Int { measured + skipped + errors }

    mutating func record(_ route: Router.Routing, expected: [String], elapsed: Duration) {
        latencies.append(elapsed)
        if expected.count == 1 {
            singles += 1
            if route.domain == expected[0] { correctDomain += 1 }
            if route.needsMoreThanOneDomain { unnecessary += 1 }
        } else if !route.needsMoreThanOneDomain {
            missed += 1
        }
    }

    // Nearest rank, including the first successful classification.
    var p95: Duration? {
        guard measured > 0 else { return nil }
        return latencies.sorted()[(95 * measured - 1) / 100]
    }

    var summary: String {
        func ratio(_ hits: Int, _ count: Int) -> String {
            count == 0 ? "N/A" : "\(hits)/\(count)"
        }
        let ms = p95.map { String(format: "%.1f", $0 / .milliseconds(1)) } ?? "N/A"
        return "total=\(total) skipped=\(skipped) errors=\(errors) measured=\(measured) "
            + "singleDomain=\(ratio(correctDomain, singles)) unnecessaryMulti=\(ratio(unnecessary, singles)) "
            + "missedMulti=\(ratio(missed, multi)) p95_ms=\(ms)"
    }
}

struct RoutingBenchmarkTests {
    private let pairs = RoutingScenario.pairs
    private let menu = ["calendar", "reminders", "maps", "weather", "contacts", "notes", "github"]

    @Test func pairedLabelsMatchTheCatalog() {
        #expect(pairs.count == 50)
        let prompts = pairs.flatMap { [$0.tr, $0.en] }.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        #expect(!prompts.contains(""))
        #expect(Set(prompts).count == 100)
        #expect(ErgonToolkit.allToolsets().map(\.name).filter(menu.contains) == menu)
        for name in menu {
            #expect(pairs.filter { $0.domains == [name] }.count == 5)
        }
        for pair in pairs {
            #expect((1...2).contains(pair.domains.count))
            #expect(Set(pair.domains).count == pair.domains.count)
            #expect(pair.domains.allSatisfy(menu.contains))
        }
    }

    @Test func domainAndScopeHaveIndependentDenominators() {
        var stats = RoutingMetrics()
        stats.skipped = 2
        stats.errors = 1
        #expect(stats.p95 == nil)
        #expect(stats.summary.contains("singleDomain=N/A unnecessaryMulti=N/A missedMulti=N/A p95_ms=N/A"))
        for i in (1...20).reversed() {
            let route = Router.Routing(domain: i == 1 ? "general" : "notes", needsMoreThanOneDomain: i > 1)
            stats.record(route, expected: i <= 2 ? ["notes"] : ["notes", "maps"], elapsed: .milliseconds(i))
        }
        #expect(stats.total == 23)
        #expect(stats.measured == 20)
        #expect(stats.singles == 2 && stats.correctDomain == 1 && stats.unnecessary == 1)
        #expect(stats.multi == 18 && stats.missed == 0)
        #expect(stats.p95 == .milliseconds(19))
        stats.record(
            .init(domain: "notes", needsMoreThanOneDomain: false),
            expected: ["notes", "maps"], elapsed: .milliseconds(100))
        #expect(stats.missed == 1 && stats.multi == 19)
        #expect(stats.p95 == .milliseconds(20))
    }

    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ERGON_ROUTING_BENCHMARK"] == "1"))
    func localRoutingBaseline() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "ergon-bench-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let availability = Ergon.availability
        let sets = ErgonToolkit.allToolsets().filter { menu.contains($0.name) }
        let names = sets.map(\.name)
        print("Ergon \(availability) menu=\(names) \(ProcessInfo.processInfo.operatingSystemVersionString)")
        let router =
            availability == .ready
            ? try Router(toolsets: sets, receiptsDirectory: directory, backend: UnreachableBackend())
            : nil
        let locales = ["tr_TR", "en_US"]
        let supported = locales.map { router != nil && Ergon.supports(Locale(identifier: $0)) }
        var scores = [RoutingMetrics(), RoutingMetrics()]

        for (index, pair) in pairs.enumerated() {
            // Alternate which translation goes first. No warmup or retries.
            for i in [index % 2, 1 - index % 2] {
                let id = "\(locales[i]) #\(index + 1)"
                guard let router, supported[i], pair.domains.allSatisfy(names.contains) else {
                    scores[i].skipped += 1
                    continue
                }
                let prompt = i == 0 ? pair.tr : pair.en
                let start = ContinuousClock.now
                do {
                    let route = try await router.classify(prompt)
                    let elapsed = start.duration(to: .now)
                    scores[i].record(route, expected: pair.domains, elapsed: elapsed)
                    print(
                        "\(id) expected=\(pair.domains) domain=\(route.domain) multi=\(route.needsMoreThanOneDomain) \(elapsed)"
                    )
                } catch {
                    scores[i].errors += 1
                    print("\(id) error=\(error)")
                }
            }
        }
        for i in locales.indices {
            print("\(locales[i]) eligible=\(supported[i]) \(scores[i].summary)")
            #expect(scores[i].total == pairs.count)
        }
    }
}
