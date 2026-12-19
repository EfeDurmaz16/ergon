import ErgonBarKit
import SwiftUI

/// The menu bar window: registered apps, who may use each, and recent activity.
/// Plain text buttons only, so the same view renders offscreen in tests.
public struct BarView: View {
    let model: BarModel
    let timeZone: TimeZone
    let quit: (() -> Void)?
    @State private var choosing: String?

    public init(model: BarModel, timeZone: TimeZone = .current, quit: (() -> Void)? = nil) {
        self.model = model
        self.timeZone = timeZone
        self.quit = quit
    }

    public var body: some View {
        let snapshot = model.snapshot
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text("Ergon").font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(snapshot.apps.count == 1 ? "1 app" : "\(snapshot.apps.count) apps")
                    .font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
            }
            if let problem = snapshot.problem {
                Text(problem).font(.system(size: 12)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            if let message = model.message {
                Text(message).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if snapshot.apps.isEmpty && snapshot.problem == nil {
                Text("No apps yet. An app built with Ergon shows up here when it opens.")
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(snapshot.apps) { app in
                appSection(app)
            }
            if !snapshot.unregistered.isEmpty {
                Text("Allowed but not registered: " + snapshot.unregistered.joined(separator: ", "))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Divider()
            activitySection(snapshot.activity)
            if let quit {
                HStack {
                    Spacer()
                    Button("Quit", action: quit).buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
        }
        .padding(16)
        .frame(width: 340, alignment: .leading)
    }

    private func appSection(_ app: BarApp) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(app.name).font(.system(size: 13, weight: .medium))
                if app.open {
                    Circle().fill(Color.accentColor).frame(width: 6, height: 6).accessibilityHidden(true)
                }
                Text(app.state).font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer()
                if !app.allowable.isEmpty && app.installed {
                    action(choosing == app.id ? "Done" : "Allow") { choosing = choosing == app.id ? nil : app.id }
                }
            }
            if app.access.isEmpty {
                Text("No AI client may use it.").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            ForEach(app.access) { access in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(access.client.label).font(.system(size: 12))
                    Text(access.summary).font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
                    Spacer()
                    if access.current {
                        action(access.paused ? "Resume" : "Pause") {
                            model.setPaused(!access.paused, app: app.id, for: access.client)
                        }
                    } else if app.installed {
                        // Keeps the grant as it was (tools, pause, launch); only the new copy is accepted.
                        action("Allow this copy") { model.acceptCommand(app.id, for: access.client) }
                    }
                    action("Revoke") { model.revoke(app.id, for: access.client) }
                }
            }
            if choosing == app.id {
                ForEach(app.allowable) { client in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(client.label).font(.system(size: 12)).foregroundStyle(.secondary)
                        Spacer()
                        if app.readCount > 0 { action("Reads") { model.allow(app.id, for: client, writes: false) } }
                        if app.writeCount > 0 {
                            action(app.readCount > 0 ? "Reads and writes" : "Writes") {
                                model.allow(app.id, for: client, writes: true)
                            }
                        }
                    }
                }
                if app.writeCount > 0 {
                    Text("Every write still asks in \(app.name) before it runs.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func activitySection(_ activity: [BarActivity]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Recent activity").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            if activity.isEmpty {
                Text("Nothing yet.").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            ForEach(activity) { item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(item.time.formatted(Self.timeStyle(timeZone)))
                        .font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
                    Text([item.app, item.tool].compactMap { $0 }.joined(separator: " "))
                        .font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text([item.outcome.label, item.client].compactMap { $0 }.joined(separator: ", "))
                        .font(.system(size: 12)).foregroundStyle(Self.color(item.outcome.tone)).lineLimit(1)
                }
            }
        }
    }

    private func action(_ title: String, _ run: @escaping () -> Void) -> some View {
        Button(title, action: run).buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Color.accentColor)
    }

    static func color(_ tone: BarActivity.Outcome.Tone) -> Color {
        switch tone {
        case .quiet: .secondary
        case .attention: .orange
        case .failure: .red
        }
    }

    static func timeStyle(_ zone: TimeZone) -> Date.FormatStyle {
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.timeZone = zone
        style.locale = Locale(identifier: "en_GB")
        return style
    }
}
