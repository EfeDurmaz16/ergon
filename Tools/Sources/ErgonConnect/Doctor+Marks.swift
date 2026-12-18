import ErgonAdd
import ErgonMark
import ErgonScan
import Foundation

// `// @ErgonAction(...)` marks in the sources. A mark only selects a declaration: it does nothing
// until `ergon add --marked` copies it into ergon.json, which is easy to forget after adding one.

extension Doctor {
    static let markIDs = ["mark_invalid", "mark_not_added"]

    /// Nothing is reported for a project without marks. `manifest` is nil before the first add.
    static func checkMarks(_ workspace: Workspace, manifest: ErgonManifest?) -> [Finding] {
        func source(_ file: String) -> String? { try? String(contentsOfFile: workspace.root + "/" + file, encoding: .utf8) }
        // Parsing every file is the slow part, so only projects that use the mark pay for it.
        let files = MarkedCandidates.swiftFiles(under: workspace.root).filter { !$0.hasSuffix(".generated.swift") }
        guard files.contains(where: { source($0)?.contains("@ErgonAction") == true }) else { return [] }
        guard let report = try? ErgonScanner.scan(root: workspace.root, options: ScanOptions(targetModule: manifest?.target.name)) else {
            return []
        }
        let marked = MarkedCandidates.find(in: report, files: files, source: source)
        guard marked.problems.isEmpty else {
            let first = marked.problems[0].description
            let more = marked.problems.count > 1 ? " (and \(marked.problems.count - 1) more)" : ""
            return [Finding("mark_invalid", .warning, "action marks", first + more + ". `ergon add --marked` adds nothing until it is fixed.",
                            fix: "Fix the mark: // @ErgonAction(.read) or // @ErgonAction(.write) on the line above a function.")]
        }
        guard !marked.matches.isEmpty else { return [] }
        let pending = marked.matches.filter { match in
            guard let action = manifest?.actions.first(where: { $0.id == match.candidate.id }) else { return true }
            return action.effect.rawValue != match.mark.effect.rawValue
                || match.mark.name.map { $0 != action.name } ?? false
                || match.mark.description.map { $0 != action.description } ?? false
        }
        guard pending.isEmpty else {
            let names = pending.map { $0.mark.name ?? $0.candidate.qualifiedName }
            return [Finding("mark_not_added", .warning, "action marks",
                            "Marked in the source but not in ergon.json as marked: \(names.joined(separator: ", ")). A mark does nothing until it is added.",
                            fix: "ergon add --marked")]
        }
        return [Finding("marks", .ok, "action marks", "\(marked.matches.count) marked declaration(s), all in ergon.json.")]
    }
}
