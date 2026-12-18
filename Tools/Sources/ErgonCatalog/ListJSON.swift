import ErgonVerify
import Foundation

/// `ergon catalog list --json`. The schema is documented in docs/local-catalog.md; keep both in step.
public func catalogListJSON(
    store: CatalogStore, statuses: [AppStatus], open: Set<String>, problems: [String], unregisteredGrants: [String] = []
) throws -> String {
    let apps: [JSON] = statuses.map { status in
        let entry = status.entry
        return [
            "id": .string(entry.id), "name": .string(entry.name), "command": .array(entry.command.map(JSON.string)),
            "sdk": .string(entry.sdk), "state": .string(status.state.rawValue),
            "running": .bool(open.contains(RunningApps.resolved(entry.command[0]))),
            "bundleID": entry.bundleID.map(JSON.string) ?? .null, "appPath": entry.appPath.map(JSON.string) ?? .null,
            "socket": entry.socket.map(JSON.string) ?? .null,
            "launchFor": .array(status.launchFor.map(JSON.string)),
            "pausedFor": .array(status.pausedFor.map(JSON.string)),
            "installed": .bool(status.installed),
            "staleCommands": .array(status.staleCommands.map { .array($0.map(JSON.string)) }),
            "tools": .array(
                status.tools.map { tool in
                    let description = entry.tools.first { $0.name == tool.name }?.description ?? ""
                    return [
                        "name": .string(tool.name),
                        "exposedName": CatalogName.compose(app: entry.id, tool: tool.name).map(JSON.string) ?? .null,
                        "effect": .string(tool.effect.rawValue), "description": .string(description),
                        "allowedFor": .array(tool.allowedFor.map(JSON.string)),
                        "effectChangedFor": .array(tool.effectChangedFor.map(JSON.string)),
                    ]
                }),
        ]
    }
    let document: JSON = [
        "format": 1, "catalog": .string(store.directory.path(percentEncoded: false)), "apps": .array(apps),
        "problems": .array(problems.map(JSON.string)),
        "unregisteredGrants": .array(unregisteredGrants.map(JSON.string)),
    ]
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    return String(decoding: try encoder.encode(document), as: UTF8.self)
}

/// `ergon catalog list`, for a person. Each line that says something is wrong also says what to run.
public func catalogListText(store: CatalogStore, statuses: [AppStatus], open: Set<String>, unregisteredGrants: [String] = [])
    -> String
{
    func who(_ keys: [String]) -> String { keys.map { $0 == AppStatus.anyClient ? "any client" : $0 }.joined(separator: ", ") }
    var lines = ["Catalog: \(store.directory.path(percentEncoded: false))"]
    if statuses.isEmpty {
        lines.append("No apps registered. Launch an app built with Ergon, or run `ergon catalog register <binary>`.")
    }
    for status in statuses {
        let id = status.entry.id
        let state =
            switch status.state {
            case .allowed: "allowed"
            case .notAllowed: "not allowed (ergon catalog allow \(id))"
            case .commandChanged:
                "registered from another place, not allowed until you run `ergon catalog allow \(id)` again"
            }
        let running = open.contains(RunningApps.resolved(status.entry.command[0])) ? ", open" : ""
        let missing = status.installed ? "" : ", missing (moved or deleted; open it again to register, or `ergon catalog deny \(id)`)"
        lines.append("\(id)\t\(status.entry.name)\t\(state)\(running)\(missing)")
        lines.append("\t\(status.entry.command.joined(separator: " "))")
        for command in status.staleCommands {
            lines.append("\tallowed before as: \(command.joined(separator: " "))")
        }
        if !status.launchFor.isEmpty { lines.append("\topens for writes: " + who(status.launchFor)) }
        if !status.pausedFor.isEmpty { lines.append("\tpaused for: " + who(status.pausedFor) + " (`ergon catalog resume " + status.entry.id + "`)") }
        for tool in status.tools {
            var note = tool.allowedFor.isEmpty ? "-" : "allowed for " + who(tool.allowedFor)
            if !tool.effectChangedFor.isEmpty {
                let was = tool.effect == .write ? "read" : "write"
                note += "; was allowed as a \(was) for \(who(tool.effectChangedFor)), now a \(tool.effect.rawValue): allow it again"
            }
            lines.append("\t\(tool.name)\t\(tool.effect.rawValue)\t\(note)")
        }
    }
    if !unregisteredGrants.isEmpty {
        lines.append(
            "Allowed but not registered: \(unregisteredGrants.joined(separator: ", ")). The grant applies again if the app registers with the same command; `ergon catalog deny <app-id>` removes it.")
    }
    return lines.joined(separator: "\n") + "\n"
}
