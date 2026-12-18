import ErgonVerify
import Foundation

/// `ergon catalog list --json`. The schema is documented in docs/local-catalog.md; keep both in step.
public func catalogListJSON(store: CatalogStore, statuses: [AppStatus], open: Set<String>, problems: [String]) throws -> String {
    let apps: [JSON] = statuses.map { status in
        let entry = status.entry
        return [
            "id": .string(entry.id), "name": .string(entry.name), "command": .array(entry.command.map(JSON.string)),
            "sdk": .string(entry.sdk), "state": .string(status.state.rawValue),
            "running": .bool(open.contains(RunningApps.resolved(entry.command[0]))),
            "bundleID": entry.bundleID.map(JSON.string) ?? .null, "appPath": entry.appPath.map(JSON.string) ?? .null,
            "socket": entry.socket.map(JSON.string) ?? .null,
            "launchFor": .array(status.launchFor.map(JSON.string)),
            "tools": .array(
                status.tools.map { tool in
                    let description = entry.tools.first { $0.name == tool.name }?.description ?? ""
                    return [
                        "name": .string(tool.name),
                        "exposedName": CatalogName.compose(app: entry.id, tool: tool.name).map(JSON.string) ?? .null,
                        "effect": .string(tool.effect.rawValue), "description": .string(description),
                        "allowedFor": .array(tool.allowedFor.map(JSON.string)),
                    ]
                }),
        ]
    }
    let document: JSON = [
        "format": 1, "catalog": .string(store.directory.path(percentEncoded: false)), "apps": .array(apps),
        "problems": .array(problems.map(JSON.string)),
    ]
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    return String(decoding: try encoder.encode(document), as: UTF8.self)
}
