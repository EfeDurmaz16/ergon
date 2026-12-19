import Foundation

/// What an AI client may ask Tiler, bound with `ergon add`. A placement goes the way a `tiler://run`
/// address goes: it is posted, and the Arranger of the running app picks it up.
@MainActor enum TilerAnswers {
    struct PlacementInfo: Codable {
        var name: String
        var title: String
    }

    struct FrontWindow: Codable {
        var frame: String
        var lastPlacement: String
    }

    struct UnknownPlacement: LocalizedError {
        var errorDescription: String? { "Tiler has no placement with that name. Ask for the placements to see the names." }
    }

    /// Every placement Tiler can run, with the name to pass to placeFrontWindow.
    static func placements() -> [PlacementInfo] {
        Placement.allCases.map { PlacementInfo(name: $0.rawValue, title: $0.title) }
    }

    /// Where the front window is now and what Tiler last did to it. Read it after a placement to see that it happened.
    static func frontWindow() -> FrontWindow {
        FrontWindow(frame: AppDelegate.history.frontFrame, lastPlacement: AppDelegate.history.applied.last?.rawValue ?? "")
    }

    /// Moves or resizes the front window with one of Tiler's placements, such as leftHalf or fill.
    static func placeFrontWindow(placement: String) throws -> String {
        guard let chosen = Placement.allCases.first(where: { $0.rawValue == placement }), chosen != .restore else { throw UnknownPlacement() }
        chosen.post()
        return "Asked Tiler to run \(chosen.rawValue) on the front window."
    }

    /// Puts the front window back where it was before Tiler last moved it.
    static func restoreFrontWindow() -> String {
        Placement.restore.post()
        return "Asked Tiler to restore the front window."
    }
}
