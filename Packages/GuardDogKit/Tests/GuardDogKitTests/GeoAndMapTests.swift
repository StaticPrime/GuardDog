import Foundation
import Testing
@testable import GuardDogKit

/// The offline location database and world map.
struct GeoAndMapTests {
    static func database() throws -> GeoDatabase {
        var builder = GeoDatabaseBuilder()
        builder.addCountry(from: "1.0.0.0", to: "1.0.0.255", country: "AU")
        builder.addCountry(from: "1.0.1.0", to: "1.0.3.255", country: "CN")
        builder.addCountry(from: "192.0.2.0", to: "192.0.2.255", country: "ZZ")
        builder.addCountry(from: "203.0.113.0", to: "203.0.113.127", country: "FR")
        builder.addCountry(from: "203.0.113.128", to: "203.0.113.255", country: "FR")
        builder.addCountry(from: "2001:db8::", to: "2001:db8:ffff:ffff:ffff:ffff:ffff:ffff", country: "DE")
        builder.addCountry(from: "2001:db8:1::", to: "2001:db8:1::ff", country: "NL")
        builder.addCountry(from: "255.255.255.0", to: "255.255.255.255", country: "US")
        builder.addNetwork(from: "1.0.0.0", to: "1.0.0.255", asn: 13335, organization: "EXAMPLE-NET - Example Networks")
        builder.addNetwork(from: "203.0.113.0", to: "203.0.113.255", asn: 64500, organization: "EXAMPLE-NET - Example Networks")
        builder.addNetwork(from: "2001:db8::", to: "2001:db8::ffff", asn: 64501, organization: "Documentation Hosting")
        builder.addNetwork(from: "1.0.1.0", to: "1.0.1.255", asn: 0, organization: "Not routed")
        return try GeoDatabase(data: builder.build(date: Date(timeIntervalSince1970: 1_700_000_000)))
    }

    @Test("addresses are found in their ranges, with the edges and the gaps between")
    func lookups() throws {
        let geo = try Self.database()
        #expect(geo.built == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(geo.lookup("1.0.0.0") == GeoInfo(country: "AU", asn: 13335, organization: "EXAMPLE-NET - Example Networks"))
        #expect(geo.lookup("1.0.0.255").country == "AU")
        #expect(geo.lookup("1.0.3.255") == GeoInfo(country: "CN"))
        #expect(geo.lookup("1.0.4.0").isEmpty)
        #expect(geo.lookup("0.255.255.255").isEmpty)
        #expect(geo.lookup("203.0.113.200") == GeoInfo(country: "FR", asn: 64500, organization: "EXAMPLE-NET - Example Networks"))
        #expect(geo.lookup("255.255.255.255").isEmpty, "a broadcast address is never looked up")
        #expect(geo.lookup("not an address").isEmpty)
    }

    @Test("IPv6 ranges are kept by their first 64 bits; a narrower one inside a wider one is covered already")
    func ipv6() throws {
        let geo = try Self.database()
        #expect(geo.lookup("2001:db8::1") == GeoInfo(country: "DE", asn: 64501, organization: "Documentation Hosting"))
        #expect(geo.lookup("2001:db8:1::5").country == "DE")
        #expect(geo.lookup("2001:db9::1").isEmpty)
    }

    @Test("a damaged or foreign file is refused")
    func damaged() throws {
        #expect(throws: (any Error).self) { try GeoDatabase(data: Data("not a database".utf8)) }
        var data = try GeoDatabaseBuilderBox.built()
        data.removeLast(100)
        #expect(throws: (any Error).self) { try GeoDatabase(data: data) }
    }

    enum GeoDatabaseBuilderBox {
        static func built() throws -> Data {
            var builder = GeoDatabaseBuilder()
            for index in 0..<50 { builder.addCountry(from: "10.\(index).0.0", to: "10.\(index).255.255", country: index % 2 == 0 ? "FR" : "DE") }
            return builder.build()
        }
    }

    @Test("flags and country names")
    func countries() {
        #expect(Countries.flag("fr") == "🇫🇷")
        #expect(Countries.flag("") == "" && Countries.flag("F1") == "")
        #expect(Countries.name("FR", locale: Locale(identifier: "en_US")) == "France")
    }

    @Test("the Equal Earth projection: the world's edges, and back again")
    func projection() throws {
        #expect(abs(EqualEarth.halfWidth - 2.7066) < 0.001)
        #expect(abs(EqualEarth.halfHeight - 1.3173) < 0.001)
        let centre = EqualEarth.unit(longitude: 0, latitude: 0)
        #expect(abs(centre.x - 0.5) < 1e-9 && abs(centre.y - 0.5) < 1e-9)
        let north = EqualEarth.unit(longitude: 0, latitude: 90)
        #expect(abs(north.y) < 1e-9)
        for (longitude, latitude) in [(2.35, 48.86), (-74.0, 40.7), (151.2, -33.9), (-179.0, -80.0)] {
            let point = EqualEarth.unit(longitude: longitude, latitude: latitude)
            let back = try #require(EqualEarth.inverse(unitX: point.x, unitY: point.y))
            #expect(abs(back.longitude - longitude) < 1e-6 && abs(back.latitude - latitude) < 1e-6)
        }
        #expect(EqualEarth.inverse(unitX: 0.001, unitY: 0.001) == nil, "a corner is off the map")
    }

    static let naturalEarth = """
        {"type":"FeatureCollection","features":[
         {"type":"Feature","properties":{"ISO_A2_EH":"FR","NAME":"France","LABEL_X":2.55,"LABEL_Y":46.7},
          "geometry":{"type":"MultiPolygon","coordinates":[[[[-1.0,43.0],[7.0,43.0],[7.0,50.0],[-1.0,50.0],[-1.0,43.0]]],
            [[[8.5,41.4],[9.5,41.4],[9.5,43.0],[8.5,43.0],[8.5,41.4]]]]}},
         {"type":"Feature","properties":{"ISO_A2_EH":"-99","NAME":"Nowhere","LABEL_X":0,"LABEL_Y":0},
          "geometry":{"type":"Polygon","coordinates":[[[0,0],[1,0],[1,1],[0,0]]]}},
         {"type":"Feature","properties":{"ISO_A2_EH":"AU","NAME":"Australia","LABEL_X":134.04,"LABEL_Y":-24.13},
          "geometry":{"type":"Polygon","coordinates":[[[113.0,-39.0],[154.0,-39.0],[154.0,-11.0],[113.0,-11.0],[113.0,-39.0]]]}}
        ]}
        """

    @Test("Natural Earth's countries become the map; a click finds the country under it")
    func worldMap() throws {
        let map = try WorldMap.fromNaturalEarth(Data(Self.naturalEarth.utf8))
        #expect(map.countries.map(\.code) == ["AU", "FR"])
        let france = try #require(map.country("FR"))
        #expect(france.rings.count == 2 && france.label == [2.55, 46.7])
        #expect(france.contains(longitude: 2.35, latitude: 48.86))
        #expect(france.contains(longitude: 9.0, latitude: 42.0), "Corsica, its second outline")
        #expect(!france.contains(longitude: 12.0, latitude: 48.0))
        let paris = EqualEarth.unit(longitude: 2.35, latitude: 48.86)
        #expect(map.country(atUnitX: paris.x, y: paris.y)?.code == "FR")
        let sydney = EqualEarth.unit(longitude: 151.2, latitude: -33.9)
        #expect(map.country(atUnitX: sydney.x, y: sydney.y)?.code == "AU")
        #expect(map.country(atUnitX: 0.5, y: 0.5) == nil)
        // It round-trips as GuardDog ships it.
        let decoded = try WorldMap(data: JSONEncoder().encode(map))
        #expect(decoded.countries.count == 2 && decoded.country("AU")?.rings.first?.count == 10)
    }

    @Test("small countries the coarse map leaves out come from a detailed one: catches Singapore drawing no line")
    func filledIn() throws {
        let coarse = try WorldMap.fromNaturalEarth(Data(Self.naturalEarth.utf8))
        let singapore = WorldMap.Country(code: "SG", name: "Singapore", label: [103.8, 1.35], rings: [[103.6, 1.2, 104.0, 1.2, 104.0, 1.5, 103.6, 1.5]])
        let detailedFrance = WorldMap.Country(code: "FR", name: "France", label: [0, 0], rings: [])
        let filled = coarse.filledIn(from: WorldMap(countries: [singapore, detailedFrance]))
        #expect(filled.countries.map(\.code) == ["AU", "FR", "SG"])
        #expect(filled.country("FR")?.label == [2.55, 46.7], "the coarse map's countries stay as they were")
        #expect(filled.country("SG")?.label == [103.8, 1.35])
    }
}
