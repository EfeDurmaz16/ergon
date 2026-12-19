import ErgonBarKit
import Foundation
import Observation

/// Holds the last snapshot and runs changes. Every change re-reads the files, so the view shows
/// what `allowed.json` says, not what it asked for.
@MainActor
@Observable
public final class BarModel {
    public private(set) var snapshot: BarSnapshot
    /// The last change that failed, in one line. Cleared by the next change that works.
    public private(set) var message: String?
    let bar: Bar?

    public init(bar: Bar?, snapshot: BarSnapshot? = nil) {
        self.bar = bar
        self.snapshot = snapshot ?? bar?.snapshot() ?? .empty
    }

    public func refresh() {
        guard let bar else { return }
        snapshot = bar.snapshot()
    }

    public func allow(_ app: String, for client: BarClient, writes: Bool) {
        change { try $0.allow(app, for: client, writes: writes) }
    }

    public func acceptCommand(_ app: String, for client: BarClient) {
        change { _ = try $0.acceptCommand(app, for: client) }
    }

    public func revoke(_ app: String, for client: BarClient) {
        change { try $0.revoke(app, for: client) }
    }

    public func setPaused(_ paused: Bool, app: String, for client: BarClient) {
        change { try $0.setPaused(paused, app: app, for: client) }
    }

    private func change(_ body: (Bar) throws -> Void) {
        guard let bar else { return }
        do {
            try body(bar)
            message = nil
        } catch {
            message = "\(error)"
        }
        refresh()
    }
}
