import Foundation
import GuardDogKit

/// Where addresses are, from the location database shipped inside GuardDog (nothing is looked up online). With the
/// sample traffic, the sample's made-up places.
@MainActor
final class GeoLookup {
    let database: GeoDatabase?
    /// The towns and cities addresses are in; nil when the build has none.
    let places: PlaceDatabase?
    private let overrides: [String: GeoInfo]
    private var cache: [String: GeoInfo] = [:]

    init(database: GeoDatabase?, places: PlaceDatabase? = nil, overrides: [String: GeoInfo] = [:]) {
        self.database = database
        self.places = places
        self.overrides = overrides
    }

    /// The databases in the app's bundle.
    static func bundled(sample: Bool) -> GeoLookup {
        GeoLookup(database: GeoDatabase.bundled(), places: PlaceDatabase.bundled(), overrides: sample ? SampleTraffic.geo : [:])
    }

    var hasDatabase: Bool { database != nil || places != nil || !overrides.isEmpty }

    func lookup(_ address: String) -> GeoInfo {
        if let known = cache[address] { return known }
        var info = overrides[address] ?? database?.lookup(address) ?? GeoInfo()
        // The town or city, unless the sample made the address up: its places stay as it made them.
        if overrides[address] == nil { info.place = places?.lookup(address) }
        if cache.count > 50_000 { cache.removeAll() }
        cache[address] = info
        return info
    }

    /// Fills in where each host is, by its first address on the internet.
    func annotate(_ hosts: [HostSummary]) -> [HostSummary] {
        hosts.map { host in
            var host = host
            if let address = host.internetAddress {
                let info = lookup(address)
                host.geo = info.isEmpty ? nil : info
            }
            return host
        }
    }

    /// Where the map's lines start: the place chosen (longitude, latitude), else the middle of the country set in macOS's
    /// Language & Region settings. Nil when neither is known.
    static func home(chosen: [Double]?, region: String? = Locale.current.region?.identifier) -> (longitude: Double, latitude: Double)? {
        if let chosen, chosen.count == 2 { return (chosen[0], chosen[1]) }
        guard let region, let center = CountryCenters.center(region) else { return nil }
        return (center.longitude, center.latitude)
    }
}
