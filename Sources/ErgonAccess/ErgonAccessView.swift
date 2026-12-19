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
/// It needs macOS 14 and no model. In an app that also runs on macOS 13, use `ErgonAccessPane`,
/// which shows this view on macOS 14 and a short note below it. A sandboxed app cannot read or edit the client configs; the
/// pane then offers the setup text to copy instead.
@available(macOS 14, *)
public struct ErgonAccessView: View {
    @State private var model: AccessModel
    @State private var adding: AIClient?
    /// The history groups that are open, by the name the AI app gave ("" for none).
    @State private var expanded: Set<String>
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
    init(model: AccessModel, live: Bool, expanded: Set<String> = []) {
        _expanded = State(initialValue: expanded)
        _model = State(initialValue: model)
        self.live = live
    }

    public var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(get: { model.isEnabled }, set: { model.setEnabled($0) })) {
                    Text(L("Let AI apps use %@", model.appName))
                    Text(
                        L("AI apps you add can read from %1$@. Anything that changes your data asks you first, here in %1$@.", model.appName)
                    )
                }
                if model.settingsUnreadable {
                    Text(
                        L("%@ cannot read the choices you saved here, so everything is off. Turn this on to start again with every action on.", model.appName)
                    )
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(L("Problem: %@", L("%@ cannot read the choices you saved here, so everything is off.", model.appName)))
                }
            }

            Section {
                ForEach(model.clients) { row in
                    LabeledContent {
                        clientControl(row)
                    } label: {
                        Text(row.client.displayName)
                        Text(statusText(row))
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel(statusSpoken(row))
                    }
                }
            } header: {
                Text(L("AI Apps"))
            } footer: {
                if model.neverConnected {
                    Text(L("No AI app can reach %@ yet. Add it to one above, then restart that app.", model.appName))
                }
            }

            Section(L("What They Can Do")) {
                if model.actions.isEmpty {
                    Text(L("Nothing is shared yet.")).foregroundStyle(.secondary)
                }
                ForEach(model.actions) { action in
                    Toggle(isOn: Binding(get: { action.isOn }, set: { model.setAction(action.name, on: $0) })) {
                        Text(action.title)
                        Text(action.isWrite ? L("Changes data. Asks you every time.") : L("Reads only. Does not ask."))
                    }
                    .help(action.detail)
                    .accessibilityHint(action.detail)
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
                                Text(grant.client.map(AccessModel.title) ?? L("Every AI app"))
                                if grant.opensApp {
                                    Text(L("Opens %@ when a change is asked for while it is closed, so you can approve it.", model.appName))
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .accessibilityElement(children: .combine)
                        }
                    case .notAllowed:
                        Text(L("Not allowed. Nothing is shared this way.")).foregroundStyle(.secondary)
                    case .commandChanged:
                        Text(L("Allowed for another copy of %@. Nothing is shared this way until it is allowed again.", model.appName))
                    case .unreadable:
                        Text(L("The catalog's files cannot be read, so nothing is shared this way. To see why, run “ergon catalog doctor” in Terminal."))
                    case .notRegistered:
                        EmptyView()
                    }
                } header: {
                    Text(L("Shared Catalog"))
                } footer: {
                    Text(
                        L("One entry in an AI app can reach every app in the Ergon catalog. It is changed in Terminal with “ergon catalog allow” and “ergon catalog deny”. The switches above apply here too.")
                    )
                }
            }

            Section(L("Recent Activity")) {
                if model.activity.isEmpty {
                    Text(model.neverConnected ? L("Nothing yet. No AI app has asked %@ for anything.", model.appName) : L("Nothing yet."))
                        .foregroundStyle(.secondary)
                }
                ForEach(model.activity) { item in
                    activityRow(item, showsClient: true)
                }
                if let problem = model.activityProblem {
                    Text(problem)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(L("Problem: %@", problem))
                }
            }

            if !model.histories.isEmpty {
                Section {
                    ForEach(model.histories) { history in
                        DisclosureGroup(
                            isExpanded: Binding(
                                get: { expanded.contains(history.id) },
                                set: { if $0 { expanded.insert(history.id) } else { expanded.remove(history.id) } })
                        ) {
                            ForEach(history.items) { item in
                                activityRow(item, showsClient: false)
                            }
                        } label: {
                            LabeledContent {
                                Text(history.last, format: timeFormat(history.last)).monospacedDigit()
                            } label: {
                                Text(AccessModel.historyName(history.client))
                                Text(history.summary)
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel("\(AccessModel.historyName(history.client)): \(history.summary)")
                            .accessibilityValue(L("Last active %@", history.last.formatted(timeFormat(history.last))))
                        }
                    }
                } header: {
                    Text(L("By AI App"))
                } footer: {
                    Text(L("Each name is what the AI app calls itself. %@ cannot check it.", model.appName))
                }
            }

            if let text = model.problem ?? model.note {
                Section {
                    Text(text)
                        .font(.callout)
                        .foregroundStyle(model.problem == nil ? .secondary : .primary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(model.problem == nil ? text : L("Problem: %@", text))
                }
            }
        }
        .formStyle(.grouped)
        // A settings window opens at its default size clamped to these bounds, so the bounds are the design.
        .frame(minWidth: 480, idealWidth: 520, maxWidth: 560, minHeight: 560, idealHeight: 640, maxHeight: .infinity)
        .confirmationDialog(
            L("Add %1$@ to %2$@?", model.appName, adding?.displayName ?? ""), isPresented: Binding(get: { adding != nil }, set: { if !$0 { adding = nil } }),
            presenting: adding
        ) { client in
            Button(L("Add")) { model.add(client) }
            Button(L("Cancel"), role: .cancel) {}
        } message: { client in
            Text(
                L("This adds one entry for %1$@ to %2$@. The file is copied first and nothing else in it changes. Restart %3$@ afterwards.", model.appName, model.configPath(client), client.displayName)
            )
        }
        // A change the user made, or a failure, is spoken: it appears at the bottom of the pane,
        // far from the control that caused it.
        .onChange(of: model.problem ?? model.note) { _, text in
            if let text { AccessibilityNotification.Announcement(text).post() }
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

    /// One call. Sighted, it is three columns; to VoiceOver it is one sentence and a time.
    private func activityRow(_ item: ActivityItem, showsClient: Bool) -> some View {
        LabeledContent {
            Text(item.time, format: timeFormat(item.time)).monospacedDigit()
            Text(resultText(item.result)).frame(minWidth: 76, alignment: .trailing)
        } label: {
            Text(AccessModel.title(item.tool))
            // The name is whatever the AI app called itself, so it is shown as a quote of that.
            if showsClient, let client = item.client { Text(L("Asked by %@", String(client.prefix(40)))) }
            // On the row, not in a tooltip: a tooltip needs a pointer, and this is the part that
            // tells the person whether to check their data.
            if let explained = AccessModel.explained(item.result, app: model.appName) {
                Text(explained).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(AccessModel.spoken(item))
        .accessibilityValue(Text(item.time, format: timeFormat(item.time)))
        .accessibilityHint(AccessModel.explained(item.result, app: model.appName) ?? "")
    }

    // Four rows have a button with the same title, so each says which AI app it is for.
    @ViewBuilder private func clientControl(_ row: AccessModel.Client) -> some View {
        switch row.status {
        case .notInstalled:
            EmptyView()
        case .added:
            if row.editable {
                Button(L("Remove")) { model.remove(row.client) }
                    .accessibilityLabel(L("Remove %1$@ from %2$@", model.appName, row.client.displayName))
            }
        case .notAdded, .outdated, .unreadable:
            if row.editable, row.status == .notAdded {
                Button(L("Add…")) { adding = row.client }
                    .accessibilityLabel(L("Add %1$@ to %2$@", model.appName, row.client.displayName))
            } else if row.editable, case .outdated = row.status {
                Button(L("Update…")) { adding = row.client }
                    .accessibilityLabel(L("Update %1$@ in %2$@", model.appName, row.client.displayName))
            } else {
                Button(L("Copy Setup")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.setupText(row.client), forType: .string)
                    model.copiedSetup(row.client)
                }
                .help(L("Copies what to add to %1$@ for %2$@.", row.client.displayName, model.appName))
                .accessibilityLabel(L("Copy setup for %@", row.client.displayName))
            }
        }
    }

    private func statusText(_ row: AccessModel.Client) -> String {
        switch row.status {
        case .notInstalled: L("Not found on this Mac")
        case .notAdded: L("Not added")
        case .added: L("Added")
        case .outdated: L("Added, but it opens another copy of %@", model.appName)
        case .unreadable(let reason): reason
        }
    }

    /// A status that is a problem says so before the text, since colour and position do not reach VoiceOver.
    private func statusSpoken(_ row: AccessModel.Client) -> String {
        if case .unreadable(let reason) = row.status { return L("Problem: %@", reason) }
        return statusText(row)
    }

    private func grantText(_ grant: CatalogAccess.Grant) -> String {
        if grant.paused { return L("Paused") }
        if grant.tools.isEmpty { return L("Nothing") }
        if grant.coversAll { return L("Everything shared above") }
        return grant.tools.map(AccessModel.title).joined(separator: ", ")
    }

    private func resultText(_ result: ActivityItem.Result) -> String {
        switch result {
        case .read: L("Read")
        case .approved: L("Approved")
        case .denied: L("Denied")
        case .expired: L("Expired")
        case .notRun: L("Not run")
        case .failed: L("Failed")
        case .interrupted: L("Interrupted")
        }
    }

    private func timeFormat(_ date: Date) -> Date.FormatStyle {
        Calendar.current.isDateInToday(date)
            ? .dateTime.hour().minute() : .dateTime.month(.abbreviated).day().hour().minute()
    }
}
#endif
