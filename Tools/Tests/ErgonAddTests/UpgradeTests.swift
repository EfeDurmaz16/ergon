import Foundation
import Testing
@testable import ErgonAdd

private let repository = "https://github.com/EfeDurmaz16/ergon.git"

@Suite("Upgrade")
struct UpgradeTests {
    @Test func localCheckoutBecomesTheRepositoryAndBack() throws {
        // A checkout folder that is not called `ergon`, as a contributor's often is not.
        let fixture = try Fixture(ergonFolder: "ergon-clients")
        defer { fixture.cleanUp() }
        try fixture.add(hoursID, .read)
        let before = try #require(fixture.read("Package.swift"))
        let workspace = try fixture.workspace
        // ergon.json holds the path as `ergon add` resolved it.
        let checkout = try #require(try workspace.loadManifest()?.ergon.path)
        let local = ".package(name: \"ergon\", path: \"\(checkout)\")"
        #expect(before.contains(local))

        let plan = try workspace.upgrade(to: .remote(url: repository, branch: "main"))
        #expect(plan.changes.map(\.path) == ["Package.swift", "ergon.json"])
        #expect(plan.steps.count == 1)
        try workspace.apply(plan.changes, manifest: plan.manifest)

        // One line of Package.swift differs, and nothing else in it.
        let after = try #require(fixture.read("Package.swift"))
        #expect(after == before.replacingOccurrences(of: local, with: ".package(url: \"\(repository)\", branch: \"main\")"))
        #expect(try workspace.loadManifest()?.ergon == .remote(url: repository, branch: "main"))
        #expect(try workspace.upgrade(to: .remote(url: repository, branch: "main")).changes.isEmpty)
        #expect(try workspace.upgrade().changes.isEmpty)

        // A tagged version in place of the branch touches the same line again.
        let tagged = try workspace.upgrade(to: .remote(url: repository, from: "0.2.0"))
        #expect(tagged.changes.first?.new?.contains(".package(url: \"\(repository)\", from: \"0.2.0\")") == true)

        // Back to the checkout: the file is byte for byte what `ergon add` wrote.
        let back = try workspace.upgrade(to: .local(path: checkout))
        try workspace.apply(back.changes, manifest: back.manifest)
        #expect(fixture.read("Package.swift") == before)
    }

    @Test func productFollowsARepositoryWithAnotherName() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.add(hoursID, .read)
        let plan = try fixture.workspace.upgrade(to: .remote(url: "https://example.com/me/ergon-fork.git", branch: "main"))
        let package = try #require(plan.changes.first { $0.path == "Package.swift" }?.new)
        // SwiftPM names a URL package after the last path component, so the product line must follow.
        #expect(package.contains(".product(name: \"ErgonMCP\", package: \"ergon-fork\")"))
        #expect(!package.contains("package: \"ergon\")"))
    }

    @Test func aPackageFileThatLostTheErgonLineIsNotGuessedAt() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.add(hoursID, .read)
        let package = try #require(fixture.read("Package.swift"))
        let checkout = try #require(try fixture.workspace.loadManifest()?.ergon.path)
        let local = ".package(name: \"ergon\", path: \"\(checkout)\")"
        #expect(package.contains(local))

        // Already edited by hand to the new source: only ergon.json is behind.
        try fixture.write("Package.swift", package.replacingOccurrences(of: local, with: ".package(url: \"\(repository)\", branch: \"main\")"))
        #expect(try fixture.workspace.upgrade(to: .remote(url: repository, branch: "main")).changes.map(\.path) == ["ergon.json"])

        // Pointing somewhere ergon.json does not know about: no line to replace, so nothing is written.
        try fixture.write("Package.swift", package.replacingOccurrences(of: local, with: ".package(path: \"../elsewhere\")"))
        #expect(throws: AddError.self) { try fixture.workspace.upgrade(to: .remote(url: repository, branch: "main")) }
        #expect(fixture.read("Package.swift")?.contains("../elsewhere") == true)
    }

    @Test func manifestFormatStepsRunInOrderAndANewerFileIsRefused() throws {
        let old = #"{ "version": 1, "app": "Timesheet" }"#
        #expect(try Workspace.migrateManifest(old).steps.isEmpty)
        #expect(try Workspace.migrateManifest(old).text == old)

        let rename = ManifestMigration(from: 1, summary: "app is now name") { object in
            object["name"] = object.removeValue(forKey: "app")
        }
        let stamp = ManifestMigration(from: 2, summary: "adds a stamp") { $0["stamp"] = true }
        let moved = try Workspace.migrateManifest(old, migrations: [stamp, rename], current: 3)
        #expect(moved.steps == ["ergon.json version 1 to 2: app is now name", "ergon.json version 2 to 3: adds a stamp"])
        let object = try #require(try JSONSerialization.jsonObject(with: Data(moved.text.utf8)) as? [String: Any])
        #expect(object["version"] as? Int == 3)
        #expect(object["name"] as? String == "Timesheet")
        #expect(object["app"] == nil)
        #expect(object["stamp"] as? Bool == true)

        // A file from a newer ergon: say so and name the fix; never rewrite it downwards.
        #expect(throws: AddError.self) { try Workspace.migrateManifest(#"{ "version": 2 }"#) }
        // A gap in the chain stops before anything is changed.
        #expect(throws: AddError.self) { try Workspace.migrateManifest(old, migrations: [stamp], current: 3) }
    }

    @Test func anXcodeProjectMovesToTheRepositoryAndBack() throws {
        let fixture = try XcodeFixture("Plain")
        defer { fixture.cleanUp() }
        try fixture.add("Plain/Greeting.swift#greeting(for:)")
        let file = "Plain.xcodeproj/project.pbxproj"
        let local = try #require(fixture.read(file))
        let links = local.components(separatedBy: "ErgonMCP").count
        let workspace = try fixture.workspace

        let out = try workspace.upgrade(to: .remote(url: repository, branch: "main"))
        #expect(Set(out.changes.map(\.path)) == [file, "ergon.json"])
        try workspace.apply(out.changes, manifest: out.manifest)
        let remote = try #require(fixture.read(file))
        #expect(remote.contains(repository) && remote.contains("kind = branch;"))
        #expect(!remote.contains("XCLocalSwiftPackageReference"))
        // The app still links the product: a swapped reference that lost it would build and then fail to import.
        #expect(remote.components(separatedBy: "ErgonMCP").count == links)
        #expect(try workspace.upgrade(to: .remote(url: repository, branch: "main")).changes.isEmpty)

        let back = try workspace.upgrade(to: .local(path: fixture.ergon.path))
        try workspace.apply(back.changes, manifest: back.manifest)
        let again = try #require(fixture.read(file))
        #expect(again.contains("XCLocalSwiftPackageReference") && again.contains("/ergon") && !again.contains(repository))
        #expect(again.components(separatedBy: "ErgonMCP").count == links)
    }

    @Test func aCheckoutPathTypedRelativeToTheShellIsResolvedForAnXcodeProject() throws {
        let fixture = try XcodeFixture("Plain")
        defer { fixture.cleanUp() }
        try fixture.add("Plain/Greeting.swift#greeting(for:)")
        let workspace = try fixture.workspace
        let out = try workspace.upgrade(to: .remote(url: repository, branch: "main"))
        try workspace.apply(out.changes, manifest: out.manifest)

        // As typed in a shell that is somewhere else than the project.
        let typed = relative(fixture.ergon.path, to: FileManager.default.currentDirectoryPath)
        try #require(!typed.hasPrefix("/"))
        let back = try workspace.upgrade(to: .local(path: typed))
        #expect(back.manifest.ergon.path == fixture.ergon.standardizedFileURL.path)
        try workspace.apply(back.changes, manifest: back.manifest)
        let project = try #require(fixture.read("Plain.xcodeproj/project.pbxproj"))
        let wanted = relative(fixture.ergon.standardizedFileURL.path, to: workspace.root)
        #expect(project.contains("relativePath = \(wanted);") || project.contains("relativePath = \"\(wanted)\";"))
    }

    @Test func anXcodeManifestWithoutItsProjectIsRefusedNotHalfUpgraded() throws {
        let fixture = try XcodeFixture("Plain")
        defer { fixture.cleanUp() }
        try fixture.add("Plain/Greeting.swift#greeting(for:)")
        let workspace = try fixture.workspace
        var manifest = try #require(try workspace.loadManifest())
        manifest.target.project = nil
        manifest.target.name = nil
        try manifest.encoded().write(to: fixture.root.appendingPathComponent("ergon.json"), atomically: true, encoding: .utf8)
        #expect { try workspace.upgrade(to: .remote(url: repository, branch: "main")) } throws: { error in
            "\(error)".contains("does not record this app's Xcode project")
        }
        // Bringing the generated files up to date needs no project file, so it still works.
        _ = try workspace.upgrade()
    }

    @Test func aMissingCheckoutUnderAnotherNameIsStillTakenOutOfTheProject() throws {
        let fixture = try XcodeFixture("Plain")
        defer { fixture.cleanUp() }
        try fixture.add("Plain/Greeting.swift#greeting(for:)")
        let workspace = try fixture.workspace
        let file = fixture.root.appendingPathComponent("Plain.xcodeproj/project.pbxproj")
        // The project was set up on another Mac, where the checkout was ~/ergon-clients.
        let gone = "/nowhere/ergon-clients"
        var manifest = try #require(try workspace.loadManifest())
        let here = relative(try #require(manifest.ergon.path), to: workspace.root)
        let text = try String(contentsOf: file, encoding: .utf8)
        try #require(text.contains(here))
        try text.replacingOccurrences(of: "relativePath = \(here);", with: "relativePath = \(gone);")
            .replacingOccurrences(of: "relativePath = \"\(here)\";", with: "relativePath = \(gone);")
            .write(to: file, atomically: true, encoding: .utf8)
        manifest.ergon = .local(path: gone)
        try manifest.encoded().write(to: fixture.root.appendingPathComponent("ergon.json"), atomically: true, encoding: .utf8)

        let out = try workspace.upgrade(to: .remote(url: repository, branch: "main"))
        try workspace.apply(out.changes, manifest: out.manifest)
        let after = try String(contentsOf: file, encoding: .utf8)
        #expect(after.contains(repository))
        #expect(!after.contains("XCLocalSwiftPackageReference") && !after.contains("ergon-clients"))
    }

    @Test func anErgonLineUnderAnotherSpellingIsNotAddedTwice() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        // Written by hand before the first `ergon add`, relative to the package.
        let package = try #require(fixture.read("Package.swift"))
        try #require(package.contains("targets: ["))
        try fixture.write("Package.swift", package.replacingOccurrences(of: "targets: [", with: "dependencies: [\n        .package(name: \"ergon\", path: \"../ergon\"),\n    ],\n    targets: [", options: [], range: package.range(of: "targets: [")))
        // `ergon add --ergon-path` with the absolute spelling of the same folder.
        try fixture.add("Sources/Timesheet/Timesheet.swift#Timesheet.hoursLogged(on:)", .read)
        let after = try #require(fixture.read("Package.swift"))
        #expect(after.components(separatedBy: ".package(").count == 2, "one package line, not two")
        #expect(after.contains(#".package(name: "ergon", path: "../ergon")"#))
        #expect(after.contains(#".product(name: "ErgonMCP", package: "ergon")"#))

        // ergon.json holds the absolute spelling; upgrade must still find the relative line.
        let workspace = try fixture.workspace
        let plan = try workspace.upgrade(to: .remote(url: repository, branch: "main"))
        try workspace.apply(plan.changes, manifest: plan.manifest)
        let moved = try #require(fixture.read("Package.swift"))
        #expect(moved.contains(repository) && !moved.contains("../ergon"))
        #expect(moved.components(separatedBy: ".package(").count == 2)
    }

    @Test func aRelativeCheckoutPathStaysRelativeToThePackage() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let workspace = try fixture.workspace
        // As typed in a shell: relative to where the command runs.
        let typed = relative(fixture.ergon.path, to: FileManager.default.currentDirectoryPath)
        try #require(!typed.hasPrefix("/"))
        let manifest = try workspace.add(AddRequest(candidateID: "Sources/Timesheet/Timesheet.swift#Timesheet.hoursLogged(on:)",
                                                    effect: .read, ergonPath: typed))
        #expect(manifest.ergon.path == "../ergon")
        try workspace.apply(try workspace.plan(manifest), manifest: manifest)
        #expect(try #require(fixture.read("Package.swift")).contains(#".package(name: "ergon", path: "../ergon")"#))
        // An absolute path is kept as given.
        let other = try Fixture()
        defer { other.cleanUp() }
        let absolute = try other.workspace.add(AddRequest(candidateID: "Sources/Timesheet/Timesheet.swift#Timesheet.hoursLogged(on:)",
                                                          effect: .read, ergonPath: other.ergon.path))
        #expect(absolute.ergon.path?.hasPrefix("/") == true)
    }
}
