import Foundation

struct LoadValue: Codable {
    var total: Double
}

struct MemoryValue: Codable {
    var used: Double
    var total: Double

    var usage: Double { used / total }
}

struct TopProcess: Codable {
    var pid: Int
    var name: String
    var usage: Double
}

/// The last value of every reader, kept as JSON under "<Module>@<Reader>". Widgets read from here.
final class Store {
    static let shared = Store()

    private let queue = DispatchQueue(label: "dev.ergon.fixture.Gauges.store")
    private var values: [String: Data] = [:]

    func insert<T: Encodable>(key: String, value: T) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        queue.sync { values[key] = data }
    }

    func findOne<T: Decodable>(_ type: T.Type, key: String) -> T? {
        queue.sync { values[key] }.flatMap { try? JSONDecoder().decode(type, from: $0) }
    }
}

/// What the readers measure. The fixture measures nothing, so a launch says what the numbers are.
enum Sampler {
    static var loadPercent = 12.0
}

class Reader<T: Codable> {
    private var value: T?
    private let key: String

    init(module: String) { key = "\(module)@\(String(describing: type(of: self)))" }

    func sample() -> T? { nil }

    final func read() {
        value = sample()
        if let value { Store.shared.insert(key: key, value: value) }
    }
}

final class LoadReader: Reader<LoadValue> {
    override func sample() -> LoadValue? { LoadValue(total: Sampler.loadPercent / 100) }
}

final class ProcessReader: Reader<[TopProcess]> {
    override func sample() -> [TopProcess]? {
        [TopProcess(pid: 4, name: "indexer", usage: Sampler.loadPercent / 2), TopProcess(pid: 9, name: "render", usage: Sampler.loadPercent / 4)]
    }
}

final class UsageReader: Reader<MemoryValue> {
    override func sample() -> MemoryValue? { MemoryValue(used: 6, total: 16) }
}

extension Notification.Name {
    /// Posted by the switch in Settings, with "module" and "state" in the user info.
    static let toggleModule = Notification.Name("GaugesToggleModule")
}

class Module {
    let name: String
    private(set) var enabled = false

    init(name: String) { self.name = name }

    func readAll() {}

    func enable() {
        enabled = true
        readAll()
    }

    func disable() { enabled = false }

    /// What the switch in Settings calls. The app delegate observes it and turns the module on or off.
    func userToggled(_ state: Bool) {
        NotificationCenter.default.post(name: .toggleModule, object: nil, userInfo: ["module": name, "state": state])
    }
}

final class Load: Module {
    private let loadReader = LoadReader(module: "Load")
    private let processReader = ProcessReader(module: "Load")

    init() { super.init(name: "Load") }

    override func readAll() {
        loadReader.read()
        processReader.read()
    }
}

final class Memory: Module {
    private let usageReader = UsageReader(module: "Memory")

    init() { super.init(name: "Memory") }

    override func readAll() { usageReader.read() }
}
