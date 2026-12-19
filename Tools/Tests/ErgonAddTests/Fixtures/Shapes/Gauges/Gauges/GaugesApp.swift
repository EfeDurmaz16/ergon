import AppKit

var modules: [Module] = [Load(), Memory()]

@main
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var observer: (any NSObjectProtocol)?

    static func main() {
        #if DEBUG
        // `Gauges --hidden` is the app without a menu bar item, for tests. See HiddenRun.swift.
        if CommandLine.arguments.contains("--hidden") { HiddenRun.start() }
        #endif
        let delegate = AppDelegate()
        NSApplication.shared.delegate = delegate
        NSApplication.shared.run()
    }

    /// Everything a launch sets up. `showStatusItem` is false only in the hidden test run.
    func start(showStatusItem: Bool, enabled: Set<String> = ["Load"]) {
        observer = NotificationCenter.default.addObserver(forName: .toggleModule, object: nil, queue: .main) { note in
            guard let name = note.userInfo?["module"] as? String, let state = note.userInfo?["state"] as? Bool else { return }
            guard let module = modules.first(where: { $0.name == name }) else { return }
            state ? module.enable() : module.disable()
        }
        modules.filter { enabled.contains($0.name) }.forEach { $0.enable() }
        if showStatusItem {
            statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            statusItem?.button?.title = "G"
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        start(showStatusItem: true)
    }
}

// MARK: - What an AI client may ask Gauges (bound with `ergon add`)

/// Reads and one switch of the running app's modules. Each one answers from objects the app already
/// keeps. It sits in this file because a classic Xcode project needs a project edit for a new file.
enum GaugesAnswers {
    struct Usage: Codable {
        var loadPercent: Double
        var memoryPercent: Double
    }

    struct ProcessUsage: Codable {
        var pid: Int
        var name: String
        var loadPercent: Double
    }

    struct ModuleState: Codable {
        var name: String
        var enabled: Bool
    }

    struct NoValueYet: LocalizedError {
        var errorDescription: String? { "Gauges has not measured this yet. Turn the module on and ask again." }
    }

    struct UnknownModule: LocalizedError {
        var errorDescription: String? { "Gauges has no module with that name. Ask for the module states to see the names." }
    }

    /// Processor load and memory use right now, in percent, as the menu bar shows them.
    static func usageNow() throws -> Usage {
        guard let load = Store.shared.findOne(LoadValue.self, key: "Load@LoadReader"),
              let memory = Store.shared.findOne(MemoryValue.self, key: "Memory@UsageReader") else { throw NoValueYet() }
        return Usage(loadPercent: (load.total * 1000).rounded() / 10, memoryPercent: (memory.usage * 1000).rounded() / 10)
    }

    /// The processes that use the most processor time right now, highest first.
    static func topProcesses() throws -> [ProcessUsage] {
        guard let list = Store.shared.findOne([TopProcess].self, key: "Load@ProcessReader") else { throw NoValueYet() }
        return list.map { ProcessUsage(pid: $0.pid, name: $0.name, loadPercent: $0.usage) }
    }

    /// Every module of Gauges and whether it is turned on.
    static func moduleStates() -> [ModuleState] {
        modules.map { ModuleState(name: $0.name, enabled: $0.enabled) }
    }

    /// Turns one module of Gauges on or off, the same way the switch in Settings does.
    static func setModule(name: String, enabled: Bool) throws -> ModuleState {
        guard let module = modules.first(where: { $0.name == name }) else { throw UnknownModule() }
        NotificationCenter.default.post(name: .toggleModule, object: nil, userInfo: ["module": module.name, "state": enabled])
        return ModuleState(name: module.name, enabled: enabled)
    }
}
