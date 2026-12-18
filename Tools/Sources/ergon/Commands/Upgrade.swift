import ErgonAdd
import ErgonScan
import Foundation

/// `ergon upgrade`: carry a project to this ergon, and optionally to another source of the package.
func runUpgrade(_ arguments: [String]) {
    let options = parse(arguments, flags: ["--dry-run", "--force"],
                        values: ["--project", "--ergon-path", "--ergon-url", "--ergon-from", "--ergon-branch"])
    let path = options.values["--ergon-path"], url = options.values["--ergon-url"]
    let from = options.values["--ergon-from"], branch = options.values["--ergon-branch"]
    if path != nil, url != nil || from != nil || branch != nil {
        fail("--ergon-path is a local checkout. It cannot be combined with --ergon-url, --ergon-from or --ergon-branch.", code: 64)
    }
    if from != nil, branch != nil { fail("Pass --ergon-from <version> or --ergon-branch <name>, not both.", code: 64) }
    do {
        let workspace = try Workspace(root: options.values["--project"] ?? FileManager.default.currentDirectoryPath)
        var dependency: ErgonManifest.Dependency?
        if let path {
            dependency = .local(path: path)
        } else if url != nil || from != nil || branch != nil {
            // A version or a branch alone keeps the URL the project has, or the Ergon repository.
            let known = try workspace.loadManifest()?.ergon.url
            dependency = .remote(url: url ?? known ?? "https://github.com/EfeDurmaz16/ergon.git", from: from, branch: branch)
        }
        let plan = try workspace.upgrade(to: dependency, force: options.flags.contains("--force"))
        for step in plan.steps { print(step) }
        if plan.changes.isEmpty {
            print("No changes. The project is current for ergon \(ErgonScanner.version).")
            return
        }
        for change in plan.changes {
            if let note = change.note { print("# \(change.path): \(note)") }
            print(change.diff, terminator: "")
        }
        if options.flags.contains("--dry-run") {
            print("Dry run: \(plan.changes.count) file(s) would change. Nothing was written.")
            return
        }
        try workspace.apply(plan.changes, manifest: plan.manifest)
        print("Wrote \(plan.changes.count) file(s): \(plan.changes.map(\.path).joined(separator: ", "))")
        print("Next: build the app, then ergon verify.")
    } catch let error as AddError {
        fail(error.description)
    } catch {
        fail("upgrade failed: \(error)", code: 70)
    }
}
