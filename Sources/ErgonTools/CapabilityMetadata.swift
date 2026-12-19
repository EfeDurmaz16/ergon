import Ergon

@available(macOS 26.0, iOS 26.1, *)
extension ErgonToolkit {
    /// Describes the built-ins registered on this platform without invoking them.
    /// Permissions list potential resource access, including network use. Some
    /// calls only use location when the caller omits an explicit place or point.
    /// Availability stays unknown because discovery never checks live access.
    public static func capabilityCatalog() throws -> CapabilityCatalog {
        let sets = allToolsets()
        var metadata: [String: Capability.Metadata] = [:]
        for set in sets {
            for name in set.tools.map(\.name) + set.dynamicTools.map(\.name) {
                metadata[name] = .init(permissions: requirements(domain: set.name, tool: name))
            }
        }
        return try CapabilityCatalog(toolsets: sets, metadata: metadata)
    }

    private static func requirements(domain: String, tool: String) -> [String] {
        switch domain {
        case "calendar": ["calendar.fullAccess"]
        case "reminders": ["reminders.fullAccess"]
        case "contacts": ["contacts"]
        case "notes": ["documents.ergonNotes"]
        case "alarms": ["alarms"]
        case "github": ["network"]
        case "maps" where tool == "geocodeAddress" || tool == "reverseGeocode": ["network"]
        case "maps", "weather": ["location.whenInUse", "network"]
        case "device" where tool == "readClipboard": ["clipboard.read"]
        case "device" where tool == "copyToClipboard": ["clipboard.write"]
        default: []
        }
    }
}
