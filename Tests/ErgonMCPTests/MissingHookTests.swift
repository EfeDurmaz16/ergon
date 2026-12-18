@testable import ErgonMCP
import Foundation
import Testing

struct MissingHookTests {
    @Test func aHookTheAppNeverWroteIsReportedForExposedToolsOnly() throws {
        let save = try DynamicTool(name: "save", description: "Write", arguments: [
            SchemaProperty(name: "text", description: "Value", schema: .string(oneOf: []))
        ], effect: .irreversible, run: { _ in "saved" })
            .checked { _ in }
            .hook(.check, "ErgonCheckSave", found: false)
            .hook(.preview, "ErgonPreviewSave", found: true)
            .limited(["text": InputLimits(maxLength: 5)])
        let other = DynamicTool(name: "other", description: "Read", arguments: [], effect: .read, run: { _ in "" })
            .hook(.preview, "ErgonPreviewOther", found: false)
        #expect(save.hooks.map(\.name) == ["ErgonCheckSave", "ErgonPreviewSave"])
        let missing = MCPServer.missingHooks([save, other], exposed: ["save"])
        #expect(missing.map(\.kind) == [.check])
        #expect(missing.first?.message.hasPrefix("save asks for ErgonCheckSave, but ErgonActions does not conform to it.") == true)
        #expect(MCPServer.missingHooks([other], exposed: ["other"]).map(\.kind) == [.preview])
    }
}
