#if os(macOS)
import AppKit
import ErgonCore
import ErgonMCP
import SwiftUI

/// A settings pane that shows the person using your app what AI clients can reach in it, and
/// lets them turn it off.
///
/// Add it to your app's settings with one line, passing what you pass to `serveIfRequested`:
///
///     Settings {
///         ErgonAccessView(
///             name: "Timesheet", actions: ErgonActions.all, reads: ErgonActions.reads, writes: ErgonActions.writes)
///     }
///
/// The pane shows which AI clients have the app in their config (Codex, Claude Desktop, Claude
/// Code, Cursor) and can add or remove the app's own entry, the actions you exposed with a switch
/// for each, and what was called lately, without arguments or results. The switches are kept
/// next to the receipt log and every Ergon server for the app checks them on each request, so
/// turning something off also stops a client that is already connected.
///
/// It needs macOS 14 and no model. A sandboxed app cannot read or edit the client configs; the
/// pane then offers the setup text to copy instead.
public struct ErgonAccessView: View {
    @State private var model: AccessModel
    @State private var adding: AIClient?
    private let live: Bool

    /// - Parameters:
    ///   - name: The server name, the same one you pass to `MCPServer.serveIfRequested`.
    ///   - actions: Your registered actions, for their descriptions.
    ///   - reads: The exposed reads.
    ///   - writes: The exposed writes.
    ///   - receiptsDirectory: Pass it only if you also pass it to the server.
    public init(
        name: String, actions: [DynamicTool], reads: Set<String>, writes: Set<String> = [],
        receiptsDirectory: URL? = nil
    ) {
        let details = Dictionary(actions.map { ($0.name, $0.description) }, uniquingKeysWith: { first, _ in first })
        let exposed = reads.union(writes).map { (name: $0, detail: details[$0] ?? "", isWrite: writes.contains($0)) }
        let executable = Bundle.main.executablePath ?? CommandLine.arguments.first ?? name
        self.init(
            model: AccessModel(
                appName: name, actions: exposed,
                directory: AccessSettings.directory(for: name, override: receiptsDirectory),
                store: ClientConfigStore(appName: name, executable: executable),
                catalogDirectory: try? CatalogEntry.directory()),
            live: true)
    }

    /// For tests and previews: a model that is already loaded, and no refresh loop.
    init(model: AccessModel, live: Bool) {
        _model = State(initialValue: model)
        self.live = live
    }

    public var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(get: { model.isEnabled }, set: { model.setEnabled($0) })) {
                    Text("Let AI apps use \(model.appName)")
                    Text(
                        "AI apps you add can read from \(model.appName). Anything that changes your data asks you first, here in \(model.appName)."
                    )
                }
            }

            Section("AI Apps") {
                ForEach(model.clients) { row in
                    LabeledContent {
                        clientControl(row)
                    } label: {
                        Text(row.client.displayName)
                        Text(statusText(row))
                    }
                }
            }

            Section("What They Can Do") {
                if model.actions.isEmpty {
                    Text("Nothing is shared yet.").foregroundStyle(.secondary)
                }
                ForEach(model.actions) { action in
                    Toggle(isOn: Binding(get: { action.isOn }, set: { model.setAction(action.name, on: $0) })) {
                        Text(action.title)
                        Text(action.isWrite ? "Changes data. Asks you every time." : "Reads only. Does not ask.")
                    }
                    .help(action.detail)
                }
            }
            .disabled(!model.isEnabled)

            if model.catalog.state != .notRegistered {
                Section {
                    switch model.catalog.state {
                    case .allowed:
                        ForEach(model.catalog.grants) { grant in
                            LabeledContent {
                                Text(grantText(grant))
                            } label: {
                                Text(grant.client.map(AccessModel.title) ?? "Every AI app")
                                if grant.opensApp {
                                    Text("Opens \(model.appName) when a change is asked for while it is closed, so you can approve it.")
                                }
                            }
                        }
                    case .notAllowed:
                        Text("Not allowed. Nothing is shared this way.").foregroundStyle(.secondary)
                    case .commandChanged:
                        Text("Allowed for another copy of \(model.appName). Nothing is shared this way until it is allowed again.")
                    case .unreadable:
                        Text("The catalog's files cannot be read, so nothing is shared this way.")
                    case .notRegistered:
                        EmptyView()
                    }
                } header: {
                    Text("Shared Catalog")
                } footer: {
                    Text(
                        "One entry in an AI app can reach every app in the Ergon catalog. It is changed in Terminal with \u{201C}ergon catalog allow\u{201D} and \u{201C}ergon catalog deny\u{201D}. The switches above apply here too."
                    )
                }
            }

            Section("Recent Activity") {
                if model.activity.isEmpty {
                    Text("Nothing yet.").foregroundStyle(.secondary)
                }
                ForEach(model.activity) { item in
                    LabeledContent {
                        Text(item.time, format: timeFormat(item.time)).monospacedDigit()
                        Text(resultText(item.result)).frame(minWidth: 76, alignment: .trailing)
                    } label: {
                        Text(AccessModel.title(item.tool))
                        // The name is whatever the AI app called itself, so it is shown as a quote of that.
                        if let client = item.client { Text("Asked by \(String(client.prefix(40)))") }
                    }
                }
            }

            if let text = model.problem ?? model.note {
                Section {
                    Text(text)
                        .font(.callout)
                        .foregroundStyle(model.problem == nil ? .secondary : .primary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(model.problem == nil ? text : "Problem: \(text)")
                }
            }
        }
        .formStyle(.grouped)
        // A settings window opens at its default size clamped to these bounds, so the bounds are the design.
        .frame(minWidth: 480, idealWidth: 520, maxWidth: 560, minHeight: 560, idealHeight: 640, maxHeight: .infinity)
        .confirmationDialog(
            "Add \(model.appName) to \(adding?.displayName ?? "")?", isPresented: Binding(get: { adding != nil }, set: { if !$0 { adding = nil } }),
            presenting: adding
        ) { client in
            Button("Add") { model.add(client) }
            Button("Cancel", role: .cancel) {}
        } message: { client in
            Text(
                "This adds one entry for \(model.appName) to \(model.configPath(client)). The file is copied first and nothing else in it changes. Restart \(client.displayName) afterwards."
            )
        }
        .task {
            guard live else { return }
            // Files are the source of truth and other processes write them, so look again often.
            while !Task.isCancelled {
                model.refresh()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    @ViewBuilder private func clientControl(_ row: AccessModel.Client) -> some View {
        switch row.status {
        case .notInstalled:
            EmptyView()
        case .added:
            if row.editable { Button("Remove") { model.remove(row.client) } }
        case .notAdded, .outdated, .unreadable:
            if row.editable, row.status == .notAdded {
                Button("Add…") { adding = row.client }
            } else if row.editable, case .outdated = row.status {
                Button("Update…") { adding = row.client }
            } else {
                Button("Copy Setup") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.setupText(row.client), forType: .string)
                }
                .help("Copies what to add to \(row.client.displayName) for \(model.appName).")
            }
        }
    }

    private func statusText(_ row: AccessModel.Client) -> String {
        switch row.status {
        case .notInstalled: "Not found on this Mac"
        case .notAdded: "Not added"
        case .added: "Added"
        case .outdated: "Added, but it opens another copy of \(model.appName)"
        case .unreadable(let reason): reason
        }
    }

    private func grantText(_ grant: CatalogAccess.Grant) -> String {
        if grant.tools.isEmpty { return "Nothing" }
        if grant.coversAll { return "Everything shared above" }
        return grant.tools.map(AccessModel.title).joined(separator: ", ")
    }

    private func resultText(_ result: ActivityItem.Result) -> String {
        switch result {
        case .read: "Read"
        case .approved: "Approved"
        case .denied: "Denied"
        case .notRun: "Not run"
        case .failed: "Failed"
        case .interrupted: "Interrupted"
        }
    }

    private func timeFormat(_ date: Date) -> Date.FormatStyle {
        Calendar.current.isDateInToday(date)
            ? .dateTime.hour().minute() : .dateTime.month(.abbreviated).day().hour().minute()
    }
}
#endif
