import ErgonAdd
import ErgonCatalog
import ErgonScan
import ErgonVerify
import Foundation

/// The table's default cap. A real app has hundreds of candidates; the ones that can be bound
/// come first and the rest are counted, never dropped without a word.
let scanTableCap = 20

func runScan(_ arguments: [String]) {
    let options = parse(arguments, flags: ["--json", "--include-tests", "--bindable", "--all"], values: ["--filter", "--max", "--target"])
    guard options.positional.count <= 1 else { fail("only one path is accepted\n\n" + usageForThisCommand(), code: 64) }
    var cap: Int? = options.flags.contains("--all") ? nil : scanTableCap
    if let text = options.values["--max"] {
        guard let number = Int(text), number > 0 else { fail("--max takes a number above 0, not \(text).", code: 64) }
        guard !options.flags.contains("--all") else { fail("Pass --max or --all, not both.", code: 64) }
        cap = number
    }
    var scanOptions = ScanOptions()
    scanOptions.includeTests = options.flags.contains("--include-tests")
    // The target generated code goes into: named here, or the one ergon.json already records.
    let scanRoot = options.positional.first ?? FileManager.default.currentDirectoryPath
    scanOptions.targetModule = options.values["--target"] ?? (try? Workspace(root: scanRoot).loadManifest())?.target.name
    let started = Date()
    do {
        let report = try ErgonScanner.scan(root: options.positional.first ?? FileManager.default.currentDirectoryPath, options: scanOptions)
        let json = options.flags.contains("--json")
        let view = ScanView(report, filter: options.values["--filter"], bindableOnly: options.flags.contains("--bindable"),
                            cap: json ? nil : cap)
        if json {
            print(try ReportRenderer.json(view.report))
        } else {
            if options.flags.contains("--all") || options.values["--filter"] != nil {
                // Every candidate in source order, with the reason for each one that cannot be bound.
                print(ReportRenderer.table(view.report))
                for line in view.notes { print(line) }
            } else {
                // The first look: what is most likely worth exposing, best first, with its add line.
                let summary = report.summary
                print("Scanned \(summary.filesScanned) Swift files in \(report.root)")
                print("Nothing is selected. Pick what to expose with `ergon add`, or let `ergon init` walk you through it.")
                print("")
                print(ReportRenderer.ranked(report, limit: cap))
                print("")
                print("\(summary.candidates) candidates: \(summary.bindable) bindable, \(summary.notBindable) not bindable, \(summary.appIntents) App Intents")
                if let line = ReportRenderer.moduleNote(summary) { print(line) }
                print("--all lists every candidate with the reason it can or cannot be bound. --filter <text> narrows that list. --max N shows more of this one.")
            }
            print(String(format: "Scan took %.2f s.", Date().timeIntervalSince(started)))
        }
    } catch let error as ScanError {
        fail(error.description, code: 66)
    } catch {
        fail("scan failed: \(error)", code: 70)
    }
}

/// What `ergon scan` shows of a report: the candidates left after --filter and --bindable, cut
/// to the cap with bindable ones kept first, and a line for everything that is not shown.
struct ScanView {
    var report: ScanReport
    var notes: [String] = []

    init(_ full: ScanReport, filter: String?, bindableOnly: Bool, cap: Int?) {
        var kept = full.candidates
        if let filter, !filter.isEmpty {
            kept = kept.filter { $0.id.range(of: filter, options: .caseInsensitive) != nil }
        }
        if bindableOnly { kept = kept.filter { $0.binding.status == .bindable } }
        let matched = kept
        if let cap, kept.count > cap {
            // Keep source order, but give the room to what is most worth adding.
            var pool = full
            pool.candidates = kept
            let bindable = Set(Relevance.ranked(pool).prefix(cap).map(\.candidate.id))
            var room = cap - bindable.count
            kept = kept.filter { candidate in
                if bindable.contains(candidate.id) { return true }
                guard candidate.binding.status != .bindable, room > 0 else { return false }
                room -= 1
                return true
            }
        }
        report = full
        report.candidates = kept
        if matched.count != full.candidates.count {
            let what = [filter.map { "--filter \($0)" }, bindableOnly ? "--bindable" : nil].compactMap { $0 }.joined(separator: " and ")
            notes.append("\(what) matched \(matched.count) of \(full.candidates.count) candidates. The counts above are for the whole project.")
        }
        if kept.count < matched.count {
            let shown = Set(kept.map(\.id))
            let hidden = matched.filter { !shown.contains($0.id) }
            let bindable = hidden.filter { $0.binding.status == .bindable }.count
            notes.append("Showing \(kept.count) of \(matched.count). Hidden: \(bindable) bindable, \(hidden.count - bindable) not bindable. "
                + "Narrow it with --filter <text> or --bindable, or pass --all.")
        }
    }
}

/// Print every diff, then write unless --dry-run.
