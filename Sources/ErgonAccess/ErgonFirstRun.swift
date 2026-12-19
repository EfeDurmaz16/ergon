#if os(macOS)
import ErgonCore
import SwiftUI

/// Whether the person using the app has been told, once, that AI apps can work with it.
public enum ErgonFirstRun {
    static func key(_ name: String) -> String { "dev.ergon.firstRunSeen." + name }

    /// True until `markSeen` was called for this app name.
    public static func shouldShow(name: String, defaults: UserDefaults = .standard) -> Bool {
        !defaults.bool(forKey: key(name))
    }

    /// Records that the explainer was shown and closed, so it is not due again.
    public static func markSeen(name: String, defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: key(name))
    }

    /// Shows the explainer again next time, for a "Show this again" item in your Help menu.
    public static func reset(name: String, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key(name))
    }

    /// What the explainer says: three short points, each a heading and one or two sentences.
    /// Kept apart from the view so it can be read and tested as text.
    public static func points(name: String, reads: Int, writes: Int) -> [(title: String, detail: String)] {
        let shared = reads + writes
        let can =
            writes == 0
            ? L("Actions %1$@ shares: %2$lld. They only read. Nothing here can change your data.", name, shared)
            : L("Actions %1$@ shares: %2$lld. Reading does not ask. Anything that changes your data asks you first, here in %1$@, and nothing changes unless you approve.", name, shared)
        return [
            (
                L("What this means"),
                L("AI apps on this Mac can ask %1$@ to do things for you. Nothing is connected yet: an AI app can reach %1$@ only after you add it.", name)
            ),
            (L("What they can do"), can),
            (
                L("Where to change it"),
                L("Settings shows which AI apps have %@ and what they asked for. One switch there turns all of it off.", name)
            ),
        ]
    }
}

/// A short explainer to show once: what AI access means in this app, what happens only with
/// the user's approval, and where to change it.
///
///     ContentView()
///         .ergonFirstRun(name: "Timesheet", reads: ErgonActions.reads, writes: ErgonActions.writes)
///
/// Or place `ErgonFirstRunView` yourself, for example in an AppKit sheet, and call
/// `ErgonFirstRun.markSeen` when it closes.
public struct ErgonFirstRunView: View {
    private let name: String
    private let points: [(title: String, detail: String)]
    private let openSettings: (() -> Void)?
    private let done: () -> Void

    /// - Parameters:
    ///   - openSettings: Opens your settings window. The button is left out when nil.
    ///   - done: Called when the person closes the explainer with either button.
    public init(
        name: String, reads: Set<String>, writes: Set<String> = [], openSettings: (() -> Void)? = nil, done: @escaping () -> Void
    ) {
        self.name = name
        self.points = ErgonFirstRun.points(name: name, reads: reads.count, writes: writes.count)
        self.openSettings = openSettings
        self.done = done
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(L("AI apps can work with %@", name))
                .font(.title2.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            ForEach(points.indices, id: \.self) { index in
                VStack(alignment: .leading, spacing: 4) {
                    Text(points[index].title).font(.headline).fixedSize(horizontal: false, vertical: true)
                    Text(points[index].detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
            HStack {
                if let openSettings {
                    Button(L("Open Settings…")) {
                        done()
                        openSettings()
                    }
                }
                Spacer()
                Button(L("OK")) { done() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 440)
        // Escape closes it too. Nothing is lost by closing: the explainer only informs.
        .onExitCommand(perform: done)
    }
}

extension View {
    /// Shows `ErgonFirstRunView` in a sheet the first time this view appears for the app name,
    /// and never again once it was closed.
    public func ergonFirstRun(
        name: String, reads: Set<String>, writes: Set<String> = [], defaults: UserDefaults = .standard,
        openSettings: (() -> Void)? = nil
    ) -> some View {
        modifier(FirstRunSheet(name: name, reads: reads, writes: writes, defaults: defaults, openSettings: openSettings))
    }
}

private struct FirstRunSheet: ViewModifier {
    let name: String
    let reads: Set<String>
    let writes: Set<String>
    // UserDefaults is thread safe; it is not marked Sendable.
    nonisolated(unsafe) let defaults: UserDefaults
    let openSettings: (() -> Void)?
    @State private var showing = false

    func body(content: Content) -> some View {
        content
            .onAppear { showing = ErgonFirstRun.shouldShow(name: name, defaults: defaults) }
            .sheet(isPresented: $showing, onDismiss: { ErgonFirstRun.markSeen(name: name, defaults: defaults) }) {
                ErgonFirstRunView(name: name, reads: reads, writes: writes, openSettings: openSettings) { showing = false }
            }
    }
}
#endif
