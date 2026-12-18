import Foundation

/// `ergon <command> --help`: the lines of `usage` that are about one command, so a reader does
/// not scroll through every other command. Cut from the one usage text, so it cannot drift.
func help(for command: String) -> String? {
    // add, remove, generate and list are one family in the text; ci is listed as `ci init`.
    let lines = usage.components(separatedBy: "\n")
    var synopsis: [String] = []
    var index = 0
    while index < lines.count {
        let line = lines[index]
        if line == "  ergon \(command)" || line.hasPrefix("  ergon \(command) ") {
            synopsis.append(line)
            index += 1
            // Continuation lines are indented further and are not another command.
            while index < lines.count, lines[index].hasPrefix("    "), !lines[index].hasPrefix("  ergon ") {
                synopsis.append(lines[index])
                index += 1
            }
        } else {
            index += 1
        }
    }
    guard !synopsis.isEmpty else { return nil }

    var description: [String] = []
    if let start = lines.firstIndex(where: { isHeading($0, command) }) {
        description.append(lines[start])
        var next = start + 1
        while next < lines.count, lines[next].hasPrefix("    ") {
            description.append(lines[next])
            next += 1
        }
    }
    var out = ["usage:"] + synopsis
    if !description.isEmpty { out += [""] + description }
    if ["add", "remove", "generate", "upgrade"].contains(command) {
        out += ["", "--dry-run prints every change as a diff and writes nothing. --diff prints the diff and writes."]
    }
    out += ["", "`ergon --help` lists every command."]
    return out.joined(separator: "\n")
}

/// A description starts at two spaces, the command name, then its text: `  scan      Read ...`.
private func isHeading(_ line: String, _ command: String) -> Bool {
    guard line.hasPrefix("  \(command) "), !line.hasPrefix("  ergon ") else { return false }
    let rest = line.dropFirst(2 + command.count)
    // `ci` is described under `ci init`.
    return rest.hasPrefix("  ") || rest.hasPrefix(" init ")
}

/// What to print under a usage error: the help of the command being run, or everything.
func usageForThisCommand() -> String {
    CommandLine.arguments.dropFirst().first.flatMap(help(for:)) ?? usage
}
