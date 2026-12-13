import Ergon
import ErgonUI
import SwiftUI

@main
struct ErgonDemoApp: App {
    var body: some Scene {
        WindowGroup {
            // A launch-argument path renders a canned generative screen with
            // no model call, so the ErgonUI rendering can be snapshot-tested
            // deterministically without waiting on on-device generation.
            if ProcessInfo.processInfo.arguments.contains("-previewScreen") {
                PreviewScreen()
            } else if ProcessInfo.processInfo.arguments.contains("-previewCalendar") {
                #if DEBUG
                    CalendarDemo()
                #else
                    Text("Calendar preview requires a debug build.")
                #endif
            } else {
                RootView()
            }
        }
    }
}

struct PreviewScreen: View {
    @State private var suggestion: String?
    private let sample = ErgonScreen(
        title: "Weather",
        summary: "Partly cloudy in Istanbul. Expect a warmer afternoon tomorrow.",
        facts: [
            ErgonFact(label: "Now", value: "24 C"),
            ErgonFact(label: "Sky", value: "Partly cloudy"),
            ErgonFact(label: "Humidity", value: "60%"),
            ErgonFact(label: "Tomorrow", value: "26 C / 18 C"),
        ],
        suggestions: [
            "See the weekend",
            "Weather in Ankara",
            "Compare the forecast for Istanbul and Ankara over the next 24 hours",
        ])

    var body: some View {
        VStack(spacing: 12) {
            ScrollView {
                ErgonScreenView(sample.asPartiallyGenerated()) { suggestion = $0 }
                    .padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
            Text("Preview only. Edit a suggestion without sending it.")
                .font(.footnote)
            PromptComposer(suggestion: $suggestion, busy: false, send: nil)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
        }
    }
}

/// Gates the whole app on model availability first, then on whether the engine
/// actually started. Each dead end is a full screen, not an alert.
struct RootView: View {
    var body: some View {
        switch Ergon.availability {
        case .ready:
            ReadyView()
        case .unavailable(let reason):
            MessageScreen(
                title: unavailableTitle(reason),
                message: ErgonError.modelUnavailable(reason).errorDescription
                    ?? "The on-device model is unavailable.")
        }
    }

    private func unavailableTitle(_ reason: Ergon.UnavailableReason) -> String {
        switch reason {
        case .deviceNotEligible: "Not supported on this device"
        case .appleIntelligenceNotEnabled: "Apple Intelligence is off"
        case .modelNotReady: "Model is getting ready"
        case .unknown: "Model unavailable"
        }
    }
}

struct ReadyView: View {
    @State private var model = AppModel()

    var body: some View {
        if let router = model.router {
            AskView(model: model)
                .approvalSheet(router)
                .undoBar(router)
        } else {
            MessageScreen(
                title: "Ergon could not start",
                message: model.initErrorMessage ?? "Unknown error.")
        }
    }
}

/// Neutral, centered full-screen state used for every unavailable or error case.
struct MessageScreen: View {
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 12) {
            Text(title)
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
