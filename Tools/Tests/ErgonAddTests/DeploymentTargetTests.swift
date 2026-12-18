import Foundation
import Testing
@testable import ErgonAdd

/// A SwiftPM app below the platform ErgonMCP needs is refused before Package.swift is edited:
/// SwiftPM would refuse the dependency only at the next build, after ergon changed the file.
@Suite("Deployment target")
struct DeploymentTargetTests {
    private func check(_ platforms: String) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ergon-floor-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Workspace(root: folder.path).checkPackagePlatform("let package = Package(name: \"A\", \(platforms) targets: [])")
    }

    @Test func aPackageBelowTheFloorIsRefusedWithTheMinimum() throws {
        #expect { try check("platforms: [.macOS(.v12)],") } throws: {
            ($0 as? AddError)?.description == "Package.swift declares macOS 12 (.macOS(.v12)), and ErgonMCP needs macOS 13.0. Raise the platform in Package.swift, then run ergon add again."
        }
        #expect { try check("platforms: [.macOS(.v10_15)],") } throws: { ($0 as? AddError)?.description.contains("macOS 10.15") == true }
        #expect { try check("platforms: [.macOS(\"12.7\")],") } throws: { ($0 as? AddError)?.description.contains("macOS 12.7") == true }
        try check("platforms: [.macOS(.v13)],")
        #expect { try check("") } throws: {
            ($0 as? AddError)?.description.hasPrefix("Package.swift declares no macOS platform, so SwiftPM builds for macOS 10.13") == true
        }
        try check("platforms: [.macOS(.v14)],")
        try check("platforms: [.iOS(.v17), .macOS(\"15.0\")],")
    }
}
