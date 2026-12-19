import Foundation

public struct ScanOptions: Sendable {
    public var includeTests: Bool
    /// Files larger than this are skipped and reported.
    public var maxFileBytes: Int
    /// At most this many Swift files are parsed; the rest are reported.
    public var maxFiles: Int
    public var maxDepth: Int
    /// The module generated bindings are written into. Candidates from other modules then need
    /// public access (`crossModuleAccess`). nil skips the check.
    public var targetModule: String?

    public init(includeTests: Bool = false, maxFileBytes: Int = 512 * 1024, maxFiles: Int = 20_000, maxDepth: Int = 64,
                targetModule: String? = nil) {
        self.targetModule = targetModule
        self.includeTests = includeTests
        self.maxFileBytes = maxFileBytes
        self.maxFiles = maxFiles
        self.maxDepth = maxDepth
    }
}

/// An in-memory source file, path relative to the scan root.
public struct SourceFile: Sendable {
    public var path: String
    public var text: String

    public init(path: String, text: String) {
        self.path = path
        self.text = text
    }
}

public enum ScanError: Error, CustomStringConvertible {
    case notFound(String)
    case notReadable(String)

    public var description: String {
        switch self {
        case let .notFound(path): return "No such file or directory: \(path)"
        case let .notReadable(path): return "Cannot read: \(path)"
        }
    }
}

public enum ErgonScanner {
    public static let version = "0.1.0"
    /// Files whose first 512 bytes contain this marker were written by `ergon add` and are skipped.
    public static let generatedMarker = "ergon:generated"

    /// Scans a directory (or one `.swift` file) on disk. Reads files only. Symlinks are never
    /// followed, hard-linked files are skipped, and nothing is compiled or executed.
    public static func scan(root: String, options: ScanOptions = ScanOptions()) throws -> ScanReport {
        let walk = try FileWalker.walk(root: root, options: options)
        return scan(sources: walk.files, root: walk.root, options: options, limits: walk.limits)
    }

    /// Scans in-memory sources. Applies the same generated-file and test-file rules as `scan(root:)`.
    public static func scan(sources: [SourceFile], root: String = "<memory>", options: ScanOptions = ScanOptions(),
                            limits: [LimitNote] = []) -> ScanReport {
        var limits = limits
        var kept: [SourceFile] = []
        var testsExcluded = 0
        for source in sources.sorted(by: { $0.path < $1.path }) {
            if String(decoding: source.text.utf8.prefix(512), as: UTF8.self).contains(generatedMarker) {
                limits.append(LimitNote(code: .generatedFileSkipped, path: source.path, count: nil,
                                        detail: "written by ergon add (marker `\(generatedMarker)`)"))
                continue
            }
            if !options.includeTests, isTestFile(source) {
                testsExcluded += 1
                continue
            }
            if (source.path as NSString).lastPathComponent == "Package.swift" {
                limits.append(LimitNote(code: .packageManifestSkipped, path: source.path, count: nil, detail: "SwiftPM manifest"))
                continue
            }
            kept.append(source)
        }
        if testsExcluded > 0 {
            limits.append(LimitNote(code: .testsExcluded, path: nil, count: testsExcluded,
                                    detail: "test, mock and stub files are excluded; pass --include-tests to scan them"))
        }

        var records = parseAll(kept)
        records = withoutErgonOwned(records)
        CallEffects.follow(&records)
        AppSurfaces.markLiveState(&records)
        AppSurfaces.markSilentErrors(&records)
        let assessor = Assessor(files: records, targetModule: options.targetModule)
        var (candidates, skipped) = assessor.assess(files: records)
        for (reason, count) in skipped.sorted(by: { $0.key < $1.key }) {
            limits.append(LimitNote(code: .declarationsSkipped, path: nil, count: count, detail: reason))
        }
        for member in records.flatMap(\.members) where member.docTruncated {
            limits.append(LimitNote(code: .docCommentTruncated, path: "\(member.file):\(member.line)", count: nil,
                                    detail: "doc comment cut at \(maxDocCommentLength) characters"))
        }

        disambiguate(&candidates)
        assessor.markTextSearch(&candidates)
        for index in candidates.indices {
            Suggestions.attach(to: &candidates[index])
            Descriptions.attach(to: &candidates[index])
        }
        assessor.proposeDescriptions(&candidates)
        candidates.sort { ($0.file, $0.line, $0.column, $0.id) < ($1.file, $1.line, $1.column, $1.id) }
        limits.sort { ($0.code.rawValue, $0.path ?? "", $0.detail) < ($1.code.rawValue, $1.path ?? "", $1.detail) }

        var byKind: [String: Int] = [:]
        var byIssue: [String: Int] = [:]
        for candidate in candidates {
            byKind[candidate.kind.rawValue, default: 0] += 1
            for code in Set(candidate.binding.issues.map(\.code.rawValue)) { byIssue[code, default: 0] += 1 }
        }
        let bindable = candidates.filter { $0.binding.status == .bindable }.count
        var summary = Summary(filesScanned: kept.count, candidates: candidates.count, bindable: bindable,
                              notBindable: candidates.count - bindable,
                              appIntents: candidates.filter { $0.kind == .appIntent }.count,
                              byKind: byKind, byIssue: byIssue)
        // Generated code lands in one target. With several modules and none named, the total
        // counts members that target may not be able to reach, so say where they are.
        let modules = Dictionary(grouping: candidates.filter { $0.binding.status == .bindable }, by: { $0.moduleHint ?? "" })
        if options.targetModule == nil, Set(candidates.compactMap(\.moduleHint)).count > 1 {
            summary.bindableByModule = modules.filter { !$0.key.isEmpty }.mapValues(\.count)
        }
        summary.targetModule = options.targetModule
        return ScanReport(generator: "ergon-scan \(version)", root: root, summary: summary, candidates: candidates, limits: limits)
    }

    static func isTestFile(_ source: SourceFile) -> Bool {
        let components = source.path.split(separator: "/").map(String.init)
        for directory in components.dropLast() where directory.hasSuffix("Tests") || directory.hasSuffix("Test") || directory == "Tests" {
            return true
        }
        // Test support that ships beside the app's sources: mocks, stubs, fakes.
        let support: Set<String> = ["mocks", "mock", "stubs", "fakes", "testsupport", "testing", "testhelpers", "testutilities",
                                    "testdoubles", "previewcontent"]
        for directory in components.dropLast() {
            let plain = directory.lowercased().filter { $0.isLetter }
            if support.contains(plain) || plain.hasSuffix("testsupport") || plain.hasSuffix("testhelpers") { return true }
        }
        let name = components.last ?? ""
        if name.hasSuffix("Tests.swift") || name.hasSuffix("Test.swift") { return true }
        let stem = String(name.dropLast(name.hasSuffix(".swift") ? 6 : 0))
        if ["Mock", "Mocks", "Stub", "Stubs", "Fake", "Fakes"].contains(where: { stem.hasSuffix($0) || (stem.hasPrefix($0) && stem.dropFirst($0.count).first?.isUppercase == true) }) {
            return true
        }
        return false
    }

    static func moduleHint(_ path: String) -> String? {
        let components = path.split(separator: "/").map(String.init)
        guard let index = components.lastIndex(of: "Sources"), index + 1 < components.count - 1 else { return nil }
        return components[index + 1]
    }

    static func parseRecords(_ sources: [SourceFile]) -> [FileRecords] { parseAll(sources) }

    /// Drops what belongs to Ergon and not to the app: members of the generated `ErgonActions`
    /// type and of any extension that conforms a type to an `Ergon...` protocol (check, preview
    /// and receiver hooks). They are how tools are wired, never tools themselves.
    static func withoutErgonOwned(_ files: [FileRecords]) -> [FileRecords] {
        files.map { file in
            var file = file
            let hooked = Set(file.containers.filter { container in
                container.inherited.contains { $0.hasPrefix("Ergon") && $0 != "ErgonActions" }
            }.map(\.path))
            let before = file.members.count
            file.members.removeAll { $0.enclosingPath.first == "ErgonActions" || (hooked.contains($0.enclosingPath) && $0.enclosingKind == .extension) }
            if file.members.count < before { file.skipped["Ergon hook or generated type", default: 0] += before - file.members.count }
            return file
        }
    }

    private static func parseAll(_ sources: [SourceFile]) -> [FileRecords] {
        let results = ResultBox(count: sources.count)
        DispatchQueue.concurrentPerform(iterations: sources.count) { index in
            let source = sources[index]
            results.set(index, Collector.collect(file: source.path, moduleHint: moduleHint(source.path), source: source.text))
        }
        return results.values
    }

    /// Ids must be unique. Overloads that share labels get their parameter types appended, and
    /// any remaining duplicates (for example `#if` branches) get `~2`, `~3` in source order.
    private static func disambiguate(_ candidates: inout [Candidate]) {
        var groups: [String: [Int]] = [:]
        for (index, candidate) in candidates.enumerated() { groups[candidate.id, default: []].append(index) }
        for (_, indices) in groups where indices.count > 1 {
            for index in indices {
                let types = candidates[index].signature.parameters.map(\.type).joined(separator: ",")
                if candidates[index].kind != .computedProperty && candidates[index].kind != .appIntent {
                    candidates[index].id += "[\(types)]"
                }
            }
        }
        groups = [:]
        for (index, candidate) in candidates.enumerated() { groups[candidate.id, default: []].append(index) }
        for (_, indices) in groups where indices.count > 1 {
            let ordered = indices.sorted { (candidates[$0].line, candidates[$0].column) < (candidates[$1].line, candidates[$1].column) }
            for (position, index) in ordered.enumerated() where position > 0 {
                candidates[index].id += "~\(position + 1)"
            }
        }
    }
}

private final class ResultBox: @unchecked Sendable {
    private var storage: [FileRecords]
    private let lock = NSLock()

    init(count: Int) { storage = Array(repeating: FileRecords(), count: count) }

    func set(_ index: Int, _ value: FileRecords) {
        lock.lock()
        storage[index] = value
        lock.unlock()
    }

    var values: [FileRecords] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}
