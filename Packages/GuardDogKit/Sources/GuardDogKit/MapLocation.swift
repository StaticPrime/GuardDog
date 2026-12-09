import Foundation

/// Where the map puts a host: the place the location database gives for its address (a town or city, or a part of
/// one), or the middle of its country when that's all that's known. Hosts at the same location share a marker.
public struct MapLocation: Hashable, Sendable {
    /// Identifies the location: its coordinates to the database's four decimals (about 10 m), or "country:FR" for a
    /// country's middle.
    public var key: String
    public var latitude: Double
    public var longitude: Double
    /// The ISO 3166 code of the country, when it's known.
    public var country: String?
    /// The town or city; nil when only the country is known.
    public var place: GeoPlace?

    public init(key: String, latitude: Double, longitude: Double, country: String?, place: GeoPlace?) {
        self.key = key
        self.latitude = latitude
        self.longitude = longitude
        self.country = country
        self.place = place
    }

    /// The location for what's known about an address; nil when neither a place nor a country with a known middle is.
    public init?(_ geo: GeoInfo?) {
        guard let geo else { return nil }
        if let place = geo.place {
            self.init(key: Self.key(latitude: place.latitude, longitude: place.longitude), latitude: place.latitude,
                      longitude: place.longitude, country: geo.country, place: place)
        } else if let country = geo.country, let center = CountryCenters.center(country) {
            self.init(key: "country:" + country.uppercased(), latitude: center.latitude, longitude: center.longitude,
                      country: country.uppercased(), place: nil)
        } else {
            return nil
        }
    }

    /// Whether only the country is known, so the marker stands for all of it.
    public var isCountryOnly: Bool { place == nil }

    /// "Frankfurt am Main, Hesse" or, for a country only, its name.
    public var title: String {
        place?.title ?? country.map { Countries.name($0) } ?? "Unknown place"
    }

    static func key(latitude: Double, longitude: Double) -> String {
        String(format: "%.4f,%.4f", latitude, longitude)
    }
}

extension HostSummary {
    /// Where the map puts the host; nil when its address isn't on the internet or isn't in the location database.
    public var mapLocation: MapLocation? { MapLocation(geo) }
}
