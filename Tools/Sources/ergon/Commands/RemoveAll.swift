import ErgonAdd
import ErgonCatalog
import ErgonConnect
import Foundation

/// `ergon remove --all`: the project as it was before the first `ergon add`.
func removeAll(_ workspace: Workspace, options: Options) throws {
    let plan = try workspace.planRemoveAll(force: options.flags.contains("--force"))
    let manifest = plan.manifest
    let dryRun = options.flags.contains("--dry-run")
    let full = dryRun || options.flags.contains("--diff")
    print("Removing Ergon from \(manifest.app) in \(workspace.root):")
    for change in plan.changes {
        if full {
            if let note = change.note { print("# \(change.path): \(note)") }
            print(change.diff, terminator: "")
        } else {
            print(changeSummary(change))
        }
    }
    if !plan.packageRestored {
        print("Package.swift: its ergon lines were edited since ergon wrote them, so they are cut as they are. Look at the result with git diff.")
    }

    let store = try? CatalogStore.standard()
    let id = catalogAppID(manifest.app)
    let keepCatalog = options.flags.contains("--keep-catalog")
    let registered = store?.entries().apps.contains { $0.id == id } ?? false
    let granted = ((try? store?.allowList()).map { CatalogPolicy.unregisteredGrants(entries: [], list: $0) } ?? []).contains(id)
    if !keepCatalog, registered || granted {
        print("Catalog: \(id) is unregistered and its grants are removed.")
    }
    for line in plan.leftovers { print("Left as it is: " + line) }

    if dryRun {
        print("Dry run: \(plan.changes.count) file(s) would change. Nothing was written.")
        return
    }
    if !options.flags.contains("--yes") {
        guard isatty(STDIN_FILENO) != 0 else {
            fail("Nothing was removed: there is no terminal to ask in. Review the list above, then pass --yes.")
        }
        print("Remove Ergon from \(manifest.app)? [y/N] ", terminator: "")
        fflush(stdout)
        let answer = readLine()?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        guard answer == "y" || answer == "yes" else {
            print("Nothing was removed.")
            return
        }
    }
    // The plan was made before the question. A file saved while it waited must not be overwritten.
    let moved = changedSincePlanned(plan.changes, root: workspace.root)
    guard moved.isEmpty else {
        fail("Nothing was removed: \(moved.joined(separator: ", ")) changed after the list above was made. Run `ergon remove --all` again.")
    }
    try workspace.apply(plan.changes, manifest: manifest)
    print("Wrote \(plan.changes.count) file(s): \(plan.changes.map(\.path).joined(separator: ", "))")
    let folders = workspace.removeEmptyPackageFolders(manifest)
    if !folders.isEmpty { print("Removed the empty folders xcodebuild made for the package: \(folders.joined(separator: ", "))") }
    if !keepCatalog, registered || granted {
        do { try store?.unregister(id) } catch { print("warning: the catalog entry could not be removed: \(error)") }
    }

    // Client config is the user's: say what points here, change nothing.
    let environment = ClientEnvironment.current()
    let name = clientConfigName(manifest.app)
    for client in Client.allCases {
        guard let servers = try? Connector.servers(client, environment: environment), let entry = servers[name], !entry.isCatalog, entry.isErgons else { continue }
        print("\(client.displayName) still has the entry \"\(name)\". Take it out with: ergon connect \(client.rawValue) --remove --name \(name)")
    }
    print("Done. \(manifest.app) has no Ergon in it. `git status` shows what changed.")
}

/// The paths of `changes` whose file no longer holds what the plan read.
func changedSincePlanned(_ changes: [FileChange], root: String) -> [String] {
    changes.filter { change in
        let now = FileManager.default.contents(atPath: root + "/" + change.path).map { String(decoding: $0, as: UTF8.self) }
        return now != change.old
    }.map(\.path)
}
