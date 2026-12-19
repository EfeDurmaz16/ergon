import ErgonConnect
import Foundation
import Testing

@Suite("ergon doctor --fix")
struct DoctorFixTests {
    private let project = "/Users/me/My App"

    @Test func fixesRunInTheOrderEachNeedsTheOneBefore() {
        let binary = "/Users/me/My App/.build/debug/Timesheet"
        let findings = [
            Finding("catalog_not_registered", .warning, "catalog", "", fix: "ergon catalog register \(binary)"),
            Finding("app_not_built", .failure, "built app", "", fix: "swift build"),
            Finding("generated_stale", .failure, "generated files", "", fix: "ergon generate"),
            Finding("mark_not_added", .warning, "marks", "", fix: "ergon add --marked"),
            Finding("mcp_check_failed", .failure, "mcp --check", "", fix: "Run ergon generate, rebuild, then try again."),
            Finding("socket_folder_unsafe", .failure, "live app", "", fix: "chmod 700 /tmp/ergon 501/x"),
            Finding("generated", .ok, "generated files", "", fix: "ergon generate"),
        ]
        let plan = DoctorFix.plan(findings, project: project, clients: false)
        #expect(plan.repairs.map(\.command) == [
            ["ergon", "add", "--marked", "--project", project],
            ["ergon", "generate", "--project", project],
            ["ergon", "build", "--project", project],
            ["/bin/chmod", "700", "/tmp/ergon 501/x"],
            // The path has a space and stays one argument.
            ["ergon", "catalog", "register", binary],
        ])
        // Two findings with one fix run it once.
        #expect(plan.repairs[1].findings == ["generated_stale", "mcp_check_failed"])
        #expect(plan.repairs[4].line == "ergon catalog register '\(binary)'")
    }

    @Test func aClientConfigIsOnlyTouchedWhenAsked() {
        let findings = [
            Finding("client_entry_missing", .warning, "Codex", "", fix: "ergon connect codex"),
            Finding("client_entry_other_build", .warning, "Cursor", "", fix: "ergon connect cursor --per-app"),
            Finding("catalog_not_allowed", .warning, "catalog", "", fix: "ergon catalog allow timesheet"),
        ]
        let without = DoctorFix.plan(findings, project: project, clients: false)
        #expect(without.repairs.map(\.command) == [["ergon", "catalog", "allow", "timesheet"]])
        #expect(without.skipped.count == 2 && without.skipped.allSatisfy(\.writesClientConfig))
        let with = DoctorFix.plan(findings, project: project, clients: true)
        #expect(with.repairs.map(\.command).suffix(2) == [
            ["ergon", "connect", "codex"],
            ["ergon", "connect", "cursor", "--per-app", "--project", project],
        ])
        #expect(with.skipped.isEmpty)
    }

    /// A moved app's grants are accepted as they were: the repair is `accept`, never an `allow`
    /// that would replace a narrow, paused or per-client grant with every read for every client.
    @Test func aMovedAppIsAcceptedNotAllowedAgain() {
        let findings = [Finding("catalog_command_changed", .warning, "catalog", "", fix: "ergon catalog accept timesheet")]
        #expect(DoctorFix.plan(findings, project: project, clients: false).repairs.map(\.command)
            == [["ergon", "catalog", "accept", "timesheet"]])
        let old = [Finding("catalog_command_changed", .warning, "catalog", "", fix: "ergon catalog allow timesheet")]
        #expect(DoctorFix.plan(old, project: project, clients: false).repairs.isEmpty)
        // A launch grant that cannot follow the copy gets advice, which is never run.
        let lost = [Finding("catalog_command_changed", .warning, "catalog", "",
                            fix: "Run ergon catalog doctor: a grant that opens timesheet for a write cannot follow this copy, which registers no live socket.")]
        #expect(DoctorFix.plan(lost, project: project, clients: false).repairs.isEmpty)
    }

    @Test func whatNeedsADecisionIsNeverACommand() {
        let findings = [
            // Grants for writes, a dependency change and advice with a placeholder stay advice.
            Finding("catalog_writes_not_allowed", .warning, "catalog", "", fix: "ergon catalog allow timesheet --writes"),
            Finding("catalog_not_allowed", .warning, "catalog", "", fix: "ergon catalog allow timesheet --writes"),
            Finding("dependency_local_path", .warning, "Ergon package", "", fix: "ergon upgrade --ergon-url https://example.com/ergon.git"),
            Finding("catalog_not_registered", .warning, "catalog", "", fix: "Open Timesheet once, or run ergon catalog register <binary>."),
            Finding("read_with_effect", .failure, "ergon.json", "", fix: "ergon add 'x' --write"),
            Finding("app_not_running", .skipped, "live app", "", fix: "Open Timesheet."),
        ]
        let plan = DoctorFix.plan(findings, project: project, clients: true)
        #expect(plan.repairs.isEmpty && plan.skipped.isEmpty)
    }

    @Test func everyFixableStateIsOneDoctorCanName() {
        #expect(Set(DoctorFix.fixableIDs).isSubset(of: Set(Doctor.knownIDs)))
    }

    @Test func perAppRepairKeepsTheBinaryThatWasChecked() {
        let finding = Finding("client_entry_other_build", .warning, "codex", "points at another build", fix: "ergon connect codex --per-app")
        let plan = DoctorFix.plan([finding], project: "/p", clients: true, binary: "/custom/App")
        #expect(plan.repairs.map(\.command) == [["ergon", "connect", "codex", "--per-app", "--project", "/p", "--binary", "/custom/App"]])
        let catalog = Finding("client_entry_missing", .warning, "codex", "", fix: "ergon connect codex")
        #expect(DoctorFix.plan([catalog], project: "/p", clients: true, binary: "/custom/App").repairs.map(\.command) == [["ergon", "connect", "codex"]])
    }
}
