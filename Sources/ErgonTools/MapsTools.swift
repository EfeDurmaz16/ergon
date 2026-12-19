import Ergon
import FoundationModels
import MapKit
import CoreLocation

// Cross-platform: MapKit/CoreLocation compile on macOS too, so this file is
// not wrapped in #if os(iOS). MKLocalSearch, MKDirections, and the geocoding
// requests all need network access and can fail offline; every tool here
// returns a described string on failure instead of throwing, per ReadTool
// contract (a throw aborts the whole generation).

/// One-line "name - address" summary for a map item.
///
/// Reads `address` and `location`, not the deprecated `placemark`. On iOS 26
/// the placemark of an item returned by the modern search and geocoding APIs
/// does not carry a usable coordinate, which is not a cosmetic problem: a
/// drive to a hotel forty kilometres away was reported as 0.5 km because the
/// destination coordinate read back as roughly the search region's centre.
@available(macOS 26.0, iOS 26.1, *)
private func describe(_ item: MKMapItem) -> String {
    let name = item.name ?? "Unknown place"
    let address = item.address?.fullAddress ?? item.address?.shortAddress ?? "no address"
    return "\(name) - \(address)"
}

@available(macOS 26.0, iOS 26.1, *)
private func coordinate(of item: MKMapItem) -> CLLocationCoordinate2D {
    item.location.coordinate
}

@available(macOS 26.0, iOS 26.1, *)
private func transportType(for mode: String) -> MKDirectionsTransportType {
    switch mode {
    case "walking": return .walking
    case "transit": return .transit
    default: return .automobile
    }
}

/// Either a fix, or the sentence to tell the user why there isn't one. Tools
/// surface the reason as normal output; a throw would abort the generation.
@available(macOS 26.0, iOS 26.1, *)
enum LocationFix {
    case at(CLLocation)
    case unavailable(String)
}

/// One-shot current location. Since iOS 18, iterating a modern Core Location
/// async sequence implicitly holds a `CLServiceSession` representing a
/// when-in-use goal, so simply iterating `liveUpdates` both raises the
/// authorization prompt and delivers the fix: no delegate, no explicit
/// `requestWhenInUseAuthorization` (WWDC24 "What's new in location
/// authorization"). The host must still ship NSLocationWhenInUseUsageDescription.
@available(macOS 26.0, iOS 26.1, *)
enum CurrentLocation {
    /// The sequence yields diagnostic updates while the user decides on the
    /// prompt and can stall indefinitely if they never answer, so the fix is
    /// raced against a deadline: a tool call must not hang a generation.
    static func fix(timeout: Duration = .seconds(10),
                    updates: @escaping @Sendable () async -> LocationFix = firstFix) async -> LocationFix {
        await withTaskGroup(of: LocationFix.self) { group in
            group.addTask { await updates() }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return .unavailable("Timed out waiting for a location fix.")
            }
            let winner = await group.next() ?? .unavailable("Could not start location updates.")
            group.cancelAll()
            return winner
        }
    }

    private static func firstFix() async -> LocationFix {
        do {
            for try await update in CLLocationUpdate.liveUpdates() {
                if let location = update.location { return .at(location) }
                if update.authorizationDenied || update.authorizationDeniedGlobally {
                    return .unavailable("Location access is off. Turn it on in Settings for nearby results.")
                }
            }
            return .unavailable("Location updates ended before a fix arrived.")
        } catch {
            return .unavailable("Could not get the current location: \(error.localizedDescription)")
        }
    }
}

/// Reports where the user is right now. Read-only.
@available(macOS 26.0, iOS 26.1, *)
public struct CurrentLocationTool: ReadTool {
    @Generable
    public struct Arguments {}

    public let name = "currentLocation"
    public let description = "Get the user's current location: city, address, and coordinates. Call this for anything about 'here', 'near me', 'nearby', or 'where am I'."

    public init() {}

    public func call(arguments: Arguments) async throws -> String {
        switch await CurrentLocation.fix() {
        case .unavailable(let message):
            return message
        case .at(let location):
            let coordinate = location.coordinate
            let position = "\(coordinate.latitude), \(coordinate.longitude)"
            guard let request = MKReverseGeocodingRequest(location: location),
                  let item = try? await request.mapItems.first else {
                return "You are at \(position)."
            }
            return "You are at \(describe(item)), coordinates \(position)."
        }
    }
}

/// Searches nearby places by name or category. Read-only.
@available(macOS 26.0, iOS 26.1, *)
public struct SearchPlacesTool: ReadTool {
    @Generable
    public struct Arguments {
        @Guide(description: "Natural language search query, like 'coffee shops' or 'Eiffel Tower'")
        public var query: String
        @Guide(description: "Optional latitude to bias the search near")
        public var nearLatitude: Double?
        @Guide(description: "Optional longitude to bias the search near")
        public var nearLongitude: Double?
    }

    public let name = "searchPlaces"
    public let description = "Search for places matching a query, optionally biased near a coordinate."

    public init() {}

    public func call(arguments: Arguments) async throws -> String {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = arguments.query
        // An unbiased MKLocalSearch matches anywhere on earth, so "coffee
        // shops" without a region returns a cafe a thousand km away. Fall back
        // to the user's own position rather than trusting the model to chain
        // a location lookup first.
        var center: CLLocationCoordinate2D?
        if let lat = arguments.nearLatitude, let lon = arguments.nearLongitude {
            center = CLLocationCoordinate2D(latitude: lat, longitude: lon)
        } else if case .at(let location) = await CurrentLocation.fix() {
            center = location.coordinate
        }
        if let center {
            request.region = MKCoordinateRegion(center: center,
                                                latitudinalMeters: 10_000,
                                                longitudinalMeters: 10_000)
        }
        do {
            let response = try await MKLocalSearch(request: request).start()
            guard !response.mapItems.isEmpty else {
                return "No places found for '\(arguments.query)'."
            }
            let origin = center.map { CLLocation(latitude: $0.latitude, longitude: $0.longitude) }
            let lines = response.mapItems.prefix(5).map { item -> String in
                guard let origin else { return describe(item) }
                let there = item.location
                return describe(item) + String(format: " (%.1f km away)", origin.distance(from: there) / 1000)
            }
            return "Places matching '\(arguments.query)':\n" + lines.joined(separator: "\n")
        } catch {
            return "Could not search places: \(error.localizedDescription)"
        }
    }
}

/// Turns an address into a coordinate. Read-only.
@available(macOS 26.0, iOS 26.1, *)
public struct GeocodeAddressTool: ReadTool {
    @Generable
    public struct Arguments {
        @Guide(description: "Address or place name to geocode, like '1 Infinite Loop, Cupertino'")
        public var address: String
    }

    public let name = "geocodeAddress"
    public let description = "Look up the coordinate and formatted address for a given address or place name."

    public init() {}

    public func call(arguments: Arguments) async throws -> String {
        guard let request = MKGeocodingRequest(addressString: arguments.address) else {
            return "Could not build a geocoding request for '\(arguments.address)'."
        }
        do {
            guard let item = try await request.mapItems.first else {
                return "No location found for '\(arguments.address)'."
            }
            let coordinate = coordinate(of: item)
            return "\(describe(item)) at \(coordinate.latitude), \(coordinate.longitude)"
        } catch {
            return "Could not geocode '\(arguments.address)': \(error.localizedDescription)"
        }
    }
}

/// Turns a coordinate into an address. Read-only.
@available(macOS 26.0, iOS 26.1, *)
public struct ReverseGeocodeTool: ReadTool {
    @Generable
    public struct Arguments {
        @Guide(description: "Latitude of the point to reverse geocode")
        public var latitude: Double
        @Guide(description: "Longitude of the point to reverse geocode")
        public var longitude: Double
    }

    public let name = "reverseGeocode"
    public let description = "Look up the address at a given latitude and longitude."

    public init() {}

    public func call(arguments: Arguments) async throws -> String {
        let location = CLLocation(latitude: arguments.latitude, longitude: arguments.longitude)
        guard let request = MKReverseGeocodingRequest(location: location) else {
            return "Could not build a reverse geocoding request for that coordinate."
        }
        do {
            guard let item = try await request.mapItems.first else {
                return "No address found for \(arguments.latitude), \(arguments.longitude)."
            }
            return describe(item)
        } catch {
            return "Could not reverse geocode that coordinate: \(error.localizedDescription)"
        }
    }
}

/// Estimates travel time and distance between two points. Read-only.
@available(macOS 26.0, iOS 26.1, *)
public struct TravelETATool: ReadTool {
    @Generable
    public struct Arguments {
        @Guide(description: "Destination as a place name or address, like 'Bursa city center' or 'Ataturk Airport'. Prefer this over coordinates.")
        public var toPlace: String?
        @Guide(description: "Starting place name or address. Omit to start from the user's current location.")
        public var fromPlace: String?
        @Guide(description: "Starting latitude, only if you were given one. Omit to start from the user's current location.")
        public var fromLatitude: Double?
        @Guide(description: "Starting longitude, only if you were given one. Omit to start from the user's current location.")
        public var fromLongitude: Double?
        @Guide(description: "Destination latitude, only if you were given one. Prefer toPlace.")
        public var toLatitude: Double?
        @Guide(description: "Destination longitude, only if you were given one. Prefer toPlace.")
        public var toLongitude: Double?
        @Guide(description: "Travel mode", .anyOf(["driving", "walking", "transit"]))
        public var mode: String
    }

    public let name = "travelETA"
    public let description = "Estimate travel time and distance to a place for a given travel mode. Name the destination; it is looked up for you. Leave the start empty to travel from where the user is."

    public init() {}

    /// Looks a place name up rather than trusting a coordinate the model
    /// invented. Guessed destination coordinates are not a small error: they
    /// silently turn a 40 km drive into a 330 km one, and the answer still
    /// looks authoritative.
    ///
    /// Biased to a region for the same reason nearby search is: an unbiased
    /// lookup for "Bursa city center" matches the best "city center" anywhere
    /// on earth. Falls back to plain geocoding for full addresses and for
    /// destinations genuinely far from the bias point.
    private func resolve(_ place: String, near center: CLLocationCoordinate2D?) async -> MKMapItem? {
        let search = MKLocalSearch.Request()
        search.naturalLanguageQuery = place
        if let center {
            search.region = MKCoordinateRegion(center: center,
                                               latitudinalMeters: 200_000,
                                               longitudinalMeters: 200_000)
        }
        if let item = try? await MKLocalSearch(request: search).start().mapItems.first {
            return item
        }
        guard let geocode = MKGeocodingRequest(addressString: place) else { return nil }
        return try? await geocode.mapItems.first
    }

    public func call(arguments: Arguments) async throws -> String {
        let from: CLLocationCoordinate2D
        if let lat = arguments.fromLatitude, let lon = arguments.fromLongitude {
            from = CLLocationCoordinate2D(latitude: lat, longitude: lon)
        } else if let place = arguments.fromPlace, !place.isEmpty {
            guard let resolved = await resolve(place, near: nil) else {
                return "Could not find a place called '\(place)'."
            }
            from = coordinate(of: resolved)
        } else {
            switch await CurrentLocation.fix() {
            case .unavailable(let message): return message
            case .at(let location): from = location.coordinate
            }
        }

        let to: CLLocationCoordinate2D
        // Named so the user can see where it decided to go. A silently wrong
        // destination is the failure mode worth surfacing here.
        var destinationName = ""
        if let place = arguments.toPlace, !place.isEmpty {
            guard let resolved = await resolve(place, near: from) else {
                return "Could not find a place called '\(place)'."
            }
            to = coordinate(of: resolved)
            destinationName = " to \(describe(resolved))"
        } else if let lat = arguments.toLatitude, let lon = arguments.toLongitude {
            to = CLLocationCoordinate2D(latitude: lat, longitude: lon)
        } else {
            return "Name the destination to estimate travel time to it."
        }

        let source = MKMapItem(location: CLLocation(latitude: from.latitude, longitude: from.longitude),
                               address: nil)
        let destination = MKMapItem(location: CLLocation(latitude: to.latitude, longitude: to.longitude),
                                    address: nil)

        let request = MKDirections.Request()
        request.source = source
        request.destination = destination
        request.transportType = transportType(for: arguments.mode)

        do {
            let eta = try await MKDirections(request: request).calculateETA()
            let minutes = Int((eta.expectedTravelTime / 60).rounded())
            let km = eta.distance / 1000
            // Both forms, already converted: asked for one, the model does the
            // arithmetic itself and gets it wrong, reporting "240 minutes (or
            // 4 hours and 32 minutes)" in a single sentence.
            let spelled = minutes >= 60
                ? "\(minutes / 60) h \(minutes % 60) min (\(minutes) minutes)"
                : "\(minutes) minutes"
            return "About \(spelled), \(String(format: "%.1f", km)) km by \(arguments.mode)\(destinationName)."
        } catch {
            return "Could not estimate travel time: \(error.localizedDescription)"
        }
    }
}
