import Foundation
import Testing

/// `<App> mcp` must run tool bodies on the process main thread. AppKit raises
/// "NSWindow should only be instantiated on the main thread" anywhere else, and many app objects
/// create a window, a panel or a view in `init`. Found on Stats: a read that made the app delegate
/// ended the server with that exception, because `dispatchMain()` gives the main queue to a
/// worker thread.
struct ServeMainThreadTests {
    /// The fixture executable SwiftPM builds next to the test bundle.
    private static var probe: URL? {
        // Walk up from the code of this test to the folder that holds the built products.
        var folder = Bundle(for: Marker.self).bundleURL
        for _ in 0..<4 {
            folder = folder.deletingLastPathComponent()
            let url = folder.appending(path: "ErgonMainThreadProbe")
            if FileManager.default.isExecutableFile(atPath: url.path) { return url }
        }
        return nil
    }

    private final class Marker {}

    @Test func aToolBodyRunsOnTheProcessMainThread() throws {
        let probe = try #require(Self.probe, "ErgonMainThreadProbe was not built next to the tests")
        let folder = FileManager.default.temporaryDirectory.appending(path: "ergon-main-thread-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let process = Process()
        process.executableURL = probe
        process.arguments = ["mcp"]
        var environment = ProcessInfo.processInfo.environment
        environment["ERGON_RECEIPTS_DIR"] = folder.appending(path: "receipts").path
        environment["ERGON_CATALOG_DIR"] = folder.appending(path: "catalog").path
        environment["ERGON_CATALOG_REGISTER"] = "0"
        environment["ERGON_LOCAL"] = "1"
        process.environment = environment
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()

        let lines = [
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"test","version":"0"}}}"#,
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"onMainThread","arguments":{}}}"#,
        ]
        input.fileHandleForWriting.write(Data((lines.joined(separator: "\n") + "\n").utf8))
        // End of input ends the server, after it has answered every line.
        try input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let answers = String(decoding: data, as: UTF8.self).split(separator: "\n")
        let call = try #require(answers.first { $0.contains(#""id":2"#) }, "no answer to tools/call in: \(answers)")
        let object = try #require(try JSONSerialization.jsonObject(with: Data(call.utf8)) as? [String: Any])
        let result = try #require(object["result"] as? [String: Any], "tools/call failed: \(call)")
        #expect(result["isError"] as? Bool != true, "\(call)")
        let content = try #require(result["content"] as? [[String: Any]])
        #expect(content.first?["text"] as? String == "true", "the tool body ran off the main thread: \(call)")
        #expect(process.terminationStatus == 0)
    }
}
