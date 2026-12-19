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

// Hand edit: this empty enum. A classic Xcode project needs a project edit for a new file, so the
// facade goes in a file the target already compiles, and `ergon facade new --file` wants the enum there.
enum GaugesAnswers {
    // Hand edit: the three result types and the two errors. The reads over the value store and the module
    // list came out of `ergon facade` as a signature and a `let source` line only.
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
    @MainActor static func usageNow() throws -> Usage {
        let source = Store.shared
        // Hand edit: the body from here, the result type and `throws`.
        guard let load = source.findOne(LoadValue.self, key: "Load@LoadReader"),
              let memory = source.findOne(MemoryValue.self, key: "Memory@UsageReader") else { throw NoValueYet() }
        return Usage(loadPercent: (load.total * 1000).rounded() / 10, memoryPercent: (memory.usage * 1000).rounded() / 10)
    }

    /// The processes that use the most processor time right now, highest first.
    @MainActor static func topProcesses() throws -> [ProcessUsage] {
        let source = Store.shared
        // Hand edit: the body from here, the result type and `throws`.
        guard let list = source.findOne([TopProcess].self, key: "Load@ProcessReader") else { throw NoValueYet() }
        return list.map { ProcessUsage(pid: $0.pid, name: $0.name, loadPercent: $0.usage) }
    }

    /// Every module of Gauges and whether it is turned on. Call it after setModule to see what changed.
    @MainActor static func moduleStates() -> [ModuleState] {
        let source = modules
        return source.map { ModuleState(name: $0.name, enabled: $0.enabled) }  // Hand edit: this line and the result type.
    }

    /// Turns one module of Gauges on or off, the same way the switch in Settings does. Returns before the result can be seen: call moduleStates afterwards to check.
    @MainActor static func setModule(module: String, state: Bool) throws -> String {
        // Hand edit: this guard and `throws`. The observer ignores a name it does not know.
        guard modules.contains(where: { $0.name == module }) else { throw UnknownModule() }
        NotificationCenter.default.post(name: .toggleModule, object: nil, userInfo: ["module": module, "state": state])
        return "Asked Gauges to handle toggleModule."
    }
}
