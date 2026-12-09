import Foundation

/// Where this Mac's public address puts it, as the location databases have it: its town or city with the point they
/// give, or only its country and the country's middle. Kept without the address.
public struct PublicPlace: Codable, Hashable, Sendable {
    public var latitude: Double
    public var longitude: Double
    /// The town or city; nil when only the country is known.
    public var city: String?
    /// The state, province or region, when the database has one.
    public var region: String?
    /// The ISO 3166 code of the country, when it's known.
    public var country: String?

    public init(latitude: Double, longitude: Double, city: String? = nil, region: String? = nil, country: String? = nil) {
        self.latitude = latitude
        self.longitude = longitude
        self.city = city
        self.region = region
        self.country = country
    }

    /// The place for what the databases say about an address, as the map would put a server there: nil when they place
    /// it nowhere (no town, and no country with a known middle).
    public init?(_ geo: GeoInfo) {
        guard let location = MapLocation(geo) else { return nil }
        self.init(latitude: location.latitude, longitude: location.longitude, city: location.place?.city,
                  region: location.place?.region, country: location.country)
    }

    /// Whether only the country is known, so the place is its middle.
    public var isCountryOnly: Bool { city == nil }

    /// "Zurich, Switzerland", or the country alone when the town isn't known.
    public var title: String {
        let countryName = country.map { Countries.name($0) }
        return [city, countryName].compactMap { $0 }.joined(separator: ", ").nonEmpty ?? "Unknown place"
    }
}

/// Where the map's lines start, and what put them there.
public struct MapHome: Hashable, Sendable {
    /// What decided where this Mac is, from the first that counts to the last.
    public enum Source: Hashable, Sendable {
        /// Where Location Services says the Mac is (Settings ▸ Monitor ▸ Use Location Services), once it has said.
        case locationServices
        /// A place chosen on the map, or a country chosen in Settings.
        case chosen
        /// Where this Mac's public address puts it: its town or city, else its country's middle.
        case publicAddress
        /// The middle of the country set in macOS's Language & Region settings.
        case region
    }

    public var longitude: Double
    public var latitude: Double
    public var source: Source

    public init(longitude: Double, latitude: Double, source: Source) {
        self.longitude = longitude
        self.latitude = latitude
        self.source = source
    }

    /// Where the lines start: where Location Services says the Mac is (nil while it's off or hasn't said), else the
    /// place chosen (`[longitude, latitude]`), else where the public address puts the Mac, else the middle of the
    /// region's country. Nil when none of them is known.
    public static func resolve(locationServices: CoarseLocation?, chosen: [Double]?, publicPlace: PublicPlace?,
                               region: String?) -> MapHome? {
        if let place = locationServices { return MapHome(longitude: place.longitude, latitude: place.latitude, source: .locationServices) }
        if let chosen, chosen.count == 2, chosen.allSatisfy(\.isFinite) {
            return MapHome(longitude: chosen[0], latitude: chosen[1], source: .chosen)
        }
        if let place = publicPlace { return MapHome(longitude: place.longitude, latitude: place.latitude, source: .publicAddress) }
        guard let region, let center = CountryCenters.center(region) else { return nil }
        return MapHome(longitude: center.longitude, latitude: center.latitude, source: .region)
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
