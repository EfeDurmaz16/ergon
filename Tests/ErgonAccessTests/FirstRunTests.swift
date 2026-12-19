import ErgonCore
import Foundation
import Testing

@testable import ErgonAccess

@Suite @MainActor struct FirstRunTests {
    @Test func theExplainerIsDueOnceForEachApp() throws {
        let suite = "ergon-first-run-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(ErgonFirstRun.shouldShow(name: "Timesheet", defaults: defaults))
        ErgonFirstRun.markSeen(name: "Timesheet", defaults: defaults)
        #expect(!ErgonFirstRun.shouldShow(name: "Timesheet", defaults: defaults))
        // Another app that shares the defaults, such as a helper, still gets its own.
        #expect(ErgonFirstRun.shouldShow(name: "Notebook", defaults: defaults))
        ErgonFirstRun.reset(name: "Timesheet", defaults: defaults)
        #expect(ErgonFirstRun.shouldShow(name: "Timesheet", defaults: defaults))
    }

    @Test func itSaysOnlyWhatIsTrueForTheApp() {
        let withWrites = ErgonFirstRun.points(name: "Timesheet", reads: 2, writes: 1)
        #expect(withWrites.map(\.title) == ["What this means", "What they can do", "Where to change it"])
        #expect(withWrites[0].detail.contains("Nothing is connected yet"))
        #expect(withWrites[1].detail.hasPrefix("Actions Timesheet shares: 3.") && withWrites[1].detail.contains("nothing changes unless you approve"))
        // An app that shares no write does not talk about approving changes.
        let readOnly = ErgonFirstRun.points(name: "Timesheet", reads: 2, writes: 0)[1].detail
        #expect(readOnly == "Actions Timesheet shares: 2. They only read. Nothing here can change your data.")
        ErgonLocalization.$scoped.withValue("tr") {
            #expect(ErgonFirstRun.points(name: "Timesheet", reads: 2, writes: 0)[2].title == "Nereden değiştirilir")
        }
    }

    @Test func itDrawsOffScreen() throws {
        let view = ErgonFirstRunView(name: "Timesheet", reads: ["a", "b"], writes: ["c"], openSettings: {}) {}
        let png = try #require(PaneSnapshot.png(view))
        #expect(png.count > 10_000)
        if let folder = ProcessInfo.processInfo.environment["ERGON_DOC_IMAGES"] {
            try png.write(to: URL(filePath: folder).appending(path: "first-run.png"))
        }
        if let folder = ProcessInfo.processInfo.environment["ERGON_ACCESS_SNAPSHOT"] {
            try ErgonLocalization.$scoped.withValue("tr") {
                try PaneSnapshot.png(ErgonFirstRunView(name: "Timesheet", reads: ["a", "b"], writes: ["c"], openSettings: {}) {})?
                    .write(to: URL(filePath: folder).appending(path: "first-run-tr.png"))
            }
            try ErgonLocalization.$scoped.withValue("tr") {
                try PaneSnapshot.png(ErgonAccessUnavailableView(name: "Timesheet", writes: true), appearance: .accessibilityHighContrastAqua)?
                    .write(to: URL(filePath: folder).appending(path: "access-macos13-tr.png"))
            }
        }
    }

    /// What an app that also runs on macOS 13 shows there in place of the pane.
    @Test func belowMacOS14ThePaneSaysWhatIsMissingAndWhatStillHolds() throws {
        let withWrites = ErgonAccessUnavailableView.lines(name: "Timesheet", writes: true)
        #expect(withWrites[0] == "The switches and the history for AI apps need macOS 14 or later.")
        #expect(withWrites[1].hasSuffix("Anything that changes your data still asks you first, here in Timesheet."))
        #expect(ErgonAccessUnavailableView.lines(name: "Timesheet", writes: false)[1].hasSuffix("It can only read."))
        let png = try #require(PaneSnapshot.png(ErgonAccessUnavailableView(name: "Timesheet", writes: true)))
        #expect(png.count > 5_000)
        if let folder = ProcessInfo.processInfo.environment["ERGON_DOC_IMAGES"] {
            try png.write(to: URL(filePath: folder).appending(path: "access-macos13.png"))
        }
    }
}
