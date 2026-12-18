import Foundation
import Testing
@testable import ErgonVerify

@Suite("Codex config")
struct ConfigTests {
    @Test func escapesTOMLBasicStrings() {
        #expect(tomlString("/Apps/My Server/bin") == #""/Apps/My Server/bin""#)
        #expect(tomlString(#"/tmp/a "quoted" dir"#) == #""/tmp/a \"quoted\" dir""#)
        #expect(tomlString(#"C:\path\to"#) == #""C:\\path\\to""#)
        #expect(tomlString("line\nbreak\ttab\u{7F}\u{1}") == #""line\nbreak\ttab\u007F\u0001""#)
        #expect(tomlString("caf\u{E9} \u{1F600}") == "\"caf\u{E9} \u{1F600}\"")
    }

    @Test func rendersServerCommand() {
        let config = renderCodexConfig(command: [
            "/Users/me/My Apps/\"Quoted\" Server/server", "--root", "/tmp/with space", #"back\slash"#,
        ])
        #expect(config.contains("[mcp_servers.ergon]\n"))
        #expect(config.contains(#"command = "/Users/me/My Apps/\"Quoted\" Server/server""# + "\n"))
        #expect(config.contains(#"args = ["--root", "/tmp/with space", "back\\slash"]"# + "\n"))
        #expect(config.contains(#"env_vars = ["HOME", "CFFIXED_USER_HOME", "TMPDIR", "ERGON_RECEIPTS_DIR", "ERGON_LOCAL"]"#))
    }

    @Test func isolatesTheModelAndHost() {
        let config = renderCodexConfig(command: ["/bin/server"])
        for line in [
            #"model_providers.offline.base_url = "http://127.0.0.1:1/v1""#, #"chatgpt_base_url = "http://127.0.0.1:1""#,
            "check_for_update_on_startup = false", "analytics.enabled = false", "features.shell_tool = false",
            "features.plugins = false", "features.apps = false", "features.hooks = false",
            "features.mcp_lazy_stdio_startup = false", "args = []",
        ] {
            #expect(config.contains(line + "\n"), "missing \(line)")
        }
    }

    /// Parses the rendered file with Python's TOML reader when one is available (3.11+),
    /// so escaping is checked by a real parser, not only by string comparison.
    @Test func roundTripsThroughATOMLParser() throws {
        let command = ["/Users/me/My Apps/\"Q\" \\ Server/server", "a b", "tab\there", "\u{E9}"]
        let python = ["/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"]
        let script = "import sys,json\ntry:\n import tomllib\nexcept ImportError:\n print('skip'); sys.exit(0)\n"
            + "c=tomllib.loads(sys.stdin.read())['mcp_servers']['ergon']\nprint(json.dumps([c['command']]+c['args']))"
        for path in python where FileManager.default.isExecutableFile(atPath: path) {
            let process = Process()
            process.executableURL = URL(filePath: path)
            process.arguments = ["-I", "-c", script]
            let input = Pipe()
            let output = Pipe()
            process.standardInput = input
            process.standardOutput = output
            try process.run()
            try input.fileHandleForWriting.write(contentsOf: Data(renderCodexConfig(command: command).utf8))
            try input.fileHandleForWriting.close()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if text == "skip" { continue }
            #expect(try JSONDecoder().decode([String].self, from: Data(text.utf8)) == command)
            return
        }
    }
}
