import Foundation
import Testing
@testable import GuardDogKit

/// The offline location database.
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

    @Test("geo reads DB-IP's city list for its countries, and its country list too: catches a quoted name with a comma shifting the columns")
    func dbipLists() throws {
        let cities = """
            0.0.0.0,0.255.255.255,ZZ,ZZ,,,0,0
            1.0.0.0,1.0.0.255,OC,AU,Queensland,"South Brisbane",-27.4767,153.017
            1.0.1.0,1.0.1.255,OC,AU,"New South Wales",Sydney,-33.8688,151.209
            1.0.2.0,1.0.3.255,AS,JP,Saitama,"Misato, Saitama",35.8437,139.883
            1.0.4.0,1.0.4.255,ZZ,ZZ,,,0,0
            1.0.5.0,1.0.5.255,EU,CH,Zurich,Zürich,47.3769,8.5417
            2001:db8::,2001:db8:ffff:ffff:ffff:ffff:ffff:ffff,EU,DE,Hesse,"Frankfurt am Main",50.1109,8.6821
            """
        var builder = GeoDatabaseBuilder()
        #expect(builder.addDBIP(Data(cities.utf8)) == 7)
        let geo = try GeoDatabase(data: builder.build())
        #expect(geo.lookup("1.0.0.1") == GeoInfo(country: "AU") && geo.lookup("1.0.1.200") == GeoInfo(country: "AU"))
        #expect(geo.lookup("1.0.3.255").country == "JP")
        #expect(geo.lookup("1.0.4.1").isEmpty, "ZZ is no country")
        #expect(geo.lookup("1.0.5.1").country == "CH")
        #expect(geo.lookup("2001:db8:1::1").country == "DE")
        // AU's two rows make one range: AU, JP, nothing, CH, nothing; then DE, nothing.
        #expect(geo.rangeCount == 7)

        let countries = "1.0.0.0,1.0.0.255,AU\n\"1.0.1.0\",\"1.0.1.255\",\"JP\"\n"
        var countryBuilder = GeoDatabaseBuilder()
        #expect(countryBuilder.addDBIP(Data(countries.utf8)) == 2)
        let fromCountries = try GeoDatabase(data: countryBuilder.build())
        #expect(fromCountries.lookup("1.0.0.1").country == "AU" && fromCountries.lookup("1.0.1.1").country == "JP")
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
}
