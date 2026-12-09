import Foundation
import GuardDogKit

/// Where addresses are, from the location database shipped inside GuardDog (nothing is looked up online), and the
/// world map. With the sample traffic, the sample's made-up places.
@MainActor
final class GeoLookup {
    let database: GeoDatabase?
    let map: WorldMap?
    private let overrides: [String: GeoInfo]
    private var cache: [String: GeoInfo] = [:]

    init(database: GeoDatabase?, map: WorldMap?, overrides: [String: GeoInfo] = [:]) {
        self.database = database
        self.map = map
        self.overrides = overrides
    }

    /// The database and map in the app's bundle.
    static func bundled(sample: Bool) -> GeoLookup {
        GeoLookup(database: GeoDatabase.bundled(), map: WorldMap.bundled(), overrides: sample ? SampleTraffic.geo : [:])
    }

    var hasDatabase: Bool { database != nil || !overrides.isEmpty }

    func lookup(_ address: String) -> GeoInfo {
        if let known = cache[address] { return known }
        let info = overrides[address] ?? database?.lookup(address) ?? GeoInfo()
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

    /// Where the map's lines start: a place chosen on the map, else the middle of the country set in macOS's Language &
    /// Region settings.
    func home(chosen: [Double]?) -> (longitude: Double, latitude: Double)? {
        if let chosen, chosen.count == 2 { return (chosen[0], chosen[1]) }
        guard let region = Locale.current.region?.identifier, let country = map?.country(region), country.label.count == 2 else { return nil }
        return (country.label[0], country.label[1])
    }
}
