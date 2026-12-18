import Foundation

/// One block of tracked work.
struct Entry: Codable, Equatable, Sendable {
    var project: String
    var day: String
    var minutes: Int
    var note: String
}

/// The app's own data. Entries live in a JSON file in Application Support.
struct Timesheet: Sendable {
    var entries: [Entry]

    static func load(from url: URL = Timesheet.defaultURL) -> Timesheet {
        guard let data = try? Data(contentsOf: url),
            let entries = try? JSONDecoder().decode([Entry].self, from: data)
        else { return Timesheet(entries: Timesheet.sample) }
        return Timesheet(entries: entries)
    }

    static var defaultURL: URL {
        URL.applicationSupportDirectory.appending(path: "Timesheet/entries.json")
    }

    /// Project names in first-logged order.
    func projects() -> [String] {
        var seen: [String] = []
        for entry in entries where !seen.contains(entry.project) { seen.append(entry.project) }
        return seen
    }

    /// Hours logged on a project, rounded to a quarter hour.
    func hoursLogged(on project: String) -> Double {
        let minutes = entries.filter { $0.project.caseInsensitiveCompare(project) == .orderedSame }
            .reduce(0) { $0 + $1.minutes }
        return (Double(minutes) / 15).rounded() * 15 / 60
    }

    /// The billable amount for a project at an hourly rate in whole currency units.
    func invoiceTotal(for project: String, hourlyRate: Int) -> Int {
        Int((hoursLogged(on: project) * Double(hourlyRate)).rounded())
    }

    /// Entries already logged on the same project and day as a proposed entry.
    func overlapping(with entry: Entry) -> [Entry] {
        entries.filter { $0.day == entry.day && $0.project.caseInsensitiveCompare(entry.project) == .orderedSame }
    }

    static let sample: [Entry] = [
        Entry(project: "Acme", day: "2026-12-14", minutes: 95, note: "Kickoff and scope"),
        Entry(project: "Acme", day: "2026-12-15", minutes: 160, note: "Billing screen"),
        Entry(project: "Northwind", day: "2026-12-15", minutes: 45, note: "Bug triage"),
        Entry(project: "Acme", day: "2026-12-16", minutes: 50, note: "Review"),
    ]
}
