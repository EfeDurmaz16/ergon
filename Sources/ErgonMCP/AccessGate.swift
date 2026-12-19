import Foundation

extension MCPServer {
    /// Why a call must not run under the user's current settings, or nil when it may.
    ///
    /// The text is for the person using the client: it says where the switch is, so they can
    /// turn it back on themselves. It never depends on the arguments.
    func accessRefusal(_ tool: String, _ access: AccessSettings) -> String? {
        if !access.enabled {
            return "AI access is turned off in \(appName). Turn it on in \(appName)'s settings to use its tools."
        }
        if !access.allows(tool) {
            return "\(tool) is turned off in \(appName)'s settings."
        }
        return nil
    }
}
