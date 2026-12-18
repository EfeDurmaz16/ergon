import ErgonAdd
import ErgonCatalog
import ErgonScan
import ErgonVerify
import Foundation

func runCall(_ arguments: [String]) async {
    let options = parse(arguments, flags: [], values: ["--project", "--arguments", "--binary"])
    guard options.positional.count == 1 else { fail("ergon call takes one tool name\n\n" + usage, code: 64) }
    let tool = options.positional[0]
    do {
        let workspace = try Workspace(root: options.values["--project"] ?? FileManager.default.currentDirectoryPath)
        let manifest = try workspace.loadManifest()
        let callArguments = try parseJSON(options.values["--arguments"] ?? "{}", "--arguments")
        let binary = appBinary(options, workspace, manifest)
        let result = try await callDirect(command: [binary, "mcp"], tool: tool, arguments: callArguments)
        if let failure = result.failure { fail(failure.description) }
        guard let value = result.value else { fail("\(tool) returned no value.") }
        print(String(decoding: try value.encoded(), as: UTF8.self))
        for warning in result.warnings { FileHandle.standardError.write(Data("warning: \(warning)\n".utf8)) }
        if let action = manifest?.actions.first(where: { $0.name == tool }) {
            print("")
            print("Check the value is right, then record it (only ergon.json changes):")
            print("  " + recordExampleCommand(action, arguments: callArguments, value: value))
        }
        exit(0)
    } catch let failure as VerifyFailure {
        fail(failure.description)
    } catch let error as AddError {
        fail(error.description)
    } catch {
        fail("call failed: \(error)", code: 70)
    }
}
