import Foundation

/// What an AI client may ask Tiler. Each function is bound with `ergon add` and reaches an
/// object the app already keeps, so it answers from the running app.
enum TilerAnswers {
    /// The app has not finished starting.
    struct NotReady: Error, CustomStringConvertible {
        var description: String { "Tiler is not ready yet. Try again in a moment." }
    }

    /// A name the app does not have.
    struct UnknownName: Error, CustomStringConvertible {
        var name: String
        var description: String { "Tiler has nothing named \(name)." }
    }

    /// The names placeFrontWindow accepts.
    @MainActor static func placeFrontWindowNames() -> [String] {
        ["leftHalf", "rightHalf", "fill", "restore"]
    }

    // Hand edit: the result type and the body of the paired read. `ergon facade` wrote the rest of this file.
    struct FrontWindow: Codable {
        var frame: String
        var lastPlacement: String
    }

    /// Where the front window is now and what Tiler last did to it. Call it after placeFrontWindow or restoreFrontWindow to see what changed.
    @MainActor static func frontWindow() -> FrontWindow {
        FrontWindow(frame: AppDelegate.history.frontFrame, lastPlacement: AppDelegate.history.applied.last?.rawValue ?? "")
    }

    /// Runs one of Tiler's Placement commands by name. placeFrontWindowNames lists the names. Returns before the result can be seen: call frontWindow afterwards to check.
    @MainActor static func placeFrontWindow(_ name: String) throws -> String {
        guard let command = Placement(rawValue: name) else { throw UnknownName(name: name) }
        command.post()
        return "Asked Tiler to run \(name)."
    }

    /// Lists the Placement commands Tiler can run.
    @MainActor static func placements() -> [String] {
        return ["leftHalf", "rightHalf", "fill", "restore"]
    }

    /// Runs Tiler's restore command. Returns before the result can be seen: call frontWindow afterwards to check.
    @MainActor static func restoreFrontWindow() -> String {
        let command = Placement.restore
        command.post()
        return "Asked Tiler to run restore."
    }
}
