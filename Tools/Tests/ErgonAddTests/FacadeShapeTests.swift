import Foundation
import Testing
@testable import ErgonAdd
import ErgonScan

/// `ergon facade` against the Shapes miniatures with their hand-written answers removed: what
/// the command writes for the same tools, and that an app with only those functions compiles.
@Suite("Facade writes the Shapes answers")
struct FacadeShapeTests {
    static let shapes = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/Shapes")
    static let checkout = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// The app's own sources: no answers file and nothing generated.
    static func sources(_ name: String) throws -> [SourceFile] {
        let root = shapes.appendingPathComponent(name)
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        return try files.filter { $0.pathExtension == "swift" && !$0.lastPathComponent.hasSuffix("Answers.swift") && !$0.lastPathComponent.contains(".generated.") && $0.lastPathComponent != "Package.swift" }
            .map { SourceFile(path: String($0.path.dropFirst(root.path.count + 1)), text: try String(contentsOf: $0, encoding: .utf8)) }
            .sorted { $0.path < $1.path }
    }

    /// Plans each request in turn, each one added to the file the last one left.
    static func write(_ requests: [FacadeRequest], app: String) throws -> (plans: [FacadePlan], text: String, path: String) {
        let files = try sources(app)
        let surfaces = ErgonScanner.surfaces(sources: files)
        let report = ErgonScanner.scan(sources: files, root: "/tmp/\(app)")
        var existing: (path: String, text: String)?
        var plans: [FacadePlan] = []
        for request in requests {
            let plan = try Facade.plan(request, app: app, surfaces: surfaces, report: report, existing: existing)
            plans.append(plan)
            existing = (plan.path, plan.text)
        }
        return (plans, existing?.text ?? "", existing?.path ?? "")
    }

    static let tiler = [
        FacadeRequest(name: "frontWindow", over: "global:AppDelegate.history"),
        FacadeRequest(name: "placements", over: "commands:Placement"),
        FacadeRequest(name: "placeFrontWindow", over: "commands:Placement", isWrite: true, pairedRead: "frontWindow"),
        FacadeRequest(name: "restoreFrontWindow", over: "commands:Placement", isWrite: true, pairedRead: "frontWindow", command: "restore"),
    ]
    static let feeds: [FacadeRequest] = {
        var unread = FacadeRequest(name: "unreadEntries", from: "Sources/Feeds/Library.swift#Account.fetchUnread(limit:)")
        var mark = FacadeRequest(name: "markAsRead", from: "Sources/Feeds/Library.swift#Account.mark(entryIDs:read:)", isWrite: true,
                                 pairedRead: "unreadEntries", fixed: ["read=true"])
        // An article belongs to an account, so these two look the account up by id.
        unread.through = "existingAccount"
        mark.through = "existingAccount"
        // With nothing said, the first property that holds an Account is used.
        return [unread, mark, FacadeRequest(name: "addFeed", from: "Sources/Feeds/Library.swift#Account.subscribe(address:completion:)", isWrite: true)]
    }()

    @Test func tilerPlacementsAreWrittenWhole() throws {
        let written = try Self.write(Self.tiler, app: "Tiler")
        #expect(written.path == "Sources/Tiler/TilerAnswers.swift")
        // The object the app keeps in a static, read as its plain fields.
        #expect(written.text.contains("let source = AppDelegate.history"))
        #expect(written.text.contains("return PlacementHistorySummary(frontFrame: source.frontFrame)"))
        // The command list as a list, as one named command, and as a limited argument.
        #expect(written.text.contains(#"return ["leftHalf", "rightHalf", "fill", "restore"]"#))
        #expect(written.text.contains("guard let command = Placement(rawValue: name) else { throw UnknownName(name: name) }"))
        #expect(written.text.contains("let command = Placement.restore"))
        #expect(written.plans[2].limits == ["name=leftHalf|rightHalf|fill|restore"])
        // The read both writes point at exists once, and only it and the list read skip the running app.
        #expect(written.text.components(separatedBy: "func frontWindow(").count == 2)
        #expect(written.text.contains("call frontWindow afterwards to check"))
        #expect(written.plans.map(\.needsApp) == [true, false, true, true])
        // What is left for a person: one sentence of description.
        #expect(written.text.components(separatedBy: "<#").count == 2)
    }

    @Test func feedsMembersRunOnTheAccountTheAppKeeps() throws {
        let written = try Self.write(Self.feeds, app: "Feeds")
        #expect(written.text.components(separatedBy: "guard let source = Library.shared.existingAccount(accountID: accountID) else { throw NotReady() }").count == 3)
        #expect(written.text.contains("static func addFeed(address: String) async throws -> SubscriptionSummary"))
        #expect(written.text.contains("let source = Library.shared.defaultAccount"))
        #expect(written.plans[2].notes.contains { $0.contains("Other ways to one: Library.shared.existingAccount(...)") })
        var wrong = Self.feeds[0]
        wrong.through = "nowhere"
        #expect(throws: AddError.self) { try Self.write([wrong], app: "Feeds") }
        #expect(written.text.contains("static func markAsRead(accountID: String, entryIDs: Set<String>) async throws"))
        #expect(written.text.contains("let read: Bool = true"))
        // The callback's record comes back as plain fields.
        #expect(written.text.contains("let found: Subscription = try await withCheckedThrowingContinuation { continuation in"))
        #expect(written.text.contains("return SubscriptionSummary(feedID: found.feedID, name: found.name, address: found.address)"))
        #expect(written.plans.map(\.needsApp) == [true, true, true])
        // The paired read is the first function, so it is named, not written again.
        #expect(written.text.components(separatedBy: "func unreadEntries(").count == 2)
    }

    /// A classic Xcode project has no new file to add when the facade goes into one it compiles.
    @Test func aFileWithoutTheEnumGetsItAtItsEnd() throws {
        let files = try Self.sources("Gauges")
        let app = try #require(files.first { $0.path == "Gauges/Modules.swift" })
        var request = FacadeRequest(name: "moduleStates", over: "global:modules")
        request.file = app.path
        let plan = try Facade.plan(request, app: "Gauges", surfaces: ErgonScanner.surfaces(sources: files),
                                   report: ErgonScanner.scan(sources: files, root: "/tmp/Gauges"), existing: (app.path, app.text))
        #expect(!plan.isNewFile && plan.path == app.path)
        #expect(plan.text.hasPrefix(app.text.trimmingCharacters(in: .newlines)))
        #expect(plan.text.contains("enum GaugesAnswers {") && plan.text.hasSuffix("    }\n}\n"))
        #expect(plan.text.components(separatedBy: "import Foundation").count == 2)
    }

    @Test func gaugesAndPaneldListWhatTheyKeep() throws {
        let gauges = ErgonScanner.surfaces(sources: try Self.sources("Gauges"))
        let ids = gauges.holders.map(\.id)
        #expect(ids.contains("global:modules") && ids.contains("shared:Store"))
        let paneld = ErgonScanner.surfaces(sources: try Self.sources("Paneld"))
        #expect(paneld.holders.contains { $0.id == "shared:Tree" && $0.module == "PanelCore" })
    }

    /// The written files compile in the app, with the tools added. Builds two packages, so it
    /// runs with the other fixture builds (ERGON_SHAPE_TESTS=1). Nothing is launched.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ERGON_SHAPE_TESTS"] == "1"), .timeLimit(.minutes(30)),
          arguments: ["Tiler", "Feeds"])
    func theWrittenAnswersCompile(app: String) throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("ergon-facade-shape-\(UUID().uuidString.prefix(8))")
        let root = base.appendingPathComponent(app)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        try fm.copyItem(at: Self.shapes.appendingPathComponent(app), to: root)
        for stale in ["Sources/\(app)/\(app)Answers.swift", "Sources/\(app)/ErgonActions.generated.swift", "ergon.json"] {
            try? fm.removeItem(at: root.appendingPathComponent(stale))
        }
        let written = try Self.write(app == "Tiler" ? Self.tiler : Self.feeds, app: app)
        let text = written.text.replacingOccurrences(of: #"<#[^#]*#>"#, with: "What \(app) shows.", options: .regularExpression)
        try text.write(to: root.appendingPathComponent(written.path), atomically: true, encoding: .utf8)

        let scanned = try ErgonScanner.scan(root: root.path)
        for (plan, request) in zip(written.plans, app == "Tiler" ? Self.tiler : Self.feeds) {
            let candidate = try #require(scanned.candidates.first { $0.id == plan.candidateID }, "\(plan.candidateID)")
            #expect(candidate.binding.status == .bindable, "\(plan.candidateID): \(candidate.binding.issues.map(\.message))")
            let workspace = try Workspace(root: root.path)
            var add = AddRequest(candidateID: plan.candidateID, effect: request.isWrite ? .write : .read, ergonPath: Self.checkout.path,
                                 limits: plan.limits, repeats: request.isWrite ? .repeatable : nil)
            if plan.needsApp { add.needsApp = true }
            let manifest = try workspace.add(add)
            try workspace.apply(try workspace.plan(manifest), manifest: manifest)
        }
        let build = try TypeCoverageTests.run("/usr/bin/env", ["swift", "build", "--package-path", root.path])
        #expect(build.status == 0, "\(build.output.split(separator: "\n").filter { $0.contains("error") }.prefix(12).joined(separator: "\n"))")
    }
}
