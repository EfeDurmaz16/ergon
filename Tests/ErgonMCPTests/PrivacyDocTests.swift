import Foundation
import Testing

/// docs/privacy.md says what leaves the Mac. Two kinds of claim are checked here: every test the
/// page names exists, and the parts the page calls offline hold no code that can open a
/// connection.
struct PrivacyDocTests {
    static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    static func swiftFiles(under folder: String) -> [URL] {
        var found: [URL] = []
        let files = FileManager.default.enumerator(at: root.appending(path: folder), includingPropertiesForKeys: nil)
        while let file = files?.nextObject() as? URL {
            if file.pathExtension == "swift", !file.path.contains("/.build/") { found.append(file) }
        }
        return found
    }

    /// The names of the APIs and programs that open a connection from Swift on a Mac.
    static var network: Regex<Substring> { /URLSession|URLRequest|NWConnection|NWListener|import Network|CFStream|NSURLConnection|CFSocketCreate|\bcurl\b|\bwget\b|\/usr\/bin\/nc\b|\bssh\b|\bscp\b/ }

    static func networkUses(in folders: [String], allowing allowed: [String: String] = [:]) throws -> [String] {
        var hits: [String] = []
        for folder in folders {
            for file in swiftFiles(under: folder) {
                let text = try String(contentsOf: file, encoding: .utf8)
                guard text.contains(network) else { continue }
                for (number, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
                where line.contains(network) {
                    if let reason = allowed[file.lastPathComponent], line.contains(reason) { continue }
                    hits.append("\(file.lastPathComponent):\(number + 1): \(line.trimmingCharacters(in: .whitespaces))")
                }
            }
        }
        return hits
    }

    @Test func everyTestThePageNamesExists() throws {
        let page = try String(contentsOf: Self.root.appending(path: "docs/privacy.md"), encoding: .utf8)
        var sources = ""
        for folder in ["Tests", "Tools/Tests"] {
            for file in Self.swiftFiles(under: folder) { sources += (try? String(contentsOf: file, encoding: .utf8)) ?? "" }
        }
        let cited = page.matches(of: /`([A-Za-z]+Tests)\.([A-Za-z0-9]+)`/).map { (String($0.output.1), String($0.output.2)) }
        #expect(cited.count >= 20, "the page names \(cited.count) tests")
        for (suite, test) in cited {
            #expect(sources.contains("struct \(suite)") || sources.contains("class \(suite)"), "no suite \(suite)")
            #expect(sources.contains("func \(test)("), "no test \(suite).\(test)")
        }
    }

    /// What goes into an app: the runtime, the MCP server, the settings pane and the client types.
    @Test func whatShipsInsideAnAppHasNoNetworkCode() throws {
        #expect(try Self.networkUses(in: ["Sources/ErgonCore", "Sources/ErgonMCP", "Sources/ErgonAccess", "Sources/ErgonClient"]) == [])
    }

    /// The `ergon` command line tool and Ergon Bar. `ergon describe` is the one part that calls a
    /// model, in its own module, and only when the developer runs it.
    @Test func theCommandLineToolHasNoNetworkCodeOutsideDescribe() throws {
        let folders = try FileManager.default.contentsOfDirectory(atPath: Self.root.appending(path: "Tools/Sources").path)
            .filter { $0 != "ErgonDescribe" && !$0.hasPrefix(".") }.sorted().map { "Tools/Sources/" + $0 }
        // The scanner and `ergon init --yes` look for these names in the developer's code to warn
        // about a tool that would reach the network or the system. They call nothing.
        let hits = try Self.networkUses(in: folders, allowing: ["HintScanner.swift": "callee.contains(",
                                                                "InitSafety.swift": "\"URLSession\", \"NSSound\""])
        #expect(hits == [])
    }

    /// The parts that can reach the network are the ones the page lists, and no others.
    @Test func networkCodeLivesOnlyWhereThePageSaysItDoes() throws {
        let files = Set(try Self.networkUses(in: ["Sources"]).map { String($0.split(separator: ":")[0]) })
        #expect(files == ["AnthropicBackend.swift", "Remote.swift", "WeatherTools.swift"], "\(files.sorted())")
    }
}
