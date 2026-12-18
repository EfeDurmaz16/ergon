import ErgonAdd
import ErgonCatalog
import ErgonScan
import ErgonVerify
import Foundation

/// The table's default cap. A real app has hundreds of candidates; the ones that can be bound
/// come first and the rest are counted, never dropped without a word.
let scanTableCap = 50

func runScan(_ arguments: [String]) {
    let options = parse(arguments, flags: ["--json", "--include-tests", "--bindable", "--all"], values: ["--filter", "--max"])
    guard options.positional.count <= 1 else { fail("only one path is accepted\n\n" + usageForThisCommand(), code: 64) }
    var cap: Int? = options.flags.contains("--all") ? nil : scanTableCap
    if let text = options.values["--max"] {
        guard let number = Int(text), number > 0 else { fail("--max takes a number above 0, not \(text).", code: 64) }
        guard !options.flags.contains("--all") else { fail("Pass --max or --all, not both.", code: 64) }
        cap = number
    }
    var scanOptions = ScanOptions()
    scanOptions.includeTests = options.flags.contains("--include-tests")
    let started = Date()
    do {
        let report = try ErgonScanner.scan(root: options.positional.first ?? FileManager.default.currentDirectoryPath, options: scanOptions)
        let json = options.flags.contains("--json")
        let view = ScanView(report, filter: options.values["--filter"], bindableOnly: options.flags.contains("--bindable"),
                            cap: json ? nil : cap)
        if json {
            print(try ReportRenderer.json(view.report))
        } else {
            print(ReportRenderer.table(view.report))
            for line in view.notes { print(line) }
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
            // Keep source order, but give the room to what can be added.
            let bindable = Set(kept.filter { $0.binding.status == .bindable }.prefix(cap).map(\.id))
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
