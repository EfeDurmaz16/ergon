import Foundation
import Testing

/// docs/security.md ties each claim to a test by name. A renamed or deleted test must not leave
/// the page pointing at nothing.
struct SecurityDocTests {
    @Test func everyTestThePageNamesExists() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let page = try String(contentsOf: root.appending(path: "docs/security.md"), encoding: .utf8)
        var sources = ""
        for folder in ["Tests", "Tools/Tests"] {
            let files = FileManager.default.enumerator(at: root.appending(path: folder), includingPropertiesForKeys: nil)
            while let file = files?.nextObject() as? URL {
                guard file.pathExtension == "swift", !file.path.contains("/.build/") else { continue }
                sources += (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            }
        }
        let cited = page.matches(of: /`([A-Za-z]+Tests)\.([A-Za-z0-9]+)`/).map { (String($0.output.1), String($0.output.2)) }
        #expect(cited.count >= 60, "the page names \(cited.count) tests")
        for (suite, test) in cited {
            #expect(sources.contains("struct \(suite)") || sources.contains("class \(suite)"), "no suite \(suite)")
            #expect(sources.contains("func \(test)("), "no test \(suite).\(test)")
        }
    }
}
