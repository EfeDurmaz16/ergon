import ErgonScan
import Foundation

/// What `ergon init` will not do on its own. A first call runs the app's code with nobody
/// watching, so anything that could reach past the app's own data is left to the developer.
extension InitPlan {
    /// Words in a type's name that say it drives the app or the system, not its data.
    static let driverWords = ["Delegate", "Controller", "Manager", "Coordinator", "Window", "Panel", "Menu", "StatusItem",
                              "Hotkey", "HotKey", "Shortcut", "Accessibility", "Screen", "Workspace", "Launcher", "Monitor", "Observer"]

    /// What in a source file says its code reaches AppKit, other apps or the system.
    static let systemReach = ["AXUIElement", "AXIsProcessTrusted", "CGEvent", "CGWindow", "NSWorkspace", "NSRunningApplication",
                              "NSAppleScript", "NSUserScriptTask", "Process(", "NSPasteboard", "NSScreen", "NSApp.", "NSApplication.shared",
                              "NSWindow", "NSEvent", "NSStatusBar", "IOKit", "SMAppService", "LSSharedFileList", "DistributedNotificationCenter",
                              "URLSession", "NSSound", "AVCapture", "CLLocationManager", "EKEventStore", "CNContactStore", "SecItem"]

    static func ownerName(_ candidate: Candidate) -> String {
        candidate.binding.receiver.type ?? candidate.qualifiedName.split(separator: ".").dropLast().joined(separator: ".")
    }

    static func isDriver(_ type: String) -> Bool {
        let last = type.split(separator: ".").last.map(String.init) ?? type
        return driverWords.contains { last.contains($0) }
    }

    /// Why `--yes` must not pick this candidate, or nil when it may. `source` is the text of the
    /// candidate's file, when it could be read. The scan's own effect hints come first; the rest
    /// is a wider net for what the hints do not see yet.
    static func unattendedBlock(_ candidate: Candidate, source: String?) -> String? {
        if !candidate.effectHints.isEmpty { return "the scan saw signs that it changes something" }
        let receiver = candidate.binding.receiver
        if receiver.strategies.first == .liveObject || receiver.liveBase != nil { return "it runs on a live \(receiver.liveBase ?? "app object")" }
        let owner = ownerName(candidate)
        if isDriver(owner) { return "\(owner) looks like a type that drives the app or the system" }
        let types = ([candidate.signature.returnType ?? ""] + candidate.signature.parameters.map(\.type)).joined(separator: " ")
        if types.range(of: #"\b(NS|AX|CG|UI)[A-Z]"#, options: .regularExpression) != nil { return "its signature uses AppKit or system types" }
        if let source, let word = systemReach.first(where: source.contains) { return "its file uses \(word)" }
        if source == nil { return "its source file could not be read" }
        return nil
    }

    /// Why init must not call this candidate for its first answer, whoever picked it: making a
    /// fresh app delegate, controller or manager runs set up code that was written to run once,
    /// inside the running app.
    static func firstCallBlock(_ candidate: Candidate) -> String? {
        let receiver = candidate.binding.receiver
        guard receiver.kind == .instance, receiver.strategies.first == .defaultInit else { return nil }
        let owner = ownerName(candidate)
        return isDriver(owner) ? "it would make a new \(owner) to call it on" : nil
    }
}
