import Foundation

struct Address: Codable, Sendable {
    var city: String
    var zip: String?
}

enum Priority: String, Codable, Sendable, CaseIterable {
    case low, high
}

struct Entry: Codable, Sendable {
    var project: String
    var minutes: Int
    var start: Date
    var link: URL?
    var id: UUID
    var tags: [String]
    var priority: Priority
    var address: Address?

    enum CodingKeys: String, CodingKey {
        case project, minutes, start = "started_at", link, id, tags, priority, address
    }
}

struct Summary: Codable, Sendable {
    var project: String
    var hours: Double
    var finished: Date
    var entry: Entry
    var notes: [String]?
}

struct Library: Sendable {
    init() {}

    /// The same time on the next day.
    func dayAfter(_ date: Date) -> Date { date.addingTimeInterval(86_400) }

    func host(of url: URL) -> String { url.host ?? "none" }

    func folder(of file: URL) -> URL { file.deletingLastPathComponent() }

    func echo(id: UUID) -> UUID { id }

    func greet(name: String?, times: Int?) -> String {
        Array(repeating: "hi \(name ?? "you")", count: times ?? 1).joined(separator: ", ")
    }

    func summarize(entry: Entry) -> Summary {
        Summary(
            project: entry.project, hours: Double(entry.minutes) / 60,
            finished: entry.start.addingTimeInterval(Double(entry.minutes) * 60), entry: entry,
            notes: entry.address.map { [$0.city] })
    }

    func total(entries: [Entry]) -> Int { entries.reduce(0) { $0 + $1.minutes } }

    func find(project: String) -> Entry? {
        guard project == "Acme" else { return nil }
        return Entry(
            project: "Acme", minutes: 90, start: Date(timeIntervalSince1970: 0), link: URL(string: "https://acme.test/a"),
            id: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!, tags: ["x"], priority: .high, address: nil)
    }

    func slow(_ count: Int) async throws -> Int {
        try await Task.sleep(for: .milliseconds(1))
        return count * 2
    }

    @MainActor func onMain(_ text: String) -> String { text.uppercased() }

    func small(_ value: Int32, ratio: Float) -> Double { Double(value) * Double(ratio) }

    func latest(_ dates: [Date]) -> Date? { dates.max() }

    func rank(_ levels: [Priority]) -> Priority { levels.contains(.high) ? .high : .low }
}

/// Stored properties without a written type, and framework value types as results.
struct Shape: Codable, Sendable {
    var name = "card"
    var sides = 4
    var label = String()
    var corners = [String]()
    var scale = 1.5
}

extension Library {
    func shape() -> Shape { Shape() }

    func frame() -> CGRect { CGRect(x: 1, y: 2, width: 30, height: 40) }

    func selection() -> NSRange { NSRange(location: 3, length: 5) }

    func bytes() -> Data { Data("hi".utf8) }

    func size(of data: Data) -> Int { data.count }

    /// More items than one call should return.
    func numbers(upTo count: Int) -> [Int] { Array(1...max(count, 1)) }

    static let defaultPrefix = "#"

    /// Six defaults, past the three that fit as call forms. The literal ones are repeated at the call; only `prefix` needs two forms.
    func label(_ text: String = "note", copies: Int = 1, loud: Bool = false, tags: [String] = [],
               prefix: String = Library.defaultPrefix, scale: Double = -1.5) -> String {
        "\(prefix)\(text) x\(copies) \(loud) \(tags.count) \(scale)"
    }

    /// A type inside a type, and a static member of it.
    struct Drawer {
        static func depth() -> Int { 2 }
    }

    /// Has its own `limit`, so it is not paged a second time.
    func firstNames(limit: Int) -> [String] { Array(["Ada", "Bo", "Cy"].prefix(limit)) }

    func turn(_ heading: Heading, then others: [Heading]?) -> Heading {
        switch others?.last ?? heading {
        case .north: return .east
        case .east: return .south
        case .south: return .north
        }
    }

    func quieter(_ volume: Volume, floor: Volume?) -> Volume {
        volume == .high ? .low : (floor ?? .none)
    }

    func route() -> Route { Route() }

    func end(of range: NSRange) -> Int { range.location + range.length }

    func area(of size: CGSize, from point: CGPoint?) -> Double { Double(size.width * size.height + (point?.x ?? 0)) }

    func widths(of frames: [CGRect]) -> [Double] { frames.map { Double($0.width) } }
}

/// An enum with no raw value, sent by case name. Its description is not its name.
enum Heading: Encodable, CustomStringConvertible {
    case north, east
    case south

    var description: String { "heading" }
}

/// An enum with a case called `none`, which a bare `.none` would read as no value at all.
enum Volume: Encodable {
    case none, low, high
}

struct Route: Encodable, Sendable {
    var start: Heading = .north
    var legs: [Heading] = [.east, .south]
}

/// One function per error shape a tool can throw.
enum LedgerError: Error { case projectNotFound, quota(limit: Int) }

enum AccessError: LocalizedError {
    case locked(String)
    var errorDescription: String? {
        switch self { case .locked(let name): return "The timesheet \(name) is locked." }
    }
}

struct InternalFault: Error { let detail = "/Users/someone/private.db is corrupt" }

extension Library {
    func fail(_ how: String) throws -> String {
        switch how {
        case "enum": throw LedgerError.projectNotFound
        case "payload": throw LedgerError.quota(limit: 3)
        case "localized": throw AccessError.locked("Acme")
        case "file": return try String(contentsOf: URL(fileURLWithPath: "/nonexistent-ergon-coverage/notes.txt"), encoding: .utf8)
        case "internal": throw InternalFault()
        default: return "fine"
        }
    }
}

actor Counter {
    private var value = 0
    init() {}

    func bump(by amount: Int) -> Int {
        value += amount
        return value
    }
}

final class Remote: Sendable {
    init() async throws {}

    func ping() async throws -> String { "pong" }
}

@MainActor final class Board {
    init() {}

    func title() -> String { "Board" }
}
