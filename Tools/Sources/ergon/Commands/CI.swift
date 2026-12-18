import ErgonAdd
import ErgonCI
import Foundation

/// `ergon ci init`: write a GitHub Actions workflow that builds the app and runs `ergon verify`.
func runCI(_ arguments: [String]) {
    guard arguments.first == "init" else { fail(usage, code: 64) }
    let options = parse(Array(arguments.dropFirst()), flags: ["--dry-run", "--force", "--json"],
                        values: ["--project", "--branch", "--runner", "--ergon-ref"])
    do {
        let project = options.values["--project"] ?? FileManager.default.currentDirectoryPath
        let force = options.flags.contains("--force")
        // git answers from any folder inside the repository; outside one, the plan says so.
        let branch = options.values["--branch"] ?? defaultBranch(project) ?? "main"
        let plan = try CIInit.plan(project: project, branches: [branch], runner: options.values["--runner"],
                                   ergonRef: options.values["--ergon-ref"], force: force)
        let dryRun = options.flags.contains("--dry-run")
        if !dryRun { try CIInit.apply(plan) }

        if options.flags.contains("--json") {
            printJSON(CIReport(action: plan.action.rawValue, file: plan.file.path,
                               written: !dryRun && plan.action != .unchanged, notes: plan.notes))
            return
        }
        switch plan.action {
        case .unchanged:
            print("No changes. \(plan.file.path) is already current.")
        case .create, .update:
            print(plan.diff, terminator: "")
            print(dryRun ? "Dry run: nothing was written." : "Wrote \(plan.file.path)")
        }
        for note in plan.notes { print("note: \(note)") }
        if !dryRun, plan.action != .unchanged {
            print("")
            print("Commit the file and push. The workflow runs on pull requests and on pushes to \(branch).")
        }
    } catch let error as CIError {
        fail(error.description)
    } catch let error as AddError {
        fail(error.description)
    } catch {
        fail("ci init failed: \(error)", code: 70)
    }
}

private struct CIReport: Encodable {
    var action: String
    var file: String
    var written: Bool
    var notes: [String]
}

/// The branch `origin/HEAD` points at, when the clone records one.
private func defaultBranch(_ repository: String) -> String? {
    guard let text = shell("/usr/bin/env", ["git", "-C", repository, "symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD"]) else { return nil }
    let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard name.hasPrefix("origin/"), name.count > 7 else { return nil }
    return String(name.dropFirst(7))
}
