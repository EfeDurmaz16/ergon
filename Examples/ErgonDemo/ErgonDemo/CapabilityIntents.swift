import AppIntents
import Ergon
import ErgonTools
import Foundation

/// Only publish the catalog selected by this app. No engine or model is needed.
private func shortcutCatalog() throws -> CapabilityCatalog {
    try ErgonToolkit.capabilityCatalog()
}

struct ErgonDomainOptions: DynamicOptionsProvider {
    func results() async throws -> [String] {
        try Set(shortcutCatalog().capabilities.map(\.domain)).sorted()
    }
}

struct ListErgonActionsIntent: AppIntent {
    static let title: LocalizedStringResource = "List Ergon Actions"
    static let description = IntentDescription(
        "Returns registered action names, optionally filtered by domain. No actions run or request access."
    )

    @Parameter(title: "Domain", optionsProvider: ErgonDomainOptions())
    var domain: String?

    func perform() async throws -> some IntentResult & ReturnsValue<[String]> & ProvidesDialog {
        let names = try shortcutCatalog().capabilities
            .filter { domain == nil || $0.domain == domain }
            .map { "\($0.domain).\($0.name)" }
            .sorted()
        let dialog: IntentDialog =
            switch names.count {
            case 0: "No matching actions."
            case 1: "Found one registered action."
            default: "Found \(names.count) registered actions."
            }
        return .result(value: names, dialog: dialog)
    }
}

struct ErgonAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ListErgonActionsIntent(),
            phrases: ["List actions in \(.applicationName)"],
            shortTitle: "List Actions",
            systemImageName: "list.bullet"
        )
    }
}
