import Foundation

/// Where a window can be put. The raw value is the name in a `tiler://` address.
enum Placement: String, CaseIterable, Sendable {
    case leftHalf, rightHalf, fill, restore

    static let requested = Notification.Name("TilerPlacementRequested")

    var title: String {
        switch self {
        case .leftHalf: "Left Half"
        case .rightHalf: "Right Half"
        case .fill: "Fill Screen"
        case .restore: "Restore"
        }
    }

    /// Asks the running app to place the front window. Whoever listens does the work; nothing comes back.
    func post() {
        NotificationCenter.default.post(name: Self.requested, object: PlacementRequest(placement: self, source: .address))
    }
}

/// What travels with the notification. Not a value a client could send.
final class PlacementRequest: Sendable {
    enum Source: Sendable { case shortcut, menu, address }
    let placement: Placement
    let source: Source

    init(placement: Placement, source: Source) {
        self.placement = placement
        self.source = source
    }
}

/// What the app last did to each window, kept so Restore can put it back.
@MainActor final class PlacementHistory {
    private(set) var applied: [Placement] = []
    private(set) var frontFrame = "100,100,800,600"

    func record(_ placement: Placement, frame: String) {
        applied.append(placement)
        frontFrame = frame
    }
}
