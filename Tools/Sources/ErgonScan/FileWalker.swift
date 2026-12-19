import Foundation

/// Read-only directory walk. Never follows symlinks (checked with `lstat` and again with
/// `O_NOFOLLOW` at open), skips hard-linked files, build and dependency folders, hidden
/// entries, oversize files, and caps the file count. Every skip is reported.
enum FileWalker {
    static let excludedDirectories: Set<String> = [".build", "DerivedData", "Pods", "Carthage", ".git", "node_modules", ".swiftpm"]
    private static let maxNotesPerCode = 200

    struct Result {
        var root: String
        var files: [SourceFile]
        var limits: [LimitNote]
    }

    static func walk(root: String, options: ScanOptions) throws -> Result {
        guard let resolved = realpath(root, nil) else { throw ScanError.notFound(root) }
        let canonical = String(cString: resolved)
        free(resolved)

        var walker = State(options: options)
        var info = stat()
        guard lstat(canonical, &info) == 0 else { throw ScanError.notFound(root) }
        if info.st_mode & S_IFMT == S_IFREG {
            let name = (canonical as NSString).lastPathComponent
            walker.consider(absolute: canonical, relative: name, info: info)
            return Result(root: (canonical as NSString).deletingLastPathComponent, files: walker.files, limits: walker.finish())
        }
        guard info.st_mode & S_IFMT == S_IFDIR else { throw ScanError.notReadable(root) }
        walker.visit(directory: canonical, relative: "", depth: 0)
        return Result(root: canonical, files: walker.files, limits: walker.finish())
    }

    private struct State {
        let options: ScanOptions
        var files: [SourceFile] = []
        var limits: [LimitNote] = []
        var noteCounts: [LimitNote.Code: Int] = [:]
        var hiddenSkipped = 0
        var objectiveC = 0
        var capped = 0

        init(options: ScanOptions) { self.options = options }

        mutating func note(_ code: LimitNote.Code, _ path: String, _ detail: String) {
            noteCounts[code, default: 0] += 1
            if noteCounts[code]! <= maxNotesPerCode {
                limits.append(LimitNote(code: code, path: path, count: nil, detail: detail))
            }
        }

        mutating func finish() -> [LimitNote] {
            for (code, count) in noteCounts where count > maxNotesPerCode {
                limits.append(LimitNote(code: code, path: nil, count: count - maxNotesPerCode, detail: "more entries of this kind not listed"))
            }
            if hiddenSkipped > 0 {
                limits.append(LimitNote(code: .hiddenEntrySkipped, path: nil, count: hiddenSkipped, detail: "hidden files and folders are not scanned"))
            }
            if objectiveC > 0 {
                limits.append(LimitNote(code: .objectiveCSource, path: nil, count: objectiveC,
                                        detail: "Objective-C files are not read: Ergon binds Swift declarations. Wrap what you need in a Swift function"))
            }
            if capped > 0 {
                limits.append(LimitNote(code: .fileCountCapped, path: nil, count: capped,
                                        detail: "only the first \(options.maxFiles) Swift files in path order were scanned"))
            }
            return limits
        }

        mutating func visit(directory: String, relative: String, depth: Int) {
            if depth > options.maxDepth {
                note(.depthCapped, relative, "deeper than \(options.maxDepth) folders")
                return
            }
            let names: [String]
            do {
                names = try FileManager.default.contentsOfDirectory(atPath: directory).sorted()
            } catch {
                note(.unreadable, relative.isEmpty ? "." : relative, "folder could not be listed")
                return
            }
            for name in names {
                let absolute = directory + "/" + name
                let path = relative.isEmpty ? name : relative + "/" + name
                var info = stat()
                guard lstat(absolute, &info) == 0 else { note(.unreadable, path, "lstat failed"); continue }
                let type = info.st_mode & S_IFMT
                if type == S_IFLNK {
                    note(.symlinkSkipped, path, "symlinks are never followed")
                    continue
                }
                if excludedDirectories.contains(name), type == S_IFDIR {
                    note(.excludedDirectory, path, "build, dependency, or VCS folder")
                    continue
                }
                if name.hasPrefix(".") { hiddenSkipped += 1; continue }
                if type == S_IFDIR {
                    visit(directory: absolute, relative: path, depth: depth + 1)
                } else if type == S_IFREG, name.hasSuffix(".swift") {
                    consider(absolute: absolute, relative: path, info: info)
                } else if type == S_IFREG, name.hasSuffix(".m") || name.hasSuffix(".mm") {
                    objectiveC += 1
                }
            }
        }

        mutating func consider(absolute: String, relative: String, info: stat) {
            if files.count >= options.maxFiles { capped += 1; return }
            if info.st_nlink > 1 { note(.hardLinkSkipped, relative, "file has \(info.st_nlink) hard links"); return }
            if Int(info.st_size) > options.maxFileBytes {
                note(.fileTooLarge, relative, "\(info.st_size) bytes, limit \(options.maxFileBytes)")
                return
            }
            switch readFile(absolute, limit: options.maxFileBytes) {
            case let .success(text): files.append(SourceFile(path: relative, text: text))
            case let .failure(problem): note(problem.code, relative, problem.detail)
            }
        }
    }

    struct ReadProblem: Error {
        var code: LimitNote.Code
        var detail: String
    }

    /// Opens with `O_NOFOLLOW` so a file swapped for a symlink after `lstat` is refused, then
    /// re-checks type, link count, and size on the open descriptor.
    static func readFile(_ path: String, limit: Int) -> Swift.Result<String, ReadProblem> {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else {
            return .failure(ReadProblem(code: errno == ELOOP ? .symlinkSkipped : .unreadable, detail: "open failed: \(String(cString: strerror(errno)))"))
        }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            return .failure(ReadProblem(code: .unreadable, detail: "not a regular file"))
        }
        if info.st_nlink > 1 { return .failure(ReadProblem(code: .hardLinkSkipped, detail: "file has \(info.st_nlink) hard links")) }
        if Int(info.st_size) > limit { return .failure(ReadProblem(code: .fileTooLarge, detail: "\(info.st_size) bytes, limit \(limit)")) }

        var bytes = [UInt8](repeating: 0, count: limit + 1)
        var total = 0
        while total <= limit {
            let count = bytes.withUnsafeMutableBytes { buffer in
                read(fd, buffer.baseAddress! + total, limit + 1 - total)
            }
            if count < 0 {
                if errno == EINTR || errno == EAGAIN { continue }
                return .failure(ReadProblem(code: .unreadable, detail: "read failed"))
            }
            if count == 0 { break }
            total += count
        }
        if total > limit { return .failure(ReadProblem(code: .fileTooLarge, detail: "grew past \(limit) bytes while reading")) }
        guard let text = String(bytes: bytes[0..<total], encoding: .utf8) else {
            return .failure(ReadProblem(code: .notUTF8, detail: "not valid UTF-8"))
        }
        return .success(text)
    }
}
