import Testing

@testable import ErgonCore
@testable import ErgonMCP

/// `ToolFailure` keeps an app's error case from passing for a code the runtime owns. Its list
/// has to be the server's list.
@Test func everyServerCodeIsReservedForTheRuntime() {
    #expect(ToolFailure.reserved == Set(ToolErrorCode.allCases.map(\.rawValue)))
}
