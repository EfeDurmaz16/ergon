import ErgonScan
import Foundation

/// Joins the marks in a project's sources with the candidates `ergon scan` found.
public struct MarkedCandidates: Sendable, Equatable {
    public struct Match: Sendable, Equatable {
        public var candidate: Candidate
        public var mark: Mark
        /// Line of the mark itself.
        public var line: Int
    }

    public struct Problem: Sendable, Equatable {
        public var file: String
        public var line: Int
        public var message: String

        public var description: String { "\(file):\(line): \(message)" }
    }

    /// Marked candidates, in the report's order.
    public var matches: [Match] = []
    /// Marks that cannot be used, each with the reason. A project with problems adds nothing
    /// until they are fixed, so a typo never drops a tool silently.
    public var problems: [Problem] = []

    /// - Parameter source: Returns the text of a file given its path relative to the report
    ///   root, or nil when it cannot be read.
    public static func find(in report: ScanReport, files: [String], source: (String) -> String?) -> MarkedCandidates {
        var result = MarkedCandidates()
        let byFile = Dictionary(grouping: report.candidates, by: \.file)
        for file in Set(files).union(byFile.keys).sorted() {
            guard let text = source(file), text.contains(Mark.keyword) else { continue }
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            var used = Set<Int>()
            for candidate in byFile[file] ?? [] where candidate.line >= 1 && candidate.line <= lines.count {
                // Walk up from the declaration through its attributes and comments.
                var found: [Int] = []
                var index = candidate.line - 2
                while index >= 0 {
                    let trimmed = lines[index].drop(while: { $0 == " " || $0 == "\t" })
                    guard trimmed.hasPrefix("//") || trimmed.hasPrefix("@") else { break }
                    if Mark.isMark(lines[index]) { found.append(index) }
                    index -= 1
                }
                guard let markIndex = found.first else { continue }
                used.formUnion(found)
                if found.count > 1 {
                    result.problems.append(
                        Problem(file: file, line: markIndex + 1, message: "\(candidate.qualifiedName) has more than one @ErgonAction mark."))
                    continue
                }
                switch Mark.parse(lines[markIndex]) {
                case .success(let mark):
                    result.matches.append(Match(candidate: candidate, mark: mark, line: markIndex + 1))
                case .failure(let failure):
                    result.problems.append(Problem(file: file, line: markIndex + 1, message: failure.message))
                }
            }
            for (index, line) in lines.enumerated() where Mark.isMark(line) && !used.contains(index) {
                result.problems.append(
                    Problem(
                        file: file, line: index + 1,
                        message:
                            "this mark is not right above a function, method, computed property or App Intent that `ergon scan` lists. Only attributes and comments may sit between the mark and the declaration."
                    ))
            }
        }
        // Two marks that ask for the same tool name would overwrite each other.
        var names: [String: Match] = [:]
        for match in result.matches {
            guard let name = match.mark.name else { continue }
            if let first = names[name] {
                result.problems.append(
                    Problem(
                        file: match.candidate.file, line: match.line,
                        message: "the name \"\(name)\" is already used by the mark at \(first.candidate.file):\(first.line)."))
            } else {
                names[name] = match
            }
        }
        result.problems.sort { ($0.file, $0.line) < ($1.file, $1.line) }
        return result
    }

    /// Swift files under `root`, relative and `/` separated, skipping what `ergon scan` skips:
    /// hidden entries, build and dependency folders, symlinks and files over 2 MB.
    public static func swiftFiles(under root: String) -> [String] {
        let skipped: Set<String> = [".build", "DerivedData", "Pods", "Carthage", ".git", "node_modules", ".swiftpm"]
        let base = URL(filePath: root, directoryHint: .isDirectory).standardizedFileURL
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey, .fileSizeKey]
        guard let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
        else { return [] }
        var files: [String] = []
        for case let url as URL in walker {
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            if values.isSymbolicLink == true {
                walker.skipDescendants()
                continue
            }
            if values.isDirectory == true {
                if skipped.contains(url.lastPathComponent) { walker.skipDescendants() }
                continue
            }
            guard values.isRegularFile == true, url.pathExtension == "swift", (values.fileSize ?? 0) <= 2_000_000 else { continue }
            let path = url.standardizedFileURL.path
            guard path.hasPrefix(base.path + "/") else { continue }
            files.append(String(path.dropFirst(base.path.count + 1)))
        }
        return files.sorted()
    }
}
