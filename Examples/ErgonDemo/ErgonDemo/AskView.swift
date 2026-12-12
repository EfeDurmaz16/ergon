import Ergon
import ErgonUI
import SwiftUI

/// The single Ask screen: transcript above, one input field below. The primary
/// action and the live streaming indicator are the only things that carry the
/// accent color; everything else is weight and text hierarchy.
struct AskView: View {
    let model: AppModel

    @State private var suggestion: String?
    @State private var showReceipts = false
    @State private var showConnect = false

    private let turkishSupported = Ergon.supports(Locale(identifier: "tr"))

    private let examples = [
        "yarın 9'a diş randevusu koy, çakışma varsa haber ver",
        "set a timer for 10 minutes",
        "find coffee shops near me",
        "what is my battery level",
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                transcript
                inputArea
            }
            .navigationTitle("Ergon")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(model.isConnected ? "Connected" : "Connect") { showConnect = true }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Notes") { showReceipts = true }
                }
            }
            .sheet(isPresented: $showReceipts) {
                ReceiptsView(model: model)
            }
            .sheet(isPresented: $showConnect) {
                ConnectView(model: model)
            }
            .task {
                model.prewarm()
                await model.loadConnection()
            }
        }
    }

    private var transcript: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if !turkishSupported {
                    Text("Turkish needs iOS 26.1 or later. English works on this device.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if model.transcript.isEmpty {
                    emptyState
                } else {
                    ForEach(model.transcript) { turn in
                        turnView(turn)
                    }
                    if let screen = model.presenter.screen, model.presenter.errorText == nil {
                        ErgonScreenView(screen) { suggestion = $0 }
                            .disabled(model.isRunning)
                            .padding(16)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 14))
                            .accessibilityIdentifier("generativeScreen")
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .defaultScrollAnchor(.bottom)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(
                "Pick a question to edit or write your own. Some changes run immediately and offer Undo. Others ask for approval first."
            )
            .font(.subheadline)
            .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(examples, id: \.self) { example in
                    Button {
                        suggestion = example
                    } label: {
                        Text(example)
                            .font(.callout)
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.top, 8)
    }

    private func turnView(_ turn: AppModel.Turn) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(turn.role == .user ? "You" : "Ergon")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                if let domain = turn.domain, turn.role == .assistant {
                    Text(domain)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                }
            }
            Text(turn.text)
                .font(.body)
                .foregroundStyle(turn.role == .user ? .primary : .secondary)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var inputArea: some View {
        VStack(spacing: 8) {
            if let banner = model.banner {
                bannerView(banner)
            }
            PromptComposer(suggestion: $suggestion, busy: model.isRunning, send: model.submit)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    private func bannerView(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                model.banner = nil
            } label: {
                Image(systemName: "xmark").font(.caption2)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.tertiary)
        }
        .padding(12)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
    }
}

/// Model suggestions and examples are text until the user explicitly sends them.
/// Previews deliberately supply no send callback.
struct PromptComposer: View {
    @Binding var suggestion: String?
    let busy: Bool
    let send: ((String) -> Void)?

    @State private var input = ""
    @State private var confirmReplacement = false
    @FocusState private var focused: Bool

    private var trimmed: String { input.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        HStack(spacing: 8) {
            TextField("Ask Ergon", text: $input, axis: .vertical)
                .lineLimit(1...5)
                .focused($focused)
                .accessibilityIdentifier("promptDraft")
            if busy {
                ProgressView().accessibilityLabel("Working")
            } else if let send {
                Button {
                    guard !busy, !trimmed.isEmpty else { return }
                    send(trimmed)
                    input = ""
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Send")
                .disabled(trimmed.isEmpty)
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .frame(minHeight: 56)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 14))
        .onChange(of: suggestion) {
            guard let suggestion else { return }
            if trimmed.isEmpty || input == suggestion {
                useSuggestion()
            } else {
                confirmReplacement = true
            }
        }
        .alert("Replace your draft?", isPresented: $confirmReplacement) {
            Button("Keep draft", role: .cancel) { suggestion = nil }
            Button("Replace", role: .destructive) { useSuggestion() }
        } message: {
            Text(suggestion ?? "")
        }
    }

    private func useSuggestion() {
        guard let suggestion else { return }
        input = suggestion
        self.suggestion = nil
        focused = true
    }
}

/// Distinguish model routing from the network access of individual tools.
struct ConnectView: View {
    let model: AppModel

    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var problem: String?
    @State private var checking = false
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(
                        "The default model runs on device. Weather, maps and GitHub can use the network. Connecting lets Ergon send requests that span tool groups and their tool results to Anthropic. Usage may incur charges."
                    )
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }
                if model.isConnected {
                    Section {
                        Label("Connected", systemImage: "checkmark")
                            .font(.subheadline)
                        Button("Disconnect", role: .destructive) {
                            Task { await model.disconnect() }
                        }
                    } footer: {
                        Text(
                            "The key is kept in this device's keychain and never leaves it except in requests to Anthropic."
                        )
                    }
                } else {
                    Section {
                        SecureField("sk-ant-...", text: $key)
                            .focused($focused)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                            .onSubmit(connect)
                        Button(checking ? "Checking..." : "Connect", action: connect)
                            .disabled(checking || key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    } footer: {
                        if let problem {
                            Text(problem).foregroundStyle(.red)
                        } else {
                            Text(
                                "Get a key at console.anthropic.com. It is checked once before it is stored, so a mistyped key fails here rather than halfway through a request."
                            )
                        }
                    }
                }
            }
            .navigationTitle("Model")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task { focused = !model.isConnected }
        }
    }

    private func connect() {
        let pasted = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pasted.isEmpty else { return }
        checking = true
        problem = nil
        Task {
            do {
                try await model.connect(pasted)
                key = ""
                dismiss()
            } catch {
                // The runtime prefixes its errors with "Generation failed",
                // which on a key-entry screen names the wrong thing.
                let described = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                problem = described.replacingOccurrences(of: "Generation failed: ", with: "")
            }
            checking = false
        }
    }
}
