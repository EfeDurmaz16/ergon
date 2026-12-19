import Foundation
import Testing

@testable import ErgonAccess
@testable import ErgonCore
@testable import ErgonMCP

/// The text Ergon shows a person is in one String Catalog, in English and Turkish. These tests
/// read the sources, so a new text that skips the catalog, or a key without a translation, fails
/// here and not in front of a user.
@Suite struct LocalizationTests {
    private static let sources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources")

    /// The files whose text a person reads: the approval prompt, what it says will change, the
    /// access pane and the history.
    private static let userFacing = [
        "ErgonMCP/WriteAlert.swift", "ErgonCore/ContextChanges.swift", "ErgonAccess/ErgonAccessView.swift",
        "ErgonAccess/AccessModel.swift", "ErgonAccess/Activity.swift", "ErgonAccess/CatalogAccess.swift",
        "ErgonAccess/ClientConfig.swift", "ErgonAccess/ErgonFirstRun.swift", "ErgonAccess/ErgonAccessPane.swift",
    ]

    /// Literals in those files that are not shown as prose: names of products and files, and identifiers.
    private static let notProse: Set<String> = [
        "Claude Desktop", "Claude Code", "Codex", "Cursor", "Library/Application Support/Claude",
        // The command a person pastes into Terminal for Claude Code.
        "claude mcp add --scope user  --  mcp",
    ]

    private struct Literal {
        var text: String
        var localized: Bool
        var file: String
        var line: Int
    }

    /// Every string literal outside comments, with whether it is the key of an `L(...)` call.
    private static func literals(in file: String) throws -> [Literal] {
        let source = try String(contentsOf: sources.appendingPathComponent(file), encoding: .utf8)
        var found: [Literal] = []
        for (number, line) in source.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let characters = Array(line)
            var index = 0
            while index < characters.count {
                if characters[index] == "/", index + 1 < characters.count, characters[index + 1] == "/" { break }
                guard characters[index] == "\"" else { index += 1; continue }
                let start = index
                var text = ""
                var depth = 0
                index += 1
                while index < characters.count, depth > 0 || characters[index] != "\"" {
                    if characters[index] == "\\", index + 1 < characters.count {
                        if characters[index + 1] == "(" { depth += 1; index += 2; continue }
                        if depth == 0 { text.append(characters[index + 1]) }
                        index += 2
                        continue
                    }
                    if depth > 0 {
                        if characters[index] == "(" { depth += 1 }
                        if characters[index] == ")" { depth -= 1 }
                    } else {
                        text.append(characters[index])
                    }
                    index += 1
                }
                index += 1
                let before = String(characters[max(0, start - 2)..<start])
                found.append(Literal(text: text, localized: before == "L(", file: file, line: number + 1))
            }
        }
        return found
    }

    private static func catalog() throws -> [String: String] {
        let url = sources.appendingPathComponent("ErgonCore/Resources/Localizable.xcstrings")
        let root = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let strings = try #require(root["strings"] as? [String: [String: Any]])
        var result: [String: String] = [:]
        for (key, entry) in strings {
            let unit = ((entry["localizations"] as? [String: Any])?["tr"] as? [String: Any])?["stringUnit"] as? [String: Any]
            result[key] = unit?["state"] as? String == "translated" ? unit?["value"] as? String ?? "" : ""
        }
        return result
    }

    /// The values a format puts in, as position and kind, whether written `%@` or `%1$@`.
    private static func placeholders(_ format: String) -> Set<String> {
        var result = Set<String>()
        var next = 1
        for match in format.matches(of: /%(?:(\d+)\$)?(@|lld)/) {
            let position = match.1.flatMap { Int($0) } ?? next
            next += 1
            result.insert("\(position):\(match.2)")
        }
        return result
    }

    @Test func everyKeyInTheSourcesIsInTheCatalogWithATurkishTextAndNoKeyIsLeftOver() throws {
        var used = Set<String>()
        for folder in ["ErgonCore", "ErgonMCP", "ErgonAccess"] {
            let files = FileManager.default.enumerator(at: Self.sources.appendingPathComponent(folder), includingPropertiesForKeys: nil)
            for case let url as URL in files ?? .init() where url.pathExtension == "swift" {
                let file = folder + "/" + url.path.components(separatedBy: "/Sources/\(folder)/").last!
                used.formUnion(try Self.literals(in: file).filter(\.localized).map(\.text))
            }
        }
        let catalog = try Self.catalog()
        #expect(used.subtracting(catalog.keys).sorted() == [], "used in the sources, missing from the catalog")
        #expect(Set(catalog.keys).subtracting(used).sorted() == [], "in the catalog, used nowhere")
        for (key, turkish) in catalog {
            #expect(!turkish.isEmpty, "no Turkish text for: \(key)")
            #expect(Self.placeholders(key) == Self.placeholders(turkish), "the Turkish text takes other values than: \(key)")
        }
    }

    @Test func noTextAPersonReadsBypassesTheCatalog() throws {
        var bare: [String] = []
        for file in Self.userFacing {
            for literal in try Self.literals(in: file) where !literal.localized && !Self.notProse.contains(literal.text) {
                // Prose is two words in a row, or one capitalized word. Identifiers, paths and separators are neither.
                let prose = literal.text.contains(/[A-Za-z]{2,} [A-Za-z]{2,}/) || literal.text.wholeMatch(of: /[A-Z][a-z]+[.…]?/) != nil
                if prose { bare.append("\(literal.file):\(literal.line): \(literal.text)") }
            }
        }
        #expect(bare == [])
    }

    @available(macOS 14, *)
    @Test func turkishIsLoadedAndUsedWhenChosenAndEnglishOtherwise() {
        #expect(ErgonLocalization.isLoaded)
        let item = ActivityItem(id: UUID(), time: Date(), tool: "logWork", isWrite: true, result: .approved, client: "Codex")
        #expect(AccessModel.spoken(item) == "Log Work, approved by you, asked by Codex")
        #expect(WriteAlert.requester(named: "Codex") == #"An AI client that calls itself "Codex""#)
        ErgonLocalization.$scoped.withValue("tr") {
            #expect(ErgonLocalization.current == "tr")
            #expect(AccessModel.spoken(item) == "Log Work, siz onayladınız, isteyen: Codex")
            #expect(WriteAlert.requester(named: "Codex") == #"Kendini "Codex" olarak tanıtan bir yapay zeka istemcisi"#)
            #expect(TextChanges(before: "a\nb\nc", after: "a\nc").text().hasPrefix("2. satırdan başlayarak 1 satır silinecek.\n\n"))
            #expect(L("Removed from %1$@. If %1$@ is open, it can still reach %2$@ until you quit it. To stop it now, turn off the switch at the top.", "Codex", "Sheaf").hasPrefix("Codex uygulamasından kaldırıldı. Codex açıksa, siz onu kapatana kadar Sheaf"))
        }
        // A language Ergon has no text for falls back to English.
        ErgonLocalization.$scoped.withValue("de") { #expect(AccessModel.historyName(nil) == "AI apps that gave no name") }
    }

    /// SwiftPM's older build system ships the catalog file as it is, not compiled. It is read
    /// then too, and gives the same texts as the compiled table.
    @Test func theCatalogFileItselfIsReadWhenItWasNotCompiled() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appending(path: "Sources/ErgonCore/Resources/Localizable.xcstrings"))
        let turkish = try #require(ErgonLocalization.catalogTables(data)["tr"])
        #expect(turkish["Deny"] == "Reddet")
        #expect(turkish.count > 90)
        ErgonLocalization.$scoped.withValue("tr") {
            for (key, text) in turkish where !key.contains("%") { #expect(L(key) == text) }
        }
    }
}
