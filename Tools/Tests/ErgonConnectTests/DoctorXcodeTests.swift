import ErgonAdd
import Foundation
import Testing
@testable import ErgonConnect

/// `ergon doctor` on the Nested fixture (Mac/Nested.xcodeproj, one folder down) after `ergon add`.
@Suite("Doctor on Xcode projects")
struct DoctorXcodeTests {
    let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appending(path: "ergon-doctor-xcode-\(UUID().uuidString)", directoryHint: .isDirectory)
    var root: URL { base.appending(path: "Nested", directoryHint: .isDirectory) }

    init() {
        // The built app goes to the test's temporary folder, never to ~/Library/Caches/Ergon.
        setenv("ERGON_BUILD_CACHE", FileManager.default.temporaryDirectory.appending(path: "ergon-build-cache").path(percentEncoded: false), 0)
    }

    func inputs(check: ProcessOutput?) -> DoctorInputs {
        DoctorInputs(
            project: root.path(percentEncoded: false), environment: ClientEnvironment(home: base.appending(path: "home")),
            ergon: "/usr/local/bin/ergon", ergonVersion: "ergon 0.1.0", binary: nil, catalog: base.appending(path: "catalog"),
            temporaryDirectory: base.path(percentEncoded: false), userID: getuid(),
            run: { _, arguments, _ in
                if arguments == ["swift", "--version"] { return ProcessOutput(status: 0, stdout: "Apple Swift version 6.4\n") }
                return arguments == ["mcp", "--check"] ? check : nil
            })
    }

    func found(_ check: ProcessOutput? = nil) -> [String: Finding] {
        let all = Doctor.run(inputs(check: check))
        for finding in all where finding.status != .ok { #expect(Doctor.knownIDs.contains(finding.id), "\(finding.id)") }
        return Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    @Test func namesTheProjectTheLinkAndTheBuiltApp() throws {
        let files = FileManager.default
        defer { try? files.removeItem(at: base) }
        let fixture = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "ErgonAddTests/Fixtures/Xcode/Nested")
        try files.createDirectory(at: base.appending(path: "ergon/Sources/ErgonMCP"), withIntermediateDirectories: true)
        try files.copyItem(at: fixture, to: root)
        let workspace = try Workspace(root: root.path(percentEncoded: false))
        let manifest = try workspace.add(AddRequest(candidateID: "Mac/Nested/Shout.swift#shout(_:)", effect: .read,
                                                    ergonPath: base.appending(path: "ergon").path(percentEncoded: false)))
        try workspace.apply(try workspace.plan(manifest), manifest: manifest)

        var result = found()
        #expect(result["project"]?.detail.contains("Mac/Nested.xcodeproj") == true)
        #expect(result["xcode_linked"]?.status == .ok)
        #expect(result["app_not_built"]?.fix == "ergon build, which runs: \(try #require(workspace.xcodeBuildCommand(manifest)))")

        // Where ergon build puts the app.
        let binary = try #require(workspace.xcodeBinary(manifest))
        try files.createDirectory(atPath: (binary as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try "#!/bin/sh\n".write(toFile: binary, atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary)
        result = found(ProcessOutput(status: 0, stdout: "shout\tread\n"))
        #expect(result["app"]?.detail == binary)
        #expect(result["mcp_check"]?.status == .ok)

        // Where the builds are and how to clear them; an older build left inside the project;
        // what would stop the build before it starts.
        let cache = try #require(result["build_cache"])
        #expect(cache.status == .ok && cache.detail.hasPrefix(workspace.xcodeBuildFolder + ", ") && cache.detail.hasSuffix("; clear with ergon build --clean"))
        #expect(result["build_cache_in_project"] == nil && result["build_blocked"] == nil)
        try files.createDirectory(at: root.appending(path: ".build/xcode"), withIntermediateDirectories: true)
        try "pod 'X'\n".write(to: root.appending(path: "Mac/Podfile"), atomically: true, encoding: .utf8)
        result = found(ProcessOutput(status: 0, stdout: "shout\tread\n"))
        #expect(result["build_cache_in_project"]?.status == .warning)
        #expect(result["build_cache_in_project"]?.fix?.contains(".build/xcode") == true)
        #expect(result["build_blocked"]?.detail.contains("CocoaPods") == true)
        #expect(result["build_blocked"]?.fix?.contains("pod install") == true)
        try files.removeItem(at: root.appending(path: ".build/xcode"))
        try files.removeItem(at: root.appending(path: "Mac/Podfile"))

        // ErgonMCP unlinked by hand.
        let pbxproj = root.appending(path: "Mac/Nested.xcodeproj/project.pbxproj")
        let text = try String(contentsOf: pbxproj, encoding: .utf8)
        try text.split(separator: "\n", omittingEmptySubsequences: false).filter { !$0.contains("ErgonMCP in Frameworks */,") }
            .joined(separator: "\n").write(to: pbxproj, atomically: true, encoding: .utf8)
        #expect(found()["xcode_not_linked"]?.status == .failure)

        // The app target renamed away.
        try text.replacingOccurrences(of: "name = Nested;", with: "name = Renamed;").write(to: pbxproj, atomically: true, encoding: .utf8)
        #expect(found()["xcode_target_missing"]?.status == .failure)

        try files.removeItem(at: pbxproj)
        #expect(found()["xcode_project_missing"]?.status == .failure)
    }
}
