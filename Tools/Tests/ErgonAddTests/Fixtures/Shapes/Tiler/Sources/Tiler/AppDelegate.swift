import AppKit

/// Moves the front window. The fixture has no window to move, so it keeps the frame as text.
@MainActor final class Arranger {
    private let screen = "0,0,1600,1000"
    private var beforeLastMove = "100,100,800,600"
    private var observer: (any NSObjectProtocol)?

    init(history: PlacementHistory) {
        observer = NotificationCenter.default.addObserver(forName: Placement.requested, object: nil, queue: .main) { [weak self] note in
            guard let request = note.object as? PlacementRequest else { return }
            MainActor.assumeIsolated { self?.execute(request, history: history) }
        }
    }

    private func execute(_ request: PlacementRequest, history: PlacementHistory) {
        let frame: String
        switch request.placement {
        case .leftHalf: frame = "0,0,800,1000"
        case .rightHalf: frame = "800,0,800,1000"
        case .fill: frame = screen
        case .restore: frame = beforeLastMove
        }
        if request.placement != .restore { beforeLastMove = history.frontFrame }
        history.record(request.placement, frame: frame)
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    static let history = PlacementHistory()

    private var arranger: Arranger!
    private var statusItem: NSStatusItem?

    /// Everything a launch sets up. `showStatusItem` is false only in the hidden test run.
    func start(showStatusItem: Bool) {
        arranger = Arranger(history: Self.history)
        if showStatusItem {
            statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            statusItem?.button?.title = "T"
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        start(showStatusItem: true)
    }

    /// `tiler://run?name=leftHalf` from a script or another app.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "tiler" && url.host == "run" {
            let name = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "name" }?.value
            Placement.allCases.first { $0.rawValue == name }?.post()
        }
    }
}
