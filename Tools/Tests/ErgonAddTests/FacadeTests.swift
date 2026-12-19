import ErgonScan
import Foundation
import Testing
@testable import ErgonAdd

/// `ergon facade new`: each rule the function it writes must follow.
@Suite("Facade functions")
struct FacadeTests {
    static let source = ##"""
    import AppKit
    import Combine

    /// Where a window can be put.
    enum Placement: String, CaseIterable {
        case leftHalf, rightHalf, topHalf, maximize
        func post() { Layout.shared.last = self }
    }

    final class Layout {
        static let shared = Layout()
        var last: Placement?
        /// Loads the saved layouts.
        func savedLayouts(matching text: String, completion: @escaping (Result<[String], Error>) -> Void) {}
        func describe() -> String { "last: \(last?.rawValue ?? "none")" }
    }

    let modules: [Layout] = [Layout()]
    let refreshSeconds = 5

    struct Missing: Error { var name: String }
    enum Refused: Error, LocalizedError { case locked }

    final class AppDelegate: NSObject, NSApplicationDelegate {
        func applicationDidFinishLaunching(_ note: Notification) {
            DistributedNotificationCenter.default().addObserver(self, selector: #selector(reload), name: .tilerReload, object: nil)
        }
        @objc func reload() {}
        func find(_ name: String) throws -> String { if name.isEmpty { throw Missing(name: name) }; return name }
        func unlock(_ name: String) throws -> String { if name.isEmpty { throw Refused.locked }; return name }
        func application(_ application: NSApplication, open urls: [URL]) {}
        func moduleCount() -> Int { modules.count }
    }
    """##

    static let files = [SourceFile(path: "Sources/TilerKit/Layout.swift", text: source)]
    static var surfaces: AppSurfaces { ErgonScanner.surfaces(sources: files) }
    static var report: ScanReport { ErgonScanner.scan(sources: files, root: "/tmp/tiler") }

    func plan(_ request: FacadeRequest, existing: (path: String, text: String)? = nil) throws -> FacadePlan {
        try Facade.plan(request, app: "Tiler", surfaces: Self.surfaces, report: Self.report, existing: existing)
    }

    @Test func scanFindsWhatTheAppKeepsAndAnswersTo() {
        let found = Self.surfaces
        #expect(Set(found.holders.map(\.id)) == ["shared:Layout", "global:modules", "delegate:AppDelegate"])
        #expect(found.holders.first { $0.id == "delegate:AppDelegate" }?.expression == "NSApp.delegate as? AppDelegate")
        #expect(found.surfaces.map(\.id).sorted() == ["commands:Placement", "notification:tilerReload", "url:AppDelegate.application"])
        #expect(found.surfaces.first { $0.kind == .commandList }?.names == ["leftHalf", "rightHalf", "topHalf", "maximize"])
        #expect(found.imports["Sources/TilerKit/Layout.swift"] == ["AppKit", "Combine"])
    }

    @Test func aBodyThatReadsWhatTheAppKeepsIsMarked() {
        let report = Self.report
        func live(_ name: String) -> [String]? { report.candidates.first { $0.qualifiedName == name }?.readsLiveState }
        #expect(live("AppDelegate.moduleCount") == ["modules"])
        #expect(live("Placement.post") == ["Layout.shared"])
        #expect(live("Layout.describe") == nil)
    }

    @Test func aHolderFacadeHasTheAccessWrittenAndTheRestMarked() throws {
        let plan = try plan(FacadeRequest(name: "moduleNames", over: "global:modules", parameters: "limit: Int = 10", returns: "[String]"))
        #expect(plan.path == "Sources/TilerKit/TilerAnswers.swift")
        #expect(plan.isNewFile && plan.hasPlaceholder && plan.needsApp)
        #expect(plan.function.contains("@MainActor static func moduleNames(limit: Int = 10) -> [String] {\n        let source = modules\n        <#"))
        #expect(plan.candidateID == "Sources/TilerKit/TilerAnswers.swift#TilerAnswers.moduleNames(limit:)")
        #expect(plan.text.hasPrefix("import AppKit\nimport Combine\nimport Foundation\n"))
    }

    @Test func theDelegateIsReachedThroughTheRunningApp() throws {
        let plan = try plan(FacadeRequest(name: "moduleCount", from: "Sources/TilerKit/Layout.swift#AppDelegate.moduleCount()"))
        #expect(plan.function.contains("static func moduleCount() throws -> Int {"))
        #expect(plan.function.contains("guard let source = NSApp.delegate as? AppDelegate else { throw NotReady() }\n        return source.moduleCount()"))
    }

    @Test func aCommandListBecomesOneWholeFunctionWithItsNamesAsTheLimit() throws {
        let plan = try plan(FacadeRequest(name: "placeFrontWindow", over: "commands:Placement", isWrite: true))
        #expect(!plan.hasPlaceholder)
        #expect(plan.limits == ["name=leftHalf|rightHalf|topHalf|maximize"])
        #expect(plan.function.contains("guard let command = Placement(rawValue: name) else { throw UnknownName(name: name) }\n        command.post()"))
        #expect(plan.function.contains("static func placeFrontWindowNames() -> [String]"))
        #expect(plan.candidateID.hasSuffix("#TilerAnswers.placeFrontWindow(_:)"))
    }

    @Test func aCompletionHandlerIsWrappedSoTheCallReturnsItsValue() throws {
        let plan = try plan(FacadeRequest(name: "savedLayouts", from: "Sources/TilerKit/Layout.swift#Layout.savedLayouts(matching:completion:)"))
        #expect(plan.function.contains("static func savedLayouts(matching text: String) async throws -> [String] {"))
        #expect(plan.function.contains("return try await withCheckedThrowingContinuation { continuation in\n            source.savedLayouts(matching: text, completion: { continuation.resume(with: $0) })"))
        #expect(plan.function.contains("/// Loads the saved layouts."))
        #expect(!plan.hasPlaceholder)
    }

    @Test func callbackShapes() {
        #expect(Facade.callback("@escaping () -> Void").value == nil)
        #expect(Facade.callback("@escaping (Int) -> Void").resume == "continuation.resume(returning: $0)")
        let pair = Facade.callback("@escaping ([String]?, Error?) -> Void")
        #expect(pair.value == "[String]" && pair.throwing)
        #expect(Facade.callback("(Error?) -> Void").throwing)
    }

    @Test func itIsPublicWhenGeneratedCodeLandsInAnotherModule() throws {
        let other = try plan(FacadeRequest(name: "lastPlacement", from: "Sources/TilerKit/Layout.swift#Layout.describe()", targetModule: "TilerApp"))
        #expect(other.text.contains("public enum TilerAnswers {"))
        #expect(other.function.contains("@MainActor public static func lastPlacement() -> String"))
        #expect(other.notes.contains { $0.contains("must import TilerKit") })
        let same = try plan(FacadeRequest(name: "lastPlacement", from: "Sources/TilerKit/Layout.swift#Layout.describe()", targetModule: "TilerKit"))
        #expect(same.text.contains("\nenum TilerAnswers {") && !same.function.contains("public"))
    }

    @Test func aSecondFunctionIsAddedToTheSameFile() throws {
        let first = try plan(FacadeRequest(name: "lastPlacement", from: "Sources/TilerKit/Layout.swift#Layout.describe()"))
        let second = try plan(FacadeRequest(name: "placeFrontWindow", over: "commands:Placement", isWrite: true), existing: (first.path, first.text))
        #expect(!second.isNewFile)
        #expect(second.text.components(separatedBy: "enum TilerAnswers").count == 2)
        #expect(second.text.contains("func lastPlacement()") && second.text.contains("func placeFrontWindow("))
        #expect(second.text.filter { $0 == "{" }.count == second.text.filter { $0 == "}" }.count)
        #expect(throws: AddError.self) {
            try plan(FacadeRequest(name: "lastPlacement", over: "shared:Layout"), existing: (first.path, first.text))
        }
    }

    @Test func wrongInputsAreRefusedInWords() {
        #expect(throws: AddError.self) { try plan(FacadeRequest(name: "Bad Name", over: "shared:Layout")) }
        #expect(throws: AddError.self) { try plan(FacadeRequest(name: "fine", over: "shared:Nothing")) }
        #expect(throws: AddError.self) { try plan(FacadeRequest(name: "fine", from: "Nope.swift#x()")) }
        #expect(throws: AddError.self) {
            try plan(FacadeRequest(name: "fine", over: "shared:Layout"), existing: ("Sources/TilerKit/TilerAnswers.swift", "struct Other {}\n"))
        }
    }

    @Test func aWriteCanBringTheReadThatShowsItsResult() throws {
        let plan = try plan(FacadeRequest(name: "placeFrontWindow", over: "commands:Placement", isWrite: true, pairedRead: "lastPlacement"))
        #expect(plan.function.contains("call lastPlacement afterwards to check."))
        #expect(plan.function.contains("@MainActor static func lastPlacement() -> <#Result#> {"))
        #expect(plan.pairedReadID == "Sources/TilerKit/TilerAnswers.swift#TilerAnswers.lastPlacement()")
        #expect(plan.hasPlaceholder)
        let alone = try self.plan(FacadeRequest(name: "reset", over: "shared:Layout", isWrite: true))
        #expect(alone.notes.contains { $0.contains("--paired-read") })
        #expect(throws: AddError.self) { try self.plan(FacadeRequest(name: "peek", over: "shared:Layout", pairedRead: "other")) }
    }

    @Test func aPostedNotificationAndAURLHandlerAreFacadesToo() throws {
        let posted = try plan(FacadeRequest(name: "reloadLayouts", over: "notification:tilerReload", isWrite: true))
        #expect(posted.function.contains("DistributedNotificationCenter.default().postNotificationName(Notification.Name.tilerReload, object: nil, userInfo: nil, deliverImmediately: true)"))
        #expect(posted.needsApp)
        let link = try plan(FacadeRequest(name: "openLink", over: "url:AppDelegate.application", isWrite: true))
        #expect(link.function.contains("static func openLink(_ link: String) throws {"))
        #expect(link.function.contains("guard let source = NSApp.delegate as? AppDelegate else { throw NotReady() }"))
        #expect(link.function.contains("source.application(<#"))
    }

    @Test func anErrorWhoseTextAClientNeverSeesIsNamed() {
        let report = Self.report
        func silent(_ name: String) -> [String]? { report.candidates.first { $0.qualifiedName == name }?.silentErrors }
        #expect(silent("AppDelegate.find") == ["Missing"])
        #expect(silent("AppDelegate.unlock") == nil)
        let find = report.candidates.first { $0.qualifiedName == "AppDelegate.find" }!
        #expect(Descriptions.silentErrorNote(find)?.contains("extension Missing: LocalizedError") == true)
        let plain = ErgonScanner.scan(sources: [SourceFile(path: "Sources/App/Store.swift", text: """
        struct Gone: Error {}
        public struct Store {
            public init() {}
            public func find(_ name: String) throws -> String { if name.isEmpty { throw Gone() }; return name }
        }
        """)])
        #expect(ReportRenderer.table(plain).contains("errors     throws Gone, which is not LocalizedError"))
    }
}

/// The shapes the compatibility sweep wrote by hand on real apps: a keyed store, app records
/// reached through a manager, and a command enum with no String raw value.
@Suite("Facade functions over records, stores and command lists")
struct FacadeRecordTests {
    static let source = ##"""
    import Foundation

    struct Article: Hashable {
        var articleID: String
        var title: String
        var isRead: Bool
        var body: [String]
    }

    final class Account {
        var accountID: String = "local"
        var name: String = "On My Mac"
        var articles: [String: Article] = ["a1": Article(articleID: "a1", title: "Hello", isRead: false, body: [])]

        func article(id: String) -> Article? { articles[id] }
        func unread() -> [Article] { articles.values.filter { !$0.isRead } }
        func markAsRead(_ articles: Set<Article>) { for article in articles { self.articles[article.articleID]?.isRead = true } }
        func newest() -> Article? { articles.values.first }
    }

    final class AccountManager {
        static let shared = AccountManager()
        var defaultAccount = Account()
        func existingAccount(accountID: String) -> Account? { accountID == defaultAccount.accountID ? defaultAccount : nil }
    }

    final class Store {
        static let shared = Store()
        private var values: [String: Any] = ["dock": true, "interval": 3]
        func bool(key: String, defaultValue: Bool) -> Bool { values[key] as? Bool ?? defaultValue }
        func int(key: String, defaultValue: Int) -> Int { values[key] as? Int ?? defaultValue }
        func set(key: String, value: Any) { values[key] = value }
    }

    enum WindowAction: Int, CaseIterable {
        case leftHalf, rightHalf, maximize, restore
        static var active: [WindowAction] { [.leftHalf, .maximize] }
        func post() { Store.shared.set(key: "last", value: rawValue) }
    }

    enum Keys { static let refresh = "refresh" }
    protocol Sink { func take(_ text: String) }
    struct Console: Sink { func take(_ text: String) {} }
    final class Gauge { var title: String = ""; var value: Double = 0; var sink: Sink? }
    var gauges: [Gauge] = []
    extension Account { func export(to sink: Sink, limit: Int) -> Int { limit } }
    let pollSeconds = 5
    let palette = ["red", "blue"]

    @main struct Main {
        static func main() {
            print(Store.shared.bool(key: "dock", defaultValue: false), Store.shared.int(key: "interval", defaultValue: 1))
            let module = "cpu", name = "state"
            print(Store.shared.bool(key: "\(module)@\(name)", defaultValue: true), Store.shared.int(key: Keys.refresh, defaultValue: 2))
        }
    }
    """##

    static let files = [SourceFile(path: "Sources/Feeds/Feeds.swift", text: source)]
    static var surfaces: AppSurfaces { ErgonScanner.surfaces(sources: files) }
    static var report: ScanReport { ErgonScanner.scan(sources: files, root: "/tmp/feeds") }

    func plan(_ request: FacadeRequest) throws -> FacadePlan {
        try Facade.plan(request, app: "Feeds", surfaces: Self.surfaces, report: Self.report, existing: nil)
    }

    @Test func constantsAreNotObjectsTheAppKeeps() {
        #expect(Self.surfaces.holders.map(\.id).sorted() == ["global:gauges", "shared:AccountManager", "shared:Store"])
    }

    @Test func aStoreReadByKeyListsItsKeysAndCopiesTheAppsOwnRead() throws {
        let store = try #require(Self.surfaces.holders.first { $0.id == "shared:Store" })
        #expect(store.keys?.map(\.key) == ["dock", "interval", "refresh", "{module}@{name}"])
        #expect(store.keys?.map(\.type) == ["Bool", "Int", "Int", "Bool"])
        let plan = try plan(FacadeRequest(name: "showsDock", over: "shared:Store", key: "dock"))
        #expect(plan.function.contains("static func showsDock() -> Bool {\n        return Store.shared.bool(key: \"dock\", defaultValue: false)\n    }"))
        #expect(throws: AddError.self) { try self.plan(FacadeRequest(name: "nope", over: "shared:Store", key: "missing")) }
        let bare = try self.plan(FacadeRequest(name: "anything", over: "shared:Store"))
        #expect(bare.notes.contains { $0.contains("--key <key>") && $0.contains("dock, interval, refresh") })
    }

    @Test func aMemberOfARecordRunsOnThePathTheAppKeeps() throws {
        let plan = try plan(FacadeRequest(name: "unreadArticles", from: "Sources/Feeds/Feeds.swift#Account.unread()"))
        #expect(plan.function.contains("let source = AccountManager.shared.defaultAccount\n        let found = source.unread()"))
        #expect(plan.notes.contains { $0.contains("Other ways to one: AccountManager.shared.existingAccount(...)") })
        #expect(plan.needsApp)
    }

    @Test func aRecordResultBecomesItsPlainFields() throws {
        let many = try plan(FacadeRequest(name: "unreadArticles", from: "Sources/Feeds/Feeds.swift#Account.unread()"))
        #expect(many.function.contains("struct ArticleSummary: Codable, Sendable {\n        var articleID: String\n        var title: String\n        var isRead: Bool\n    }"))
        #expect(many.function.contains("-> [ArticleSummary] {"))
        #expect(many.function.contains("return found.map { ArticleSummary(articleID: $0.articleID, title: $0.title, isRead: $0.isRead) }"))
        let one = try plan(FacadeRequest(name: "newestArticle", from: "Sources/Feeds/Feeds.swift#Account.newest()"))
        #expect(one.function.contains("-> ArticleSummary? {"))
        #expect(!many.notes.contains { $0.contains("Scan's reason still stands") })
    }

    @Test func aRecordParameterBecomesAnIdLookedUpOnTheApp() throws {
        let plan = try plan(FacadeRequest(name: "markAsRead", from: "Sources/Feeds/Feeds.swift#Account.markAsRead(_:)", isWrite: true))
        #expect(plan.function.contains("static func markAsRead(articleIDs: [String]) {"))
        #expect(plan.function.contains("let articles = Set(articleIDs.compactMap { source.article(id: $0) })\n        source.markAsRead(articles)"))
        #expect(plan.candidateID.hasSuffix("#FeedsAnswers.markAsRead(articleIDs:)"))
    }

    @Test func aCommandListHasAReadAFixedCommandAndALookupWithoutARawString() throws {
        let list = try plan(FacadeRequest(name: "windowActions", over: "commands:WindowAction"))
        #expect(list.function.contains("static func windowActions() -> [String] {\n        return WindowAction.active.map { \"\\($0)\" }"))
        #expect(!list.function.contains("post()") && list.limits.isEmpty)
        let fixed = try plan(FacadeRequest(name: "maximizeWindow", over: "commands:WindowAction", isWrite: true, command: "maximize"))
        #expect(fixed.function.contains("static func maximizeWindow() -> String {\n        let command = WindowAction.maximize\n        command.post()"))
        #expect(throws: AddError.self) { try self.plan(FacadeRequest(name: "x", over: "commands:WindowAction", isWrite: true, command: "sideways")) }
        let named = try plan(FacadeRequest(name: "runWindowAction", over: "commands:WindowAction", isWrite: true))
        #expect(named.function.contains("WindowAction.allCases.first(where: { \"\\($0)\" == name })"))
        #expect(named.function.contains("guard WindowAction.active.contains(command) else { throw UnknownName(name: name) }"))
        #expect(named.limits == ["name=leftHalf|rightHalf|maximize|restore"])
    }

    @Test func aKeyBuiltFromNamesTakesThemAsArgumentsAndAConstantKeyIsCopied() throws {
        let built = try plan(FacadeRequest(name: "moduleFlag", over: "shared:Store", key: "{module}@{name}"))
        #expect(built.function.contains("static func moduleFlag(module: String, name: String) -> Bool {\n        return Store.shared.bool(key: \"\\(module)@\\(name)\", defaultValue: true)"))
        let constant = try plan(FacadeRequest(name: "refreshSeconds", over: "shared:Store", key: "refresh"))
        #expect(constant.function.contains("return Store.shared.int(key: Keys.refresh, defaultValue: 2)"))
    }

    @Test func aReadOverAKeptListReturnsItsPlainFields() throws {
        let plan = try plan(FacadeRequest(name: "gaugeValues", over: "global:gauges"))
        #expect(plan.function.contains("struct GaugeSummary: Codable, Sendable {\n        var title: String\n        var value: Double\n    }"))
        #expect(plan.function.contains("static func gaugeValues() -> [GaugeSummary] {\n        let source = gauges\n        return source.map { GaugeSummary(title: $0.title, value: $0.value) }"))
    }

    @Test func aParameterNoClientCanSendGetsOneValue() throws {
        let id = "Sources/Feeds/Feeds.swift#Account.export(to:limit:)"
        let open = try plan(FacadeRequest(name: "exportArticles", from: id, isWrite: true))
        #expect(open.notes.contains { $0.contains("--fix 'sink=<expression>'") })
        let fixed = try plan(FacadeRequest(name: "exportArticles", from: id, isWrite: true, fixed: ["sink=Console()"]))
        #expect(fixed.function.contains("static func exportArticles(limit: Int) -> Int {"))
        #expect(fixed.function.contains("let sink: Sink = Console()\n        return source.export(to: sink, limit: limit)"))
        #expect(throws: AddError.self) { try self.plan(FacadeRequest(name: "x", from: id, fixed: ["nothing=1"])) }
    }

    @Test func theFacadesOwnErrorsReachTheClient() throws {
        let plan = try plan(FacadeRequest(name: "showsDock", over: "shared:Store", key: "dock"))
        #expect(plan.text.contains("struct NotReady: LocalizedError {\n        var errorDescription: String? {"))
        #expect(plan.text.contains("struct UnknownName: LocalizedError {"))
    }
}

/// The write-safety review of `ergon facade`, one test per finding.
@Suite("Facade review findings")
struct FacadeReviewTests {
    static let app = ##"""
    import Foundation

    final class Library {
        static let shared = Library()
        var folder = URL(fileURLWithPath: "/tmp/downloads")
        var visits = 0
        /// Deletes finished downloads and says how many are left.
        func pruneFinished() -> Int { try? FileManager.default.removeItem(at: folder); return 0 }
        func titles() -> [String] { [] }
        var nextTitle: String { visits += 1; return "" }
    }
    final class AppDelegate: NSObject, NSApplicationDelegate {
        func applicationDidFinishLaunching(_ note: Notification) {
            DistributedNotificationCenter.default().addObserver(self, selector: #selector(reload), name: .libraryReload, object: nil)
        }
        @objc func reload() {}
        func application(_ application: NSApplication, open urls: [URL]) {}
    }
    """##

    /// What a facade looks like once written, by hand or by the command.
    static let answers = ##"""
    enum ShelfAnswers {
        @MainActor static func remainingDownloads() -> Int {
            let source = Library.shared
            return source.pruneFinished()
        }
        @MainActor static func titles() -> [String] {
            let source = Library.shared
            return source.titles()
        }
        @MainActor static func upNext() -> String {
            let source = Library.shared
            return source.nextTitle
        }
        @MainActor static func resetVisits() -> Int {
            guard let source = Optional(Library.shared) else { return 0 }
            let library = Library.shared
            library.visits = 0
            return source.visits
        }
        @MainActor static func reloadLibrary() {
            DistributedNotificationCenter.default().postNotificationName(.libraryReload, object: nil, userInfo: nil, deliverImmediately: true)
        }
    }
    """##

    static let files = [SourceFile(path: "Sources/Shelf/Library.swift", text: app)]
    static var surfaces: AppSurfaces { ErgonScanner.surfaces(sources: files) }
    static var report: ScanReport { ErgonScanner.scan(sources: files, root: "/tmp/shelf") }
    static let prune = "Sources/Shelf/Library.swift#Library.pruneFinished()"

    func plan(_ request: FacadeRequest, app: String = "Shelf", existing: (path: String, text: String)? = nil) throws -> FacadePlan {
        try Facade.plan(request, app: app, surfaces: Self.surfaces, report: Self.report, existing: existing)
    }

    @Test func aFacadeOverAMemberThatChangesSomethingIsNotAReadByDefault() throws {
        #expect(throws: AddError.self) { try self.plan(FacadeRequest(name: "remainingDownloads", from: Self.prune)) }
        #expect(try plan(FacadeRequest(name: "remainingDownloads", from: Self.prune, isWrite: true)).function.contains("source.pruneFinished()"))
        let accepted = try plan(FacadeRequest(name: "remainingDownloads", from: Self.prune, acceptEffect: true))
        #expect(accepted.notes.contains { $0.contains("--accept-effect") && $0.contains("fileSystemWrite") })
        #expect(try plan(FacadeRequest(name: "titles", from: "Sources/Shelf/Library.swift#Library.titles()")).function.contains("source.titles()"))
    }

    /// Scan follows a call through `let source = Holder.shared`, so the written facade carries
    /// the evidence too and `ergon add --read`, verify and doctor all see it.
    @Test func scanSeesEffectsThroughTheHolderAlias() throws {
        let report = ErgonScanner.scan(sources: Self.files + [SourceFile(path: "Sources/Shelf/ShelfAnswers.swift", text: Self.answers)])
        func hints(_ name: String) -> [EffectHint.Code] { report.candidates.first { $0.qualifiedName == "ShelfAnswers." + name }?.effectHints.map(\.code) ?? [] }
        #expect(hints("remainingDownloads").contains(.fileSystemWrite))
        #expect(hints("titles").isEmpty)
        #expect(hints("upNext").contains(.assignsState))
        #expect(hints("resetVisits").contains(.assignsState))
        #expect(!hints("reloadLibrary").isEmpty)
    }

    /// Every way a hand-written body can name the holder before calling a member that writes.
    @Test(arguments: [
        "let source = Library.shared",
        "let source: Library = .shared",
        "let source = currentLibrary()",
        "let (source, _) = (Library.shared, 1)",
        "var source: Library; source = Library.shared",
        "let source = Bool.random() ? Library.shared : Library.shared",
        "guard let source = Optional(Library.shared) else { return 0 }",
        "let first = Library.shared; let source = first",
    ])
    func aWriteReachedThroughAnyLocalIsSeen(binding: String) {
        let answers = "func currentLibrary() -> Library { Library.shared }\nenum ShelfAnswers {\n    static func left() -> Int {\n        \(binding)\n        return source.pruneFinished()\n    }\n    static func names() -> [String] {\n        \(binding.replacingOccurrences(of: "return 0", with: "return []"))\n        return source.titles()\n    }\n}\n"
        let report = ErgonScanner.scan(sources: Self.files + [SourceFile(path: "Sources/Shelf/ShelfAnswers.swift", text: answers)])
        func hints(_ name: String) -> [EffectHint.Code] { report.candidates.first { $0.qualifiedName == "ShelfAnswers." + name }?.effectHints.map(\.code) ?? [] }
        #expect(hints("left").contains(.fileSystemWrite), "\(binding)")
        #expect(hints("names").isEmpty, "\(binding): \(hints("names"))")
    }

    @Test func aFacadeThatPostsOrOpensALinkIsAWrite() throws {
        #expect(throws: AddError.self) { try self.plan(FacadeRequest(name: "reloadLibrary", over: "notification:libraryReload")) }
        #expect(throws: AddError.self) { try self.plan(FacadeRequest(name: "openLink", over: "url:AppDelegate.application")) }
        #expect(try plan(FacadeRequest(name: "reloadLibrary", over: "notification:libraryReload", isWrite: true)).needsApp)
    }

    @Test func theFunctionGoesInsideTheEnumOrNowhere() throws {
        let first = try plan(FacadeRequest(name: "titles", from: "Sources/Shelf/Library.swift#Library.titles()"))
        let trailing = first.text + "\nextension Library { func extra() {} }\n"
        #expect(throws: AddError.self) {
            try self.plan(FacadeRequest(name: "other", over: "shared:Library"), existing: (first.path, trailing))
        }
        let second = try plan(FacadeRequest(name: "other", over: "shared:Library"), existing: (first.path, first.text))
        #expect(second.text.hasSuffix("    }\n}\n"))
    }

    @Test func theAppNameCannotBreakOutOfAStringLiteral() throws {
        let plan = try plan(FacadeRequest(name: "titles", from: "Sources/Shelf/Library.swift#Library.titles()"), app: "Shelf\"); print(\"x")
        #expect(!plan.text.contains("print("))
        #expect(plan.text.contains("Shelf x is not ready yet") || plan.text.contains("Shelf printx is not ready yet"))
    }
}
