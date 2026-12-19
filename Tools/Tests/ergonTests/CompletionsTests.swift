import Foundation
import Testing

@testable import ergon

@Suite("ergon completions")
struct CompletionsTests {
    let spec = CompletionSpec.parse(usage)

    /// The usage synopsis, one entry per `ergon ...` line with its continuation lines.
    var entries: [(command: String, text: String)] {
        var out: [(String, String)] = []
        var inside = false
        for line in usage.split(separator: "\n", omittingEmptySubsequences: false) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text == "usage:" { inside = true; continue }
            guard inside else { continue }
            if text.isEmpty { break }
            if text.hasPrefix("ergon ") { out.append((String(text.split(separator: " ")[1]), text)) }
            else { out[out.count - 1].1 += " " + text }
        }
        return out
    }

    func flags(in text: String) -> Set<String> {
        let pattern = try! NSRegularExpression(pattern: "--[a-z][a-z-]*")
        return Set(pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { String(text[Range($0.range, in: text)!]) })
    }

    @Test func everyCommandAndFlagOfTheUsageTextIsCompletedAndNothingElse() {
        let wanted = Dictionary(grouping: entries, by: \.command).mapValues { lines in lines.map { flags(in: $0.text) }.reduce(Set()) { $0.union($1) } }
        #expect(Set(spec.commands.map(\.name)) == Set(wanted.keys))
        #expect(wanted.count > 15)
        for command in spec.commands {
            #expect(Set(command.flags.map(\.name)) == wanted[command.name], "\(command.name)")
        }
        // Each shell's script names every flag of every command.
        for shell in ["zsh", "bash", "fish"] {
            let script = spec.script(for: shell)!
            for command in spec.commands {
                for flag in command.flags {
                    let needle = shell == "fish" ? "-n '__fish_seen_subcommand_from \(command.name)' -l \(flag.name.dropFirst(2))" : flag.name
                    #expect(script.contains(needle), "\(shell): \(command.name) \(flag.name)")
                }
            }
        }
        #expect(spec.script(for: "tcsh") == nil)
    }

    @Test func valuesWordsAndPathsComeFromTheUsageText() throws {
        func flag(_ command: String, _ name: String) throws -> CompletionSpec.Flag {
            try #require(spec.commands.first { $0.name == command }?.flags.first { $0.name == name })
        }
        #expect(try flag("add", "--receiver").choices == ["current", "hook", "menu", "none"])
        #expect(try flag("init", "--context").choices == ["selection", "none"])
        #expect(try flag("doctor", "--project").path)
        #expect(try flag("doctor", "--json") == CompletionSpec.Flag(name: "--json"))
        #expect(try flag("scan", "--max").takesValue && !flag("scan", "--all").takesValue)
        // `--example` is a switch for init and takes JSON for add.
        #expect(try !flag("init", "--example").takesValue && flag("add", "--example").takesValue)
        #expect(spec.commands.first { $0.name == "connect" }?.words == ["codex", "claude-desktop", "claude-code", "cursor", "gemini", "all"])
        #expect(spec.commands.first { $0.name == "catalog" }?.subcommands == ["list", "status", "doctor", "register", "allow", "accept", "deny", "pause", "resume", "expose", "mcp"])
        #expect(spec.commands.first { $0.name == "completions" }?.words == ["zsh", "bash", "fish"])
    }

    /// Runs a shell on a script with a hard stop. Nothing here opens a window.
    func shell(_ path: String, _ arguments: [String]) throws -> (status: Int32, output: String) {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let stop = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: stop)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        stop.cancel()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    @Test func theScriptsParseAndBashCompletesFromThem() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ergon-completions-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["zsh", "bash", "fish"] {
            try spec.script(for: name)!.write(to: folder.appending(path: name), atomically: true, encoding: .utf8)
        }
        #expect(try shell("/bin/zsh", ["-n", folder.appending(path: "zsh").path]).status == 0)
        #expect(try shell("/bin/bash", ["-n", folder.appending(path: "bash").path]).status == 0)
        func complete(_ words: [String]) throws -> [String] {
            let line = "source '\(folder.appending(path: "bash").path)'; COMP_WORDS=(\(words.map { "'\($0)'" }.joined(separator: " "))); "
                + "COMP_CWORD=\(words.count - 1); _ergon; printf '%s\\n' \"${COMPREPLY[@]}\""
            return try shell("/bin/bash", ["-c", line]).output.split(separator: "\n").map(String.init)
        }
        #expect(try complete(["ergon", "do"]) == ["doctor"])
        #expect(try complete(["ergon", "doctor", "--re"]) == ["--report"])
        #expect(try complete(["ergon", "add", "x", "--receiver", ""]) == ["current", "hook", "menu", "none"])
        #expect(try complete(["ergon", "connect", "cl"]) == ["claude-desktop", "claude-code"])
        #expect(try complete(["ergon", "catalog", "al"]) == ["allow"])
    }
}
