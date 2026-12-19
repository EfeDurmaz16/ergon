import Ergon
import ErgonTools
import Testing

struct ToolkitMetadataTests {
    @available(macOS 26.0, iOS 26.1, *)
    @Test func discoveryDescribesPotentialAccessWithoutClaimingAuthorization() throws {
        let catalog = try ErgonToolkit.capabilityCatalog()
        let entries = catalog.capabilities
        #expect(entries.allSatisfy { $0.availability == .unknown })
        #expect(entries.filter { $0.permissions.isEmpty }.allSatisfy { $0.name == "batteryStatus" })
        #expect(catalog["queryCalendar"]?.permissions == ["calendar.fullAccess"])
        #expect(catalog["createReminder"]?.permissions == ["reminders.fullAccess"])
        #expect(catalog["findContact"]?.permissions == ["contacts"])
        #expect(catalog["writeNote"]?.permissions == ["documents.ergonNotes"])
        #expect(catalog["writeNote"]?.effect == .reversible)
        #expect(catalog["deleteNote"]?.effect == .approval)
        #expect(catalog["searchRepositories"]?.permissions == ["network"])
        #expect(catalog["listIssues"]?.effect == .read)

        #if canImport(AlarmKit)
            #expect(catalog["createTimer"]?.permissions == ["alarms"])
            #expect(catalog["cancelAlarm"]?.effect == .approval)
        #else
            #expect(!entries.contains { $0.domain == "alarms" })
        #endif
        #if canImport(UIKit)
            #expect(catalog["readClipboard"]?.permissions == ["clipboard.read"])
            #expect(catalog["copyToClipboard"]?.permissions == ["clipboard.write"])
            #expect(catalog["copyToClipboard"]?.effect == .approval)
        #else
            #expect(!entries.contains { $0.domain == "device" })
        #endif
    }

    @available(macOS 26.0, iOS 26.1, *)
    @Test func locationFallbacksAreVisibleButGeocodingOnlyNeedsNetwork() throws {
        let catalog = try ErgonToolkit.capabilityCatalog()
        for name in ["getWeather", "currentLocation", "searchPlaces", "travelETA"] {
            #expect(catalog[name]?.permissions == ["location.whenInUse", "network"])
        }
        for name in ["geocodeAddress", "reverseGeocode"] {
            #expect(catalog[name]?.permissions == ["network"])
        }
    }
}
