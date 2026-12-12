import AppIntents
import Ergon
import Foundation

@main
struct Check {
    @MainActor
    static func main() async throws {
        // Both intents operate entirely on synthetic input and need no account or system access.
        let flag = try AppIntentAdapter.read(
            Boolean.self, name: "passBoolean", description: "Return a boolean.", argument: "value",
            authorize: { (_: Bool) in true }, bind: { $0.boolean = $1 })
        let uuid = try AppIntentAdapter.read(
            GenerateUUID.self, name: "makeUUID", description: "Generate a UUID.", authorize: { true })
        let actions = Toolset(name: "actions", description: "Local utilities", dynamicTools: [flag, uuid])
        let engine = try Ergon.localWorkflow(
            toolsets: [actions], allowing: [flag.name, uuid.name], receiptsURL: URL(filePath: CommandLine.arguments[1]))
        for value in [true, false] {
            let args = ToolArguments(["value": .bool(value)])
            let result = try await engine.invokeTool(named: flag.name, argumentsJSON: args.jsonString)
            precondition(result == String(value))
        }
        let identifier = try await engine.invokeTool(named: uuid.name, argumentsJSON: "{}")
        precondition(UUID(uuidString: identifier) != nil)
        let receipts = await engine.receipts()
        precondition(receipts.count == 3 && receipts.allSatisfy { $0.decision == .autoRead })
        print("Actions 2.10.0 passed both boolean values and generated a valid UUID through Ergon.")
    }
}
