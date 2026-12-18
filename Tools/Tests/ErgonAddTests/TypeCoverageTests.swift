import ErgonAdd
import ErgonVerify
import Foundation
import Testing

/// The `Fixtures/Coverage` app has one function or intent per supported type. These tests run
/// `ergon add` on every one of them, then check the generated binding and, in the second test,
/// build the app against this checkout and call each tool through `Coverage mcp`.
@Suite("Type coverage")
struct TypeCoverageTests {
    static let library = "Sources/Coverage/Library.swift#"
    static let intents = "Sources/Coverage/Intents.swift#"
    static let candidates: [String] = [
        library + "Library.dayAfter(_:)", library + "Library.host(of:)", library + "Library.folder(of:)",
        library + "Library.echo(id:)", library + "Library.greet(name:times:)", library + "Library.summarize(entry:)",
        library + "Library.total(entries:)", library + "Library.find(project:)", library + "Library.slow(_:)",
        library + "Library.onMain(_:)", library + "Library.small(_:ratio:)", library + "Library.latest(_:)",
        library + "Library.rank(_:)", library + "Library.shape()", library + "Library.frame()",
        library + "Library.selection()", library + "Library.bytes()", library + "Library.end(of:)", library + "Library.size(of:)", library + "Library.numbers(upTo:)", library + "Library.firstNames(limit:)", library + "Library.label(_:copies:loud:tags:prefix:scale:)", library + "Library.Drawer.depth()", library + "Library.fail(_:)", intents + "FailingIntent", intents + "FileTask", intents + "JoinTags", library + "Library.turn(_:then:)", library + "Library.quieter(_:floor:)", library + "Library.route()",
        library + "Library.area(of:from:)", library + "Library.widths(of:)", library + "Counter.bump(by:)", library + "Remote.ping()", library + "Board.title()",
        intents + "ReadNote", intents + "MergeNotes", intents + "TaskName", intents + "TouchNote",
    ]

    static var checkout: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
    }

    /// A copy of the fixture app with every candidate added as a read.
    static func generated() throws -> URL {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/Coverage")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ergon-coverage-\(UUID().uuidString)/Coverage")
        try FileManager.default.createDirectory(at: root.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: source, to: root)
        do {
            let workspace = try Workspace(root: root.path)
            for id in candidates {
                // The fixture is about types, so some reads here change state on purpose.
                var request = AddRequest(candidateID: id, effect: .read, ergonPath: checkout.path)
                request.acceptEffect = true
                let manifest = try workspace.add(request)
                try workspace.apply(try workspace.plan(manifest), manifest: manifest)
            }
        } catch {
            cleanUp(root)
            throw error
        }
        return root
    }

    /// Keeps the fixture app, which the tests launch, out of the user's real catalog and receipts.
    /// The app inherits the test process's environment.
    static func isolateAppData() {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("ergon-test-appdata").path
        setenv("ERGON_CATALOG_DIR", base + "/catalog", 1)
        setenv("ERGON_RECEIPTS_DIR", base + "/receipts", 1)
        setenv("ERGON_CATALOG_REGISTER", "0", 1)
    }

    static func cleanUp(_ root: URL) { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }

    @Test func eachTypeGetsItsBinding() throws {
        let root = try Self.generated()
        defer { Self.cleanUp(root) }
        let actions = try String(contentsOf: root.appendingPathComponent("Sources/Coverage/ErgonActions.generated.swift"), encoding: .utf8)
        for line in [
            // Date, URL and UUID in and out.
            "                    .input(\"date\", Date.self),",
            "                    let date: Date = try inputs.required(\"date\")",
            "                run: { @MainActor (inputs: ActionInputs) async throws -> Date in",
            "                    .input(\"url\", URL.self, description: \"url: host of url.\"),",
            "                    return ActionValue.text(Library().folder(of: file))",
            "                    .input(\"id\", UUID.self),",
            "                run: { @MainActor (inputs: ActionInputs) async throws -> UUID in",
            // A throwing call reports what it threw.
            "                    do {",
            "                        return try Library().fail(how)",
            "                    } catch {",
            "                        throw ToolFailure.report(error)",
            // What the intent says about itself and its parameters is what the client reads.
            "                \"fileTask\", description: \"Files a task under a tag with a priority and a color.\",",
            "                    .input(\"name\", String.self, description: \"name: Title. What the task is called.\"),",
            "                    .input(\"tag\", String.self, description: \"tag: the id of a TagEntity, or text to find one by\"),",
            "                    .choice(\"priority\", [\"low\", \"normal\", \"urgent\"], description: \"priority: Default: normal.\", optional: true),",
            "                    .input(\"color\", String.self, description: \"color: One of the values the app offers.\", optional: true),",
            "                    .input(\"copies\", Int.self, description: \"copies: Default: 1.\", optional: true, limits: InputLimits(minimum: 1, maximum: 5)),",
            "                    if let color { try await AppIntentAdapter.offered(color, by: ColorOptions(), argument: \"color\") }",
            "                    .input(\"tags\", [String].self, description: \"tags: ids of TagEntity items, or text to find each one by\"),",
            // A doc comment's first paragraph and its labels describe a function.
            "                \"numbers\", description: \"More items than one call should return.\",",
            "                    .input(\"count\", Int.self, description: \"count: numbers up to count.\"),",
            // A read that returns a collection takes a page size and a start.
            "                    .input(\"limit\", Int.self, description: \"limit: most items to return, 50 unless given\", optional: true, limits: InputLimits(minimum: 1, maximum: 200)),",
            "                    .input(\"offset\", Int.self, description: \"offset: items to skip, to get the next page\", optional: true, limits: InputLimits(minimum: 0)),",
            "                    return ResultPage.page(Library().numbers(upTo: count), limit: pageLimit, offset: pageOffset)",
            "                    return Library().firstNames(limit: limit)",
            // Past three defaults, literal ones are repeated at the call. A default that is an expression is kept by leaving the argument out.
            "                        return Library().label(text ?? \"note\", copies: copies ?? 1, loud: loud ?? false, tags: tags ?? [], scale: scale ?? -1.5)",
            "                        return Library().label(text ?? \"note\", copies: copies ?? 1, loud: loud ?? false, tags: tags ?? [], prefix: prefix, scale: scale ?? -1.5)",
            // A static member of a nested type.
            "                    return Library.Drawer.depth()",
            // Optional inputs.
            "                    .input(\"name\", String.self, optional: true),",
            "                    let times: Int? = try inputs.optional(\"times\")",
            // A Codable struct in, with its CodingKeys name, a nested struct and an enum.
            "                    .object(\"entry\", type: \"Entry\", [",
            "                        .input(\"started_at\", Date.self),",
            "                        .input(\"link\", URL.self, optional: true),",
            "                        .choice(\"priority\", [\"low\", \"high\"]),",
            "                        .object(\"address\", type: \"Address\", [",
            "                    let entry: Entry = try inputs.decoded(\"entry\")",
            "                    .objects(\"entries\", type: \"Entry\", [",
            // A struct and an optional struct out.
            "                    return ErgonSummaryOutput(Library().summarize(entry: entry))",
            "                run: { @MainActor (inputs: ActionInputs) async throws -> ErgonEntryOutput? in",
            "        case start = \"started_at\"",
            "        .required(\"started_at\", Date.self),",
            // Narrow numbers: the schema carries the range the conversion takes.
            "                    .input(\"value\", Int.self, limits: InputLimits(minimum: -2147483648, maximum: 2147483647)),",
            "                    guard let value_ = Int32(exactly: value_Raw) else { throw InputRejected(\"value is not a value Int32 can hold.\") }",
            "                    let ratio = Float(ratioRaw)",
            // Arrays of dates and of enums.
            "                    .input(\"dates\", [Date].self),",
            "                    SchemaProperty(name: \"levels\", description: \"levels\", schema: .array(of: .string(oneOf: [\"low\", \"high\"])), isOptional: false),",
            // async, throws, @MainActor, an actor and an async throwing init.
            "                    return try await Library().slow(count)",
            "                    return Library().onMain(text)",
            "                    return await Counter().bump(by: amount)",
            "                    return try await Remote().ping()",
            "                    return Board().title()",
            // Entity parameters are ids, looked up through the entity's query.
            "                    .input(\"note\", String.self, description: \"note: the id of a NoteEntity\"),",
            "                    let note = try await AppIntentAdapter.entity(NoteEntity.self, id: noteRaw, argument: \"note\")",
            "                    .input(\"notes\", [String].self, description: \"notes: ids of NoteEntity items\"),",
            "                    let notes = try await AppIntentAdapter.entities(NoteEntity.self, ids: notesRaw, argument: \"notes\")",
            "                    let task = try await AppIntentAdapter.entity(TaskEntity.self, id: taskRaw, argument: \"task\")",
            // An intent that returns nothing.
            "                    _ = try await intent.perform()",
            "                    return \"touchNote completed.\"",
        ] {
            #expect(actions.contains(line + "\n"), "missing: \(line)")
        }
    }

    struct Call: Sendable {
        var tool: String
        var arguments: String
        /// The expected `structuredContent.value` as JSON, or nil when `rejection` is set.
        var expected: String?
        /// Text the error must contain.
        var rejection: String?

        init(_ tool: String, _ arguments: String, _ expected: String) {
            (self.tool, self.arguments, self.expected) = (tool, arguments, expected)
        }

        init(_ tool: String, _ arguments: String, rejects rejection: String) {
            (self.tool, self.arguments, self.rejection) = (tool, arguments, rejection)
        }
    }

    static let entry = #"{"project":"Acme","minutes":90,"started_at":"2026-12-18T10:00:00Z","id":"11111111-2222-3333-4444-555555555555","tags":["a"],"priority":"high","address":{"city":"Izmir"},"link":"https://acme.test"}"#
    static let schema = "Arguments do not match the tool schema"

    static let calls: [Call] = [
        Call("dayAfter", #"{"date":"2026-12-18T10:00:00Z"}"#, #""2026-12-19T10:00:00Z""#),
        Call("dayAfter", #"{"date":"2026-12-18T13:00:00+03:00"}"#, #""2026-12-19T10:00:00Z""#),
        Call("dayAfter", #"{"date":"yesterday"}"#, rejects: schema),
        Call("host", #"{"url":"https://example.com/a"}"#, #""example.com""#),
        Call("host", #"{"url":"not a url"}"#, rejects: schema),
        Call("folder", #"{"file":"/tmp/a/b.txt"}"#, #""/tmp/a""#),
        Call("echo", #"{"id":"11111111-2222-3333-4444-555555555555"}"#, #""11111111-2222-3333-4444-555555555555""#),
        Call("echo", #"{"id":"nope"}"#, rejects: schema),
        Call("greet", "{}", #""hi you""#),
        Call("greet", #"{"name":"Efe","times":2}"#, #""hi Efe, hi Efe""#),
        Call("greet", #"{"name":null}"#, rejects: schema),
        Call("summarize", #"{"entry":\#(entry)}"#,
             #"{"project":"Acme","hours":1.5,"finished":"2026-12-18T11:30:00Z","notes":["Izmir"],"entry":\#(entry)}"#),
        Call("summarize", #"{"entry":{"project":"Acme","minutes":90}}"#, rejects: schema),
        Call("summarize", #"{"entry":\#(entry.replacingOccurrences(of: "started_at", with: "start"))}"#, rejects: "entry.started_at"),
        Call("summarize", #"{"entry":\#(entry.replacingOccurrences(of: #""high""#, with: #""urgent""#))}"#, rejects: schema),
        Call("total", #"{"entries":[\#(entry),\#(entry)]}"#, "180"),
        Call("total", #"{"entries":[]}"#, "0"),
        Call("find", #"{"project":"Acme"}"#,
             #"{"project":"Acme","minutes":90,"started_at":"1970-01-01T00:00:00Z","link":"https://acme.test/a","id":"11111111-2222-3333-4444-555555555555","tags":["x"],"priority":"high"}"#),
        Call("find", #"{"project":"Nope"}"#, "null"),
        Call("slow", #"{"count":4}"#, "8"),
        Call("onMain", #"{"text":"abc"}"#, #""ABC""#),
        Call("small", #"{"value":3,"ratio":0.5}"#, "1.5"),
        Call("small", #"{"value":3000000000,"ratio":0.5}"#, rejects: schema),
        Call("latest", #"{"dates":["2026-12-18T10:00:00Z","2026-12-19T10:00:00Z"]}"#, #""2026-12-19T10:00:00Z""#),
        Call("latest", #"{"dates":[]}"#, "null"),
        Call("latest", #"{"dates":["soon"]}"#, rejects: schema),
        Call("rank", #"{"levels":["low","high"]}"#, #""high""#),
        Call("rank", #"{"levels":["urgent"]}"#, rejects: schema),
        Call("shape", "{}", #"{"name":"card","sides":4,"label":"","corners":[],"scale":1.5}"#),
        Call("frame", "{}", #"{"origin":{"x":1,"y":2},"size":{"width":30,"height":40}}"#),
        Call("selection", "{}", #"{"location":3,"length":5}"#),
        Call("bytes", "{}", #""aGk=""#),
        Call("size", #"{"data":"aGk="}"#, "2"),
        Call("size", #"{"data":"not base64!"}"#, rejects: "data is not a value Data can hold."),
        Call("turn", #"{"heading":"north"}"#, #""east""#),
        Call("turn", #"{"heading":"north","others":["east","south"]}"#, #""north""#),
        Call("turn", #"{"heading":"west"}"#, rejects: schema),
        Call("turn", #"{"heading":"north","others":["up"]}"#, rejects: schema),
        // A case called `none` is that case, not a missing value.
        Call("quieter", #"{"volume":"none"}"#, #""none""#),
        Call("quieter", #"{"volume":"low","floor":"none"}"#, #""none""#),
        Call("quieter", #"{"volume":"high","floor":"none"}"#, #""low""#),
        Call("route", "{}", #"{"start":"north","legs":["east","south"]}"#),
        Call("fail", #"{"how":"none"}"#, #""fine""#),
        Call("fail", #"{"how":"enum"}"#, rejects: "The tool failed: project not found."),
        Call("fail", #"{"how":"payload"}"#, rejects: "The tool failed: quota."),
        Call("fail", #"{"how":"localized"}"#, rejects: "The timesheet Acme is locked."),
        Call("fail", #"{"how":"file"}"#, rejects: "The file does not exist."),
        Call("fail", #"{"how":"internal"}"#, rejects: "Tool call failed."),
        // App Intents depth: an App Enum, an entity found by id or by text, an options provider,
        // a declared range, and defaults the intent keeps when an input is left out.
        Call("fileTask", #"{"name":"Pay rent","tag":"t2"}"#, #""Pay rent [Work] normal none x1""#),
        Call("fileTask", #"{"name":"Pay rent","tag":"work","priority":"urgent","color":"red","copies":5}"#, #""Pay rent [Work] urgent red x5""#),
        Call("fileTask", #"{"name":"Pay rent","tag":"Home"}"#, #""Pay rent [Home] normal none x1""#),
        Call("fileTask", #"{"name":"Pay rent","tag":"hom"}"#, rejects: "2 tag items match that text. Pass the id of one: t1, t3."),
        Call("fileTask", #"{"name":"Pay rent","tag":"zzz"}"#, rejects: "No tag has the id or matches the text zzz."),
        Call("fileTask", #"{"name":"Pay rent","tag":"t2","color":"pink"}"#, rejects: "color must be one of the values the app offers: red, green, blue."),
        Call("fileTask", #"{"name":"Pay rent","tag":"t2","copies":6}"#, rejects: schema),
        Call("fileTask", #"{"name":"Pay rent","tag":"t2","priority":"later"}"#, rejects: schema),
        // A list of entities: each item an id or text, in the order given.
        Call("joinTags", #"{"tags":["t2","Home","work"]}"#, #""Work+Home+Work""#),
        Call("joinTags", #"{"tags":["t2","hom"]}"#, rejects: "2 tags items match that text. Pass the id of one: t1, t3."),
        Call("joinTags", #"{"tags":["zzz"]}"#, rejects: "No tags has the id or matches the text zzz."),
        Call("failing", #"{"name":"ok"}"#, #""ok""#),
        Call("failing", #"{"name":""}"#, rejects: "The timesheet Intent is locked."),
        Call("numbers", #"{"count":3}"#, "[1,2,3]"),
        Call("numbers", #"{"count":120,"limit":2,"offset":118}"#, "[119,120]"),
        Call("numbers", #"{"count":120,"limit":3}"#, "[1,2,3]"),
        Call("numbers", #"{"count":120,"limit":500}"#, rejects: schema),
        Call("numbers", #"{"count":120,"offset":-1}"#, rejects: schema),
        Call("firstNames", #"{"limit":2}"#, #"["Ada","Bo"]"#),
        Call("label", "{}", ##""#note x1 false 0 -1.5""##),
        Call("label", #"{"text":"a","copies":3,"loud":true,"tags":["x","y"],"prefix":">","scale":2}"#, ##"">a x3 true 2 2.0""##),
        Call("depth", "{}", "2"),
        Call("end", #"{"range":{"location":3,"length":5}}"#, "8"),
        Call("end", #"{"range":{"location":-1,"length":5}}"#, rejects: schema),
        Call("end", #"{"range":[3,5]}"#, rejects: schema),
        Call("area", #"{"size":{"width":3,"height":4}}"#, "12"),
        Call("area", #"{"size":{"width":3,"height":4},"point":{"x":0.5,"y":9}}"#, "12.5"),
        Call("widths", #"{"frames":[{"origin":{"x":0,"y":0},"size":{"width":7,"height":1}}]}"#, "[7]"),
        Call("bump", #"{"amount":3}"#, "3"),
        Call("ping", "{}", #""pong""#),
        Call("title", "{}", #""Board""#),
        Call("readNote", #"{"note":"n1","uppercase":true}"#, #""GROCERIES""#),
        Call("readNote", #"{"note":"n2"}"#, #""Ideas""#),
        Call("readNote", #"{"note":"zz"}"#, rejects: "No note has the id zz."),
        Call("mergeNotes", #"{"notes":["n2","n1"]}"#, #"{"id":"n2+n1","title":"Ideas and Groceries"}"#),
        Call("mergeNotes", #"{"notes":["n2","zz"]}"#, rejects: "No notes has the id zz."),
        Call("taskName", #"{"task":"7"}"#, #""Task 7""#),
        Call("taskName", #"{"task":"x"}"#, rejects: "task is not a valid id: x."),
        Call("touchNote", #"{"note":"n1","when":"2026-12-18T10:00:00Z"}"#, #""touchNote completed.""#),
    ]

    /// Builds the generated app against this checkout and calls every tool over stdio. Nothing
    /// opens a window: `Coverage mcp` answers on stdin and stdout and exits with each call.
    @Test(.timeLimit(.minutes(15))) func eachTypeRoundTripsThroughTheBuiltApp() async throws {
        Self.isolateAppData()
        let root = try Self.generated()
        defer { Self.cleanUp(root) }
        // The build folder sits in this package's own, so a second run reuses it.
        let scratch = Self.checkout.appendingPathComponent("Tools/.build/type-coverage")
        let build = try run("/usr/bin/env", ["swift", "build", "--package-path", root.path, "--scratch-path", scratch.path])
        try #require(build.status == 0, "The generated app did not build:\n\(build.output)")
        let binary = scratch.appendingPathComponent("debug/Coverage").path

        let check = try run(binary, ["mcp", "--check"])
        try #require(check.status == 0, "mcp --check failed:\n\(check.output)")
        let published = Set(check.output.split(separator: "\n").compactMap { $0.split(separator: "\t").first.map(String.init) })
        #expect(published == Set(Self.calls.map(\.tool)))

        for call in Self.calls {
            let result = try await callDirect(command: [binary, "mcp"], tool: call.tool, arguments: try JSON.parse(call.arguments))
            let label = "\(call.tool) \(call.arguments)"
            if let rejection = call.rejection {
                let message = result.failure?.message ?? "no error, value \(String(describing: result.value))"
                #expect(message.contains(rejection), "\(label): \(message)")
            } else if let expected = call.expected {
                #expect(result.failure == nil, "\(label): \(result.failure?.message ?? "")")
                #expect(result.source == "structuredContent", "\(label) came back as \(result.source ?? "nothing")")
                if let value = result.value {
                    let mismatch = compareJSON(expected: try JSON.parse(expected), actual: value)
                    #expect(mismatch == nil, "\(label): \(mismatch?.description ?? "")")
                }
            }
        }
    }

    private func run(_ executable: String, _ arguments: [String]) throws -> (status: Int32, output: String) { try Self.run(executable, arguments) }

    static func run(_ executable: String, _ arguments: [String]) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
