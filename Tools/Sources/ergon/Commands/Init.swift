import ErgonAdd
import ErgonCatalog
import ErgonScan
import ErgonVerify
import Foundation

/// One `--pick`: a candidate and, when given, the arguments for its first call.
struct InitPick: Equatable {
    var candidate: Candidate
    var arguments: JSON?
}

/// The choices `ergon init` makes before it touches the project. No I/O, so it is tested directly.
enum InitPlan {
    /// How many candidates the question shows. `ergon add` lists every one.
    static let shown = 8
    static let repository = "https://github.com/EfeDurmaz16/ergon.git"

    /// Lower is easier to call for the first time: it needs no live object, its inputs have
    /// simple example values, and there are few of them.
    static func callCost(_ candidate: Candidate) -> Int {
        (candidate.binding.receiver.kind == .instance ? 6 : 0)
            + (InteractiveAdd.suggestedArguments(for: candidate) == nil ? 8 : 0)
            + min(candidate.binding.inputs.count, 5)
    }

    /// Bindable candidates that are not tools yet, most useful first (the scan's own ranking).
    static func ranked(_ report: ScanReport, existing: Set<String>) -> [Candidate] {
        Relevance.ranked(report).map(\.candidate).filter { !existing.contains($0.id) }
    }

    /// The candidates `--yes` tries, in order, when no `--pick` names one.
    /// `source` reads a candidate's file; a candidate whose file cannot be read is not tried.
    static func unattended(_ ranked: [Candidate], source: (String) -> String?) -> [Candidate] {
        // Among those init may call with nobody watching, the easiest to call first; ties keep the ranking.
        var files: [String: String?] = [:]
        let safe = ranked.enumerated().filter { item in
            let text = files[item.element.file] ?? source(item.element.file)
            files[item.element.file] = text
            return unattendedBlock(item.element, source: text) == nil && firstCallBlock(item.element) == nil
        }
        return Array(safe.sorted {
            (likelyUnstable($0.element) ? 1 : 0, callCost($0.element), $0.offset) < (likelyUnstable($1.element) ? 1 : 0, callCost($1.element), $1.offset)
        }.map(\.element).prefix(unattendedTries))
    }

    /// An answer that is a place, a moment or a fresh id usually differs from run to run, so it
    /// cannot be a recorded example. Tried last: each failed try costs a build.
    static func likelyUnstable(_ candidate: Candidate) -> Bool {
        let type = (candidate.signature.returnType ?? "").filter { !"?! ".contains($0) }
        return ["URL", "Date", "UUID", "Foundation.URL", "Foundation.Date", "Foundation.UUID"].contains(type)
    }

    /// How many candidates `--yes` tries before it gives up. Each try is an add and a build.
    static let unattendedTries = 3

    /// `--pick` text: a number from the list, a candidate id, or a name, optionally `=<json>`.
    static func resolve(_ text: String, ranked: [Candidate], all: [Candidate]) throws -> InitPick {
        var what = text
        var arguments: JSON?
        if let split = text.range(of: "={") {
            what = String(text[..<split.lowerBound])
            let json = String(text[text.index(before: split.upperBound)...])
            do { arguments = try JSON.parse(json) } catch { throw AddError("--pick \(what): the arguments are not valid JSON: \(json)") }
        }
        if let number = Int(what) {
            guard ranked.indices.contains(number - 1) else {
                throw AddError("--pick \(number): the list has \(ranked.count) candidate(s). Run `ergon init --dry-run` to see them.")
            }
            return InitPick(candidate: ranked[number - 1], arguments: arguments)
        }
        let bindable = all.filter { $0.binding.status == .bindable }
        let matches = bindable.filter { candidate in
            let symbol = candidate.id.split(separator: "#", maxSplits: 1).last.map(String.init) ?? candidate.id
            let base = symbol.split(separator: "(").first.map(String.init) ?? symbol
            return candidate.id == what || symbol == what || base == what || base.hasSuffix("." + what)
        }
        if matches.count == 1 { return InitPick(candidate: matches[0], arguments: arguments) }
        if matches.isEmpty {
            let blocked = all.contains { $0.id == what || $0.id.hasSuffix("#" + what) || $0.qualifiedName.hasSuffix(what) }
            throw AddError(blocked
                ? "--pick \(what): the scan found it but cannot bind it. `ergon scan --filter \(what)` says why."
                : "--pick \(what): no candidate has that number, name or id. `ergon scan --bindable` lists them.")
        }
        throw AddError("--pick \(what) matches \(matches.count) candidates. Use one id:\n" + matches.map { "  " + ReportRenderer.shellQuoted($0.id) }.joined(separator: "\n"))
    }

    /// The arguments for a tool's first call: the ones given, else an example value per input.
    static func firstArguments(_ pick: InitPick?, candidate: Candidate?) -> JSON? {
        if let given = pick?.arguments { return given }
        guard let candidate else { return nil }
        return InteractiveAdd.suggestedArguments(for: candidate).flatMap { try? JSON.parse($0) }
    }
}

/// `ergon init`: scan, pick, add, build, record an example, verify, register and allow.
func runInit(_ arguments: [String]) async {
    var options = parse(arguments, flags: ["--yes", "--no-catalog", "--dry-run", "--direct", "--diff", "--force", "--example", "--no-write",
                                           "--trust-plugins", "--trust-macros", "--accept-arguments"],
                        values: ["--project", "--target", "--ergon-path", "--ergon-url", "--ergon-from", "--ergon-branch", "--pick",
                                 "--write", "--receiver", "--context"])
    guard options.positional.isEmpty else { fail("ergon init takes no positional argument\n\n" + usageForThisCommand(), code: 64) }
    let yes = options.flags.contains("--yes")
    let dryRun = options.flags.contains("--dry-run")
    func step(_ title: String) { print("\n== \(title)"); fflush(stdout) }
    func confirm(_ question: String) -> Bool {
        if yes { return true }
        print(question + " [Y/n] ", terminator: "")
        fflush(stdout)
        guard let answer = readLine()?.trimmingCharacters(in: .whitespaces).lowercased() else { return false }
        return answer.isEmpty || answer == "y" || answer == "yes"
    }
    do {
        if options.flags.contains("--example") {
            let folder = options.values["--project"] ?? FileManager.default.currentDirectoryPath + "/" + ExampleApp.name
            step("Sample app")
            if dryRun {
                print("Would write \(ExampleApp.files.map(\.path).joined(separator: ", ")) in \(folder), then go on as below on a real run.")
                exit(0)
            }
            do { try ExampleApp.create(in: folder) } catch let error as ExampleError { fail(error.description) }
            print("Wrote \(ExampleApp.name), a small Mac app with no Ergon in it, to \(folder):")
            for file in ExampleApp.files { print("  " + file.path) }
            print("Run it at any time with: swift run --package-path \(ReportRenderer.shellQuoted(folder))")
            options.values["--project"] = folder
        }
        let workspace = try Workspace(root: options.values["--project"] ?? FileManager.default.currentDirectoryPath)
        var manifest = try workspace.loadManifest()
        if manifest == nil, options.values["--ergon-path"] == nil, options.values["--ergon-url"] == nil {
            options.values["--ergon-url"] = InitPlan.repository
            if options.values["--ergon-from"] == nil, options.values["--ergon-branch"] == nil { options.values["--ergon-branch"] = "main" }
        }

        step("Scan \(workspace.root)")
        let report = try ErgonScanner.scan(root: workspace.root, options: ScanOptions(targetModule: manifest?.target.name))
        let existing = Set((manifest?.actions ?? []).map(\.id))
        let ranked = InitPlan.ranked(report, existing: existing)
        print("\(report.summary.candidates) candidates, \(report.summary.bindable) can become tools, \(existing.count) already are.")

        var picks: [InitPick] = []
        var items: [(label: String, request: AddRequest)] = []
        // With --yes and no --pick: the candidates to try next when the first cannot be an example.
        var autoQueue: [Candidate] = []
        if let texts = options.lists["--pick"] {
            for text in texts {
                let pick = try InitPlan.resolve(text, ranked: ranked, all: report.candidates)
                picks.append(pick)
                guard !existing.contains(pick.candidate.id) else { continue }
                // Not accepted on the developer's behalf: a pick with a sign of writing is refused by add, with the reason.
                items.append((ReportRenderer.shellQuoted(pick.candidate.id), AddRequest(candidateID: pick.candidate.id, effect: .read)))
            }
        } else if !existing.isEmpty {
            print("ergon.json already has \(existing.count) tool(s): \(manifest!.actions.map(\.name).joined(separator: ", ")). Nothing new is picked; pass --pick to add one.")
        } else if yes || dryRun {
            autoQueue = InitPlan.unattended(ranked) { try? String(contentsOfFile: workspace.root + "/" + $0, encoding: .utf8) }
            guard let first = autoQueue.first else {
                fail(ranked.isEmpty ? "The scan found nothing it can bind. `ergon scan` gives the reason for each candidate."
                    : "--yes picks only a function that plainly reads the app's own data, and none of the \(ranked.count) candidates qualifies: each shows a sign of changing something, runs on a live object, belongs to a type that drives the app or the system, or sits in a file that reaches AppKit or a system service. Nothing was added or run. Choose one yourself: `ergon init` without --yes, or --pick <name>.")
            }
            autoQueue.removeFirst()
            print("Picked for you (--yes): \(first.id)")
            picks.append(InitPick(candidate: first))
            items.append((ReportRenderer.shellQuoted(first.id), AddRequest(candidateID: first.id, effect: .read)))
        } else {
            guard !ranked.isEmpty else { fail("The scan found nothing it can bind. `ergon scan` gives the reason for each candidate.") }
            var short = report
            short.candidates = Array(ranked.prefix(InitPlan.shown))
            if ranked.count > short.candidates.count {
                print("The \(short.candidates.count) most likely to work as a first tool, of \(ranked.count). `ergon add` lists all of them.")
            }
            let outcome = InteractiveAdd.run(report: short, existing: [], readLine: { prompt in
                print(prompt, terminator: "")
                fflush(stdout)
                return readLine()
            }, write: { print($0) })
            guard case .selected(let choices) = outcome else {
                if case .cancelled(let reason) = outcome { fail(reason) }
                return
            }
            for choice in choices {
                if let candidate = ranked.first(where: { $0.id == choice.candidateID }) { picks.append(InitPick(candidate: candidate)) }
                items.append((choice.name, choice.request))
            }
        }

        if !items.isEmpty {
            step("Add")
            var ask: ((String) -> String?)?
            if !yes, !dryRun { ask = askForDescription }
            let result = try addEach(items, workspace: workspace, options: options, replaceDescription: ask)
            if dryRun {
                print("\nDry run: nothing was written, built or registered.")
                exit(0)
            }
            if result.added.isEmpty { fail("\nNothing was added, so there is nothing to build.") }
            // A tool that was asked for by name and refused is a failed setup, not a smaller one.
            if !result.failed.isEmpty, options.values["--pick"] != nil || options.lists["--pick"] != nil {
                fail("\nNot added: \(result.failed.joined(separator: ", ")). The others were. Fix or drop that --pick, then run `ergon init` again: it goes on from here.")
            }
            manifest = try workspace.loadManifest()
        } else if dryRun {
            print("\nDry run: nothing to add. Without --dry-run the app is built, verified and registered.")
            exit(0)
        }
        guard var manifest, !manifest.actions.isEmpty else { fail("ergon.json has no tools.") }

        var binary = ""
        while true {
            step("Build")
            let status = buildApp(workspace, manifest, summary: true, trust: trustFlags(options.flags), acceptArguments: options.flags.contains("--accept-arguments"))
            guard status == 0 else { fail("\nThe build failed (status \(status)). Fix it, then run `ergon init` again: the tools stay added.") }
            binary = appBinary(options, workspace, manifest)

            step("First call")
            var unusable: [ErgonManifest.Action] = []
            for action in manifest.actions where action.effect == .read && action.verify == nil {
                let pick = picks.first { $0.candidate.id == action.id }
                let candidate = pick?.candidate ?? report.candidates.first { $0.id == action.id }
                if let candidate, let reason = InitPlan.firstCallBlock(candidate) {
                    print("\(action.name): not called here, because \(reason). Open the app and call it yourself: ergon call \(action.name) --arguments '{...}'")
                    unusable.append(action)
                    continue
                }
                guard let callArguments = InitPlan.firstArguments(pick, candidate: candidate) else {
                    print("\(action.name): an input has no simple example value. Call it yourself: ergon call \(action.name) --arguments '{...}'")
                    unusable.append(action)
                    continue
                }
                let result = try await callDirect(command: [binary, "mcp"], tool: action.name, arguments: callArguments)
                guard result.failure == nil, let value = result.value else {
                    print("\(action.name) \(callArguments.compactText) did not answer: \(result.failure?.description ?? "no value"). Try other arguments: ergon call \(action.name) --arguments '{...}'")
                    unusable.append(action)
                    continue
                }
                print("\(action.name) \(callArguments.compactText) returned \(value.compactText)")
                // Every call runs in a new empty home folder. An answer that differs between two
                // calls (a path, a time, a random id) can never be matched by verify.
                let again = try await callDirect(command: [binary, "mcp"], tool: action.name, arguments: callArguments)
                guard again.value == value else {
                    print("A second call returned \(again.value?.compactText ?? "nothing"). The answer changes from call to call, so it cannot be this tool's example.")
                    unusable.append(action)
                    continue
                }
                // The app's own answer becomes the expected value, so the developer is asked whether it is right.
                guard confirm("Is that the right answer? It becomes this tool's example, and verify fails when it changes.") else {
                    print("Not recorded. Later: " + recordExampleCommand(action, arguments: callArguments, value: value))
                    continue
                }
                let request = AddRequest(candidateID: action.id, name: action.name, effect: action.effect,
                                         example: .init(arguments: callArguments, expected: value))
                // Not accepted here: what the developer accepted when adding is in ergon.json, and
                // a sign of writing that appeared since then must stop this, not pass with it.
                let next = try workspace.add(request)
                _ = try applyPlan(workspace, next, options: options)
                manifest = next
            }
            if manifest.actions.contains(where: { $0.effect == .read && $0.verify != nil }) { break }
            // Nobody chose these, so a pick that cannot be verified is taken back and the next is tried.
            guard let next = autoQueue.first else { break }
            autoQueue.removeFirst()
            for action in unusable where picks.contains(where: { $0.candidate.id == action.id }) {
                print("\nTaking \(action.name) back out.")
                _ = try applyPlan(workspace, try workspace.remove(name: action.name), options: options)
            }
            print("Picked for you (--yes): \(next.id)")
            picks = [InitPick(candidate: next)]
            let result = try addEach([(ReportRenderer.shellQuoted(next.id), AddRequest(candidateID: next.id, effect: .read))],
                                     workspace: workspace, options: options)
            guard let added = result.manifest else { continue }
            manifest = added
        }
        guard manifest.actions.contains(where: { $0.effect == .read && $0.verify != nil }) else {
            fail("\nNo read has an example yet, so nothing can be verified. Record one with `ergon call`, then run `ergon init` again.")
        }

        step("Verify")
        let verify = ["verify", "--project", workspace.root, "--binary", binary] + (options.flags.contains("--direct") ? ["--direct"] : [])
        guard runSelf(verify) == 0 else { fail("\nVerify failed. The app is built and the tools are added; `ergon doctor` names what is wrong.") }
        // Reads that answer only from the running app are not checked while it is closed. Verify
        // named them; the last line of init says so again, where it is read.
        let needing = LiveNeed.tools(root: workspace.root)
        let unchecked = LiveApp.isListening(app: manifest.app, binary: binary) ? []
            : manifest.actions.filter { $0.effect == .read && $0.verify != nil && needing.contains($0.name) }.map(\.name)
        let uncheckedNote = LiveNeed.initNote(unchecked, app: manifest.app, open: LiveApp.openCommand(binary: binary))

        if !options.flags.contains("--no-write") {
            step("A write (optional)")
            let before = manifest
            if let withWrite = try initOfferWrite(workspace: workspace, manifest: manifest, report: report, options: options, confirm: confirm) {
                manifest = withWrite
                step("Build")
                if buildApp(workspace, manifest, summary: true, trust: trustFlags(options.flags), acceptArguments: options.flags.contains("--accept-arguments")) != 0 {
                    // The read is verified and must stay usable: the write goes back out.
                    let added = manifest.actions.filter { action in !before.actions.contains { $0.id == action.id } }
                    for action in added { _ = try applyPlan(workspace, try workspace.remove(name: action.name), options: options) }
                    print("\nThe build failed with the write in it, so it was taken back out (\(added.map(\.name).joined(separator: ", "))). The usual cause is a missing ErgonReceiver hook.")
                    manifest = try workspace.loadManifest() ?? before
                    guard buildApp(workspace, manifest, summary: true, trust: trustFlags(options.flags), acceptArguments: options.flags.contains("--accept-arguments")) == 0 else { fail("\nThe build still fails. Fix it, then run `ergon init` again.") }
                } else {
                    binary = appBinary(options, workspace, manifest)
                    step("Verify the write, app closed")
                    // Proves it is listed as a write and refused while nobody can approve it. No write runs.
                    if runSelf(["verify", "--writes", "--project", workspace.root, "--binary", binary]) != 0 {
                        print("The write is added, but the closed check failed. `ergon doctor` names what is wrong.")
                    }
                    if let added = manifest.actions.first(where: { action in !before.actions.contains { $0.id == action.id } }) {
                        // The live check calls the write, so it needs the arguments to call it with.
                        let arguments = report.candidates.first { $0.id == added.id }.flatMap(InteractiveAdd.suggestedArguments(for:)) ?? "{}"
                        print("To see the approval sheet yourself, first record what to call it with and what it answers:")
                        print("  ergon add \(ReportRenderer.shellQuoted(added.id)) --write --example '\(arguments)' --expect '<what it returns, as JSON>'")
                        print("Then open \(manifest.app), run `ergon verify --writes --live`, and press Deny, then Approve, for \(added.name).")
                    }
                }
            }
        }

        if options.flags.contains("--no-catalog") {
            print("\nVerified. Skipped the catalog (--no-catalog). To let a client reach this app alone: ergon connect <client> --per-app")
            if let uncheckedNote { print(uncheckedNote) }
            exit(0)
        }
        step("Catalog")
        // Register ends with "Not allowed yet ... run ergon catalog allow". Init asks that question
        // itself on the next line, so that sentence is left out here.
        guard runSelf(["catalog", "register", binary], dropping: InitText.registerHint) == 0 else { fail("\nThe app could not register itself in the catalog.") }
        let store = try CatalogStore.standard()
        // /tmp and /private/tmp are one folder: compare the files, not the spellings.
        let real = { (path: String) in URL(fileURLWithPath: path).resolvingSymlinksInPath().path }
        guard let entry = store.entries().0.first(where: { $0.command.first.map(real) == real(binary) }) else {
            fail("The app registered, but no catalog entry names \(binary). `ergon catalog list` shows what is there.")
        }
        let reads = entry.tools.filter { $0.effect == .read }.map(\.name)
        guard confirm("Let AI clients on this Mac call \(entry.name)'s reads (\(reads.joined(separator: ", "))) through the one ergon entry?") else {
            print("Not allowed. Later: ergon catalog allow \(entry.id)")
            if let uncheckedNote { print(uncheckedNote) }
            exit(0)
        }
        guard runSelf(["catalog", "allow", entry.id]) == 0 else { fail("\nergon catalog allow \(entry.id) failed.") }
        guard runSelf(["verify", "--catalog", "--direct", "--project", workspace.root]) == 0 else {
            fail("\nThe app verified on its own but not through the catalog. `ergon doctor` names what is wrong.")
        }

        print("\nDone. \(entry.name) answers as \(reads.map { entry.id + CatalogName.separator + $0 }.joined(separator: ", ")).")
        if manifest.actions.contains(where: { $0.effect == .write }) {
            print("Its writes are not allowed through the catalog yet. When you want them: ergon catalog allow \(entry.id) --writes")
        }
        if let uncheckedNote { print(uncheckedNote) }
        print("One command left, for the client you use:")
        print("  ergon connect codex          (or claude-desktop, claude-code, cursor, gemini)")
        exit(0)
    } catch let error as AddError {
        fail(error.description)
    } catch let error as CatalogError {
        fail(error.description)
    } catch let failure as VerifyFailure {
        fail(failure.description)
    } catch {
        fail("init failed: \(error)", code: 70)
    }
}

/// Runs this ergon with `arguments`, output to this terminal, and returns its exit status.
/// `dropping` leaves out the output lines it returns true for; the rest is printed when the run ends.
private func runSelf(_ arguments: [String], dropping: ((String) -> Bool)? = nil) -> Int32 {
    fflush(stdout)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: ergonExecutablePath())
    process.arguments = arguments
    let pipe = Pipe()
    if dropping != nil { process.standardOutput = pipe }
    do { try process.run() } catch { fail("Cannot run ergon itself: \(error)") }
    if let dropping {
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        print(InitText.without(text, dropping), terminator: "")
    }
    process.waitUntilExit()
    return process.terminationStatus
}

enum InitText {
    /// The closing line of `ergon catalog register`, which tells the reader to run `catalog allow`.
    static func registerHint(_ line: String) -> Bool { line.hasPrefix("Not allowed yet.") }

    static func without(_ text: String, _ dropping: (String) -> Bool) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).filter { !dropping(String($0)) }.joined(separator: "\n")
    }
}
