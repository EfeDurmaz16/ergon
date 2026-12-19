import ErgonAdd
import ErgonDescribe
import ErgonScan
import Foundation

/// `ergon facade` lists what the app keeps and answers to. `ergon facade new <name>` writes one
/// function over one of them, for `ergon add`.
func runFacade(_ arguments: [String]) {
    let options = parse(arguments, flags: ["--json", "--dry-run", "--add", "--read", "--write", "--send", "--accept", "--accept-effect"],
                        values: ["--project", "--over", "--from", "--params", "--returns", "--file", "--target", "--draft-with", "--paired-read", "--command", "--key", "--fix", "--through"])
    do {
        let workspace = try Workspace(root: options.values["--project"] ?? FileManager.default.currentDirectoryPath)
        let manifest = try workspace.loadManifest()
        let target = options.values["--target"] ?? manifest?.target.name
        let surfaces = try ErgonScanner.surfaces(root: workspace.root)
        guard options.positional.first == "new" else {
            guard options.positional.isEmpty else { fail("ergon facade takes no argument, or `new <name>`\n\n" + usage, code: 64) }
            if options.flags.contains("--json") {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                print(String(decoding: try encoder.encode(surfaces), as: UTF8.self))
            } else {
                print(renderSurfaces(surfaces))
            }
            return
        }
        guard options.positional.count == 2 else { fail("ergon facade new takes one function name\n\n" + usage, code: 64) }
        guard options.flags.contains("--read") != options.flags.contains("--write") else {
            fail("Say whether the tool reads or writes: --read or --write. A write asks the user before it runs.", code: 64)
        }
        guard options.values["--over"] != nil || options.values["--from"] != nil else {
            fail("Say what the function reaches: --over <id from `ergon facade`>, or --from <candidate id scan could not bind>.", code: 64)
        }
        let project = ((try? FileManager.default.contentsOfDirectory(atPath: workspace.root)) ?? []).sorted().first { $0.hasSuffix(".xcodeproj") }
        let app = manifest?.app ?? project.map { ($0 as NSString).deletingPathExtension } ?? (workspace.root as NSString).lastPathComponent
        let report = try ErgonScanner.scan(root: workspace.root, options: ScanOptions(targetModule: target))
        var request = FacadeRequest(name: options.positional[1], over: options.values["--over"], from: options.values["--from"],
                                    parameters: options.values["--params"], returns: options.values["--returns"],
                                    isWrite: options.flags.contains("--write"), file: options.values["--file"], targetModule: target,
                                    pairedRead: options.values["--paired-read"], command: options.values["--command"], key: options.values["--key"], fixed: options.lists["--fix"] ?? [],
                                    acceptEffect: options.flags.contains("--accept-effect"))
        for (option, value) in options.values where value.hasPrefix("--") {
            fail("\(option) needs a value, but \(value) follows it.", code: 64)
        }
        request.through = options.values["--through"]
        if options.flags.contains("--accept-effect"), request.from == nil {
            fail("--accept-effect goes with --from: it accepts the signs scan saw in that member, and names them. For a facade over an object, add it with `ergon add`, which shows what it accepts.", code: 64)
        }
        // A model's code is never written and bound in one run: a person reads it in between.
        if options.values["--draft-with"] != nil, options.flags.contains("--add") {
            fail("--draft-with does not combine with --add. Keep the draft, read it in the file, then run the `ergon add` line this command prints.", code: 64)
        }
        // An existing facade file is extended, wherever it is.
        let enumName = Facade.enumName(app: app)
        let existing = try existingFacade(workspace, named: enumName, at: options.values["--file"])
        var plan = try Facade.plan(request, app: app, surfaces: surfaces, report: report, existing: existing)
        // A file at that path that scan could not read (not UTF-8, too large, skipped) is not replaced.
        if plan.isNewFile, FileManager.default.fileExists(atPath: workspace.root + "/" + plan.path) {
            fail("\(plan.path) exists, but it could not be read as a Swift source file, so it was not replaced. Pass --file to write somewhere else.")
        }

        if let named = options.values["--draft-with"], plan.hasPlaceholder {
            var drafting = options
            drafting.values["--with"] = named
            let client = modelClient(drafting, command: "ergon facade new --draft-with")
            let anchors = Set((surfaces.holders.filter { $0.id == request.over }.map(\.file)) + (surfaces.surfaces.filter { $0.id == request.over }.map(\.file))
                + (report.candidates.filter { $0.id == request.from }.map(\.file)))
            let sources = anchors.sorted().compactMap { path in
                (try? String(contentsOfFile: workspace.root + "/" + path, encoding: .utf8)).map { (path: path, text: $0) }
            }
            let payload = FacadeDraft.prompt(function: plan.function, app: app, sources: sources)
            print("This is everything \(client.name) would be sent, between the lines. It goes to the model behind your own \(client.name) login.")
            print(String(repeating: "-", count: 72))
            print(payload)
            print(String(repeating: "-", count: 72))
            print("\(payload.utf8.count) bytes from \(sources.map(\.path).joined(separator: ", ")). String literals that read as credentials are replaced with <redacted>.")
            let dryRun = options.flags.contains("--dry-run")
            if let drafted = try FacadeDraft.draftIfAllowed(prompt: payload, name: request.name, client: client, dryRun: dryRun,
                                                            confirm: { confirmSend(options, to: client.name) }) {
                print("")
                print("Draft by \(client.name). A model wrote it: read every line against your code before you keep it.")
                print(drafted)
                print("")
                if acceptDraft(options) {
                    plan.text = plan.text.replacingOccurrences(of: lastFunction(plan.function), with: drafted)
                    plan.function = plan.function.replacingOccurrences(of: lastFunction(plan.function), with: drafted)
                    plan.hasPlaceholder = plan.function.contains(Facade.placeholderOpen)
                } else {
                    print("The draft was not kept. The function is written with its marked spot.")
                }
            } else {
                print(dryRun ? "Nothing was sent (--dry-run)." : "Nothing was sent.")
            }
        }

        print("\(plan.isNewFile ? "New file" : "Added to") \(plan.path):")
        print("")
        print(plan.function)
        print("")
        for note in plan.notes { print("note: " + note) }
        var addLine = "ergon add \(ReportRenderer.shellQuoted(plan.candidateID)) --\(request.isWrite ? "write" : "read")"
        for limit in plan.limits { addLine += " --limit \(ReportRenderer.shellQuoted(limit))" }
        if plan.needsApp { addLine += " --needs-app" }
        if !request.isWrite, request.acceptEffect, request.from != nil { addLine += " --accept-effect" }
        // A classic Xcode project compiles only the files its project lists.
        let xcodeProject = manifest?.target.project ?? project
        let xcodeTarget = options.values["--target"] ?? manifest?.target.name ?? project.map { ($0 as NSString).deletingPathExtension }
        if let target = options.values["--target"] { addLine += " --target \(target)" }
        if options.flags.contains("--dry-run") {
            if plan.isNewFile, let xcodeProject, let xcodeTarget {
                print("Would also add \(plan.path) to target \(xcodeTarget) in \(xcodeProject), unless a synchronized folder already covers it.")
            }
            print("Nothing written (--dry-run).")
            return
        }
        try writeFacade(workspace, plan)
        if plan.isNewFile, let xcodeProject, let xcodeTarget {
            do {
                if try workspace.xcodeAddSource(plan.path, target: xcodeTarget, project: xcodeProject) {
                    print("Added \(plan.path) to target \(xcodeTarget) in \(xcodeProject).")
                }
            } catch {
                print("note: \(plan.path) was written but not added to \(xcodeProject): \(error). Add it to the app's target in Xcode so it is compiled.")
            }
        }
        if plan.needsApp {
            print("note: this function reads an object only the running app has. Bound as a tool it must answer from the running app, not from a second copy.")
        }
        if plan.hasPlaceholder {
            print("Finish the spots marked <#...#> in \(plan.path), build, then:")
            print("  " + addLine)
            if let read = plan.pairedReadID { print("  ergon add \(ReportRenderer.shellQuoted(read)) --read") }
            return
        }
        guard options.flags.contains("--add"), manifest != nil else {
            print("Build, then add it:")
            print("  " + addLine)
            return
        }
        var add = AddRequest(candidateID: plan.candidateID, effect: request.isWrite ? .write : .read)
        add.limits = plan.limits
        if plan.needsApp { add.needsApp = true }
        add.acceptEffect = !request.isWrite && request.acceptEffect
        add.target = options.values["--target"]
        let (updated, _) = try workspace.addReporting(add)
        _ = try applyPlan(workspace, updated, options: options)
        print("Added. Build the app, then `ergon verify` calls it.")
    } catch let error as ModelClientError {
        fail(error.description)
    } catch {
        fail("\(error)")
    }
}

func renderSurfaces(_ surfaces: AppSurfaces) -> String {
    var out: [String] = []
    if surfaces.holders.isEmpty && surfaces.surfaces.isEmpty {
        return "Scan found no shared object, file-scope object, app delegate or outside command surface.\nWrite a static function that reaches what the app keeps, then `ergon add` it."
    }
    if !surfaces.surfaces.isEmpty {
        out.append("Already answers from outside (the smallest facade copies one of these):")
        for surface in surfaces.surfaces {
            out.append("  \(surface.id)\t\(surface.what)\t\(surface.file):\(surface.line)")
            if surface.kind == .urlHandler || surface.kind == .notification {
                out.append("      ergon facade new <name> --over \(ReportRenderer.shellQuoted(surface.id)) --write")
            }
        }
        out.append("")
    }
    if !surfaces.holders.isEmpty {
        out.append("Objects the app keeps (most read first):")
        for holder in surfaces.holders.prefix(30) {
            let module = holder.module.map { "\tmodule \($0)" } ?? ""
            out.append("  \(holder.id)\t\(holder.expression)\tread by \(holder.readers)\t\(holder.file):\(holder.line)\(module)")
            if let keys = holder.keys {
                out.append("      read by key (\(keys.count)): " + keys.prefix(10).map { $0.key + ($0.type.map { " \($0)" } ?? "") }.joined(separator: ", ") + (keys.count > 10 ? ", ..." : ""))
                out.append("      ergon facade new <name> --over \(holder.id) --key <key> --read")
            }
        }
        if surfaces.holders.count > 30 { out.append("  and \(surfaces.holders.count - 30) more (--json lists all)") }
        out.append("")
    }
    out.append("Write a function over one of them:")
    out.append("  ergon facade new <name> --over <id> --read|--write [--params 'project: String'] [--returns Type]")
    out.append("Or start from a member scan could not bind (`ergon scan --all`):")
    out.append("  ergon facade new <name> --from <candidate-id> --read|--write")
    return out.joined(separator: "\n")
}

/// The function named last in a plan's text: the tool itself, after any helper written with it.
func lastFunction(_ text: String) -> String {
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    guard let start = lines.lastIndex(where: { $0.hasPrefix("    ///") && !$0.contains("names") }) else { return text }
    // Back up to the first line of that doc comment.
    var first = start
    while first > 0, lines[first - 1].hasPrefix("    ///") { first -= 1 }
    return lines[first...].joined(separator: "\n")
}

func acceptDraft(_ options: Options) -> Bool {
    if options.flags.contains("--accept") { return true }
    guard isatty(fileno(stdin)) != 0 else { return false }
    print("Keep this draft in the file? [y/N] ", terminator: "")
    return ["y", "yes"].contains((readLine() ?? "").trimmingCharacters(in: .whitespaces).lowercased())
}

func hasXcodeProject(_ root: String) -> Bool {
    ((try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []).contains { $0.hasSuffix(".xcodeproj") }
}

/// The facade file already in the project, found by its enum.
func existingFacade(_ workspace: Workspace, named enumName: String, at file: String?) throws -> (path: String, text: String)? {
    if let file {
        guard let text = try? String(contentsOfFile: workspace.root + "/" + file, encoding: .utf8) else { return nil }
        return (file, text)
    }
    return try ErgonScanner.sourceFile(named: enumName + ".swift", root: workspace.root)
}

/// Writes the facade file. The path must be a plain relative Swift path inside the project.
func writeFacade(_ workspace: Workspace, _ plan: FacadePlan) throws {
    guard !plan.path.hasPrefix("/"), !plan.path.split(separator: "/").contains(".."), plan.path.hasSuffix(".swift") else {
        throw AddError("Refusing to write \(plan.path): not a plain relative Swift path.")
    }
    let full = workspace.root + "/" + plan.path
    let folder = (full as NSString).deletingLastPathComponent
    guard let resolved = realpath(folder, nil) else { throw AddError("Missing folder for \(plan.path).") }
    let real = String(cString: resolved)
    free(resolved)
    guard let rootResolved = realpath(workspace.root, nil) else { throw AddError("Cannot resolve \(workspace.root).") }
    let realRoot = String(cString: rootResolved)
    free(rootResolved)
    guard real == realRoot || real.hasPrefix(realRoot + "/") else { throw AddError("Refusing to write \(plan.path): outside the project.") }
    if let attributes = try? FileManager.default.attributesOfItem(atPath: full), attributes[.type] as? FileAttributeType == .typeSymbolicLink {
        throw AddError("Refusing to write \(plan.path): it is a symbolic link.")
    }
    try Data(plan.text.utf8).write(to: URL(fileURLWithPath: full), options: .atomic)
}
