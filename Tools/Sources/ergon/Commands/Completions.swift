import Foundation

/// Shell completions, made from the usage text so they cannot name a flag the tool does not take.
struct CompletionSpec: Equatable {
    struct Flag: Equatable {
        var name: String
        var takesValue = false
        /// The values the usage text lists for it, as in `--receiver current|hook|none`.
        var choices: [String] = []
        /// The value is a file or a folder.
        var path = false
    }

    struct Command: Equatable {
        var name: String
        /// `list`, `allow`, ... for `ergon catalog`.
        var subcommands: [String] = []
        /// Words the command takes in place, as `ergon connect codex`.
        var words: [String] = []
        var flags: [Flag] = []
    }

    var commands: [Command] = []

    /// Reads the synopsis: the lines from `usage:` to the first empty line. A line that does not
    /// start with `ergon` continues the one above it.
    static func parse(_ usage: String) -> CompletionSpec {
        var entries: [String] = []
        var inside = false
        for line in usage.split(separator: "\n", omittingEmptySubsequences: false) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text == "usage:" { inside = true; continue }
            guard inside else { continue }
            if text.isEmpty { break }
            if text.hasPrefix("ergon ") { entries.append(String(text.dropFirst("ergon ".count))) }
            else if !entries.isEmpty { entries[entries.count - 1] += " " + text }
        }
        var spec = CompletionSpec()
        // A flag, then its value when the next thing is not another flag, a bracket or a bar.
        let flag = try! NSRegularExpression(pattern: #"(--[a-z][a-z-]*)(?: (?![\[\]()|]|--)(\S+))?"#)
        let wordGroup = try! NSRegularExpression(pattern: #"^\[([a-z-]+(?: \| [a-z-]+)+)\]"#)
        for entry in entries {
            let parts = entry.split(separator: " ", maxSplits: 2).map(String.init)
            guard let name = parts.first else { continue }
            var rest = parts.dropFirst().joined(separator: " ")
            var index = spec.commands.firstIndex { $0.name == name } ?? {
                spec.commands.append(Command(name: name))
                return spec.commands.count - 1
            }()
            index = min(index, spec.commands.count - 1)
            if parts.count > 1, parts[1].range(of: "^[a-z]+$", options: .regularExpression) != nil {
                if !spec.commands[index].subcommands.contains(parts[1]) { spec.commands[index].subcommands.append(parts[1]) }
                rest = parts.count > 2 ? parts[2] : ""
            }
            let whole = NSRange(rest.startIndex..., in: rest)
            if let match = wordGroup.firstMatch(in: rest, range: whole), let range = Range(match.range(at: 1), in: rest) {
                for word in rest[range].components(separatedBy: " | ") where !spec.commands[index].words.contains(word) {
                    spec.commands[index].words.append(word)
                }
            }
            for match in flag.matches(in: rest, range: whole) {
                guard let nameRange = Range(match.range(at: 1), in: rest) else { continue }
                var found = Flag(name: String(rest[nameRange]))
                if let valueRange = Range(match.range(at: 2), in: rest) {
                    found.takesValue = true
                    let value = rest[valueRange].trimmingCharacters(in: CharacterSet(charactersIn: "[]().'\""))
                    if value.range(of: #"^[a-z-]+(\|[a-z-]+)+$"#, options: .regularExpression) != nil { found.choices = value.components(separatedBy: "|") }
                    found.path = ["path", "folder", "file", "binary"].contains { value.hasPrefix($0) }
                }
                if let at = spec.commands[index].flags.firstIndex(where: { $0.name == found.name }) {
                    // The same flag on two usage lines: keep the fuller one.
                    if found.takesValue, !spec.commands[index].flags[at].takesValue { spec.commands[index].flags[at] = found }
                } else {
                    spec.commands[index].flags.append(found)
                }
            }
        }
        return spec
    }

    func script(for shell: String) -> String? {
        switch shell {
        case "zsh": return zsh
        case "bash": return bash
        case "fish": return fish
        default: return nil
        }
    }

    var zsh: String {
        var out = ["#compdef ergon", "# Made by `ergon completions zsh` from the usage text. Do not edit.", "", "_ergon() {",
                   "  local -a commands", "  commands=(\(commands.map(\.name).joined(separator: " ")))",
                   "  if (( CURRENT == 2 )); then", "    compadd -a commands", "    return", "  fi",
                   "  case ${words[2]} in"]
        for command in commands {
            out.append("    \(command.name))")
            var specs = command.flags.map { flag -> String in
                if !flag.choices.isEmpty { return "'\(flag.name)=:value:(\(flag.choices.joined(separator: " ")))'" }
                if flag.path { return "'\(flag.name)=:path:_files'" }
                return flag.takesValue ? "'\(flag.name)=:value:'" : "'\(flag.name)'"
            }
            let words = command.subcommands + command.words
            specs.append(words.isEmpty ? "'*:file:_files'" : "'*:word:(\(words.joined(separator: " ")))'")
            // -s is not given: every flag is long. A value may follow after a space or `=`.
            out.append("      _arguments " + specs.map { $0.replacingOccurrences(of: "=:", with: ":") }.joined(separator: " "))
            out.append("      ;;")
        }
        out += ["  esac", "}", "", "_ergon \"$@\""]
        return out.joined(separator: "\n") + "\n"
    }

    var bash: String {
        var out = ["# Made by `ergon completions bash` from the usage text. Do not edit.", "_ergon() {",
                   "  local cur prev words", "  cur=\"${COMP_WORDS[COMP_CWORD]}\"", "  prev=\"${COMP_WORDS[COMP_CWORD-1]}\"",
                   "  if [ \"$COMP_CWORD\" -eq 1 ]; then",
                   "    COMPREPLY=($(compgen -W \"\(commands.map(\.name).joined(separator: " "))\" -- \"$cur\"))", "    return", "  fi",
                   "  case \"${COMP_WORDS[1]}\" in"]
        for command in commands {
            out.append("    \(command.name))")
            let valued = command.flags.filter { !$0.choices.isEmpty || $0.path }
            if !valued.isEmpty {
                out.append("      case \"$prev\" in")
                for flag in valued {
                    out.append("        \(flag.name)) " + (flag.choices.isEmpty
                        ? "COMPREPLY=($(compgen -f -- \"$cur\")); return ;;"
                        : "COMPREPLY=($(compgen -W \"\(flag.choices.joined(separator: " "))\" -- \"$cur\")); return ;;"))
                }
                out.append("      esac")
            }
            out.append("      words=\"\((command.subcommands + command.words + command.flags.map(\.name)).joined(separator: " "))\"")
            out.append("      ;;")
        }
        out += ["    *) words=\"\" ;;", "  esac", "  COMPREPLY=($(compgen -W \"$words\" -- \"$cur\"))",
                "  if [ ${#COMPREPLY[@]} -eq 0 ]; then COMPREPLY=($(compgen -f -- \"$cur\")); fi", "}", "complete -F _ergon ergon"]
        return out.joined(separator: "\n") + "\n"
    }

    var fish: String {
        var out = ["# Made by `ergon completions fish` from the usage text. Do not edit.",
                   "complete -c ergon -n __fish_use_subcommand -f -a '\(commands.map(\.name).joined(separator: " "))'"]
        for command in commands {
            let seen = "__fish_seen_subcommand_from \(command.name)"
            let words = command.subcommands + command.words
            if !words.isEmpty { out.append("complete -c ergon -n '\(seen)' -f -a '\(words.joined(separator: " "))'") }
            for flag in command.flags {
                var line = "complete -c ergon -n '\(seen)' -l \(flag.name.dropFirst(2))"
                if !flag.choices.isEmpty { line += " -x -a '\(flag.choices.joined(separator: " "))'" }
                else if flag.path { line += " -r -F" }
                else if flag.takesValue { line += " -x" }
                out.append(line)
            }
        }
        return out.joined(separator: "\n") + "\n"
    }
}

/// `ergon completions zsh|bash|fish`: prints the script. Where it goes is the developer's choice.
func runCompletions(_ arguments: [String]) {
    guard arguments.count == 1, let script = CompletionSpec.parse(usage).script(for: arguments[0]) else {
        fail("ergon completions takes one shell: zsh, bash or fish\n\n" + usageForThisCommand(), code: 64)
    }
    print(script, terminator: "")
}
