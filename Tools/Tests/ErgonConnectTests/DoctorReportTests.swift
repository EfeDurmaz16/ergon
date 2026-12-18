import Foundation
import Testing

@testable import ErgonConnect

@Suite("ergon doctor --report")
struct DoctorReportTests {
    let places = DoctorReport.Places(
        project: "/Users/dana/code/Notes", homes: ["/Users/dana"], temporary: ["/private/var/folders/ab/xyz/T/"], user: "dana")

    @Test func noPersonalPathSurvives() {
        let findings = [
            Finding("ergon", .ok, "ergon", "ergon 0.1.0 at /Users/dana/.local/bin/ergon"),
            Finding("swift", .ok, "swift", "Apple Swift version 6.1"),
            Finding("project", .ok, "project", "Swift package in /Users/dana/code/Notes"),
            Finding("manifest", .ok, "ergon.json", "Notes: 2 read(s), 1 write(s)"),
            Finding("app_not_built", .failure, "built app", "No executable at /Users/dana/code/Notes/.build/debug/Notes",
                    fix: "swift build --package-path /Users/dana/code/Notes"),
            Finding("live_socket_folder", .warning, "live socket", "/var/folders/ab/xyz/T/ergon-501 is open to others | fix it"),
            Finding("sandbox_catalog_register", .warning, "catalog", "Receipts in /Volumes/Work/Users/dana/Library/Containers/com.dana.notes/Data"),
            Finding("client_not_installed", .skipped, "Cursor", "Not found on this Mac."),
        ]
        let text = DoctorReport.render(findings, system: "macOS 15.5, arm64", places: places)
        #expect(!text.contains("dana") && !text.contains("/var/folders"))
        #expect(text.contains("- project: Swift package in <project>"))
        #expect(text.contains("- ergon: ergon 0.1.0 at ~/.local/bin/ergon"))
        #expect(text.contains("| `app_not_built` | FAIL | built app | No executable at <project>/.build/debug/Notes |"))
        #expect(text.contains("<tmp>/ergon-501 is open to others \\| fix it"))
        #expect(text.contains("com.<user>.notes"))
        #expect(text.contains("- checks: 4 ok, 2 warning, 1 failure, 1 skipped"))
        #expect(text.contains("Not checked: Cursor (`client_not_installed`)"))
        // The ok rows are counted, not listed: an issue needs what is wrong.
        #expect(!text.contains("| `swift`"))
    }

    @Test func anAccountNameInsideAnotherWordIsLeftAlone() {
        var short = places
        short.user = "efe"
        #expect(DoctorReport.redact("a reference for efe in com.efe.app", short) == "a reference for <user> in com.<user>.app")
    }

    @Test func aCleanRunSaysSo() {
        let text = DoctorReport.render([Finding("swift", .ok, "swift", "6.1")], system: "macOS", places: places)
        #expect(text.contains("Nothing failed and nothing warned.") && !text.contains("| state |"))
    }
}
