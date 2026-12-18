@testable import ErgonAdd
import Foundation
import Testing

/// Every file under `root`, by relative path. Two snapshots are equal when the folder is byte for byte the same.
private func snapshot(_ root: URL) -> [String: Data] {
    var out: [String: Data] = [:]
    let base = root.resolvingSymlinksInPath().path
    for case let path as String in FileManager.default.enumerator(atPath: base) ?? FileManager.DirectoryEnumerator() {
        if let data = FileManager.default.contents(atPath: base + "/" + path) { out[path] = data }
    }
    return out
}

@Suite("ergon remove --all")
struct RemoveAllTests {
    private static let hours = "Sources/Timesheet/Timesheet.swift#Timesheet.hoursLogged(on:)"
    private static let invoice = "Sources/Timesheet/Timesheet.swift#Timesheet.invoiceTotal(for:hourlyRate:)"

    /// Package.swift files as developers write them: no dependencies, some on several lines, some on one.
    private static let packages: [String] = [
        "",
        """
        // swift-tools-version: 6.1
        import PackageDescription

        let package = Package(
            name: "Timesheet",
            platforms: [.macOS(.v14)],
            dependencies: [
                .package(url: "https://github.com/apple/swift-collections.git", from: "1.1.0"),
            ],
            targets: [
                .executableTarget(
                    name: "Timesheet",
                    dependencies: [
                        .product(name: "Collections", package: "swift-collections"),
                    ]
                )
            ]
        )

        """,
        """
        // swift-tools-version: 6.1
        import PackageDescription
        let package = Package(name: "Timesheet", platforms: [.macOS(.v14)], dependencies: [.package(url: "https://github.com/apple/swift-collections.git", from: "1.1.0")],
                              targets: [.executableTarget(name: "Timesheet", dependencies: ["Other"]), .target(name: "Other")])

        """,
        """
        // swift-tools-version: 6.1
        import PackageDescription
        let package = Package(
            name: "Timesheet",
            platforms: [.macOS(.v14)],
            dependencies: [],
            targets: [
                .executableTarget(name: "Timesheet", dependencies: [], path: "Sources/Timesheet")
            ]
        )
        """,
        """
        // swift-tools-version: 6.1
        import PackageDescription
        let package = Package(
            name: "Timesheet",
            platforms: [.macOS(.v14)],
            dependencies: [
            ],
            targets: [.executableTarget(name: "Timesheet", dependencies: [
                "Other"
            ]), .target(name: "Other")]
        )

        """,
    ]

    @Test(arguments: packages.indices)
    func aSwiftPackageGoesBackByteForByte(_ index: Int) throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        if !Self.packages[index].isEmpty { try fixture.write("Package.swift", Self.packages[index]) }
        let before = snapshot(fixture.root)
        try fixture.add(Self.hours, .read)
        try fixture.add(Self.invoice, .read)
        #expect(snapshot(fixture.root) != before)

        let workspace = try fixture.workspace
        let plan = try workspace.planRemoveAll()
        #expect(plan.packageRestored)
        #expect(plan.changes.last?.path == "ergon.json" && plan.changes.last?.new == nil)
        try workspace.apply(plan.changes, manifest: plan.manifest)
        let after = snapshot(fixture.root)
        #expect(after == before, "differs in: \(Set(after.keys).symmetricDifference(before.keys).sorted() + before.keys.filter { after[$0] != nil && after[$0] != before[$0] }.sorted())")
        // Nothing left to remove.
        #expect(throws: AddError.self) { try workspace.planRemoveAll() }
    }

    @Test(arguments: shapes.map(\.name) + ["Plain"])
    func anXcodeProjectGoesBackByteForByte(_ name: String) throws {
        let fixture = try XcodeFixture(name)
        defer { fixture.cleanUp() }
        let id = shapes.first { $0.name == name }?.id ?? "Plain/Greeting.swift#greeting(for:)"
        let before = snapshot(fixture.root)
        try fixture.add(id)
        #expect(snapshot(fixture.root) != before)
        let workspace = try fixture.workspace
        let plan = try workspace.planRemoveAll()
        try workspace.apply(plan.changes, manifest: plan.manifest)
        let after = snapshot(fixture.root)
        #expect(after == before, "differs in: \(Set(after.keys).symmetricDifference(before.keys).sorted() + before.keys.filter { after[$0] != nil && after[$0] != before[$0] }.sorted())")
    }

    @Test func editedErgonLinesAreCutAndReportedAndTheDevelopersCodeIsNamed() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.add(Self.hours, .read)
        // The developer reformatted the dependency and wrote a hook of their own.
        let package = try #require(fixture.read("Package.swift"))
        try #require(package.contains(#".product(name: "ErgonMCP", package: "ergon")"#))
        try fixture.write("Package.swift", package.replacingOccurrences(of: #".product(name: "ErgonMCP", package: "ergon")"#,
                                                                         with: #".product(name: "ErgonMCP", package: "ergon"), "Extra""#))
        try fixture.write("Sources/Timesheet/Hooks.swift", "import ErgonMCP\n// @ErgonAction(.read)\nfunc mine() {}\n")
        let workspace = try fixture.workspace
        let plan = try workspace.planRemoveAll()
        #expect(!plan.packageRestored)
        #expect(plan.leftovers.contains { $0.contains("still imports Ergon") && $0.contains("Hooks.swift") })
        #expect(plan.leftovers.contains { $0.contains("@ErgonAction") })
        try workspace.apply(plan.changes, manifest: plan.manifest)
        let after = try #require(fixture.read("Package.swift"))
        #expect(!after.contains("ErgonMCP") && !after.contains(".package(") && after.contains("\"Extra\""))
        #expect(fixture.read("Sources/Timesheet/Hooks.swift") != nil)
        #expect(fixture.read("ergon.json") == nil)
    }

    @Test func aGeneratedFileEditedByHandStopsTheRemovalBeforeAnythingIsWritten() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.add(Self.hours, .read)
        let path = "Sources/Timesheet/ErgonActions.generated.swift"
        try fixture.write(path, try #require(fixture.read(path)) + "\n// mine\n")
        let before = snapshot(fixture.root)
        #expect(throws: AddError.self) { try fixture.workspace.planRemoveAll() }
        #expect(snapshot(fixture.root) == before)
        // --force is the developer saying the edit can go.
        #expect(try fixture.workspace.planRemoveAll(force: true).changes.contains { $0.path == path && $0.new == nil })
    }

    @Test func aDependencyAddedAfterErgonKeepsItsSeparator() throws {
        let start = """
        // swift-tools-version: 6.1
        import PackageDescription
        let package = Package(
            name: "App",
            targets: [
                .executableTarget(name: "App", dependencies: ["Other"])
            ]
        )

        """
        let dependency = ErgonManifest.Dependency.remote(url: "https://example.com/ergon.git", branch: "main")
        let added = try addErgonDependency(start, targetName: "App", dependency: dependency, root: "/nowhere")
        // The developer appends one more after ergon's.
        let product = #".product(name: "ErgonMCP", package: "ergon")"#
        try #require(added.contains(product + "]"))
        let edited = added.replacingOccurrences(of: product + "]", with: product + #", "Extra"]"#)
        let removed = try removeErgonDependency(edited, targetName: "App", dependency: dependency, root: "/nowhere", commas: nil)
        #expect(!removed.exact)
        #expect(removed.text.contains(#"dependencies: ["Other", "Extra"]"#), "\(removed.text)")
    }
}

@Suite struct DeploymentNoteTests {
    @Test func aPackageBelowMacOS14IsToldThePaneNeeds14AndHowItWasVerified() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.write("Package.swift", """
        // swift-tools-version: 6.1
        import PackageDescription
        let package = Package(name: "Timesheet", platforms: [.macOS(.v13)], targets: [.executableTarget(name: "Timesheet")])

        """)
        try fixture.add("Sources/Timesheet/Timesheet.swift#Timesheet.hoursLogged(on:)", .read)
        let notes = try fixture.workspace.deploymentNotes(try #require(try fixture.workspace.loadManifest()))
        #expect(notes.count == 2)
        #expect(notes[0].contains("macOS 13") && notes[0].contains("needs macOS 14"))
        #expect(notes[1].contains("not been run on a real macOS 13"))
    }
}
