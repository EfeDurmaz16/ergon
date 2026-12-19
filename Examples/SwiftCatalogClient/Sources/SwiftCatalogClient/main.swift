// Lists the Mac apps this client may use through Ergon, then calls one tool.
//
//   swift run SwiftCatalogClient                                  # list
//   swift run SwiftCatalogClient timesheet__hoursLogged '{"project":"Acme"}'
//
// Needs `ergon` on PATH (or ERGON_BIN) and apps allowed with `ergon catalog allow`.
import ErgonClient
import Foundation

let environment = ProcessInfo.processInfo.environment
let ergon = try await ErgonCatalogClient.connect(
    command: environment["ERGON_BIN"].map { URL(filePath: $0) }, clientName: "swift-catalog-client")

for app in try await ergon.apps() {
    print("\(app.name) (\(app.running ? "open" : "closed")): \(app.tools) tools, writes when closed: \(app.writesWhenClosed)")
}
for tool in try await ergon.tools() {
    print("  \(tool.name)  \(tool.effect)")
}

let arguments = CommandLine.arguments.dropFirst()
if let tool = arguments.first {
    let input = try JSONDecoder().decode([String: JSONValue].self, from: Data((arguments.dropFirst().first ?? "{}").utf8))
    do {
        let result = try await ergon.call(tool, arguments: input, idempotencyKey: UUID().uuidString)
        print(result.text)
    } catch ErgonClientError.refused(let code, let message, _) {
        print("Refused (\(code.rawValue)): \(message)")
    }
}
await ergon.close()
