import ErgonAdd
import Foundation
import Testing

@testable import ErgonConnect

@Suite("ergon version --check")
struct VersionCheckTests {
    @Test func majorAndMinorDecide() {
        #expect(VersionCheck.compare(cli: "0.2.0", package: "0.2.7") == .match)
        #expect(VersionCheck.compare(cli: "0.2.0", package: "0.1.9") == .packageOlder)
        #expect(VersionCheck.compare(cli: "0.9.0", package: "0.10.0") == .cliOlder)
        #expect(VersionCheck.compare(cli: "1.0.0", package: "0.10.0") == .packageOlder)
        #expect(VersionCheck.compare(cli: "0.2.0", package: nil) == .unknown)
        #expect(VersionCheck.compare(cli: "0.2.0", package: "main") == .unknown)
        #expect(VersionCheck.compare(cli: "0.2.0", package: "0.2.0-beta.1") == .match)
    }

    @Test func thePackageVersionIsReadFromItsRealSource() throws {
        // The file this reads in every project: a rename there must break this test, not users.
        let source = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Sources/ErgonMCP/MCPServer.swift")
        let version = try #require(VersionCheck.packageVersion(inSource: try String(contentsOf: source, encoding: .utf8)))
        #expect(VersionCheck.numbers(version) != nil)
        #expect(VersionCheck.packageVersion(inSource: "let other = 1") == nil)
    }

    @Test func theFixFollowsWhereThePackageComesFrom() {
        let remote = ErgonManifest.Dependency.remote(url: "https://github.com/EfeDurmaz16/ergon.git", from: "0.1.0")
        let branch = ErgonManifest.Dependency.remote(url: "https://github.com/EfeDurmaz16/ergon.git", branch: "main")
        #expect(VersionCheck.fix(.match, cli: "0.2.0", dependency: remote, swiftpm: true) == nil)
        #expect(VersionCheck.fix(.packageOlder, cli: "0.2.0", dependency: remote, swiftpm: true)
            == "ergon upgrade --ergon-url https://github.com/EfeDurmaz16/ergon.git --ergon-from 0.2.0")
        #expect(VersionCheck.fix(.packageOlder, cli: "0.2.0", dependency: branch, swiftpm: true) == "swift package update ergon")
        #expect(VersionCheck.fix(.packageOlder, cli: "0.2.0", dependency: .local(path: "/x/ergon"), swiftpm: true)?.contains("/x/ergon") == true)
        #expect(VersionCheck.fix(.cliOlder, cli: "0.1.0", dependency: remote, swiftpm: true)?.contains("install.sh") == true)
        #expect(VersionCheck.packageSources(root: "/p", dependency: branch)
            == ["/p/.build/checkouts/ergon/Sources/ErgonMCP/MCPServer.swift", "/p/.build/xcode/SourcePackages/checkouts/ergon/Sources/ErgonMCP/MCPServer.swift"])
        #expect(VersionCheck.packageSources(root: "/p", dependency: .local(path: "../ergon")) == ["/p/../ergon/Sources/ErgonMCP/MCPServer.swift"])
    }
}
