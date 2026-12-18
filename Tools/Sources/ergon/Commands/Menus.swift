import ErgonScan
import Foundation

/// `ergon menus`: the commands of the app's main menu that the project declares, each with the
/// line that exposes it. Reads files only.
func runMenus(_ arguments: [String]) {
    let options = parse(arguments, flags: ["--json"], values: ["--filter"])
    guard options.positional.count <= 1 else { fail("only one path is accepted\n\n" + usageForThisCommand(), code: 64) }
    let root = options.positional.first ?? FileManager.default.currentDirectoryPath
    var found = MenuCommands.find(root: root)
    if let filter = options.values["--filter"]?.lowercased() {
        found = found.filter { $0.id.lowercased().contains(filter) || ($0.action ?? "").lowercased().contains(filter) }
    }
    if options.flags.contains("--json") {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(found) else { fail("Could not encode the menu commands.") }
        print(String(decoding: data, as: UTF8.self))
        return
    }
    guard !found.isEmpty else {
        print("No menu commands found in a storyboard, a xib or SwiftUI Commands under \(root).")
        print("A menu built in code sends @objc actions: `ergon scan` lists them, and `ergon add <id> --write --receiver menu` exposes one as its menu command.")
        return
    }
    var file = ""
    for command in found {
        if command.file != file {
            file = command.file
            print(file)
        }
        print("  " + command.path.joined(separator: " > ") + (command.action.map { "    sends \($0)" } ?? ""))
    }
    print("")
    print("\(found.count) menu command\(found.count == 1 ? "" : "s"). Nothing is selected. To expose one as a tool:")
    print("  ergon add \"\(found[0].id)\" --write")
    print("The app asks Approve or Deny, then runs the command as if it was chosen from the menu. While the menu item is disabled the call is refused and nobody is asked.")
}
