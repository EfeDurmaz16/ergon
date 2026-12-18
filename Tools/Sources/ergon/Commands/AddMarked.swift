import ErgonAdd
import ErgonMark
import ErgonScan
import Foundation

/// `ergon add --marked`: add every declaration that carries a `// @ErgonAction(...)` mark.
///
/// The mark says read or write, so nothing is asked. A mark that cannot be used stops the whole
/// run before anything is written. Removing a mark does not remove the tool: `ergon remove` does.
func runMarkedAdd(_ workspace: Workspace, options: Options) throws {
    let single = options.flags.subtracting(["--marked", "--dry-run", "--force", "--diff"]).sorted()
        + options.values.keys.filter { !["--project", "--target", "--ergon-path", "--ergon-url", "--ergon-from"].contains($0) }.sorted()
        + options.lists.keys.sorted() + options.positional
    guard single.isEmpty else {
        fail("\(single.joined(separator: ", ")) cannot be combined with --marked. Put the name and description in the mark.", code: 64)
    }
    let existing = try workspace.loadManifest()
    let report = try ErgonScanner.scan(root: workspace.root, options: ScanOptions(targetModule: existing?.target.name))
    let marked = MarkedCandidates.find(in: report, files: MarkedCandidates.swiftFiles(under: workspace.root)) { file in
        try? String(contentsOfFile: workspace.root + "/" + file, encoding: .utf8)
    }
    guard marked.problems.isEmpty else {
        fail("Fix these marks first. Nothing was added.\n" + marked.problems.map { "  " + $0.description }.joined(separator: "\n"), code: 1)
    }
    guard !marked.matches.isEmpty else {
        fail("No // @ErgonAction(.read) or // @ErgonAction(.write) mark found under \(workspace.root). Put one on the line above a function. See docs/action-marker.md.", code: 1)
    }

    var items: [(label: String, request: AddRequest)] = []
    var unchanged = 0
    for match in marked.matches {
        let effect: ErgonManifest.Action.Effect = match.mark.effect == .read ? .read : .write
        if let action = existing?.actions.first(where: { $0.id == match.candidate.id }), action.effect == effect,
            match.mark.name.map({ $0 == action.name }) ?? true, match.mark.description.map({ $0 == action.description }) ?? true,
            match.mark.strong.map({ $0 == (action.strong ?? false) }) ?? true,
            match.mark.receiver.map({ $0 == action.receiver?.rawValue }) ?? true,
            match.mark.context.map({ $0 == action.context?.rawValue }) ?? true,
            match.mark.showChanges.map({ $0 == (action.showChanges ?? false) }) ?? true,
            // A mark that accepts effects is not settled while the function shows one that ergon.json does not record.
            match.mark.acceptEffect != true
                || Set(match.candidate.effectHints.map(\.code.rawValue)).isSubset(of: action.acceptedEffects ?? [])
        {
            unchanged += 1
            continue
        }
        var request = AddRequest(
            candidateID: match.candidate.id, name: match.mark.name, effect: effect, description: match.mark.description,
            strong: match.mark.strong, receiver: match.mark.receiver, context: match.mark.context,
            showChanges: match.mark.showChanges)
        request.acceptEffect = match.mark.acceptEffect == true
        items.append((label: match.mark.name ?? match.candidate.qualifiedName, request: request))
    }
    if unchanged > 0 { print("\(unchanged) marked \(unchanged == 1 ? "action is" : "actions are") already added as marked.") }
    guard !items.isEmpty else { return }

    let result = try addEach(items, workspace: workspace, options: options)
    if !options.flags.contains("--dry-run"), let manifest = result.manifest { nextSteps(workspace, manifest) }
    if !result.failed.isEmpty { fail("\nNot added: \(result.failed.joined(separator: ", ")). The others were.", code: 1) }
}
