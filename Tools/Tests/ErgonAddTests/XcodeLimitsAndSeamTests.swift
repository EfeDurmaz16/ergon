import Foundation
import Testing
@testable import ErgonAdd

/// Call limits and the approval test seam on Xcode projects: a classic one that lists its files
/// (Plain) and one whose target takes a folder as it is on disk (Synced, a file system
/// synchronized group). SwiftPM is covered in PolicyGeneratorTests and LiveFixtureTests.
private let projects: [(name: String, id: String)] = [
    ("Plain", "Plain/Greeting.swift#greeting(for:)"), ("Synced", "Synced/Greeting.swift#greeting(for:)"),
]

private func added(_ name: String, _ id: String, realErgon: Bool = false) throws -> XcodeFixture {
    let fixture = try XcodeFixture(name, realErgon: realErgon)
    let workspace = try fixture.workspace
    var request = AddRequest(candidateID: id, effect: .write, ergonPath: fixture.ergon.path, callLimits: "reads=120/1200,writes=2/10")
    request.acceptEffect = true
    let manifest = try workspace.add(request)
    try workspace.apply(try workspace.plan(manifest), manifest: manifest)
    return fixture
}

struct XcodeLimitsAndSeamTests {
    @Test(arguments: projects.map(\.name))
    func theGeneratedFilesOfAnXcodeProjectCarryTheLimitsAndTheSeam(name: String) throws {
        let id = try #require(projects.first { $0.name == name }?.id)
        let fixture = try added(name, id)
        defer { fixture.cleanUp() }
        let manifest = try #require(try fixture.workspace.loadManifest())
        #expect(manifest.callLimits == .init(reads: .init(burst: 120, perMinute: 1200), writes: .init(burst: 2, perMinute: 10)))
        let limits = "limits: CallLimits(reads: CallLimits.Rate(burst: 120, perMinute: 1200), writes: CallLimits.Rate(burst: 2, perMinute: 10))"
        let actions = try #require(fixture.read("\(name)/ErgonActions.generated.swift"))
        let entry = try #require(fixture.read("\(name)/ErgonEntry.generated.swift"))
        #expect(actions.contains(limits + ","), "the live server does not get the limits")
        #expect(entry.contains(", " + limits + ")"), "the mcp entry does not get the limits")
        let seam = try #require(actions.range(of: "@MainActor static var confirmWriteForTesting"))
        let directives = actions[..<seam.lowerBound].split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("#if") || $0.hasPrefix("#endif") || $0.hasPrefix("#else") }
        #expect(directives.last == "#if DEBUG", "the seam is not under DEBUG")
        #expect(actions.contains("static func setAIPaused(_ paused: Bool) throws { try AIPause.set(paused, app: \"\(name)\") }"))

        // The project file lists the generated files only where the target lists its files.
        let project = try #require(fixture.read("\(name).xcodeproj/project.pbxproj"))
        #expect(project.contains("ErgonEntry.generated.swift in Sources") == (name == "Plain"))

        // `ergon generate --call-limits standard` takes them out of both files again.
        let workspace = try fixture.workspace
        var plain = manifest
        plain.callLimits = try Workspace.callLimits("standard", existing: manifest.callLimits)
        try workspace.apply(try workspace.plan(plain), manifest: plain)
        #expect(fixture.read("\(name)/ErgonActions.generated.swift")?.contains("limits: CallLimits") == false)
        #expect(fixture.read("\(name)/ErgonEntry.generated.swift")?.contains("limits: CallLimits") == false)
    }
}

/// The same on real builds: slow, so only with ERGON_XCODEBUILD_TESTS=1.
@Suite("call limits and the approval seam in xcodebuild", .enabled(if: ProcessInfo.processInfo.environment["ERGON_XCODEBUILD_TESTS"] == "1"))
struct XcodeLimitsAndSeamBuildTests {
    @Test(arguments: projects.map(\.name))
    func aDebugBuildHasTheSeamAndAReleaseBuildDoesNot(name: String) throws {
        let id = try #require(projects.first { $0.name == name }?.id)
        let fixture = try added(name, id, realErgon: true)
        defer { fixture.cleanUp() }
        let workspace = try fixture.workspace
        let manifest = try #require(try workspace.loadManifest())
        let scratch = fixture.base.appendingPathComponent("isolated")
        let isolated = [
            "ERGON_CATALOG_DIR": scratch.appendingPathComponent("catalog").path,
            "ERGON_RECEIPTS_DIR": scratch.appendingPathComponent("receipts").path, "ERGON_CATALOG_REGISTER": "0",
        ]
        func symbols(_ configuration: String) throws -> String {
            var built = manifest
            built.target.configuration = configuration
            let command = try #require(workspace.xcodeBuildCommand(built))
            // Xcode's own templates define DEBUG for the Debug configuration. These fixtures were
            // written by a tool and define nothing, so the build says it the way a template does.
            let unsigned = (command.contains("CODE_SIGNING_ALLOWED=NO") ? command : command + " CODE_SIGNING_ALLOWED=NO")
                + (configuration == "Debug" ? " SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG" : "")
            let build = try runWithDeadline("/bin/sh", ["-c", unsigned], timeout: 1800, environment: isolated)
            #expect(build.status == 0, "\(build.output.suffix(4000))")
            let binary = try #require(workspace.xcodeBinary(built))
            let check = try runWithDeadline(binary, ["mcp", "--check"], timeout: 30, environment: isolated.merging(["ERGON_LOCAL": "1"]) { $1 })
            #expect(check.status == 0 && check.output.contains("greeting\twrite"), "\(check.output)")
            // A debug build keeps its code in a debug dylib beside the binary.
            let folder = URL(fileURLWithPath: binary).deletingLastPathComponent()
            let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            return try files.map { try runWithDeadline("/usr/bin/nm", [$0.path], timeout: 120).output
                + runWithDeadline("/usr/bin/strings", ["-a", $0.path], timeout: 120).output }.joined()
        }
        #expect(try symbols("Debug").contains("confirmWriteForTesting"))
        let release = try symbols("Release")
        #expect(release.contains("startLive") || release.contains("serveLiveAfterLaunch"), "the release build has no live server to check")
        #expect(!release.contains("ForTesting"))
    }
}
