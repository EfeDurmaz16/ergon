import Foundation
import Testing
@testable import ErgonAdd
import ErgonScan

// Fixture projects in Fixtures/Xcode were written by tuist/XcodeProj 9.17.8 and build with
// `xcodebuild` unchanged: Plain (one SwiftUI app), Multi (two apps and a test bundle),
// Packages (an AppKit app with @NSApplicationMain and an existing local package), Nested (the
// project one folder down, in Mac/) and Pods (a CocoaPods-style Shop.xcworkspace holding the app
// project and Pods/Pods.xcodeproj, a shared Shop scheme, and a DEVELOPMENT_TEAM).
// Golden diffs live next to them as <Fixture>.add.diff. Set ERGON_UPDATE_GOLDEN=1 to rewrite them.

private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/Xcode")
private let repositoryRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

/// A copy of one fixture project next to a stub ergon checkout, in a temporary folder.
struct XcodeFixture {
    /// `xcodeSandboxNotes` for a fixture with greeting-like first candidate added.
    static func notes(_ name: String) throws -> [String] {
        let fixture = try XcodeFixture(name)
        defer { fixture.cleanUp() }
        try fixture.add(greetingID)
        let workspace = try fixture.workspace
        return workspace.xcodeSandboxNotes(try #require(try workspace.loadManifest()))
    }

    let base: URL
    let root: URL
    let ergon: URL

    init(_ name: String, realErgon: Bool = false) throws {
        let fm = FileManager.default
        // Builds go to the test's temporary folder, never to ~/Library/Caches/Ergon.
        setenv("ERGON_BUILD_CACHE", fm.temporaryDirectory.appendingPathComponent("ergon-build-cache").path, 0)
        base = fm.temporaryDirectory.appendingPathComponent("ergon-xcode-\(UUID().uuidString)")
        root = base.appendingPathComponent(name)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        try fm.copyItem(at: fixtures.appendingPathComponent(name), to: root)
        if realErgon {
            ergon = repositoryRoot
        } else {
            ergon = base.appendingPathComponent("ergon")
            try fm.createDirectory(at: ergon.appendingPathComponent("Sources/ErgonMCP"), withIntermediateDirectories: true)
        }
    }

    /// `project` is what `--project` would pass, relative to the fixture: a folder or an .xcodeproj.
    var project: String?

    var workspace: Workspace { get throws { try Workspace(root: project.map { root.appendingPathComponent($0).path } ?? root.path) } }

    func read(_ path: String) -> String? { try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }
    func write(_ path: String, _ text: String) throws {
        try text.write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8)
    }

    func plan(_ id: String, target: String? = nil, scheme: String? = nil, configuration: String? = nil,
              url: String? = nil, branch: String? = nil) throws -> (ErgonManifest, [FileChange]) {
        let workspace = try self.workspace
        var request = AddRequest(candidateID: id, effect: .read, target: target, ergonPath: url == nil ? ergon.path : nil,
                                 ergonURL: url, ergonBranch: branch)
        (request.scheme, request.configuration) = (scheme, configuration)
        let manifest = try workspace.add(request)
        return (manifest, try workspace.plan(manifest))
    }

    @discardableResult
    func add(_ id: String, target: String? = nil, scheme: String? = nil, configuration: String? = nil,
             url: String? = nil, branch: String? = nil) throws -> [FileChange] {
        let (manifest, changes) = try plan(id, target: target, scheme: scheme, configuration: configuration, url: url, branch: branch)
        try workspace.apply(changes, manifest: manifest)
        return changes
    }

    /// What `ergon upgrade` does to the project: point ergon.json at another package, then plan.
    @discardableResult
    func move(to dependency: ErgonManifest.Dependency) throws -> [FileChange] {
        let workspace = try self.workspace
        var manifest = try #require(try workspace.loadManifest())
        manifest.ergon = dependency
        let changes = try workspace.plan(manifest)
        try workspace.apply(changes, manifest: manifest)
        return changes
    }

    func remove(_ name: String) throws {
        let workspace = try self.workspace
        let manifest = try workspace.remove(name: name)
        try workspace.apply(try workspace.plan(manifest), manifest: manifest)
    }

    /// The checkout as `ergon add` records it: with links resolved (/var is /private/var).
    var ergonRealPath: String { (try? Workspace(root: ergon.path).root) ?? ergon.path }

    func cleanUp() {
        if let workspace = try? workspace { try? workspace.removeXcodeBuildCache() }
        try? FileManager.default.removeItem(at: base)
    }

    /// A fixture with `ergon add` done the way `shape` says: `--project`, `--target`, `--scheme`, `--configuration`.
    static func added(_ shape: XcodeShape, realErgon: Bool = false, url: String? = nil, branch: String? = nil) throws -> XcodeFixture {
        var fixture = try XcodeFixture(shape.name, realErgon: realErgon)
        fixture.project = shape.project
        try fixture.add(shape.id, target: shape.target, scheme: shape.scheme, configuration: shape.configuration, url: url, branch: branch)
        return fixture
    }

    /// The project file ergon.json names, relative to the fixture, as the checked-in copy has it.
    func projectFile() throws -> String {
        let workspace = try self.workspace
        let project = try #require(try workspace.loadManifest()?.target.project)
        let resolved = try #require(realpath(root.path, nil))
        defer { free(resolved) }
        let below = String(workspace.root.dropFirst(String(cString: resolved).count))
        return (below.isEmpty ? "" : String(below.dropFirst()) + "/") + project + "/project.pbxproj"
    }
}

/// One way to run the first `ergon add` on a fixture.
struct XcodeShape: Sendable, CustomTestStringConvertible {
    var name: String
    var id: String
    var tool: String
    var target: String? = nil
    var project: String? = nil
    var scheme: String? = nil
    var configuration: String? = nil
    var testDescription: String { [name, project, scheme, configuration].compactMap { $0 }.joined(separator: " ") }
}

/// Gives every target of the fixture's project a team, as a shipping app has.
func teamUp(_ fixture: XcodeFixture, _ project: String) throws {
    let path = project + ".xcodeproj/project.pbxproj"
    try fixture.write(path, try #require(fixture.read(path)).replacingOccurrences(
        of: "PRODUCT_BUNDLE_IDENTIFIER = ", with: "DEVELOPMENT_TEAM = ABCDE12345;\n\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = "))
}

/// Compares the project.pbxproj diff of `changes` with Fixtures/Xcode/<golden>.
private func expectGolden(_ changes: [FileChange], project: String, golden: String) throws {
    let change = try #require(changes.first { $0.path == project + "/project.pbxproj" })
    let url = fixtures.appendingPathComponent(golden)
    if ProcessInfo.processInfo.environment["ERGON_UPDATE_GOLDEN"] == "1" {
        try change.diff.write(to: url, atomically: true, encoding: .utf8)
    }
    let expected = try String(contentsOf: url, encoding: .utf8)
    #expect(change.diff == expected)
}

private let ergonRepository = "https://github.com/EfeDurmaz16/ergon.git"
private let greetingID = "Plain/Greeting.swift#greeting(for:)"
private let wordsID = "Editor/Words.swift#wordCount(of:)"
private let titleID = "Notes/Titles.swift#title(of:)"
private let shoutID = "Mac/Nested/Shout.swift#shout(_:)"
private let dollarsID = "Shop/Prices.swift#dollars(cents:)"
private let studioID = "Studio/Tempo.swift#bpm(beat:)"

/// Project shapes beyond the hand-made five. Gen, Mixed, MenuBar, Sandboxed and Helpers were
/// written by XcodeGen 2.45.4 from the project.yml next to each. Tuisted is shaped by hand like
/// `tuist generate` output (Project.swift next to it); tuist itself was not run.
let shapes: [(name: String, id: String, tool: String)] = [
    ("Gen", "Sources/Twice.swift#twice(_:)", "twice"),                       // XcodeGen, SwiftUI @main
    ("Mixed", "Mixed/Loud.swift#loud(_:)", "loud"),                          // Objective-C and Swift, bridging header, @NSApplicationMain
    ("MenuBar", "MenuBar/Length.swift#length(of:)", "length"),               // LSUIElement, MenuBarExtra
    ("Sandboxed", "Sandboxed/Reverse.swift#reversed(_:)", "reversed"),       // App Sandbox and hardened runtime
    ("Helpers", "Helpers/Lines.swift#lineCount(of:)", "lineCount"),          // a share extension and a login item app
    ("Tuisted", "App/Sources/Initials.swift#initials(of:)", "initials"),     // Tuist shape: App/Sources, Derived/, Info.plist file
    ("Reader", "ReaderKit/Summary.swift#summary(of:)", "summary"),           // the action is in a framework target the app embeds
    ("Signed", "Signed/Totals.swift#total(of:)", "total"),                   // a team, Developer ID, a profile, paid entitlements
    ("Synced", "Kit/plugins/Store.swift#Store.exist(key:)", "exist"),        // Xcode 16 folders, the action in an embedded framework
]

/// Every Xcode fixture, with what the first `ergon add` needs for it. Suite is a workspace of two
/// projects, each added on its own; Studio has two app targets, and schemes and configurations
/// beyond Debug.
let everyFixture: [XcodeShape] =
    [.init(name: "Plain", id: greetingID, tool: "greeting"), .init(name: "Multi", id: wordsID, tool: "wordCount", target: "Editor"),
     .init(name: "Packages", id: titleID, tool: "title"), .init(name: "Nested", id: shoutID, tool: "shout"),
     .init(name: "Pods", id: dollarsID, tool: "dollars")]
    + shapes.map { XcodeShape(name: $0.name, id: $0.id, tool: $0.tool) }
    + [.init(name: "Suite", id: "Mail/Inbox.swift#replies(in:)", tool: "replies", project: "Mail/Mail.xcodeproj"),
       .init(name: "Suite", id: "Chat/Mentions.swift#mentions(in:)", tool: "mentions", project: "Chat/Chat.xcodeproj"),
       .init(name: "Studio", id: studioID, tool: "bpm", target: "Studio", scheme: "Studio Beta", configuration: "Beta"),
       .init(name: "Studio", id: studioID, tool: "bpm", target: "Studio", scheme: "Studio Release", configuration: "Release"),
       .init(name: "Studio", id: "Recorder/Takes.swift#takeName(_:)", tool: "takeName", target: "Recorder")]

@Suite("ergon add on Xcode projects")
struct XcodeProjectTests {
    @Test func plainAppGetsThePackageTheProductAndTheGeneratedFiles() throws {
        let fixture = try XcodeFixture("Plain")
        defer { fixture.cleanUp() }
        let changes = try fixture.add(greetingID)
        try expectGolden(changes, project: "Plain.xcodeproj", golden: "Plain.add.diff")
        #expect(Set(changes.map(\.path)) == ["Plain/ErgonActions.generated.swift", "Plain/ErgonEntry.generated.swift",
                                             "Plain/PlainApp.swift", "Plain.xcodeproj/project.pbxproj", "ergon.json"])
        let workspace = try fixture.workspace
        let manifest = try #require(try workspace.loadManifest())
        #expect(manifest.target == .init(kind: .xcode, name: "Plain", path: "Plain", project: "Plain.xcodeproj", product: "Plain"))
        #expect(manifest.app == "Plain")
        let edited = try #require(fixture.read("Plain.xcodeproj/project.pbxproj"))
        #expect(edited.contains("relativePath = ../ergon;"))
        #expect(edited.contains("ErgonEntry.generated.swift in Sources"))
        #expect(workspace.xcodeBinary(manifest) == workspace.xcodeBuildFolder + "/Debug/Plain.app/Contents/MacOS/Plain")
        #expect(!workspace.xcodeBuildFolder.hasPrefix(workspace.root + "/"))  // outside the source tree, where SwiftLint looks
    }

    @Test func addingAgainChangesNothing() throws {
        let fixture = try XcodeFixture("Plain")
        defer { fixture.cleanUp() }
        try fixture.add(greetingID)
        #expect(try fixture.add(greetingID).isEmpty)
        let workspace = try fixture.workspace
        #expect(try workspace.plan(try #require(try workspace.loadManifest())).isEmpty)
    }

    @Test func dryRunPlansTheDiffAndWritesNothing() throws {
        let fixture = try XcodeFixture("Plain")
        defer { fixture.cleanUp() }
        let original = fixture.read("Plain.xcodeproj/project.pbxproj")
        let (_, changes) = try fixture.plan(greetingID)
        let project = try #require(changes.first { $0.path == "Plain.xcodeproj/project.pbxproj" })
        #expect(project.diff.contains("ErgonMCP in Frameworks"))
        // Only additions: nothing the developer wrote is rewritten.
        #expect(!project.diff.split(separator: "\n").contains { $0.hasPrefix("-") && !$0.hasPrefix("---") })
        #expect(fixture.read("Plain.xcodeproj/project.pbxproj") == original)
        #expect(fixture.read("ergon.json") == nil)
    }

    @Test(arguments: [("Plain", greetingID, "greeting", nil as String?), ("Multi", wordsID, "wordCount", "Editor"),
                      ("Packages", titleID, "title", nil), ("Nested", shoutID, "shout", nil), ("Pods", dollarsID, "dollars", nil)])
    func removingTheLastActionRestoresTheProject(name: String, id: String, tool: String, target: String?) throws {
        let fixture = try XcodeFixture(name)
        defer { fixture.cleanUp() }
        let pods = fixture.read("Pods/Pods.xcodeproj/project.pbxproj")
        try fixture.add(id, target: target)
        let manifest = try #require(try fixture.workspace.loadManifest())
        let project = try #require(manifest.target.project)
        let folder = manifest.target.path
        try fixture.remove(tool)
        #expect(fixture.read("Pods/Pods.xcodeproj/project.pbxproj") == pods)
        let before = try String(contentsOf: fixtures.appendingPathComponent(name + "/" + project + "/project.pbxproj"), encoding: .utf8)
        #expect(fixture.read(project + "/project.pbxproj") == before)
        #expect(fixture.read(folder + "/ErgonActions.generated.swift") == nil)
        #expect(fixture.read(folder + "/ErgonEntry.generated.swift") == nil)
    }

    /// `ergon add` then `ergon remove`: the project file is byte for byte what it was, on every fixture.
    @Test(arguments: everyFixture)
    func addThenRemoveRestoresTheProject(shape: XcodeShape) throws {
        let fixture = try XcodeFixture.added(shape)
        defer { fixture.cleanUp() }
        let project = try fixture.projectFile()
        let before = try String(contentsOf: fixtures.appendingPathComponent(shape.name + "/" + project), encoding: .utf8)
        #expect(fixture.read(project) != before)
        try fixture.remove(shape.tool)
        #expect(fixture.read(project) == before)
    }

    /// `ergon upgrade` between every kind of source, then `ergon remove`: the project file is the
    /// developer's again, byte for byte, on every fixture. Pods' own project is never touched.
    @Test(arguments: everyFixture)
    func upgradeThenRemoveRestoresTheProject(shape: XcodeShape) throws {
        for start in [nil, "main"] as [String?] {
            let fixture = try XcodeFixture.added(shape, url: start.map { _ in ergonRepository }, branch: start)
            defer { fixture.cleanUp() }
            let pods = try? String(contentsOf: fixtures.appendingPathComponent(shape.name + "/Pods/Pods.xcodeproj/project.pbxproj"), encoding: .utf8)
            let project = try fixture.projectFile()
            let before = try String(contentsOf: fixtures.appendingPathComponent(shape.name + "/" + project), encoding: .utf8)
            for source in [ErgonManifest.Dependency.remote(url: ergonRepository, branch: "main"),
                           .remote(url: ergonRepository, branch: "release"),
                           .remote(url: ergonRepository, from: "0.2.0"),
                           .local(path: fixture.ergonRealPath),
                           .remote(url: ergonRepository, branch: "main")] {
                try fixture.move(to: source)
                #expect(try fixture.move(to: source).isEmpty, "\(shape.testDescription): moving to \(source) twice changed the project")
            }
            try fixture.remove(shape.tool)
            #expect(fixture.read(project) == before, "\(shape.testDescription) from \(start ?? "a checkout")")
            #expect(fixture.read("Pods/Pods.xcodeproj/project.pbxproj") == pods)
        }
    }

    @Test(arguments: shapes)
    func projectShapeGetsOnlyAdditionsAndRemoveRestoresIt(name: String, id: String, tool: String) throws {
        let fixture = try XcodeFixture(name)
        defer { fixture.cleanUp() }
        let project = name + ".xcodeproj/project.pbxproj"
        let before = try #require(fixture.read(project))
        let changes = try fixture.add(id)
        try expectGolden(changes, project: name + ".xcodeproj", golden: name + ".add.diff")
        let diff = try #require(changes.first { $0.path == project }).diff
        #expect(!diff.split(separator: "\n").contains { $0.hasPrefix("-") && !$0.hasPrefix("---") }, "\(diff)")
        #expect(try fixture.add(id).isEmpty)
        try fixture.remove(tool)
        #expect(fixture.read(project) == before)
    }

    @Test func extensionAndLoginItemMoveUnderTheTestBundleID() throws {
        let fixture = try XcodeFixture("Helpers")
        defer { fixture.cleanUp() }
        try teamUp(fixture, "Helpers")
        let changes = try fixture.add(shapes[4].id)
        // Only the app target is edited, chosen without --target: Launcher is its login item.
        let manifest = try #require(try fixture.workspace.loadManifest())
        #expect(manifest.target.name == "Helpers")
        let diff = try #require(changes.first { $0.path == "Helpers.xcodeproj/project.pbxproj" }).diff
        let added = diff.split(separator: "\n").filter { $0.hasPrefix("+") && !$0.hasPrefix("+++") }
        #expect(!added.isEmpty && !added.contains { $0.contains("Share") || $0.contains("Launcher") }, "\(diff)")
        let command = try #require(try fixture.workspace.xcodeBuildCommand(manifest))
        #expect(command.contains(" 'ERGON_BUNDLE_ID_Helpers=dev.ergon.fixture.Helpers.ergon-test' 'ERGON_BUNDLE_ID_Launcher=dev.ergon.fixture.Helpers.ergon-test.Launcher' 'ERGON_BUNDLE_ID_Share=dev.ergon.fixture.Helpers.ergon-test.Share' CODE_SIGNING_ALLOWED=NO "), "\(command)")
    }

    @Test func localCheckoutMovesToTheRepositoryAndBack() throws {
        let fixture = try XcodeFixture("Plain")
        defer { fixture.cleanUp() }
        let path = "Plain.xcodeproj/project.pbxproj"
        try fixture.add(greetingID)
        let local = try #require(fixture.read(path))
        let linked = try #require(local.split(separator: "\n").first { $0.contains("ErgonMCP in Frameworks */ = {") })
        let changes = try fixture.move(to: .remote(url: ergonRepository, branch: "main"))
        try expectGolden(changes, project: "Plain.xcodeproj", golden: "Plain.remote.diff")
        let remote = try #require(fixture.read(path))
        #expect(remote.contains("kind = branch;") && remote.contains("branch = main;") && !remote.contains("XCLocalSwiftPackageReference"))
        // The product stays on the target, linked by the same build file.
        #expect(remote.contains(String(linked)))
        #expect(remote.contains("package = ") && remote.contains("productName = ErgonMCP;"))
        #expect(try fixture.move(to: .remote(url: ergonRepository, branch: "main")).isEmpty)
        // A version instead of the branch changes the requirement in place.
        let versioned = try fixture.move(to: .remote(url: ergonRepository, from: "0.2.0"))
        let body = try #require(versioned.first { $0.path == path }).diff
        #expect(body.contains("+\t\t\t\tkind = upToNextMajorVersion;") && body.contains("+\t\t\t\tminimumVersion = 0.2.0;"), "\(body)")
        // And back to the checkout: the project is what the first add wrote.
        try fixture.move(to: .local(path: fixture.ergonRealPath))
        #expect(fixture.read(path) == local)
        #expect(try fixture.move(to: .local(path: fixture.ergonRealPath)).isEmpty)
    }

    @Test func repositoryMovesToALocalCheckoutAndOtherPackagesStay() throws {
        let fixture = try XcodeFixture("Packages")
        defer { fixture.cleanUp() }
        let path = "Notes.xcodeproj/project.pbxproj"
        let original = try #require(fixture.read(path))
        // `ergon add --ergon-url ... --ergon-branch main`: no tag is needed to resolve.
        let changes = try fixture.add(titleID, url: ergonRepository, branch: "main")
        try expectGolden(changes, project: "Notes.xcodeproj", golden: "Packages.remote.diff")
        #expect(try fixture.workspace.loadManifest()?.ergon == .remote(url: ergonRepository, branch: "main"))
        let swapped = try fixture.move(to: .local(path: fixture.ergonRealPath))
        try expectGolden(swapped, project: "Notes.xcodeproj", golden: "Packages.local.diff")
        let local = try #require(fixture.read(path))
        #expect(local.contains("relativePath = Packages/NotesKit;") && local.contains("relativePath = ../ergon;"))
        #expect(!local.contains("XCRemoteSwiftPackageReference") && local.contains("ErgonMCP in Frameworks"))
        #expect(try fixture.move(to: .local(path: fixture.ergonRealPath)).isEmpty)
        try fixture.remove("title")
        #expect(fixture.read(path) == original)
    }

    @Test func branchNeedsARepository() throws {
        let fixture = try XcodeFixture("Plain")
        defer { fixture.cleanUp() }
        let workspace = try fixture.workspace
        #expect { try workspace.add(AddRequest(candidateID: greetingID, effect: .read, ergonPath: fixture.ergon.path, ergonBranch: "main")) } throws: {
            ($0 as? AddError)?.description.contains("cannot be combined") == true
        }
        #expect { try workspace.add(AddRequest(candidateID: greetingID, effect: .read, ergonURL: ergonRepository, ergonFrom: "0.1.0", ergonBranch: "main")) } throws: {
            ($0 as? AddError)?.description == "Pass --ergon-from <version> or --ergon-branch <name>, not both."
        }
    }

    @Test func aTeamProfileAndPaidEntitlementsBuildUnsignedAndSayWhatIsDropped() throws {
        let fixture = try XcodeFixture("Signed")
        defer { fixture.cleanUp() }
        let path = "Signed.xcodeproj/project.pbxproj"
        let original = try #require(fixture.read(path))
        try fixture.add("Signed/Totals.swift#total(of:)")
        let workspace = try fixture.workspace
        let plan = try #require(workspace.xcodeBuild(try workspace.loadManifest()!))
        #expect(plan.command.contains("CODE_SIGNING_ALLOWED=NO"))
        let reason = try #require(plan.notes.first)
        for part in ["signs with team ABCDE12345 (DEVELOPMENT_TEAM)", "signs as \"Developer ID Application\" (CODE_SIGN_IDENTITY)",
                     "uses the provisioning profile Signed Developer ID", "runs in the App Sandbox (Signed.entitlements)"] {
            #expect(reason.contains(part), "\(part)")
        }
        #expect(plan.notes.dropFirst().first == "Unsigned, the build has none of the entitlements in Signed.entitlements: com.apple.developer.aps-environment, com.apple.developer.icloud-container-identifiers, keychain-access-groups need your team's provisioning profile, so the app cannot use them in this build; the App Sandbox is off, so receipts go where `ergon call` and `ergon log` look; com.apple.security.cs.allow-jit is a hardened runtime exception, and the build has no hardened runtime; com.apple.security.application-groups, com.apple.security.files.user-selected.read-write, com.apple.security.network.client only open the sandbox, which is off. The project's signing settings stay as they are; only the command line differs.")
        // The signing settings on disk are the developer's: add changes none of them.
        let added = try #require(fixture.read(path))
        for line in original.split(separator: "\n") where line.contains("CODE_SIGN") || line.contains("DEVELOPMENT_TEAM") || line.contains("PROVISIONING") {
            #expect(added.contains(String(line)))
        }
    }

    @Test func aBrokenOrMissingEntitlementsFileIsNamed() throws {
        // A malformed entitlements file: Xcode signs with none of its keys and says nothing.
        // This is why a locally signed variant once showed only get-task-allow.
        let fixture = try XcodeFixture("Signed")
        defer { fixture.cleanUp() }
        try fixture.add("Signed/Totals.swift#total(of:)")
        let workspace = try fixture.workspace
        let file = "Signed/Signed.entitlements"
        let text = try #require(fixture.read(file))
        try fixture.write(file, text.replacingOccurrences(of: "<key>keychain-access-groups</key>", with: ""))
        var notes = try #require(workspace.xcodeBuild(try workspace.loadManifest()!)).notes
        #expect(notes.contains("Signed.entitlements is not a valid property list (plutil -lint Signed/Signed.entitlements shows where). Xcode signs the app with none of its entitlements and does not say so."), "\(notes)")
        try FileManager.default.removeItem(at: fixture.root.appendingPathComponent(file))
        notes = try #require(workspace.xcodeBuild(try workspace.loadManifest()!)).notes
        #expect(notes.contains("CODE_SIGN_ENTITLEMENTS names Signed/Signed.entitlements, which is not in the project folder, so xcodebuild stops."), "\(notes)")
        try fixture.write(file, text)
        notes = try #require(workspace.xcodeBuild(try workspace.loadManifest()!)).notes
        #expect(!notes.contains { $0.contains("not a valid property list") || $0.contains("which is not in the project folder") })
    }

    @Test func noTeamButAnIdentityOrPaidEntitlementsStillBuildsUnsigned() throws {
        let fixture = try XcodeFixture("Signed")
        defer { fixture.cleanUp() }
        let path = "Signed.xcodeproj/project.pbxproj"
        // Automatic signing, no team, no sandbox: Xcode refuses iCloud without a development certificate.
        let lines = try #require(fixture.read(path)).split(separator: "\n", omittingEmptySubsequences: false)
        let noTeam = lines.filter { !$0.contains("DEVELOPMENT_TEAM") && !$0.contains("PROVISIONING_PROFILE") && !$0.contains("CODE_SIGN_IDENTITY") }
        try fixture.write(path, noTeam.joined(separator: "\n"))
        let entitlements = try #require(fixture.read("Signed/Signed.entitlements"))
        try fixture.write("Signed/Signed.entitlements", entitlements.replacingOccurrences(of: "<key>com.apple.security.app-sandbox</key>\n\t<true/>\n", with: ""))
        try fixture.add("Signed/Totals.swift#total(of:)")
        let workspace = try fixture.workspace
        let plan = try #require(workspace.xcodeBuild(try workspace.loadManifest()!))
        #expect(plan.command.contains("CODE_SIGNING_ALLOWED=NO"))
        #expect(plan.notes.first?.contains("has entitlements that need a team's provisioning profile (com.apple.developer.aps-environment, com.apple.developer.icloud-container-identifiers, keychain-access-groups)") == true, "\(plan.notes)")
        // A Developer ID identity alone, with nothing else, needs the certificate too.
        try fixture.write("Signed/Signed.entitlements", "<plist version=\"1.0\"><dict/></plist>")
        try fixture.write(path, noTeam.joined(separator: "\n").replacingOccurrences(of: "CODE_SIGN_STYLE = Manual;", with: "CODE_SIGN_STYLE = Manual;\n\t\t\t\tCODE_SIGN_IDENTITY = \"Developer ID Application\";"))
        let identity = try #require(workspace.xcodeBuild(try workspace.loadManifest()!))
        #expect(identity.notes.first?.hasPrefix("Signed signs as \"Developer ID Application\" (CODE_SIGN_IDENTITY), which needs that certificate in your keychain.") == true, "\(identity.notes)")
    }

    @Test func severalSchemesForTheTargetNeedScheme() throws {
        let fixture = try XcodeFixture("Studio")
        defer { fixture.cleanUp() }
        let workspace = try fixture.workspace
        // Two shared schemes run Studio and neither is named after it: ergon does not pick one.
        #expect { try fixture.plan(studioID, target: "Studio") } throws: {
            ($0 as? AddError)?.description == "Pass --scheme <name>. Shared schemes that run Studio: Studio Beta, Studio Release."
        }
        #expect(try workspace.xcodeChoiceNeeded(target: nil, scheme: nil) == .target(["Recorder", "Studio"]))
        #expect(try workspace.xcodeChoiceNeeded(target: "Studio", scheme: nil) == .scheme(target: "Studio", ["Studio Beta", "Studio Release"]))
        #expect(try workspace.xcodeChoiceNeeded(target: "Recorder", scheme: nil) == nil)
        #expect { try fixture.plan(studioID, target: "Studio", scheme: "Recorder") } throws: {
            ($0 as? AddError)?.description == "No shared scheme named Recorder runs Studio. Shared schemes that do: Studio Beta, Studio Release."
        }
        #expect { try fixture.plan(studioID, target: "Studio", scheme: "Studio Beta", configuration: "Gamma") } throws: {
            ($0 as? AddError)?.description == "Studio.xcodeproj has no build configuration named Gamma. It has: Beta, Debug, Release."
        }
        try fixture.add(studioID, target: "Studio", scheme: "Studio Beta", configuration: "Beta")
        let manifest = try #require(try workspace.loadManifest())
        #expect(manifest.target.scheme == "Studio Beta" && manifest.target.configuration == "Beta")
        let command = try #require(workspace.xcodeBuildCommand(manifest))
        #expect(command.contains("-scheme 'Studio Beta' -configuration Beta "), "\(command)")
        #expect(try #require(workspace.xcodeBinary(manifest)).hasSuffix("/Beta/Studio.app/Contents/MacOS/Studio"))
        // A later add can change the configuration, and keeps the scheme.
        try fixture.add(studioID, configuration: "Release")
        let changed = try #require(try workspace.loadManifest())
        #expect(changed.target.scheme == "Studio Beta" && changed.target.configuration == "Release")
        #expect(try #require(workspace.xcodeBuildCommand(changed)).contains("-configuration Release "))
        // A file only the other app target compiles cannot be called from this one.
        #expect { try fixture.plan("Recorder/Takes.swift#takeName(_:)") } throws: {
            ($0 as? AddError)?.description.hasPrefix("Recorder/Takes.swift is not compiled by the app target Studio") == true
        }
    }

    @Test func aFrameworkFolderTargetIsImportedAndItsOneLineGroupsStayAsTheyWere() throws {
        let fixture = try XcodeFixture("Synced")
        defer { fixture.cleanUp() }
        // Kit compiles every file under Kit/ (a PBXFileSystemSynchronizedRootGroup), so plugins/Store.swift is in Kit.
        let changes = try fixture.add("Kit/plugins/Store.swift#Store.exist(key:)")
        #expect(fixture.read("Synced/" + Workspace.actionsFile)?.contains("import Kit\n") == true)
        let diff = try #require(changes.first { $0.path == "Synced.xcodeproj/project.pbxproj" }).diff
        #expect(!diff.contains("PBXFileSystemSynchronizedRootGroup"), "\(diff)")
        // Kit and Disk are built by the project and signed with the app: no vendor, no unsigned build.
        let workspace = try fixture.workspace
        #expect(try #require(workspace.xcodeBuild(try workspace.loadManifest()!)).notes.isEmpty)
        // Also when the product's reference is not in the build products folder, as in Stats.
        let path = "Synced.xcodeproj/project.pbxproj"
        let text = try #require(fixture.read(path))
        let relocated = text.replacingOccurrences(of: "path = Disk.framework; sourceTree = BUILT_PRODUCTS_DIR;", with: "path = Disk.framework; sourceTree = \"<group>\";")
        #expect(relocated != text)
        try fixture.write(path, relocated)
        #expect(try #require(workspace.xcodeBuild(try workspace.loadManifest()!)).notes.isEmpty)
    }

    @Test func anActionInAFrameworkIsImportedAndMustBePublic() throws {
        let fixture = try XcodeFixture("Reader")
        defer { fixture.cleanUp() }
        let id = "ReaderKit/Summary.swift#summary(of:)"
        let original = try #require(fixture.read("ReaderKit/Summary.swift"))
        try fixture.write("ReaderKit/Summary.swift", original.replacingOccurrences(of: "public func", with: "func"))
        #expect { try fixture.plan(id) } throws: {
            ($0 as? AddError)?.description == "summary is in the ReaderKit framework, and the generated code is in the app target Reader. Make it public, then run ergon add again."
        }
        try fixture.write("ReaderKit/Summary.swift", original)
        try fixture.add(id)
        let actions = try #require(fixture.read("Reader/" + Workspace.actionsFile))
        #expect(actions.contains("import ReaderKit\n"))
        // ReaderKit is built and signed with the app, so the build is not sent unsigned for it.
        let workspace = try fixture.workspace
        let manifest = try #require(try workspace.loadManifest())
        #expect(try #require(workspace.xcodeBuild(manifest)).notes.isEmpty)
    }

    @Test func aWorkspaceOfSeveralProjectsNeedsProject() throws {
        var fixture = try XcodeFixture("Suite")
        defer { fixture.cleanUp() }
        #expect { try fixture.plan("Mail/Mail/Inbox.swift#replies(in:)") } throws: {
            ($0 as? AddError)?.description == "Found Chat/Chat.xcodeproj, Mail/Mail.xcodeproj. Pass --project <path to the .xcodeproj> to pick one."
        }
        // Each project gets its own ergon.json, next to it.
        fixture.project = "Mail/Mail.xcodeproj"
        try fixture.add("Mail/Inbox.swift#replies(in:)")
        fixture.project = "Chat/Chat.xcodeproj"
        try fixture.add("Chat/Mentions.swift#mentions(in:)")
        #expect(fixture.read("Mail/ergon.json")?.contains("\"replies\"") == true)
        #expect(fixture.read("Chat/ergon.json")?.contains("\"mentions\"") == true)
        #expect(fixture.read("ergon.json") == nil)
    }

    @Test func severalAppTargetsNeedTarget() throws {
        let fixture = try XcodeFixture("Multi")
        defer { fixture.cleanUp() }
        #expect { try fixture.plan(wordsID) } throws: {
            ($0 as? AddError)?.description == "Pass --target <name>. App targets in Multi.xcodeproj: Editor, Viewer"
        }
        #expect { try fixture.plan(wordsID, target: "EditorTests") } throws: {
            ($0 as? AddError)?.description.contains("no app target named EditorTests") == true
        }
        let changes = try fixture.add(wordsID, target: "Editor")
        try expectGolden(changes, project: "Multi.xcodeproj", golden: "Multi.add.diff")
        let manifest = try #require(try fixture.workspace.loadManifest())
        #expect(manifest.target.name == "Editor" && manifest.entry?.file == "Editor/EditorApp.swift")
    }

    @Test func existingLocalPackagesAndLegacyEntryAreKept() throws {
        let fixture = try XcodeFixture("Packages")
        defer { fixture.cleanUp() }
        let changes = try fixture.add(titleID)
        try expectGolden(changes, project: "Notes.xcodeproj", golden: "Packages.add.diff")
        let edited = try #require(fixture.read("Notes.xcodeproj/project.pbxproj"))
        #expect(edited.contains("relativePath = Packages/NotesKit;") && edited.contains("productName = NotesKit;"))
        #expect(fixture.read("Notes/AppDelegate.swift") == "import Cocoa\n\nclass AppDelegate: NSObject, NSApplicationDelegate {}\n")
        #expect(fixture.read("Notes/ErgonEntry.generated.swift")?.contains("AppDelegate.main()") == true)
    }

    @Test func handEditsToTheProjectSurviveAndAreNotUndone() throws {
        let fixture = try XcodeFixture("Plain")
        defer { fixture.cleanUp() }
        try fixture.add(greetingID)
        let path = "Plain.xcodeproj/project.pbxproj"
        // The developer changes a build setting in Xcode after ergon ran.
        let edited = try #require(fixture.read(path)).replacingOccurrences(of: "SWIFT_VERSION = 5.0;", with: "SWIFT_VERSION = 6.0;")
        try fixture.write(path, edited)
        #expect(try fixture.add(greetingID).isEmpty)
        #expect(fixture.read(path) == edited)
        // The developer unlinks ErgonMCP by hand; the next plan puts back only that line.
        let unlinked = edited.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.contains("ErgonMCP in Frameworks */,") }.joined(separator: "\n")
        try fixture.write(path, unlinked)
        let workspace = try fixture.workspace
        let changes = try workspace.plan(try #require(try workspace.loadManifest()))
        #expect(changes.map(\.path) == [path])
        let body = changes[0].diff.split(separator: "\n").filter { !$0.hasPrefix("+++") && !$0.hasPrefix("---") }
        #expect(body.filter { $0.hasPrefix("+") }.count == 1 && !body.contains { $0.hasPrefix("-") }, "\(changes[0].diff)")
    }

    @Test func oldDeploymentTargetIsRefusedBeforeAnythingIsWritten() throws {
        let fixture = try XcodeFixture("Plain")
        defer { fixture.cleanUp() }
        let path = "Plain.xcodeproj/project.pbxproj"
        try fixture.write(path, try #require(fixture.read(path)).replacingOccurrences(
            of: "MACOSX_DEPLOYMENT_TARGET = 14.0;", with: "MACOSX_DEPLOYMENT_TARGET = 10.13;"))
        #expect { try fixture.plan(greetingID) } throws: {
            ($0 as? AddError)?.description.contains("deploys to macOS 10.13 (MACOSX_DEPLOYMENT_TARGET), and ErgonMCP needs macOS 13.0") == true
        }
        #expect(fixture.read("ergon.json") == nil)
    }

    @Test func aDeploymentTargetFromAnIncludedXcconfigIsRefusedToo() throws {
        // IINA and AltTab: the pbxproj has no MACOSX_DEPLOYMENT_TARGET, an included .xcconfig does.
        let fixture = try XcodeFixture("Configured")
        defer { fixture.cleanUp() }
        #expect(fixture.read("Configured.xcodeproj/project.pbxproj")?.contains("MACOSX_DEPLOYMENT_TARGET") == false)
        #expect { try fixture.plan("Configured/Echo.swift#echo(_:)") } throws: {
            ($0 as? AddError)?.description.contains("deploys to macOS 12.0 (MACOSX_DEPLOYMENT_TARGET)") == true
        }
        #expect(fixture.read("ergon.json") == nil)
        // The target's own setting wins over its .xcconfig, as in Xcode.
        let path = "Configured.xcodeproj/project.pbxproj"
        try fixture.write(path, try #require(fixture.read(path)).replacingOccurrences(
            of: "PRODUCT_BUNDLE_IDENTIFIER = dev.ergon.fixture.Configured;", with: "MACOSX_DEPLOYMENT_TARGET = 14.0;\n\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = dev.ergon.fixture.Configured;"))
        _ = try fixture.plan("Configured/Echo.swift#echo(_:)")
    }

    @Test func pluginsAndMacrosGetANoteAndErgonJSONArgumentsReachTheLine() throws {
        let fixture = try XcodeFixture("Plain")
        defer { fixture.cleanUp() }
        try fixture.add(greetingID)
        let path = "Plain.xcodeproj/project.pbxproj"
        // What Xcode writes for a target that runs SwiftLint's build tool plugin, as CodeEdit does.
        try fixture.write(path, try #require(fixture.read(path)) + "\n/* productName = \"plugin:SwiftLintBuildToolPlugin\"; */\n")
        let workspace = try fixture.workspace
        let macros = workspace.xcodeBuildFolder + "/SourcePackages/checkouts/swift-case-paths"
        try FileManager.default.createDirectory(atPath: macros, withIntermediateDirectories: true)
        try ".macro(name: \"CasePathsMacros\")".write(toFile: macros + "/Package.swift", atomically: true, encoding: .utf8)
        var manifest = try #require(try workspace.loadManifest())
        let notes = try #require(workspace.xcodeBuild(manifest)).notes
        #expect(notes.contains { $0.hasPrefix("The project runs the package plugin SwiftLintBuildToolPlugin.") && $0.contains("pass --trust-plugins to ergon build") }, "\(notes)")
        #expect(notes.contains { $0.hasPrefix("The package swift-case-paths declares Swift macros.") && $0.contains("--trust-macros") }, "\(notes)")
        #expect(!notes.contains { $0.contains("xcodebuildArguments") }, "\(notes)")
        // Arguments in ergon.json go on the line, after the folders and before the settings; the
        // trust flags do not: a committed file must not trust code for whoever builds.
        try fixture.write("ergon.json", try #require(fixture.read("ergon.json")).replacingOccurrences(
            of: "\"kind\" : \"xcode\",", with: "\"kind\" : \"xcode\",\n    \"xcodebuildArguments\" : [\"-skipPackagePluginValidation\", \"-skipMacroValidation\", \"OTHER_SWIFT_FLAGS=-D ERGON\"],"))
        manifest = try #require(try workspace.loadManifest())
        #expect(manifest.target.xcodebuildArguments?.count == 3)
        let plan = try #require(workspace.xcodeBuild(manifest))
        #expect(plan.command.contains("/SourcePackages' 'OTHER_SWIFT_FLAGS=-D ERGON' "), "\(plan.command)")
        #expect(!plan.arguments.contains("-skipPackagePluginValidation") && !plan.arguments.contains("-skipMacroValidation"))
        let refusal = try #require(Workspace.xcodeTrustRefusal(manifest))
        #expect(refusal.hasPrefix("ergon.json lists -skipPackagePluginValidation and -skipMacroValidation in \"xcodebuildArguments\".") && refusal.contains("--trust-plugins --trust-macros"))
        #expect(plan.notes.contains(refusal) && plan.notes.count == 3, "\(plan.notes)")
        // From the command line of the person building, they go on the line and silence the notes.
        manifest.target.xcodebuildArguments = ["OTHER_SWIFT_FLAGS=-D ERGON"]
        #expect(Workspace.xcodeTrustRefusal(manifest) == nil)
        let trusted = try #require(workspace.xcodeBuild(manifest, trust: ["-skipPackagePluginValidation", "-skipMacroValidation"]))
        #expect(trusted.command.contains("/SourcePackages' 'OTHER_SWIFT_FLAGS=-D ERGON' -skipPackagePluginValidation -skipMacroValidation "), "\(trusted.command)")
        #expect(trusted.notes.isEmpty, "\(trusted.notes)")
        // A later add keeps the field.
        try fixture.add(greetingID)
        #expect(try workspace.loadManifest()?.target.xcodebuildArguments?.count == 3)
    }

    @Test func argumentsFromErgonJSONNeverReachAShellUnquoted() throws {
        let fixture = try XcodeFixture("Plain")
        defer { fixture.cleanUp() }
        try fixture.add(greetingID)
        let workspace = try fixture.workspace
        var manifest = try #require(try workspace.loadManifest())
        // U+0D4E joins the next scalar into one Character, which Character.isLetter passes.
        let hostile = ["\u{0D4E};", "/bin/sh", "-c", "id > /tmp/poc", "$(id)", "Debug"]
        manifest.target.xcodebuildArguments = hostile
        manifest.target.configuration = "\u{0D4E};id"
        let plan = try #require(workspace.xcodeBuild(manifest))
        #expect(plan.command.contains(" '\u{0D4E};' /bin/sh -c 'id > /tmp/poc' '$(id)' Debug "), "\(plan.command)")
        #expect(plan.command.contains(" -configuration '\u{0D4E};id' "), "\(plan.command)")
        // What runs is the list: each element arrives as it is, one argument each.
        #expect(plan.arguments.first == "xcodebuild")
        #expect(plan.arguments.joined(separator: "\u{0}").contains(hostile.joined(separator: "\u{0}")))
        #expect(plan.arguments.contains("\u{0D4E};id"))
        #expect(!plan.arguments.contains { $0.contains("'") })
    }

    @Test func argumentsThatPickWhatRunsAreApprovedOncePerSet() throws {
        let fixture = try XcodeFixture("Plain")
        defer { fixture.cleanUp() }
        try fixture.add(greetingID)
        let workspace = try fixture.workspace
        var manifest = try #require(try workspace.loadManifest())
        manifest.target.xcodebuildArguments = ["GCC_TREAT_WARNINGS_AS_ERRORS=NO", "-quiet"]
        #expect(Workspace.xcodeArgumentsNeedingApproval(manifest) == [])
        manifest.target.xcodebuildArguments = ["SWIFT_EXEC=/tmp/x", "CC=cc", "-quiet", "-xcconfig", "/tmp/a.xcconfig",
                                               "-toolchain=swift", "SYMROOT=/tmp/out", "LD=/bin/ld", "MY_TOOL_PATH=/tmp/t"]
        let sensitive = ["SWIFT_EXEC=/tmp/x", "CC=cc", "-xcconfig /tmp/a.xcconfig", "-toolchain=swift", "SYMROOT=/tmp/out", "LD=/bin/ld", "MY_TOOL_PATH=/tmp/t"]
        #expect(Workspace.xcodeArgumentsNeedingApproval(manifest) == sensitive)
        #expect(workspace.xcodeArgumentsToApprove(manifest) == sensitive)
        try workspace.approveXcodeArguments(manifest)
        #expect(workspace.xcodeArgumentsToApprove(manifest) == [])
        // The approval is this user's, in the build cache, not in the project.
        #expect(workspace.xcodeApprovalFile.hasPrefix(workspace.xcodeBuildFolder + "/") && !workspace.xcodeApprovalFile.hasPrefix(workspace.root + "/"))
        // A changed set is asked again.
        manifest.target.xcodebuildArguments?.append("CXX=/tmp/evil")
        #expect(workspace.xcodeArgumentsToApprove(manifest) == sensitive + ["CXX=/tmp/evil"])
    }

    @Test func theBinaryPathStaysInTheBuildFolder() throws {
        let fixture = try XcodeFixture("Plain")
        defer { fixture.cleanUp() }
        try fixture.add(greetingID)
        let workspace = try fixture.workspace
        let text = try #require(fixture.read("ergon.json"))
        for (key, value) in [("configuration", "../../../../tmp"), ("product", "../evil"), ("configuration", ".."), ("product", "a/b")] {
            let edited = text.replacingOccurrences(of: "\"kind\" : \"xcode\",", with: "\"kind\" : \"xcode\",\n    \"\(key)\" : \"\(value)\",")
                .replacingOccurrences(of: "\"product\" : \"Plain\",", with: key == "product" ? "" : "\"product\" : \"Plain\",")
            #expect(throws: AddError.self, "\(key) \(value)") { try ErgonManifest.decode(edited) }
        }
        var manifest = try #require(try workspace.loadManifest())
        manifest.target.product = "../../x"
        #expect(workspace.xcodeBinary(manifest) == nil)
        // A link in the build folder to an executable elsewhere is not run.
        manifest.target.product = "Plain"
        let binary = try #require(workspace.xcodeBinary(manifest))
        try FileManager.default.createDirectory(atPath: (binary as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: binary, withDestinationPath: "/bin/sh")
        defer { try? FileManager.default.removeItem(atPath: workspace.xcodeBuildFolder) }
        #expect(workspace.xcodeBinary(manifest) == nil)
        try FileManager.default.removeItem(atPath: binary)
        try "#!/bin/sh\n".write(toFile: binary, atomically: true, encoding: .utf8)
        #expect(workspace.xcodeBinary(manifest) == binary)
    }

    @Test func removeAllReadsOnlyInsideTheProject() throws {
        let fixture = try XcodeFixture("Plain")
        defer { fixture.cleanUp() }
        try fixture.add(greetingID)
        let workspace = try fixture.workspace
        let text = try #require(fixture.read("ergon.json"))
        for path in ["../../../..", "/etc", "Plain/../../x", "~/Library"] {
            let edited = text.replacingOccurrences(of: "\"path\" : \"Plain\"", with: "\"path\" : \"\(path)\"")
            #expect(edited != text)
            try fixture.write("ergon.json", edited)
            #expect(throws: AddError.self, "\(path)") { try workspace.planRemoveAll(force: true) }
        }
        // A folder inside the project that is a link to one outside it.
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("ergon-outside-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createSymbolicLink(atPath: fixture.root.appendingPathComponent("Linked").path, withDestinationPath: outside.path)
        try fixture.write("ergon.json", text.replacingOccurrences(of: "\"path\" : \"Plain\"", with: "\"path\" : \"Linked\""))
        #expect { try workspace.planRemoveAll(force: true) } throws: { ($0 as? AddError)?.description.contains("leads outside") == true }
        try fixture.write("ergon.json", text)
        #expect(try workspace.planRemoveAll(force: true).changes.isEmpty == false)
    }

    @Test func temporaryFoldersGoAtTheEnd() throws {
        let folder = try TemporaryFolders.make("ergon-test")
        #expect(FileManager.default.fileExists(atPath: folder) && TemporaryFolders.registered.contains(folder))
        TemporaryFolders.remove(folder)
        #expect(!FileManager.default.fileExists(atPath: folder) && !TemporaryFolders.registered.contains(folder))
    }

    @Test func aPinOfErgonLeftInPackageResolvedIsNamedWithItsFix() throws {
        let fixture = try XcodeFixture("Plain")
        defer { fixture.cleanUp() }
        try fixture.add(greetingID)
        let workspace = try fixture.workspace
        let manifest = try #require(try workspace.loadManifest())
        #expect(workspace.ergonPinNotes(manifest).isEmpty)
        let resolved = "Plain.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
        try FileManager.default.createDirectory(at: fixture.root.appendingPathComponent((resolved as NSString).deletingLastPathComponent), withIntermediateDirectories: true)
        try fixture.write(resolved, #"{ "pins" : [ { "identity" : "swift-collections", "kind" : "remoteSourceControl", "location" : "https://github.com/apple/swift-collections" } ], "version" : 2 }"#)
        #expect(workspace.ergonPinNotes(manifest).isEmpty)
        try fixture.write(resolved, #"{ "pins" : [ { "identity" : "ergon", "kind" : "remoteSourceControl", "location" : "https://github.com/EfeDurmaz16/ergon" } ], "version" : 2 }"#)
        let notes = workspace.ergonPinNotes(manifest)
        #expect(notes.count == 1 && (notes.first ?? "").hasPrefix(resolved + " still pins ergon. To clear it, in Xcode, File > Packages > Resolve Package Versions, or run xcodebuild -resolvePackageDependencies -project '"), "\(notes)")
        #expect(try workspace.planRemoveAll(force: true).leftovers.contains(notes.first ?? "-"))
        // Version 1 of the format.
        #expect(Workspace.pinsErgon(#"{ "object" : { "pins" : [ { "package" : "ergon", "repositoryURL" : "https://github.com/EfeDurmaz16/ergon.git" } ] }, "version" : 1 }"#))
    }

    @Test func theBaselineBuildsTheCopyEvenWhenTheRootHasAQuote() {
        let root = "/tmp/it's here/App", copy = "/tmp/base/App", folder = "/cache/App-1"
        let arguments = ["xcodebuild", "-project", root + "/App.xcodeproj", "-derivedDataPath", folder + "/DerivedData",
                         "SYMROOT=" + folder, "-xcconfig", root + "/Config/x.xcconfig", "build"]
        let line = Workspace.baselineArguments(arguments, buildFolder: folder, root: root, copy: copy, output: "/tmp/base/build")
        #expect(line == ["xcodebuild", "-project", copy + "/App.xcodeproj", "-derivedDataPath", "/tmp/base/build/DerivedData",
                         "SYMROOT=/tmp/base/build", "-xcconfig", copy + "/Config/x.xcconfig", "build"])
        #expect(!line.contains { $0.contains(root) })
    }

    @Test func whatStopsABuildOnThisMacIsFoundBeforeTheBuild() throws {
        let fixture = try XcodeFixture("Phases")
        defer { fixture.cleanUp() }
        try fixture.add("Phases/Count.swift#count(words:)")
        let workspace = try fixture.workspace
        let manifest = try #require(try workspace.loadManifest())
        let path = "/usr/bin:/bin"  // no swiftlint here
        var problems = workspace.xcodePreflight(manifest, path: path)
        #expect(problems == [.init(kind: .scriptTool, problem: "The \"SwiftLint\" phase of Phases runs swiftlint, which is not installed.",
                                   fix: "brew install swiftlint, or skip it for Ergon builds only: ergon build --stub swiftlint", tool: "swiftlint")])
        #expect(workspace.xcodePreflight(manifest, stubs: ["swiftlint"], path: path).isEmpty)
        // A phase that checks first (`if which swiftlint`) does not fail without it.
        let pbxproj = "Phases.xcodeproj/project.pbxproj"
        let text = try #require(fixture.read(pbxproj))
        try fixture.write(pbxproj, text.replacingOccurrences(of: "shellScript = \"swiftlint lint --quiet\\n\";",
                                                             with: "shellScript = \"if which swiftlint >/dev/null; then swiftlint lint; fi\\n\";"))
        #expect(workspace.xcodePreflight(manifest, path: path).isEmpty)
        // A generator writes code the build needs: no stand-in.
        try fixture.write(pbxproj, text.replacingOccurrences(of: "swiftlint lint --quiet", with: "swiftgen config run"))
        problems = workspace.xcodePreflight(manifest, path: path)
        #expect(problems.map(\.fix) == ["brew install swiftgen"])
        #expect(throws: AddError.self) { try workspace.xcodeStubFolder(["swiftgen"]) }
        // Each run gets a folder of its own with only the tools it asked for, gone afterwards.
        let first = try workspace.xcodeStubFolder(["swiftformat"])
        let second = try workspace.xcodeStubFolder(["swiftlint"])
        #expect(first != second && !second.hasPrefix(workspace.root + "/"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: second) == ["swiftlint"])
        #expect(TemporaryFolders.registered.isSuperset(of: [first, second]))
        TemporaryFolders.remove(first)
        TemporaryFolders.remove(second)
        #expect(!FileManager.default.fileExists(atPath: first) && !FileManager.default.fileExists(atPath: second))
        try fixture.write(pbxproj, text.replacingOccurrences(of: "swiftlint lint --quiet", with: "echo ok"))

        // CocoaPods, Carthage, a missing binary framework and a submodule not checked out.
        try fixture.write("Podfile", "platform :osx, '14.0'\n")
        try fixture.write(".gitmodules", "[submodule \"Vendor/Lib\"]\n\tpath = Vendor/Lib\n\turl = https://example.com/lib.git\n")
        try FileManager.default.createDirectory(at: fixture.root.appendingPathComponent("Vendor/Lib"), withIntermediateDirectories: true)
        try fixture.write("Cartfile", "github \"example/Thing\"\n")
        let withFrameworks = text.replacingOccurrences(of: "swiftlint lint --quiet", with: "echo ok").replacingOccurrences(
            of: "/* End PBXFileReference section */",
            with: "\t\tAAAAAAAAAAAAAAAAAAAAAAA1 /* Thing.xcframework */ = {isa = PBXFileReference; lastKnownFileType = wrapper.xcframework; path = Carthage/Build/Thing.xcframework; sourceTree = \"<group>\"; };\n\t\tAAAAAAAAAAAAAAAAAAAAAAA2 /* Vendor.xcframework */ = {isa = PBXFileReference; lastKnownFileType = wrapper.xcframework; path = Frameworks/Vendor.xcframework; sourceTree = \"<group>\"; };\n/* End PBXFileReference section */")
        try fixture.write(pbxproj, withFrameworks)
        problems = workspace.xcodePreflight(manifest, path: path)
        #expect(problems.map(\.kind) == [.cocoaPods, .carthage, .submodule, .binaryFramework], "\(problems)")
        #expect(problems.first?.fix.hasSuffix("&& pod install") == true)
        #expect(problems.dropFirst().first?.problem == "The project uses Carthage (Cartfile), and Carthage/Build/Thing.xcframework is not built.")
        #expect(problems.dropFirst(2).first?.fix.hasSuffix("submodule update --init --recursive") == true)
        #expect(problems.last?.problem.hasPrefix("The project links Frameworks/Vendor.xcframework, which is not in the folder") == true)
        // Installed Pods that match the lock are fine.
        try fixture.write("Podfile.lock", "PODFILE CHECKSUM: 1\n")
        try FileManager.default.createDirectory(at: fixture.root.appendingPathComponent("Pods"), withIntermediateDirectories: true)
        try fixture.write("Pods/Manifest.lock", "PODFILE CHECKSUM: 2\n")
        #expect(workspace.xcodePreflight(manifest, path: path).first?.problem.hasPrefix("Pods/Manifest.lock does not match") == true)
        try fixture.write("Pods/Manifest.lock", "PODFILE CHECKSUM: 1\n")
        #expect(workspace.xcodePreflight(manifest, path: path).first?.kind == .carthage)
    }

    @Test func aFailedBuildLogIsReadForItsCause() throws {
        let fixture = try XcodeFixture("Plain")
        defer { fixture.cleanUp() }
        let workspace = try fixture.workspace
        let log = """
        PhaseScriptExecution Run\\ SwiftLint /tmp/x/Script-1.sh (in target 'Phases' from project 'Phases')
            /bin/sh -c /tmp/x/Script-1.sh
        /tmp/x/Script-1.sh: line 2: swiftlint: command not found
        Command PhaseScriptExecution failed with a nonzero exit code
        /tmp/x/App.swift:1:8: error: no such module 'Kingfisher'
        ** BUILD FAILED **
        """
        let notes = workspace.xcodeBuildFailureNotes(log: log)
        #expect(notes == [
            "The script phase \"Run SwiftLint\" failed. It runs swiftlint, which is not installed. Install it, or skip it for Ergon builds only: ergon build --stub swiftlint.",
            "The build cannot find the module Kingfisher: a dependency that was never fetched (pod install, carthage bootstrap, git submodule update --init) or a package that did not resolve.",
        ])
        #expect(workspace.xcodeBuildFailureNotes(log: "error: Validate plug-in \"SwiftLintBuildToolPlugin\"").first?.contains("run ergon build --trust-plugins, which adds -skipPackagePluginValidation to that build only") == true)
        #expect(workspace.xcodeBuildFailureNotes(log: "** BUILD FAILED **").isEmpty)
    }

    /// `git init` in the fixture, with `ignored` in .gitignore, and everything else committed.
    private func commit(_ fixture: XcodeFixture, ignoring ignored: String?) throws {
        func git(_ arguments: String...) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-C", fixture.root.path, "-c", "user.name=t", "-c", "user.email=t@example.com"] + arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            #expect(process.terminationStatus == 0, "git \(arguments)")
        }
        try git("init", "-q")
        if let ignored { try fixture.write(".gitignore", ignored + "\n") }
        try git("add", "-A")
        try git("commit", "-qm", "fixture")
    }

    @Test func anXcodeGenProjectThatGitDoesNotKeepNeedsErgonInTheSpecFirst() throws {
        let fixture = try XcodeFixture("Gen")
        defer { fixture.cleanUp() }
        try commit(fixture, ignoring: "*.xcodeproj")
        let id = "Sources/Twice.swift#twice(_:)"
        let original = try #require(fixture.read("Gen.xcodeproj/project.pbxproj"))
        #expect { try fixture.add(id) } throws: { error in
            let text = (error as? AddError)?.description ?? ""
            return text.hasPrefix("Gen.xcodeproj is generated by XcodeGen from project.yml, and git does not keep it")
                && text.contains("packages:\n  Ergon:\n    path: ../ergon\ntargets:\n  Gen:\n    dependencies:\n      - package: Ergon\n        product: ErgonMCP")
                && text.contains("The generated files go in Sources")
        }
        #expect(fixture.read("Gen.xcodeproj/project.pbxproj") == original)
        #expect(fixture.read("ergon.json") == nil)
        // With Ergon in the spec, add goes ahead.
        let spec = try #require(fixture.read("project.yml"))
        try fixture.write("project.yml", spec.replacingOccurrences(of: "    sources: [Sources]", with: "    sources: [Sources]\n    dependencies:\n      - package: Ergon\n        product: ErgonMCP") + "packages:\n  Ergon:\n    path: ../ergon\n")
        try fixture.add(id)
        #expect(fixture.read("ergon.json") != nil)
    }

    @Test func aTuistProjectThatGitDoesNotKeepNeedsErgonInTheSpecFirst() throws {
        let fixture = try XcodeFixture("Tuisted")
        defer { fixture.cleanUp() }
        try commit(fixture, ignoring: "*.xcodeproj\nDerived/")
        #expect { try fixture.add("App/Sources/Initials.swift#initials(of:)") } throws: { error in
            let text = (error as? AddError)?.description ?? ""
            return text.hasPrefix("Tuisted.xcodeproj is generated by Tuist from Project.swift")
                && text.contains("Project(packages: [.local(path: \"../ergon\")])")
                && text.contains("dependencies: [.package(product: \"ErgonMCP\")]")
        }
    }

    @Test func aSpecThatGitKeepsNextToTheProjectGetsANote() throws {
        let fixture = try XcodeFixture("Gen")
        defer { fixture.cleanUp() }
        try commit(fixture, ignoring: nil)
        try fixture.add("Sources/Twice.swift#twice(_:)")
        let workspace = try fixture.workspace
        let notes = try #require(workspace.xcodeBuild(try workspace.loadManifest()!)).notes
        #expect(notes.contains { $0.hasPrefix("project.yml also describes Gen. If you regenerate the project with XcodeGen, Ergon's changes go") }, "\(notes)")
        // A spec that lists other targets only is not this project's.
        #expect(Workspace.yamlTargets("name: X\ntargets:\n  Other:\n    type: application\n    sources: [S]\nschemes:\n  Gen:\n    build: {}\n") == ["Other"])
    }

    @Test func onlyEmptyPackageFoldersGoWithRemoveAll() throws {
        let fixture = try XcodeFixture("Plain")
        defer { fixture.cleanUp() }
        try fixture.add(greetingID)
        let workspace = try fixture.workspace
        let manifest = try #require(try workspace.loadManifest())
        let shared = fixture.root.appendingPathComponent("Plain.xcodeproj/project.xcworkspace/xcshareddata")
        try FileManager.default.createDirectory(at: shared.appendingPathComponent("swiftpm/configuration"), withIntermediateDirectories: true)
        try fixture.write("Plain.xcodeproj/project.xcworkspace/xcshareddata/IDEWorkspaceChecks.plist", "<plist/>")
        #expect(workspace.removeEmptyPackageFolders(manifest) == ["Plain.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/configuration",
                                                                   "Plain.xcodeproj/project.xcworkspace/xcshareddata/swiftpm"])
        #expect(fixture.read("Plain.xcodeproj/project.xcworkspace/xcshareddata/IDEWorkspaceChecks.plist") == "<plist/>")
    }

    @Test func oneSourceFileGoesInAndOutByteForByte() throws {
        let fixture = try XcodeFixture("Plain")
        defer { fixture.cleanUp() }
        let path = "Plain.xcodeproj/project.pbxproj"
        let original = try #require(fixture.read(path))
        try fixture.write("Plain/PlainAnswers.swift", "func answer() -> Int { 42 }\n")
        let workspace = try fixture.workspace
        #expect(try workspace.xcodeAddSource("Plain/PlainAnswers.swift", target: "Plain", project: "Plain.xcodeproj"))
        let added = try #require(fixture.read(path))
        #expect(added.contains("PlainAnswers.swift in Sources") && added.contains("path = PlainAnswers.swift"))
        #expect(try !workspace.xcodeAddSource("Plain/PlainAnswers.swift", target: "Plain", project: "Plain.xcodeproj"))
        #expect(try workspace.xcodeTargets("Plain.xcodeproj").first?.sourceFiles.contains("Plain/PlainAnswers.swift") == true)
        #expect(try workspace.xcodeRemoveSource("Plain/PlainAnswers.swift", target: "Plain", project: "Plain.xcodeproj"))
        #expect(fixture.read(path) == original)
        #expect(try !workspace.xcodeRemoveSource("Plain/PlainAnswers.swift", target: "Plain", project: "Plain.xcodeproj"))
    }

    @Test func aSynchronizedFolderAlreadyHasTheSourceFile() throws {
        let fixture = try XcodeFixture("Synced")
        defer { fixture.cleanUp() }
        let path = "Synced.xcodeproj/project.pbxproj"
        let original = try #require(fixture.read(path))
        try fixture.write("Synced/SyncedAnswers.swift", "func answer() -> Int { 42 }\n")
        let workspace = try fixture.workspace
        #expect(try !workspace.xcodeAddSource("Synced/SyncedAnswers.swift", target: "Synced", project: "Synced.xcodeproj"))
        #expect(fixture.read(path) == original)
    }

    @Test func nonMacTargetIsRefused() throws {
        let fixture = try XcodeFixture("Plain")
        defer { fixture.cleanUp() }
        let path = "Plain.xcodeproj/project.pbxproj"
        try fixture.write(path, try #require(fixture.read(path)).replacingOccurrences(of: "SDKROOT = macosx;", with: "SDKROOT = iphoneos;"))
        #expect { try fixture.plan(greetingID) } throws: { ($0 as? AddError)?.description.contains("builds for iphoneos") == true }
    }

    @Test func theMacAppIsPickedFromIOSAndCatalystTargets() throws {
        let fixture = try XcodeFixture("Platforms")
        defer { fixture.cleanUp() }
        let (manifest, _) = try fixture.plan("Mac/Echo.swift#echoMac(_:)")
        #expect(manifest.target.name == "Mac")
        #expect { try fixture.plan("Phone/Echo.swift#echoPhone(_:)", target: "Phone") } throws: {
            ($0 as? AddError)?.description == "Phone builds for iphoneos. `Phone mcp` runs on macOS only."
        }
        #expect { try fixture.plan("Cat/Echo.swift#echoCat(_:)", target: "Cat") } throws: {
            ($0 as? AddError)?.description.hasPrefix("Cat runs on the Mac through Mac Catalyst (SUPPORTS_MACCATALYST), and ErgonMCP does not build for Mac Catalyst: its context reader (ErgonCore, ContextAppKit.swift) uses AppKit") == true
        }
        // Two Mac apps: the question names them, and says which apps are not for the Mac.
        let path = "Platforms.xcodeproj/project.pbxproj"
        let text = try #require(fixture.read(path))
        try fixture.write(path, text.replacingOccurrences(of: "SDKROOT = iphoneos;", with: "SDKROOT = macosx;"))
        #expect { try fixture.plan("Mac/Echo.swift#echoMac(_:)") } throws: {
            ($0 as? AddError)?.description == "Pass --target <name>. App targets for macOS in Platforms.xcodeproj: Mac, Phone. Not for the Mac: Cat (iphoneos, Mac Catalyst)."
        }
    }

    @Test func aMultiplatformTargetBuildsForTheMac() throws {
        let fixture = try XcodeFixture("Universal")
        defer { fixture.cleanUp() }
        try fixture.add("Both/Echo.swift#echoBoth(_:)")
        let workspace = try fixture.workspace
        let manifest = try #require(try workspace.loadManifest())
        #expect(manifest.target.name == "Both")
        let command = try #require(workspace.xcodeBuildCommand(manifest))
        // No shared scheme: the -target line names the SDK. With one, -destination names macOS.
        #expect(command.contains(" -target 'Both' ") && command.contains(" -sdk macosx "), "\(command)")
        let scheme = try #require(workspace.xcodeBuildCommand({ var m = manifest; m.target.scheme = "Both"; return m }()))
        #expect(scheme.contains(" -scheme 'Both' ") && scheme.contains(" -destination 'generic/platform=macOS' "), "\(scheme)")
    }

    @Test func twoProjectsAreRefused() throws {
        let fixture = try XcodeFixture("Plain")
        defer { fixture.cleanUp() }
        try FileManager.default.copyItem(at: fixture.root.appendingPathComponent("Plain.xcodeproj"),
                                         to: fixture.root.appendingPathComponent("Other.xcodeproj"))
        #expect { try fixture.plan(greetingID) } throws: {
            ($0 as? AddError)?.description.contains("Found Other.xcodeproj, Plain.xcodeproj. Pass --project <path to the .xcodeproj>") == true
        }
        // --project names the one to edit.
        var picked = fixture
        picked.project = "Plain.xcodeproj"
        #expect(try picked.add(greetingID).contains { $0.path == "Plain.xcodeproj/project.pbxproj" })
    }

    @Test func unreadableProjectIsRefused() throws {
        let fixture = try XcodeFixture("Plain")
        defer { fixture.cleanUp() }
        try fixture.write("Plain.xcodeproj/project.pbxproj", "{ this is not a project")
        #expect { try fixture.plan(greetingID) } throws: { ($0 as? AddError)?.description.contains("could not be read") == true }
    }

    @Test func projectOneFolderDownIsFound() throws {
        let fixture = try XcodeFixture("Nested")
        defer { fixture.cleanUp() }
        let changes = try fixture.add(shoutID)
        try expectGolden(changes, project: "Mac/Nested.xcodeproj", golden: "Nested.add.diff")
        let workspace = try fixture.workspace
        let manifest = try #require(try workspace.loadManifest())
        #expect(manifest.target == .init(kind: .xcode, name: "Nested", path: "Mac/Nested", project: "Mac/Nested.xcodeproj", product: "Nested"))
        #expect(manifest.entry?.file == "Mac/Nested/NestedApp.swift")
        // Paths in the project are relative to its own folder, Mac/.
        #expect(fixture.read("Mac/Nested.xcodeproj/project.pbxproj")?.contains("relativePath = ../../ergon;") == true)
        let root = workspace.root
        #expect(workspace.xcodeBuild(manifest).map { XcodeBuildPlan(command: $0.command, notes: $0.notes) } == XcodeBuildPlan(
            command: "xcodebuild -project '\(root)/Mac/Nested.xcodeproj' -target 'Nested' -configuration Debug -IDECustomDerivedDataLocation='\(workspace.xcodeBuildFolder)/DerivedData' OBJROOT='\(workspace.xcodeBuildFolder)/Intermediates' -clonedSourcePackagesDirPath '\(workspace.xcodeBuildFolder)/SourcePackages' COMPILER_INDEX_STORE_ENABLE=NO SYMROOT='\(workspace.xcodeBuildFolder)' build",
            notes: []))
    }

    @Test func projectFlagNamesAProjectInASubfolder() throws {
        let fixture = try XcodeFixture("Nested")
        defer { fixture.cleanUp() }
        // A second project one folder down makes discovery ambiguous.
        try FileManager.default.createDirectory(at: fixture.root.appendingPathComponent("iOS"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixture.root.appendingPathComponent("Mac/Nested.xcodeproj"),
                                         to: fixture.root.appendingPathComponent("iOS/Phone.xcodeproj"))
        #expect { try fixture.plan(shoutID) } throws: {
            ($0 as? AddError)?.description == "Found Mac/Nested.xcodeproj, iOS/Phone.xcodeproj. Pass --project <path to the .xcodeproj> to pick one."
        }
        var picked = fixture
        picked.project = "Mac/Nested.xcodeproj"
        let workspace = try picked.workspace
        #expect(workspace.root == (try fixture.workspace).root + "/Mac")
        try picked.add("Nested/Shout.swift#shout(_:)")
        let manifest = try #require(try workspace.loadManifest())
        #expect(manifest.target.project == "Nested.xcodeproj" && manifest.target.path == "Nested")
        #expect(picked.read("Mac/ergon.json") != nil && fixture.read("iOS/Phone.xcodeproj/project.pbxproj")?.contains("Ergon") == false)
    }

    @Test func podsWorkspaceBuildsWithItsSchemeAndUnsignedForTheTeam() throws {
        let fixture = try XcodeFixture("Pods")
        defer { fixture.cleanUp() }
        let pods = fixture.read("Pods/Pods.xcodeproj/project.pbxproj")
        let changes = try fixture.add(dollarsID)
        try expectGolden(changes, project: "Shop.xcodeproj", golden: "Pods.add.diff")
        // The app project is edited; the Pods project and the workspace are not.
        #expect(!changes.contains { $0.path.hasPrefix("Pods/") || $0.path.hasPrefix("Shop.xcworkspace") })
        #expect(fixture.read("Pods/Pods.xcodeproj/project.pbxproj") == pods)
        let workspace = try fixture.workspace
        let manifest = try #require(try workspace.loadManifest())
        #expect(manifest.target.project == "Shop.xcodeproj")
        let root = workspace.root
        #expect(workspace.xcodeBuild(manifest).map { XcodeBuildPlan(command: $0.command, notes: $0.notes) } == XcodeBuildPlan(
            command: "xcodebuild -workspace '\(root)/Shop.xcworkspace' -scheme 'Shop' -configuration Debug -derivedDataPath '\(workspace.xcodeBuildFolder)/DerivedData' -clonedSourcePackagesDirPath '\(workspace.xcodeBuildFolder)/SourcePackages' 'PRODUCT_BUNDLE_IDENTIFIER=$(ERGON_BUNDLE_ID_$(TARGET_NAME:c99extidentifier):default=$(inherited))' 'ERGON_BUNDLE_ID_Shop=dev.ergon.fixture.Shop.ergon-test' CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=NO SYMROOT='\(workspace.xcodeBuildFolder)' build",
            notes: ["Shop signs with team ABCDE12345 (DEVELOPMENT_TEAM), which needs that team's certificate. The command builds it unsigned as dev.ergon.fixture.Shop.ergon-test, apart from your installed app."]))
    }

    @Test func workspaceWithoutASharedSchemeFallsBackToTheTarget() throws {
        let fixture = try XcodeFixture("Pods")
        defer { fixture.cleanUp() }
        try FileManager.default.removeItem(at: fixture.root.appendingPathComponent("Shop.xcodeproj/xcshareddata"))
        try fixture.add(dollarsID)
        let workspace = try fixture.workspace
        let manifest = try #require(try workspace.loadManifest())
        let plan = try #require(workspace.xcodeBuild(manifest))
        #expect(plan.command.hasPrefix("xcodebuild -project '\(workspace.root)/Shop.xcodeproj' -target 'Shop' -configuration Debug -IDECustomDerivedDataLocation='\(workspace.xcodeBuildFolder)/DerivedData' OBJROOT='\(workspace.xcodeBuildFolder)/Intermediates' -clonedSourcePackagesDirPath '\(workspace.xcodeBuildFolder)/SourcePackages' 'PRODUCT_BUNDLE_IDENTIFIER=$(ERGON_BUNDLE_ID_"))
        #expect(plan.notes.first == "Shop.xcworkspace builds with a shared scheme, and no shared scheme builds Shop. In Xcode: Product > Scheme > Manage Schemes, tick Shared for it, then run ergon add again for the -workspace command.")
    }

    @Test func sharedSchemeOfTheProjectIsUsedOnlyWhenItRunsTheTarget() throws {
        let fixture = try XcodeFixture("Plain")
        defer { fixture.cleanUp() }
        try fixture.add(greetingID)
        let workspace = try fixture.workspace
        let manifest = try #require(try workspace.loadManifest())
        let root = workspace.root
        let plain = "xcodebuild -project '\(root)/Plain.xcodeproj' -target 'Plain' -configuration Debug -IDECustomDerivedDataLocation='\(workspace.xcodeBuildFolder)/DerivedData' OBJROOT='\(workspace.xcodeBuildFolder)/Intermediates' -clonedSourcePackagesDirPath '\(workspace.xcodeBuildFolder)/SourcePackages' COMPILER_INDEX_STORE_ENABLE=NO SYMROOT='\(workspace.xcodeBuildFolder)' build"
        #expect(workspace.xcodeBuild(manifest).map { XcodeBuildPlan(command: $0.command, notes: $0.notes) } == XcodeBuildPlan(command: plain, notes: []))
        let scheme = try String(contentsOf: fixtures.appendingPathComponent("Pods/Shop.xcodeproj/xcshareddata/xcschemes/Shop.xcscheme"), encoding: .utf8)
        let folder = fixture.root.appendingPathComponent("Plain.xcodeproj/xcshareddata/xcschemes")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // A scheme for another target does not count.
        try scheme.write(to: folder.appendingPathComponent("Shop.xcscheme"), atomically: true, encoding: .utf8)
        #expect(workspace.xcodeBuild(manifest)?.command == plain)
        try scheme.replacingOccurrences(of: "Shop", with: "Plain")
            .write(to: folder.appendingPathComponent("Plain App.xcscheme"), atomically: true, encoding: .utf8)
        #expect(workspace.xcodeBuild(manifest)?.command == "xcodebuild -project '\(root)/Plain.xcodeproj' -scheme 'Plain App' -configuration Debug -derivedDataPath '\(workspace.xcodeBuildFolder)/DerivedData' -clonedSourcePackagesDirPath '\(workspace.xcodeBuildFolder)/SourcePackages' COMPILER_INDEX_STORE_ENABLE=NO SYMROOT='\(workspace.xcodeBuildFolder)' build")
    }

    @Test func embeddedVendorFrameworkBuildsUnsigned() throws {
        let fixture = try XcodeFixture("Plain")
        defer { fixture.cleanUp() }
        // An Embed Frameworks phase with Sparkle.framework, as Maccy has, and no team.
        let path = "Plain.xcodeproj/project.pbxproj"
        let embed = """
        objects = {
        \t\tEEEE00000000000000000001 /* Embed Frameworks */ = {isa = PBXCopyFilesBuildPhase; buildActionMask = 2147483647; dstPath = ""; dstSubfolderSpec = 10; files = (EEEE00000000000000000002,); name = "Embed Frameworks"; runOnlyForDeploymentPostprocessing = 0; };
        \t\tEEEE00000000000000000002 = {isa = PBXBuildFile; fileRef = EEEE00000000000000000003; };
        \t\tEEEE00000000000000000003 = {isa = PBXFileReference; lastKnownFileType = wrapper.framework; path = Sparkle.framework; sourceTree = "<group>"; };
        """
        var text = try #require(fixture.read(path)).replacingOccurrences(of: "objects = {", with: embed)
        let phases = try #require(text.range(of: "buildPhases = (\n"))
        text.insert(contentsOf: "\t\t\t\tEEEE00000000000000000001,\n", at: phases.upperBound)
        try fixture.write(path, text)
        try fixture.add(greetingID)
        let workspace = try fixture.workspace
        let manifest = try #require(try workspace.loadManifest())
        let plan = try #require(workspace.xcodeBuild(manifest))
        #expect(plan.command.contains( " 'ERGON_BUNDLE_ID_Plain=dev.ergon.fixture.Plain.ergon-test' CODE_SIGNING_ALLOWED=NO "))
        #expect(plan.notes == ["Plain embeds Sparkle.framework, signed by its vendor, which an ad hoc signed app cannot load. The command builds it unsigned as dev.ergon.fixture.Plain.ergon-test, apart from your installed app."])
    }

    @Test func sandboxedAppBuildsUnsigned() throws {
        let fixture = try XcodeFixture("Plain")
        defer { fixture.cleanUp() }
        // As LocalizationEditor has it: ad hoc signing, and the sandbox in the entitlements file.
        let path = "Plain.xcodeproj/project.pbxproj"
        try fixture.write(path, try #require(fixture.read(path)).replacingOccurrences(
            of: "ENABLE_HARDENED_RUNTIME = YES;", with: "CODE_SIGN_ENTITLEMENTS = Plain/Plain.entitlements;\n\t\t\t\tENABLE_HARDENED_RUNTIME = YES;"))
        try fixture.write("Plain/Plain.entitlements", """
            <?xml version="1.0" encoding="UTF-8"?>
            <plist version="1.0">
            <dict>
            \t<key>com.apple.security.app-sandbox</key>
            \t<true/>
            </dict>
            </plist>

            """)
        try fixture.add(greetingID)
        let workspace = try fixture.workspace
        let manifest = try #require(try workspace.loadManifest())
        let plan = try #require(workspace.xcodeBuild(manifest))
        #expect(plan.command.contains( " 'ERGON_BUNDLE_ID_Plain=dev.ergon.fixture.Plain.ergon-test' CODE_SIGNING_ALLOWED=NO "))
        #expect(plan.notes == ["Plain runs in the App Sandbox (Plain.entitlements), so a signed build keeps its receipts in its container, where `ergon call` and `ergon log` do not look. The command builds it unsigned as dev.ergon.fixture.Plain.ergon-test, apart from your installed app.",
                              "Unsigned, the build has none of the entitlements in Plain.entitlements: the App Sandbox is off, so receipts go where `ergon call` and `ergon log` look. The project's signing settings stay as they are; only the command line differs."])
        // Sandbox off: the plain line again.
        try fixture.write("Plain/Plain.entitlements", "<plist><dict><key>com.apple.security.app-sandbox</key><false/></dict></plist>\n")
        #expect(workspace.xcodeBuild(manifest)?.notes == [])
    }

    /// Signed, a sandboxed app keeps its receipts and live socket in its container, and cannot
    /// write the shared catalog. `ergon add` says where they are and how to register it.
    @Test func aSandboxedAppIsToldWhereItsReceiptsAndSocketAre() throws {
        let fixture = try XcodeFixture("Sandboxed")
        defer { fixture.cleanUp() }
        try fixture.add("Sandboxed/Reverse.swift#reversed(_:)")
        let workspace = try fixture.workspace
        let manifest = try #require(try workspace.loadManifest())
        #expect(workspace.xcodeSandboxNotes(manifest) == [
            "Sandboxed runs in the App Sandbox (ENABLE_APP_SANDBOX). Signed, it keeps its receipts and live socket in its container, ~/Library/Containers/dev.ergon.fixture.Sandboxed/Data. Ergon needs no extra entitlement: its own `mcp` runs in the same sandbox and reaches the socket there.",
            "Read its receipts with: ergon log --dir \"$HOME/Library/Containers/dev.ergon.fixture.Sandboxed/Data/Library/Application Support/Sandboxed/Ergon\"",
            "It cannot register itself in the shared catalog. Run `ergon catalog register <path to Sandboxed.app>/Contents/MacOS/Sandboxed` after each install.",
        ])
        #expect(try XcodeFixture.notes("Plain") == [])
    }

    @Test func binaryFrameworkFromAResolvedPackageBuildsUnsigned() throws {
        let fixture = try XcodeFixture("Plain")
        defer { fixture.cleanUp() }
        // Sparkle as Maccy links it: a remote package product, no Embed Frameworks entry, no team.
        let path = "Plain.xcodeproj/project.pbxproj"
        var text = try #require(fixture.read(path)).replacingOccurrences(of: "objects = {", with: """
            objects = {
            \t\tAAAA00000000000000000001 /* XCRemoteSwiftPackageReference "Sparkle" */ = {isa = XCRemoteSwiftPackageReference; repositoryURL = "https://github.com/sparkle-project/Sparkle"; requirement = {kind = upToNextMajorVersion; minimumVersion = 2.6.0;}; };
            \t\tAAAA00000000000000000002 /* Sparkle */ = {isa = XCSwiftPackageProductDependency; package = AAAA00000000000000000001; productName = Sparkle; };
            """)
        text = text.replacingOccurrences(of: "packageProductDependencies = (\n", with: "packageProductDependencies = (\n\t\t\t\tAAAA00000000000000000002,\n")
        text = text.replacingOccurrences(of: "minimizedProjectReferenceProxies = 1;", with: "minimizedProjectReferenceProxies = 1;\n\t\t\tpackageReferences = (AAAA00000000000000000001,);")
        try fixture.write(path, text)
        try fixture.add(greetingID)
        let workspace = try fixture.workspace
        let manifest = try #require(try workspace.loadManifest())
        // Not resolved yet: nothing to see, so ergon build resolves first.
        #expect(workspace.xcodeBuild(manifest)?.notes == [])
        let resolve = try #require(workspace.xcodeResolveCommand(manifest))
        #expect(resolve == "xcodebuild -project '\(workspace.root)/Plain.xcodeproj' -target 'Plain' -configuration Debug -IDECustomDerivedDataLocation='\(workspace.xcodeBuildFolder)/DerivedData' OBJROOT='\(workspace.xcodeBuildFolder)/Intermediates' -clonedSourcePackagesDirPath '\(workspace.xcodeBuildFolder)/SourcePackages' -resolvePackageDependencies")
        // What SwiftPM leaves after resolving Sparkle.
        let packages = URL(fileURLWithPath: workspace.xcodeBuildFolder + "/SourcePackages")
        try FileManager.default.createDirectory(at: packages.appendingPathComponent("checkouts"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: packages.appendingPathComponent("artifacts/sparkle/Sparkle/Sparkle.xcframework"),
                                                withIntermediateDirectories: true)
        #expect(workspace.xcodeResolveCommand(manifest) == nil)
        let plan = try #require(workspace.xcodeBuild(manifest))
        #expect(plan.command.contains( " 'ERGON_BUNDLE_ID_Plain=dev.ergon.fixture.Plain.ergon-test' CODE_SIGNING_ALLOWED=NO "))
        #expect(plan.notes == ["Plain links Sparkle.xcframework from the sparkle package, a binary framework signed by its vendor, which an ad hoc signed app cannot load. The command builds it unsigned as dev.ergon.fixture.Plain.ergon-test, apart from your installed app."])
    }

    @Test func laterCommandsFindErgonJSONOneFolderDown() throws {
        let fixture = try XcodeFixture("Nested")
        defer { fixture.cleanUp() }
        var picked = fixture
        picked.project = "Mac/Nested.xcodeproj"
        try picked.add("Nested/Shout.swift#shout(_:)")
        // From the repository root, without --project.
        let workspace = try fixture.workspace
        #expect(workspace.root == (try picked.workspace).root)
        #expect(try workspace.loadManifest()?.target.project == "Nested.xcodeproj")
        // A folder that is a project itself is never left.
        #expect(Workspace.manifestFolder(fixture.root.path + "/Mac") == fixture.root.path + "/Mac")
    }

    @Test func bundleSuffixNamesTheTargetAsXcodeDoes() throws {
        let fixture = try XcodeFixture("Plain")
        defer { fixture.cleanUp() }
        let workspace = try fixture.workspace
        #expect(workspace.c99Identifier("My App-2") == "My_App_2" && workspace.c99Identifier("2Up") == "_2Up")
    }

    @Test func removeAfterTheProjectMovedDropsThePackageByIdentity() throws {
        let fixture = try XcodeFixture("Packages")
        defer { fixture.cleanUp() }
        let before = fixture.read("Notes.xcodeproj/project.pbxproj")
        try fixture.add(titleID)
        // The app moves one folder down and its own local package is gone: the project's
        // "../ergon" and "Packages/NotesKit" point nowhere, and ergon.json still names the checkout.
        let fm = FileManager.default
        let moved = fixture.base.appendingPathComponent("deeper/Packages")
        try fm.createDirectory(at: moved.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.moveItem(at: fixture.root, to: moved)
        try fm.removeItem(at: moved.appendingPathComponent("Packages"))
        let workspace = try Workspace(root: moved.path)
        let manifest = try workspace.remove(name: "title")
        try workspace.apply(try workspace.plan(manifest), manifest: manifest)
        // Ergon's reference goes by its identity (ergon); NotesKit's is the app's and stays.
        #expect(try String(contentsOf: moved.appendingPathComponent("Notes.xcodeproj/project.pbxproj"), encoding: .utf8) == before)
    }

    @Test func relativePathsAndVersions() {
        #expect(relative("/a/b/ergon", to: "/a/c/app") == "../../b/ergon")
        #expect(relative("/a/app/Packages/X", to: "/a/app") == "Packages/X")
        #expect(relative("/a/app", to: "/a/app") == ".")
        #expect(versionLess("10.13", "14.0") && !versionLess("14.0", "14") && versionLess("14", "14.1"))
    }
}

/// Builds each fixture with the real ErgonMCP and asks the binary for its tools. Needs Xcode and
/// takes a few minutes, so it runs only with ERGON_XCODEBUILD_TESTS=1 (CI sets it).
@Suite("xcodebuild on Xcode fixtures", .enabled(if: ProcessInfo.processInfo.environment["ERGON_XCODEBUILD_TESTS"] == "1"))
struct XcodeBuildTests {
    @Test(arguments: everyFixture)
    func generatedProjectBuildsAndServesItsTool(shape: XcodeShape) throws {
        let (name, tool) = (shape.name, shape.tool)
        let fixture = try XcodeFixture.added(shape, realErgon: true)
        defer { fixture.cleanUp() }
        let workspace = try fixture.workspace
        let manifest = try #require(try workspace.loadManifest())
        let command = try #require(workspace.xcodeBuildCommand(manifest))
        // Unsigned: the check runs the binary from the build folder. Pods has a team, so its
        // command already says so; the others sign to run locally, which CI cannot always do.
        let unsigned = command.contains("CODE_SIGNING_ALLOWED=NO") ? command : command + " CODE_SIGNING_ALLOWED=NO"
        let build = try run("/bin/sh", ["-c", unsigned], timeout: 900)
        #expect(build.status == 0, "\(build.output.suffix(4000))")
        let binary = try #require(workspace.xcodeBinary(manifest))
        #expect(binary.hasPrefix(workspace.xcodeBuildFolder + "/\(shape.configuration ?? "Debug")/"))
        let check = try run(binary, ["mcp", "--check"], timeout: 30, environment: ["ERGON_LOCAL": "1"])
        #expect(check.status == 0 && check.output.contains("\(tool)\tread"), "\(check.output)")
        if name == "Pods" {
            // The test bundle id is the app's only: PodKit, built by the same scheme, keeps its own.
            let products = workspace.xcodeBuildFolder + "/Debug/"
            let shop = NSDictionary(contentsOfFile: products + "Shop.app/Contents/Info.plist")?["CFBundleIdentifier"] as? String
            let pod = NSDictionary(contentsOfFile: products + "PodKit.framework/Resources/Info.plist")?["CFBundleIdentifier"] as? String
            #expect(shop == "dev.ergon.fixture.Shop.ergon-test" && pod == "dev.ergon.fixture.PodKit", "\(shop ?? "-") \(pod ?? "-")")
        }
    }

    /// `ergon init` (build, verify --direct) then `ergon remove --all` gives back every file and
    /// folder of the project as it was, byte for byte: classic, synchronized folders, a CocoaPods
    /// workspace, several app targets.
    @Test(arguments: [("Plain", greetingID, nil), ("Synced", "Kit/plugins/Store.swift#Store.exist(key:)", nil),
                      ("Pods", dollarsID, nil), ("Multi", wordsID, "Editor")] as [(String, String, String?)])
    func initThenRemoveAllLeavesTheProjectAsItWas(name: String, id: String, target: String?) throws {
        let fixture = try XcodeFixture(name, realErgon: true)
        defer { fixture.cleanUp() }
        let ergon = ProcessInfo.processInfo.environment["ERGON_BIN"] ?? fixture.ergon.path + "/Tools/.build/debug/ergon"
        try #require(FileManager.default.isExecutableFile(atPath: ergon), "build the ergon product first, or set ERGON_BIN")
        let before = try snapshot(fixture.root)
        var arguments = ["init", "--yes", "--direct", "--no-catalog", "--no-write", "--pick", id,
                         "--ergon-path", fixture.ergon.path, "--project", fixture.root.path]
        if let target { arguments += ["--target", target] }
        let initialized = try run(ergon, arguments, timeout: 900)
        #expect(initialized.status == 0 && initialized.output.contains("1/1 verified."), "\(initialized.output.suffix(4000))")
        let removed = try run(ergon, ["remove", "--all", "--yes", "--project", fixture.root.path], timeout: 60)
        #expect(removed.status == 0, "\(removed.output)")
        let after = try snapshot(fixture.root)
        #expect(Set(after.keys) == Set(before.keys), "added: \(Set(after.keys).subtracting(before.keys).sorted()), gone: \(Set(before.keys).subtracting(after.keys).sorted())")
        #expect(before.keys.sorted().filter { before[$0] != after[$0] } == [])
    }

    /// Every file (with its bytes) and folder (with nil) under `root`, by relative path.
    private func snapshot(_ root: URL) throws -> [String: Data?] {
        var result: [String: Data?] = [:]
        let base = root.resolvingSymlinksInPath()
        let enumerator = FileManager.default.enumerator(at: base, includingPropertiesForKeys: [.isDirectoryKey])
        while let url = enumerator?.nextObject() as? URL {
            let path = String(url.resolvingSymlinksInPath().path.dropFirst(base.path.count + 1))
            let directory = try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
            result[path] = directory ? .some(nil) : .some(try Data(contentsOf: url))
        }
        return result
    }

    @Test func appWithAnExtensionAndALoginItemBuildsUnderTheTestBundleID() throws {
        let fixture = try XcodeFixture("Helpers", realErgon: true)
        defer { fixture.cleanUp() }
        try teamUp(fixture, "Helpers")
        try fixture.add(shapes[4].id)
        let workspace = try fixture.workspace
        let manifest = try #require(try workspace.loadManifest())
        let build = try run("/bin/sh", ["-c", try #require(workspace.xcodeBuildCommand(manifest))], timeout: 900)
        #expect(build.status == 0, "\(build.output.suffix(4000))")
        let app = workspace.xcodeBuildFolder + "/Debug/Helpers.app/Contents/"
        func id(_ plist: String) -> String? { NSDictionary(contentsOfFile: app + plist)?["CFBundleIdentifier"] as? String }
        #expect(id("Info.plist") == "dev.ergon.fixture.Helpers.ergon-test")
        #expect(id("PlugIns/Share.appex/Contents/Info.plist") == "dev.ergon.fixture.Helpers.ergon-test.Share")
        #expect(id("Library/LoginItems/Launcher.app/Contents/Info.plist") == "dev.ergon.fixture.Helpers.ergon-test.Launcher")
    }

    /// Runs a process with a deadline; a process still running at the deadline is terminated.
    private func run(_ executable: String, _ arguments: [String], timeout: TimeInterval,
                     environment: [String: String] = [:]) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        // A built fixture app must never write to the developer's catalog or receipts folders.
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("ergon-xcodebuild-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let isolated = [
            "ERGON_CATALOG_DIR": scratch.appendingPathComponent("catalog").path,
            "ERGON_RECEIPTS_DIR": scratch.appendingPathComponent("receipts").path, "ERGON_CATALOG_REGISTER": "0",
        ]
        process.environment = ProcessInfo.processInfo.environment.merging(isolated) { $1 }.merging(environment) { $1 }
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("ergon-xcodebuild-\(UUID().uuidString).log")
        FileManager.default.createFile(atPath: output.path, contents: nil)
        let handle = try FileHandle(forWritingTo: output)
        defer { try? FileManager.default.removeItem(at: output) }
        process.standardOutput = handle
        process.standardError = handle
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.2) }
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
        try handle.close()
        return (process.terminationStatus, (try? String(contentsOf: output, encoding: .utf8)) ?? "")
    }
}
