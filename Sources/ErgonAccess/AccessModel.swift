import ErgonCore
import Foundation
import Observation

/// The state behind ``ErgonAccessView``: what is exposed, which clients have the app, what
/// happened lately, and the user's switches. Everything it shows comes from files, so two
/// windows, or the app and its `mcp` process, never disagree for longer than one refresh.
@available(macOS 14, *)
@MainActor
@Observable
final class AccessModel {
    struct Action: Identifiable, Equatable, Sendable {
        var name: String
        var detail: String
        var isWrite: Bool
        var isOn: Bool
        var id: String { name }

        /// `logWork` as "Log Work", for people who never see the code.
        var title: String { AccessModel.title(name) }
    }

    struct Client: Identifiable, Equatable, Sendable {
        var client: AIClient
        var status: ClientStatus
        /// Whether the panel may write this client's config itself.
        var editable: Bool
        var id: String { client.id }
    }

    let appName: String
    private let directory: URL
    private let store: ClientConfigStore
    private let exposed: [(name: String, detail: String, isWrite: Bool)]
    private let activityLimit: Int
    private let catalogDirectory: URL?

    private(set) var isEnabled = true
    private(set) var actions: [Action] = []
    private(set) var clients: [Client] = []
    private(set) var activity: [ActivityItem] = []
    /// The same calls, one group for each AI app that made them.
    private(set) var histories: [ClientHistory] = []
    /// Why some activity is missing from the pane, in words for the user.
    private(set) var activityProblem: String?
    /// The saved switches exist and cannot be read. Servers treat that as everything off.
    private(set) var settingsUnreadable = false
    /// What the shared catalog serves of this app. Shown only when the app is registered there.
    private(set) var catalog = CatalogAccess(state: .notRegistered)
    /// The last thing that went wrong, in words for the user. Cleared by the next success.
    var problem: String?
    /// What the last change did, such as where the backup went.
    private(set) var note: String?

    init(
        appName: String, actions: [(name: String, detail: String, isWrite: Bool)], directory: URL,
        store: ClientConfigStore, activityLimit: Int = 8, catalogDirectory: URL? = nil
    ) {
        self.catalogDirectory = catalogDirectory
        self.appName = appName
        exposed = actions.sorted { $0.name < $1.name }
        self.directory = directory
        self.store = store
        self.activityLimit = activityLimit
    }

    /// Read everything again from disk.
    func refresh() {
        let settings = AccessSettings.load(from: directory)
        isEnabled = settings.enabled
        actions = exposed.map {
            Action(name: $0.name, detail: $0.detail, isWrite: $0.isWrite, isOn: !settings.disabledActions.contains($0.name))
        }
        clients = AIClient.allCases.map {
            Client(client: $0, status: store.status($0), editable: $0.editable && !store.sandboxed)
        }
        settingsUnreadable = Self.settingsUnreadable(in: directory)
        let read = ActivityLog.read(in: directory)
        activity = Array(read.items.prefix(activityLimit))
        histories = ActivityLog.histories(read.items)
        activityProblem = Self.activityProblem(read)
        catalog = CatalogAccess.read(appName: appName, directory: catalogDirectory)
    }

    func setEnabled(_ enabled: Bool) {
        change { $0.enabled = enabled }
    }

    func setAction(_ name: String, on: Bool) {
        change { settings in
            if on { settings.disabledActions.remove(name) } else { settings.disabledActions.insert(name) }
        }
    }

    func add(_ client: AIClient) {
        perform {
            let backup = try store.add(client)
            return L("Added to %1$@. Restart %1$@ to see %2$@.", client.displayName, appName)
                + (backup.map { " " + L("The previous settings file was kept as %@.", $0.lastPathComponent) } ?? "")
        }
    }

    func remove(_ client: AIClient) {
        perform {
            try store.remove(client)
            // A client that is running keeps the connection it already has.
            return L("Removed from %1$@. If %1$@ is open, it can still reach %2$@ until you quit it. To stop it now, turn off the switch at the top.", client.displayName, appName)
        }
    }

    func setupText(_ client: AIClient) -> String { store.setupText(client) }

    /// Where a client keeps the file the panel would change, for the confirmation text.
    /// Says that the setup text is on the clipboard and where it goes. Copying shows nothing by
    /// itself, so without this a click on Copy Setup looks like it did nothing.
    func copiedSetup(_ client: AIClient) {
        problem = nil
        note = client == .claudeCode
            ? L("Copied. Run it in Terminal, then restart %@.", client.displayName)
            : L("Copied. Paste it into %1$@, then restart %2$@.", configPath(client), client.displayName)
    }

    func configPath(_ client: AIClient) -> String {
        store.location(client).file.path.replacingOccurrences(of: store.home.path, with: "~")
    }

    /// No AI app has this app in its settings, the shared catalog does not serve it, and nothing
    /// was ever asked. The pane then says how to start, not just "Nothing yet".
    var neverConnected: Bool {
        activity.isEmpty && catalog.state != .allowed
            && !clients.contains { row in
                if case .added = row.status { return true }
                if case .outdated = row.status { return true }
                return false
            }
    }

    nonisolated static func settingsUnreadable(in directory: URL) -> Bool {
        let url = directory.appending(path: AccessSettings.fileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        guard let data = try? Data(contentsOf: url) else { return true }
        return (try? JSONDecoder().decode(AccessSettings.self, from: data)) == nil
    }

    nonisolated static func activityProblem(_ read: ActivityRead) -> String? {
        if read.unreadableLogs > 0 {
            return L("The activity log cannot be opened, so some activity is missing here. What AI apps can do is not affected.")
        }
        if read.skippedLines > 0 {
            return read.skippedLines == 1
                ? L("1 entry in the activity log cannot be read and is not shown.")
                : L("%lld entries in the activity log cannot be read and are not shown.", read.skippedLines)
        }
        return nil
    }

    /// What an ending that is not plain means and what to do, for the row's tooltip and VoiceOver
    /// hint. nil for the endings that need no explanation.
    nonisolated static func explained(_ result: ActivityItem.Result, app: String) -> String? {
        switch result {
        case .read, .approved, .denied: nil
        case .notRun: L("It was asked for and did not run: it repeated an earlier change, or %@ refused what was sent. Nothing changed.", app)
        case .failed: L("It started and reported an error, so it should have changed nothing. If you are unsure, check in %@.", app)
        case .expired: L("Nobody answered in time. Nothing ran.")
        case .interrupted: L("You approved it, and %1$@ quit before it finished. Check in %1$@ whether the change was made. It will not run again on its own.", app)
        }
    }

    /// One activity row as one sentence, for VoiceOver: what, how it ended, and who asked.
    nonisolated static func spoken(_ item: ActivityItem) -> String {
        let ending: String
        switch item.result {
        case .read: ending = L("read")
        case .approved: ending = L("approved by you")
        case .denied: ending = L("denied by you")
        case .expired: ending = L("expired")
        case .notRun: ending = L("not run")
        case .failed: ending = L("failed")
        case .interrupted: ending = L("interrupted")
        }
        return ([title(item.tool), ending] + (item.client.map { [L("asked by %@", String($0.prefix(40)))] } ?? [])).joined(separator: ", ")
    }

    /// The name on a history group. The name is the AI app's own claim, so it is shown as given.
    nonisolated static func historyName(_ client: String?) -> String {
        client.map { String($0.prefix(40)) } ?? L("AI apps that gave no name")
    }

    nonisolated static func title(_ name: String) -> String {
        var words: [String] = []
        var word = ""
        let characters = Array(name)
        for (index, character) in characters.enumerated() {
            let boundary =
                character == "_" || character == "-" || character == "."
                || (character.isUppercase && index > 0
                    && (characters[index - 1].isLowercase || characters[index - 1].isNumber
                        || (index + 1 < characters.count && characters[index + 1].isLowercase)))
            if boundary, !word.isEmpty {
                words.append(word)
                word = ""
            }
            if character.isLetter || character.isNumber { word.append(character) }
        }
        if !word.isEmpty { words.append(word) }
        return words.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    // MARK: - Internals

    /// Change the settings on disk, starting from what is there now, then show what is there.
    private func change(_ edit: (inout AccessSettings) -> Void) {
        var settings = AccessSettings.load(from: directory)
        edit(&settings)
        do {
            try settings.save(to: directory)
            problem = nil
        } catch {
            problem = L("The change could not be saved. %@", error.localizedDescription)
        }
        note = nil
        refresh()
    }

    private func perform(_ work: () throws -> String) {
        do {
            note = try work()
            problem = nil
        } catch {
            note = nil
            problem = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        refresh()
    }
}
