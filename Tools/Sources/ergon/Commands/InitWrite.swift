import ErgonAdd
import ErgonMark
import ErgonScan
import Foundation

/// One write `ergon init` can offer, with the flags `ergon add` needs for it.
struct InitWrite: Equatable {
    var candidate: Candidate
    /// From a `// @ErgonAction(.write)` mark on the function, when it has one.
    var mark: Mark?
    var receiver: String?
    var context: String?

    var flags: [String] {
        ["--write"] + (receiver.map { ["--receiver", $0] } ?? []) + (context.map { ["--context", $0] } ?? [])
    }

    var request: AddRequest {
        AddRequest(candidateID: candidate.id, name: mark?.name, effect: .write, description: mark?.description,
                   strong: mark?.strong, receiver: receiver, context: context, showChanges: mark?.showChanges)
    }
}

extension InitPlan {
    /// How many writes the question lists.
    static let writesShown = 5

    /// What a write needs, as `ergon scan` prints it: `--receiver` when it runs on a live app
    /// object. A write on a live object is also pinned to the document and selection the user
    /// approved (`--context selection`), because that is what the approval sheet shows.
    /// A mark's own choices win.
    static func write(_ candidate: Candidate, mark: Mark? = nil) -> InitWrite {
        let scanned = ReportRenderer.addArguments(candidate)
        let receiver = mark?.receiver ?? scanned.firstIndex(of: "--receiver").map { scanned[$0 + 1] }
        let live = receiver != nil && receiver != "none"
        return InitWrite(candidate: candidate, mark: mark, receiver: receiver, context: mark?.context ?? (live ? "selection" : nil))
    }

    /// The writes to offer: the ones the developer marked first, then the ranked candidates that
    /// show a sign of changing something. Nothing that is already a tool.
    static func writes(_ report: ScanReport, marks: [MarkedCandidates.Match], existing: Set<String>) -> [InitWrite] {
        var out: [InitWrite] = []
        for match in marks where match.mark.effect == .write && !existing.contains(match.candidate.id) {
            out.append(write(match.candidate, mark: match.mark))
        }
        for candidate in ranked(report, existing: existing) where !candidate.effectHints.isEmpty && !out.contains(where: { $0.candidate.id == candidate.id }) {
            out.append(write(candidate))
        }
        return out
    }

    /// What the developer is told before a write is added.
    static func approvalExplained(app: String, write: InitWrite) -> [String] {
        var lines = [
            "A write never runs on the client's word alone. When an AI client calls it, \(app) itself shows a sheet",
            "with the tool and its arguments. Approve runs it once. Deny, or no answer, runs nothing.",
            "The app has to be open: with it closed the call is refused, and nothing opens it without your say.",
        ]
        if write.receiver == "current" { lines.append("--receiver current: it runs on the document or view in front when the call arrives.") }
        if write.receiver == "hook" { lines.append("--receiver hook: your ErgonReceiver conformance finds the object. The build fails until it exists.") }
        if write.context == "selection" {
            lines.append("--context selection: the sheet names the document and the selection. If either changed before you approve, nothing is written.")
        }
        return lines
    }
}

/// The optional write step of `ergon init`. Returns the manifest with the write, or nil when
/// none was added (not asked for, declined, or refused by `ergon add`).
func initOfferWrite(workspace: Workspace, manifest: ErgonManifest, report: ScanReport, options: Options,
                    confirm: (String) -> Bool) throws -> ErgonManifest? {
    let yes = options.flags.contains("--yes")
    let existing = Set(manifest.actions.map(\.id))
    let marked = MarkedCandidates.find(in: report, files: MarkedCandidates.swiftFiles(under: workspace.root)) { file in
        try? String(contentsOfFile: workspace.root + "/" + file, encoding: .utf8)
    }
    // A mark with a typo is not read as no mark: its function would be offered without what the
    // mark asks for, such as `strong: true`.
    guard marked.problems.isEmpty else {
        print("No write is offered until these marks are fixed:")
        for problem in marked.problems { print("  " + problem.description) }
        return nil
    }
    let marks = marked.matches
    let offered = InitPlan.writes(report, marks: marks, existing: existing)

    var chosen: InitWrite
    if let text = options.values["--write"] {
        if let number = Int(text) {
            guard offered.indices.contains(number - 1) else { fail("--write \(number): the list has \(offered.count) write(s).") }
            chosen = offered[number - 1]
        } else {
            let candidate = try InitPlan.resolve(text, ranked: offered.map(\.candidate), all: report.candidates).candidate
            guard !existing.contains(candidate.id) else {
                print("\(candidate.qualifiedName) is already a tool.")
                return nil
            }
            chosen = offered.first { $0.candidate.id == candidate.id } ?? InitPlan.write(candidate)
        }
    } else {
        guard !manifest.actions.contains(where: { $0.effect == .write }) else { return nil }
        guard !offered.isEmpty else {
            print("The scan found no function that looks like a write. Add one later: ergon add <id> --write")
            return nil
        }
        print("Functions that change something, the ones you marked first:")
        for (index, write) in offered.prefix(InitPlan.writesShown).enumerated() {
            print("  \(index + 1). \(write.candidate.qualifiedName)\(write.mark == nil ? "" : "  (marked)")   \(write.flags.joined(separator: " "))")
        }
        if yes {
            // A write is the developer's decision. --yes answers questions; it does not make this one.
            print("None is added for you. To add one: ergon init --write <number or name>")
            return nil
        }
        print("Add one? A number, or Enter for none: ", terminator: "")
        fflush(stdout)
        let answer = readLine()?.trimmingCharacters(in: .whitespaces) ?? ""
        guard let number = Int(answer), offered.prefix(InitPlan.writesShown).indices.contains(number - 1) else {
            print("No write added.")
            return nil
        }
        chosen = offered[number - 1]
    }
    if let receiver = options.values["--receiver"] { chosen.receiver = receiver == "none" ? nil : receiver }
    if let context = options.values["--context"] { chosen.context = context == "none" ? nil : context }

    print("")
    for line in InitPlan.approvalExplained(app: manifest.app, write: chosen) { print(line) }
    guard confirm("Add \(chosen.candidate.qualifiedName) as a write (\(chosen.flags.joined(separator: " ")))?") else {
        print("No write added. Later: ergon add \(ReportRenderer.shellQuoted(chosen.candidate.id)) \(chosen.flags.joined(separator: " "))")
        return nil
    }
    let items = [(label: ReportRenderer.shellQuoted(chosen.candidate.id), request: chosen.request)]
    var ask: ((String) -> String?)?
    if !yes { ask = askForDescription }
    let result = try addEach(items, workspace: workspace, options: options, replaceDescription: ask)
    return result.manifest
}
