import SwiftUI

/// A model-authored answer. Suggestions are untrusted draft text. Let the
/// user review the full prompt before passing it to a model or tool.
@available(macOS 26.0, iOS 26.1, *)
public struct ErgonScreenView: View {
    let screen: ErgonScreen.PartiallyGenerated
    let onSuggestion: (String) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        _ screen: ErgonScreen.PartiallyGenerated,
        onSuggestion: @escaping (String) -> Void = { _ in }
    ) {
        self.screen = screen
        self.onSuggestion = onSuggestion
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let title = screen.title, !title.isEmpty {
                Text(title)
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
            }
            if let summary = screen.summary, !summary.isEmpty {
                Text(summary)
                    .font(.body)
                    .textSelection(.enabled)
            }
            if let facts = screen.facts, !facts.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(facts.enumerated()), id: \.offset) { index, fact in
                        if index > 0 { Divider() }
                        FactRow(fact: fact)
                    }
                }
            }
            let suggestions = followUpPrompts(screen.suggestions ?? [])
            if !suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Follow up")
                        .font(.subheadline.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    ForEach(suggestions, id: \.self) { prompt in
                        Button {
                            onSuggestion(prompt)
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Text(prompt)
                                    .font(.callout)
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                                Image(systemName: "arrow.up.left")
                                    .font(.footnote)
                                    .accessibilityHidden(true)
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: screen)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// Model output can repeat a prompt, which would also duplicate the SwiftUI identity.
@available(macOS 26.0, iOS 26.1, *)
func followUpPrompts(_ suggestions: [String]) -> [String] {
    var seen = Set<String>()
    return suggestions.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty && seen.insert($0).inserted }
}

@available(macOS 26.0, iOS 26.1, *)
private struct FactRow: View {
    let fact: ErgonFact.PartiallyGenerated

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                label.fixedSize()
                Spacer(minLength: 0)
                value.fixedSize()
            }
            VStack(alignment: .leading, spacing: 4) {
                label
                value
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }

    private var label: some View {
        Text(fact.label ?? "").font(.subheadline)
    }

    private var value: some View {
        Text(fact.value ?? "")
            .font(.title3.weight(.medium))
            .monospacedDigit()
    }
}
