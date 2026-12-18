import ErgonCatalog
import ErgonVerify
import Foundation
import Testing

private let tests = URL(filePath: #filePath).deletingLastPathComponent()
private let python = "/usr/bin/python3"
private let client = tests.appending(path: "../../../Examples/CatalogClient/catalog_client.py").standardizedFileURL

private final class Marker {}

/// The `ergon` built next to this test bundle. `swift test` builds every product.
private let ergon: String? = {
    let products = Bundle(for: Marker.self).bundleURL.deletingLastPathComponent()
    let path = products.appending(path: "ergon").path(percentEncoded: false)
    return FileManager.default.isExecutableFile(atPath: path) ? path : nil
}()

/// Set in CI, where a skipped suite would hide a broken client: missing tools then fail the run.
private let required = ProcessInfo.processInfo.environment["ERGON_REQUIRE_CLIENT_TESTS"] == "1"

/// Examples/CatalogClient against the real `ergon catalog mcp` and the fake app. Headless: the
/// fake app's write is refused as if the app were closed, so no approval UI can appear.
@Suite(
    "Reference client",
    .enabled(if: required || FileManager.default.isExecutableFile(atPath: python), "needs /usr/bin/python3"),
    .enabled(if: required || ergon != nil, "needs the ergon product built next to the tests"), .realFoldersUntouched)
struct ReferenceClientTests {
    let catalog = TempCatalog()

    @Test func listsCallsAReadAndExplainsARefusedWrite() async throws {
        defer { catalog.remove() }
        // Reached without them only when ERGON_REQUIRE_CLIENT_TESTS=1: fail, do not skip.
        try #require(ergon != nil, "ERGON_REQUIRE_CLIENT_TESTS=1 but ergon is not built next to the tests")
        try #require(FileManager.default.isExecutableFile(atPath: python), "ERGON_REQUIRE_CLIENT_TESTS=1 but no \(python)")
        try FileManager.default.createDirectory(at: catalog.root, withIntermediateDirectories: true)
        let log = catalog.root.appending(path: "app.log").path(percentEncoded: false)
        let environment = ["PATH": "/usr/bin:/bin", "FAKE_APP_SOCKET": catalog.root.appending(path: "none.sock").path(percentEncoded: false)]
        _ = try await catalog.store.registerServer(
            id: "fake", command: [python, "-I", tests.appending(path: "Fixtures/fake_app.py").path(percentEncoded: false), log],
            environment: environment)
        try catalog.store.allow("fake", writes: true, only: ["echo", "save"])

        let process = Process()
        process.executableURL = URL(filePath: python)
        process.arguments = [
            "-I", client.path(percentEncoded: false), "--ergon", try #require(ergon), "--json",
            "--read", "fake__echo", #"{"text": "hi"}"#,
            "--write", "fake__save", "{}", "op-1",
            "--read", "fake__extra", "{}",
        ]
        process.environment = environment.merging([
            "ERGON_CATALOG_DIR": catalog.root.path(percentEncoded: false),
            "ERGON_RECEIPTS_DIR": catalog.root.appending(path: "receipts").path(percentEncoded: false),
            "ERGON_CATALOG_REGISTER": "0",
        ]) { $1 }
        let output = Pipe()
        process.standardOutput = output
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)

        let summary = try JSON.parse(String(decoding: data, as: UTF8.self))
        #expect(summary["server"] == "ergon-catalog")
        #expect(summary["apps"]?[0]?["id"] == "fake")
        #expect(summary["apps"]?[0]?["writes"] == ["fake__save"])
        #expect(summary["tools"] == [
            ["name": "ergon_apps", "effect": "read"], ["name": "fake__echo", "effect": "read"],
            ["name": "fake__save", "effect": "write"],
        ])
        let calls = try #require(summary["calls"]?.arrayValue)
        #expect(calls[0]["ok"] == true)
        #expect(calls[0]["value"] == "hi")
        // The app's own refusal, explained by its code.
        #expect(calls[1]["ok"] == false)
        #expect(calls[1]["code"] == "app_not_running")
        #expect(calls[1]["meaning"] == "the app is closed; ask the user to open it")
        // Registered but not allowed: the catalog's code.
        #expect(calls[2]["code"] == "unknown_tool")
    }
}
