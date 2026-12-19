#if os(macOS)
import ErgonCore
import SwiftUI

/// The AI access pane for an app that also runs on macOS 13.
///
///     Settings {
///         ErgonAccessPane(
///             name: "Timesheet", actions: ErgonActions.all, reads: ErgonActions.reads, writes: ErgonActions.writes)
///     }
///
/// On macOS 14 and later it is `ErgonAccessView`, with the same arguments. On macOS 13 it is a
/// short note: the pane, its switches and the history are not there, and it says what the user
/// can still do. Nothing else about Ergon changes on macOS 13: reads answer, and a change still
/// asks in the app before anything is written.
public struct ErgonAccessPane: View {
    private let name: String
    private let actions: [DynamicTool]
    private let reads: Set<String>
    private let writes: Set<String>
    private let receiptsDirectory: URL?

    /// The same arguments as `ErgonAccessView.init`.
    public init(
        name: String, actions: [DynamicTool], reads: Set<String>, writes: Set<String> = [], receiptsDirectory: URL? = nil
    ) {
        (self.name, self.actions, self.reads, self.writes, self.receiptsDirectory) = (name, actions, reads, writes, receiptsDirectory)
    }

    public var body: some View {
        if #available(macOS 14, *) {
            ErgonAccessView(name: name, actions: actions, reads: reads, writes: writes, receiptsDirectory: receiptsDirectory)
        } else {
            ErgonAccessUnavailableView(name: name, writes: !writes.isEmpty)
        }
    }
}

/// What `ErgonAccessPane` shows on macOS 13: why there are no switches, and what still holds.
struct ErgonAccessUnavailableView: View {
    let name: String
    let writes: Bool

    /// The text, kept apart from the view so it can be tested on any macOS.
    static func lines(name: String, writes: Bool) -> [String] {
        [
            L("The switches and the history for AI apps need macOS 14 or later."),
            writes
                ? L("On this Mac, an AI app can reach %1$@ only if you added %1$@ to it. Anything that changes your data still asks you first, here in %1$@.", name)
                : L("On this Mac, an AI app can reach %1$@ only if you added %1$@ to it. It can only read.", name),
            L("To turn it off, remove %@ from the AI app's own settings.", name),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("AI access to %@", name)).font(.headline).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
            ForEach(Self.lines(name: name, writes: writes), id: \.self) { line in
                Text(line).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(24)
        .frame(width: 440, alignment: .leading)
    }
}
#endif
