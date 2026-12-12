import Foundation

// Run the same script runner as CotEditor, without launching the editor or opening a file.
@main
struct SelectionCheck {
    static func main() async throws {
        let script = URL(filePath: CommandLine.arguments[1])
        let task = try UserUnixTask(url: script)
        try await task.execute(arguments: ["unused.txt"], input: "Bir iki\r\nüç\ndört")
        let output = try await task.output
        if let error = try await task.error {
            FileHandle.standardError.write(Data(error.utf8))
            exit(1)
        }
        guard output == "Words: 4\nLF: 1, CRLF: 1\n" else {
            print("Unexpected selection report: \(output ?? "(empty)")")
            exit(1)
        }
        print("CotEditor selection report passed.")
    }
}
