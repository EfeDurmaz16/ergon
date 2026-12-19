import Ergon
import ErgonTools
import ErgonUI
import Foundation
import NaturalLanguage
import Observation
import os

/// The demo's single source of truth. Owns the Router (many tool domains
/// behind an on-device classifier), a ScreenPresenter for generative UI, the
/// visible transcript, the diagnostics list, and the inline error banner.
/// Everything stays on the main actor: the runtime is @MainActor, so the
/// views are too.
@MainActor
@Observable
final class AppModel {
    struct Turn: Identifiable, Equatable {
        enum Role { case user, assistant }
        let id = UUID()
        let role: Role
        var text: String
        /// The domain the router picked, shown on assistant turns.
        var domain: String?
    }

    struct Diagnostic: Identifiable {
        let id = UUID()
        let timestamp: Date
        let language: String
        let intent: String
        let reply: String
    }

    /// nil when the runtime failed to start; the reason lives in initErrorMessage.
    /// Rebuilt when the user connects or disconnects a model, because a Router
    /// carries its backend for the life of its engines.
    private(set) var router: Router?
    private(set) var presenter = ScreenPresenter()
    private var resolving = false
    private(set) var initErrorMessage: String?
    private(set) var isConnected = false

    private let credentials = KeychainCredentials()
    private static let keyName = "anthropic-api-key"

    var transcript: [Turn] = []
    var diagnostics: [Diagnostic] = []
    var banner: String?

    private static let logger = Logger(subsystem: "dev.efedurmaz.ErgonDemo", category: "resolution")

    init() {
        rebuildRouter(connected: false)
    }

    /// Reading the keychain is asynchronous and starting the app is not, so the
    /// router starts on device and picks up a stored key a moment later. The
    /// only cost of that order is that a request sent in the first instant
    /// after launch stays on device, which is the harmless direction.
    func loadConnection() async {
        guard !isConnected,
            await credentials.credential(named: Self.keyName) != nil
        else { return }
        rebuildRouter(connected: true)
    }

    /// Checks the key against the real API before storing it. A key that is
    /// wrong or out of credit otherwise fails in the middle of a multi-step
    /// request, where the user reads it as the assistant being broken.
    func connect(_ key: String) async throws {
        let probe = AnthropicBackend(
            credentials: InMemoryCredentials([Self.keyName: key]),
            maximumTokens: 16)
        _ = try await probe.respond(
            to: "Reply with OK.", instructions: "", tools: [],
            invoke: { _, _ in "" })
        try credentials.save(key, named: Self.keyName)
        rebuildRouter(connected: true)
    }

    func disconnect() async {
        credentials.remove(named: Self.keyName)
        rebuildRouter(connected: false)
    }

    private func rebuildRouter(connected: Bool) {
        do {
            router = try Router(
                toolsets: ErgonToolkit.allToolsets(),
                // The person connected their own key in Settings to have this model answer with their
                // data. A host that has not asked for that uses `.ask` or leaves the default.
                backend: connected ? AnthropicBackend(credentials: credentials, sharing: .always) : nil)
            initErrorMessage = nil
            isConnected = connected
        } catch let error as ErgonError {
            router = nil
            initErrorMessage = error.errorDescription ?? "The runtime could not start."
        } catch {
            router = nil
            initErrorMessage = error.localizedDescription
        }
    }

    var isRunning: Bool { resolving || (router?.isRunning ?? false) || presenter.isPresenting }

    func prewarm() {
        router?.prewarm()
        presenter.prewarm()
    }

    /// Resolve one intent. Streams the reply into an assistant turn (partial
    /// carries the whole text so far, so we replace). If the run stages no
    /// approval, it was informational, so present a rich generative screen
    /// grounded in the reply. Approval, when needed, is handled by the
    /// drop-in sheet attached at the root.
    func submit(_ intent: String) {
        guard let router, !intent.isEmpty, !isRunning else { return }
        resolving = true
        // Never carry an old answer or its follow-ups into the next turn.
        if presenter.screen != nil || presenter.errorText != nil {
            presenter = ScreenPresenter()
        }
        banner = nil
        transcript.append(Turn(role: .user, text: intent))
        let assistant = Turn(role: .assistant, text: "")
        transcript.append(assistant)
        let assistantID = assistant.id

        Task {
            defer { resolving = false }
            var sawApproval = false
            var sawExecuted = false
            var finalReply = ""
            var domain: String?
            var toolOutput: [String] = []
            do {
                for try await event in router.run(intent) {
                    switch event {
                    case .routed(let name):
                        domain = name
                        setDomain(id: assistantID, domain: name)
                    case .partial(let text):
                        finalReply = text
                        setAssistant(id: assistantID, text: text)
                    case .reply(let text):
                        finalReply = text
                        setAssistant(id: assistantID, text: text)
                    case .needsApproval:
                        sawApproval = true
                    case .executed(let receipt):
                        sawExecuted = true
                        // Ground the screen on what the tools actually
                        // returned, not only on the model's one-sentence
                        // paraphrase. The paraphrase drops values the tool
                        // did return (a coordinate, a distance), and the
                        // presenter then fills the gap by inventing them.
                        if case .success(let output) = receipt.outcome {
                            toolOutput.append(output)
                        }
                    }
                }
            } catch let error as ErgonError {
                banner = error.errorDescription ?? "Something went wrong."
            } catch {
                banner = error.localizedDescription
            }

            // Informational answer: render it as a native screen, grounded in
            // the reply plus every tool output behind it.
            if banner == nil, !sawApproval, !finalReply.isEmpty {
                let grounding = ([finalReply] + toolOutput).joined(separator: "\n")
                await presenter.present(intent, grounding: grounding)
            }
            logResolutionIfNeeded(
                intent: intent, reply: finalReply, domain: domain,
                sawApproval: sawApproval, sawExecuted: sawExecuted)
        }
    }

    private func setAssistant(id: UUID, text: String) {
        guard let index = transcript.firstIndex(where: { $0.id == id }) else { return }
        transcript[index].text = text
    }

    private func setDomain(id: UUID, domain: String) {
        guard let index = transcript.firstIndex(where: { $0.id == id }) else { return }
        transcript[index].domain = domain
    }

    /// If the run staged nothing, executed nothing, and did not warn about a
    /// conflict, it did not resolve to an action. Log it per detected language.
    private func logResolutionIfNeeded(
        intent: String, reply: String, domain: String?,
        sawApproval: Bool, sawExecuted: Bool
    ) {
        guard !sawApproval, !sawExecuted, !looksLikeConflictWarning(reply) else { return }
        let language = detectedLanguage(intent)
        Self.logger.log(
            "resolution: no action, language=\(language, privacy: .public), domain=\(domain ?? "none", privacy: .public)"
        )
        diagnostics.insert(
            Diagnostic(
                timestamp: Date(), language: language,
                intent: intent, reply: reply), at: 0)
    }

    private func detectedLanguage(_ text: String) -> String {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        return recognizer.dominantLanguage?.rawValue ?? "und"
    }

    private func looksLikeConflictWarning(_ reply: String) -> Bool {
        let lower = reply.lowercased()
        let markers = [
            "conflict", "çakış", "cakis", "already", "busy", "instead",
            "alternative", "alternatif", "dolu", "yerine", "başka", "meşgul",
        ]
        return markers.contains { lower.contains($0) }
    }

    func receipts() async -> [Receipt] {
        await router?.receipts() ?? []
    }
}
