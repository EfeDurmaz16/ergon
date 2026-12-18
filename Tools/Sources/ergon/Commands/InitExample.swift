import Foundation

/// `ergon init --example`: a small Mac app with no Ergon in it, for trying the tool without a
/// project at hand. Two reads and one marked write, in a Swift package that builds on its own.
enum ExampleApp {
    static let name = "Pantry"
    /// Spelled in two parts: the compiler looks for this attribute in every file of the tool itself.
    private static let entryAttribute = "@" + "main"

    static let files: [(path: String, text: String)] = [
        ("Package.swift", """
        // swift-tools-version: 6.1
        import PackageDescription

        // A sample app made by `ergon init --example`. It has no Ergon code of its own.
        let package = Package(
            name: "Pantry",
            platforms: [.macOS(.v14)],
            targets: [
                .executableTarget(name: "Pantry")
            ]
        )

        """),
        ("Sources/Pantry/PantryApp.swift", """
        import SwiftUI

        \(entryAttribute)
        struct PantryApp: App {
            @State private var items = Pantry.items()

            var body: some Scene {
                WindowGroup("Pantry") {
                    List(items, id: \\.self) { item in
                        LabeledContent(item, value: String(Pantry.count(of: item)))
                    }
                    .frame(minWidth: 320, minHeight: 240)
                    .onReceive(NotificationCenter.default.publisher(for: Pantry.changed)) { _ in items = Pantry.items() }
                }
            }
        }

        """),
        ("Sources/Pantry/Pantry.swift", """
        import Foundation

        /// What is in the kitchen cupboard. One name per line in a text file in Application Support.
        enum Pantry {
            static let changed = Notification.Name("PantryChanged")

            private static var file: URL {
                URL.applicationSupportDirectory.appending(path: "Pantry/items.txt")
            }

            private static func all() -> [String] {
                guard let text = try? String(contentsOf: file, encoding: .utf8) else { return ["rice", "rice", "lentils", "olive oil"] }
                return text.split(separator: "\\n").map(String.init)
            }

            /// The different things in the pantry, in the order they were first added.
            static func items() -> [String] {
                var seen: [String] = []
                for item in all() where !seen.contains(item) { seen.append(item) }
                return seen
            }

            /// How many of one thing are in the pantry.
            static func count(of item: String) -> Int {
                all().filter { $0.caseInsensitiveCompare(item) == .orderedSame }.count
            }

            /// Put one more of a thing in the pantry.
            // @ErgonAction(.write)
            static func add(item: String) throws {
                let list = all() + [item]
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try list.joined(separator: "\\n").write(to: file, atomically: true, encoding: .utf8)
                NotificationCenter.default.post(name: changed, object: nil)
            }
        }

        """),
    ]

    /// Writes the sample into `folder`, which must be missing or empty. Nothing is overwritten.
    static func create(in folder: String) throws {
        let manager = FileManager.default
        if let existing = try? manager.contentsOfDirectory(atPath: folder), !existing.filter({ $0 != ".DS_Store" }).isEmpty {
            throw ExampleError("\(folder) is not empty. --example writes a new app: name a new folder with --project, or remove this one.")
        }
        for file in files {
            let path = folder + "/" + file.path
            try manager.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try file.text.write(toFile: path, atomically: true, encoding: .utf8)
        }
    }
}

struct ExampleError: Error, CustomStringConvertible {
    var description: String
    init(_ description: String) { self.description = description }
}
