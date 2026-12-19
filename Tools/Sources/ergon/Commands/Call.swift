import ErgonAdd
import ErgonCatalog
import ErgonScan
import ErgonVerify
import Foundation

func runCall(_ arguments: [String]) async {
    let options = parse(arguments, flags: ["--live"], values: ["--project", "--arguments", "--binary"])
    guard options.positional.count == 1 else { fail("ergon call takes one tool name\n\n" + usage, code: 64) }
    let tool = options.positional[0]
    do {
        let workspace = try Workspace(root: options.values["--project"] ?? FileManager.default.currentDirectoryPath)
        let manifest = try workspace.loadManifest()
        let callArguments = try parseJSON(options.values["--arguments"] ?? "{}", "--arguments")
        let binary = appBinary(options, workspace, manifest)
        VerifyTemp.removeOnInterrupt()
        // --live: the read runs in the open app on its real data, under the rules of `ergon verify --live`.
        let live = options.flags.contains("--live")
        var liveCheck: (@Sendable () -> Bool)?
        if live {
            LiveGate.require([tool], workspace: workspace, manifest: manifest, binary: binary,
                             findings: LiveGate.findings(workspace, manifest), again: "ergon call --live \(tool)")
            if let app = manifest?.app {
                liveCheck = { LiveApp.isListening(app: app, binary: binary) && LiveApp.otherBuild(app: app, binary: binary) == nil }
            }
        } else if manifest?.actions.contains(where: { $0.name == tool && $0.effect == .read }) == true,
                  let refusal = LiveGate.refused([tool], findings: LiveGate.findings(workspace, manifest) ?? []).first {
            // The same refusal as a live call: a read that now looks like a write is not run on anyone's word.
            fail(refusal.replacingOccurrences(of: "not run in the open app: ", with: "not run: ") + "\nNothing was called.")
        }
        let result = try await callDirect(command: [binary, "mcp"], tool: tool, arguments: callArguments, live: live, liveCheck: liveCheck)
        if let failure = result.failure {
            var text = printable(failure.description, keeping: ["\n", "\t"])
            if failure.kind == .appNotRunning, !live, let app = manifest?.app {
                text += "\n" + CallText.needsLive(tool, app: app, open: LiveApp.isListening(app: app, binary: binary),
                                                  how: LiveApp.openCommand(binary: binary))
            }
            fail(text)
        }
        guard let value = result.value else { fail("\(tool) returned no value.") }
        print(String(decoding: try value.encoded(), as: UTF8.self))
        for warning in result.warnings { FileHandle.standardError.write(Data("warning: \(warning)\n".utf8)) }
        if live {
            FileHandle.standardError.write(Data(("Live: answered by the running \(manifest?.app ?? "app") with its real data"
                + " (" + (manifest.flatMap { LiveApp.owner(app: $0.app, binary: binary) } ?? LiveApp.unknownOwner) + ")"
                + ". The app recorded the call in its receipts.\n").utf8))
        }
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

enum CallText {
    /// What to do when a tool that answers only from the running app was called without --live.
    static func needsLive(_ tool: String, app: String, open: Bool, how: String) -> String {
        open ? "\(app) is open. This tool answers only from the running app: run `ergon call --live \(tool)`."
            : "This tool answers only from the running app. Open \(app) (\(how)), then run `ergon call --live \(tool)`."
    }
}
