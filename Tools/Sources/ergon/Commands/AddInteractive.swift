import ErgonAdd
import ErgonScan
import Foundation

/// `ergon add` with no candidate id: list what can become a tool, ask which, ask read or write
/// for each, then add them one at a time through the same path as `ergon add <id>`.
///
/// Options that describe a single tool (`--name`, `--read`, `--example`, ...) have no meaning
/// here and are refused, so nothing is silently applied to every pick.
func runInteractiveAdd(_ workspace: Workspace, options: Options) throws {
    let single = options.flags.subtracting(["--dry-run", "--force"]).sorted()
        + options.values.keys.filter { !["--project", "--target", "--scheme", "--configuration", "--ergon-path", "--ergon-url", "--ergon-from", "--ergon-branch"].contains($0) }.sorted()
        + options.lists.keys.sorted()
    guard single.isEmpty else {
        fail("\(single.joined(separator: ", ")) needs a candidate id. Run `ergon add` alone to pick from a list, or `ergon scan` to see the ids.", code: 64)
    }
    var options = options
    // The first add on an Xcode project with several app targets, or several shared schemes
    // that run the target, asks which. `ergon add <id>` without the flag fails and says so.
    while let choice = try workspace.xcodeChoiceNeeded(target: options.values["--target"], scheme: options.values["--scheme"]) {
        let (flag, what, names) = switch choice {
        case .target(let names): ("--target", "Which app target gets the tools?", names)
        case .scheme(let target, let names): ("--scheme", "Which shared scheme builds \(target)?", names)
        }
        print(what)
        for (index, name) in names.enumerated() { print("  \(index + 1). \(name)") }
        print("Number (or q to quit): ", terminator: "")
        fflush(stdout)
        guard let line = readLine()?.trimmingCharacters(in: .whitespaces), line != "q" else {
            fail("Nothing added. Pass \(flag) <name> to pick one of: \(names.joined(separator: ", ")).")
        }
        guard let number = Int(line), names.indices.contains(number - 1) else {
            print("Type a number from 1 to \(names.count).")
            continue
        }
        options.values[flag] = names[number - 1]
    }
    let existing = try workspace.loadManifest()
    // The same scan `add` runs, so a candidate that is listed is judged the same way when added.
    let report = try ErgonScanner.scan(root: workspace.root, options: ScanOptions(targetModule: existing?.target.name))
    let outcome = InteractiveAdd.run(
        report: report, existing: existing?.actions ?? [],
        readLine: { prompt in
            print(prompt, terminator: "")
            fflush(stdout)
            return readLine()
        },
        write: { print($0) })
    guard case .selected(let choices) = outcome else {
        if case .cancelled(let reason) = outcome { fail(reason) }
        return
    }

    let result = try addEach(choices.map { (label: $0.name, request: $0.request) }, workspace: workspace, options: options)
    let added = choices.filter { result.added.contains($0.name) }
    let (failed, manifest) = (result.failed, result.manifest)
    let dryRun = options.flags.contains("--dry-run")
    if dryRun {
        if choices.count > 1 { print("\nDry run: each diff above is against the project as it is now, not on top of the one before.") }
    } else if let manifest, !added.isEmpty {
        nextSteps(workspace, manifest)
        let calls = added.filter { $0.effect == .read }.compactMap { choice in
            choice.suggestedArguments.map { "  ergon call \(choice.name) --arguments '\($0)'" }
        }
        if !calls.isEmpty {
            print("")
            print("Try your reads with example arguments (replace the values with real ones):")
            calls.forEach { print($0) }
        }
    }
    if !failed.isEmpty { fail("\nNot added: \(failed.joined(separator: ", ")). The others were.", code: 1) }
}

/// Adds several candidates through the same path as `ergon add <id>`, one at a time, so one
/// that the generator refuses does not lose the others. Project flags are copied to each request.
func addEach(_ items: [(label: String, request: AddRequest)], workspace: Workspace, options: Options) throws
    -> (added: [String], failed: [String], manifest: ErgonManifest?)
{
    var added: [String] = []
    var failed: [String] = []
    var manifest: ErgonManifest?
    for item in items {
        print("")
        print("# \(item.label)")
        var request = item.request
        request.target = options.values["--target"]
        request.scheme = options.values["--scheme"]
        request.configuration = options.values["--configuration"]
        request.ergonPath = options.values["--ergon-path"]
        request.ergonURL = options.values["--ergon-url"]
        request.ergonFrom = options.values["--ergon-from"]
        request.ergonBranch = options.values["--ergon-branch"]
        do {
            // Each one is written before the next is planned: `add` starts from ergon.json on disk.
            let next = try workspace.add(request)
            _ = try applyPlan(workspace, next, options: options)
            manifest = next
            added.append(item.label)
        } catch let error as AddError {
            // What the scan calls bindable is a little wider than what the generator accepts.
            print("Not added: \(error.description)")
            failed.append(item.label)
        }
    }
    return (added, failed, manifest)
}
