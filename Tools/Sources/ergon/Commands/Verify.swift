import ErgonAdd
import ErgonCatalog
import ErgonScan
import ErgonVerify
import Foundation

func runVerify(_ arguments: [String]) async {
    let options = parse(arguments, flags: ["--direct", "--json"],
                        values: ["--project", "--tool", "--arguments", "--expected", "--binary", "--repeat"])
    do {
        let workspace = try Workspace(root: options.values["--project"] ?? FileManager.default.currentDirectoryPath)
        let manifest = try workspace.loadManifest()

        var cases: [VerifyCase] = []
        if let tool = options.values["--tool"] {
            guard let expected = options.values["--expected"] else { fail("--tool needs --expected '<json>'.", code: 64) }
            cases = [VerifyCase(tool: tool, arguments: try parseJSON(options.values["--arguments"] ?? "{}", "--arguments"),
                                expected: try parseJSON(expected, "--expected"))]
        } else {
            guard let manifest else { fail("No ergon.json in \(workspace.root). Pass --tool, --arguments, and --expected.") }
            let plan = VerifyPlan(manifest)
            for note in plan.notes { print(note) }
            cases = plan.cases
            guard !cases.isEmpty else { fail("Nothing to verify: no read has an example.") }
        }

        let binary = appBinary(options, workspace, manifest)
        let hooks = builtHookWarnings(binary)
        for line in hooks.lines { FileHandle.standardError.write(Data((line + "\n").utf8)) }
        let command = [binary, "mcp"]
        let repeatCount = Int(options.values["--repeat"] ?? "0") ?? 0

        var results: [VerifyResult]
        var path: VerifyClient = options.flags.contains("--direct") ? .direct : .codex
        if path == .codex {
            do {
                results = try await verifyWithCodex(command: command, cases: cases, repeat: repeatCount)
            } catch let failure as VerifyFailure where failure.kind == .codexMissing {
                FileHandle.standardError.write(Data("Codex was not found, so this run speaks MCP directly. \(failure.message)\n".utf8))
                path = .direct
                results = try await verifyDirect(command: command, cases: cases, repeat: repeatCount)
            }
        } else {
            results = try await verifyDirect(command: command, cases: cases, repeat: repeatCount)
        }

        if options.flags.contains("--json") {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            print(String(decoding: try encoder.encode(results), as: UTF8.self))
        } else {
            let codexVersion = results.first?.codexVersion.map { " (\($0))" } ?? ""
            print("Path: \(path == .codex ? "Codex app-server" + codexVersion : "direct MCP over stdio, not a Codex verification")")
            print("Server: \(command.joined(separator: " "))")
            for result in results {
                let mark = result.verified ? "verified" : "FAILED"
                let actual = result.actual.map { (try? String(decoding: $0.encoded(), as: UTF8.self)) ?? "?" } ?? "-"
                let expected = (try? String(decoding: result.expected.encoded(), as: UTF8.self)) ?? "?"
                let arguments = (try? String(decoding: result.arguments.encoded(), as: UTF8.self)) ?? "?"
                print("\(mark)\t\(result.tool) \(arguments)\texpected \(expected)\tactual \(actual)\t[\(result.client.rawValue)]")
                if let failure = result.failure { print("\t\(failure.description)") }
                for warning in result.warnings { print("\twarning: \(warning)") }
            }
            let passed = results.filter(\.verified).count
            print("\(passed)/\(results.count) verified.")
        }
        if hooks.missingCheck {
            FileHandle.standardError.write(Data("A check ergon.json asks for is not in the app, so its bound is not enforced. See the warning above.\n".utf8))
        }
        exit(results.allSatisfy(\.verified) && !results.isEmpty && !hooks.missingCheck ? 0 : 1)
    } catch let failure as VerifyFailure {
        fail(failure.description)
    } catch let error as AddError {
        fail(error.description)
    } catch {
        fail("verify failed: \(error)", code: 70)
    }
}
