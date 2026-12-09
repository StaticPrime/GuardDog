import Foundation
import Testing
@testable import GuardDogKit

/// This Mac's public address, learned from the Mac and its router: which addresses are public, which interfaces count,
/// which address is taken, what the router's answer means, the place kept, and where the map's lines start.
struct PublicAddressTests {
    private func address(_ text: String) -> IPAddress {
        IPAddress(text)!
    }

    private func isPublic(_ text: String) -> Bool {
        PublicAddress.isPublic(address(text))
    }

    @Test("IPv4: public addresses are told from private, shared, link-local, documentation and reserved ones: catches a carrier-grade NAT address placing the Mac")
    func ipv4Ranges() {
        for text in ["5.6.7.8", "81.2.69.160", "100.63.255.255", "100.128.0.0", "172.15.255.255", "172.32.0.0", "192.169.0.1",
                     "198.17.255.255", "198.20.0.0", "223.255.255.255", "1.0.0.1"] {
            #expect(isPublic(text), "\(text)")
        }
        for text in ["0.1.2.3", "10.1.2.3", "100.64.0.1", "100.127.255.255", "127.0.0.1", "169.254.1.1", "172.16.0.1", "172.31.255.255",
                     "192.0.0.8", "192.0.2.5", "192.88.99.1", "192.168.1.1", "198.18.0.1", "198.19.255.255", "198.51.100.40",
                     "203.0.113.9", "224.0.0.251", "239.255.255.250", "240.0.0.1", "255.255.255.255"] {
            #expect(!isPublic(text), "\(text)")
        }
    }

    @Test("IPv6: only global unicast that places a Mac is public: catches a link-local, unique local, Teredo or documentation address counting")
    func ipv6Ranges() {
        for text in ["2a02:1200::1", "2600:1700::5", "2001:200::1", "2001:470::1", "3fff:1000::1", "2c0f:f000::1"] {
            #expect(isPublic(text), "\(text)")
        }
        for text in ["::", "::1", "fe80::1", "fd12:3456::1", "fc00::1", "ff02::1", "2001:1ff::1", "2001:db8::1",
                     "2001:0:4136:e378:8000:63bf:3fff:fdd2", "2002:506:708::1", "3fff::1", "3fff:fff::1", "1fff::1", "4000::1",
                     "64:ff9b::506:708"] {
            #expect(!isPublic(text), "\(text)")
        }
    }

    @Test("a 6to4 address carries its router's IPv4 address, and nothing else does")
    func sixToFour() {
        #expect(PublicAddress.sixToFour(address("2002:506:708::1")) == address("5.6.7.8"))
        #expect(PublicAddress.sixToFour(address("2002:c0a8:101::1")) == address("192.168.1.1"))
        #expect(PublicAddress.sixToFour(address("2001:db8::1")) == nil)
        #expect(PublicAddress.sixToFour(address("5.6.7.8")) == nil)
    }

    @Test("only Ethernet and Wi-Fi are the Mac's own interfaces: catches a VPN, a tunnel or a bridge to virtual machines counting")
    func ownInterfaces() {
        for name in ["en0", "en7", "en12"] {
            #expect(PublicAddress.isOwnInterface(name), "\(name)")
        }
        for name in ["utun3", "ipsec0", "ppp0", "gif0", "stf0", "awdl0", "llw0", "anpi1", "ap1", "nan0", "bridge100", "bridge0", "lo0",
                     "vmenet0", "feth3", "en", "enx", "en0 ", "en١"] {
            #expect(!PublicAddress.isOwnInterface(name), "\(name)")
        }
    }

    @Test("behind a router with no IPv6, nothing on the Mac is public: catches a VPN's or a link-local address placing the Mac")
    func behindRouter() {
        let addresses = [PublicAddress.InterfaceAddress("lo0", "127.0.0.1"), PublicAddress.InterfaceAddress("en0", "fe80::879:e81e:4cb9:53c"),
                         PublicAddress.InterfaceAddress("en0", "192.168.2.50"), PublicAddress.InterfaceAddress("utun4", "2a0c:1::5"),
                         PublicAddress.InterfaceAddress("utun4", "5.6.7.8"), PublicAddress.InterfaceAddress("awdl0", "fe80::e46e:91ff:fece:f8ae"),
                         PublicAddress.InterfaceAddress("en0", "fd12:3456::9"), PublicAddress.InterfaceAddress("en5", "100.72.1.4")].compactMap { $0 }
        #expect(addresses.count == 8)
        #expect(PublicAddress.pick(from: addresses, primary: ["utun4", "en0"]) == nil)
    }

    @Test("a global IPv6 address comes first, the primary interface's first: catches a public IPv4 or another interface winning")
    func picksIPv6() {
        let addresses = [PublicAddress.InterfaceAddress("en0", "5.6.7.8"), PublicAddress.InterfaceAddress("en0", "fe80::1"),
                         PublicAddress.InterfaceAddress("en0", "2a02:1200:aa::5"), PublicAddress.InterfaceAddress("en0", "2a02:1200:aa::6"),
                         PublicAddress.InterfaceAddress("en7", "2a03:2::6"), PublicAddress.InterfaceAddress("bridge100", "2a04:3::7")].compactMap { $0 }
        #expect(PublicAddress.pick(from: addresses) == address("2a02:1200:aa::5"))
        #expect(PublicAddress.pick(from: addresses, primary: ["en7", "en0"]) == address("2a03:2::6"))
        #expect(PublicAddress.pick(from: addresses, primary: ["utun2", "en0"]) == address("2a02:1200:aa::5"))
    }

    @Test("with no global IPv6, a public IPv4 address on the Mac (no router between) places it; 6to4 gives its IPv4, Teredo nothing")
    func picksIPv4() {
        let direct = [PublicAddress.InterfaceAddress("en1", "10.0.0.5"), PublicAddress.InterfaceAddress("en0", "81.2.69.160"),
                      PublicAddress.InterfaceAddress("bridge100", "5.6.7.8")].compactMap { $0 }
        #expect(PublicAddress.pick(from: direct, primary: ["en1"]) == address("81.2.69.160"))
        let sixToFour = [PublicAddress.InterfaceAddress("en0", "192.168.1.20"), PublicAddress.InterfaceAddress("en0", "2002:5106:45a0::20")].compactMap { $0 }
        #expect(PublicAddress.pick(from: sixToFour) == address("81.6.69.160"))
        let teredo = [PublicAddress.InterfaceAddress("en0", "2001:0:4136:e378:8000:63bf:3fff:fdd2"),
                      PublicAddress.InterfaceAddress("en0", "192.168.1.20")].compactMap { $0 }
        #expect(PublicAddress.pick(from: teredo) == nil)
        #expect(PublicAddress.pick(from: []) == nil)
    }

    @Test("the router's answer is read in network order: catches a byte-swapped address, and a private or shared one taken as public")
    func routerAnswer() {
        #expect(PublicAddress.routerAnswer(networkOrder: UInt32(0x0506_0708).bigEndian) == .address(address("5.6.7.8")))
        #expect(PublicAddress.routerAnswer(networkOrder: UInt32(0x5102_45A0).bigEndian) == .address(address("81.2.69.160")))
        #expect(PublicAddress.routerAnswer(networkOrder: 0) == PublicAddress.RouterAnswer.none)
        #expect(PublicAddress.routerAnswer(networkOrder: UInt32(0xC0A8_0101).bigEndian) == .behindAnother)
        #expect(PublicAddress.routerAnswer(networkOrder: UInt32(0x6440_0102).bigEndian) == .behindAnother)
        #expect(PublicAddress.routerAnswer(networkOrder: UInt32(0x0A00_0001).bigEndian) == .behindAnother)
    }

    @Test("an address is made from its bytes: IPv4, IPv6, and IPv4 carried in IPv6, nothing from other counts")
    func fromBytes() {
        #expect(IPAddress(networkBytes: [5, 6, 7, 8]) == address("5.6.7.8"))
        #expect(IPAddress(networkBytes: [0x2A, 0x02, 0x12, 0x00] + [UInt8](repeating: 0, count: 11) + [1]) == address("2a02:1200::1"))
        #expect(IPAddress(networkBytes: [UInt8](repeating: 0, count: 10) + [0xFF, 0xFF, 5, 6, 7, 8]) == address("5.6.7.8"))
        #expect(IPAddress(networkBytes: [5, 6, 7]) == nil)
        #expect(IPAddress(networkBytes: []) == nil)
    }

    @Test("the place kept is the town or city with its point, else the country's middle, and never the address")
    func place() throws {
        let zurich = GeoPlace(city: "Zurich", region: "Zurich", latitude: 47.3769, longitude: 8.5417)
        let found = try #require(PublicPlace(GeoInfo(country: "CH", asn: 64504, organization: "Example AG", place: zurich)))
        #expect(found == PublicPlace(latitude: 47.3769, longitude: 8.5417, city: "Zurich", region: "Zurich", country: "CH"))
        #expect(!found.isCountryOnly && found.title == "Zurich, \(Countries.name("CH"))")
        let country = try #require(PublicPlace(GeoInfo(country: "ch")))
        #expect(country.isCountryOnly && country.latitude == 46.72 && country.longitude == 7.46 && country.title == Countries.name("CH"))
        #expect(PublicPlace(GeoInfo()) == nil)
        #expect(PublicPlace(GeoInfo(country: "ZZ")) == nil, "a country with no known middle places nothing")
        let data = try JSONEncoder().encode(found)
        let keys = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any]).keys.sorted()
        #expect(keys == ["city", "country", "latitude", "longitude", "region"])
        #expect(try JSONDecoder().decode(PublicPlace.self, from: data) == found)
    }

    @Test("the lines start at Location Services' place, else the place chosen, else the public address's, else the region's country: catches the public address overriding a place chosen")
    func homePrecedence() throws {
        let services = CoarseLocation(longitude: 2.35, latitude: 48.86)
        let publicPlace = PublicPlace(latitude: 47.3769, longitude: 8.5417, city: "Zurich", country: "CH")
        let chosen = [151.21, -33.87]
        #expect(MapHome.resolve(locationServices: services, chosen: chosen, publicPlace: publicPlace, region: "US")
            == MapHome(longitude: 2.4, latitude: 48.9, source: .locationServices))
        #expect(MapHome.resolve(locationServices: nil, chosen: chosen, publicPlace: publicPlace, region: "US")
            == MapHome(longitude: 151.21, latitude: -33.87, source: .chosen))
        #expect(MapHome.resolve(locationServices: nil, chosen: nil, publicPlace: publicPlace, region: "US")
            == MapHome(longitude: 8.5417, latitude: 47.3769, source: .publicAddress))
        #expect(MapHome.resolve(locationServices: nil, chosen: nil, publicPlace: nil, region: "us")
            == MapHome(longitude: -97.48, latitude: 39.54, source: .region))
        #expect(MapHome.resolve(locationServices: nil, chosen: [1, 2, 3], publicPlace: publicPlace, region: nil)?.source == .publicAddress,
                "a damaged place chosen is passed over")
        #expect(MapHome.resolve(locationServices: nil, chosen: [.nan, 2], publicPlace: nil, region: "CH")?.source == .region)
        #expect(MapHome.resolve(locationServices: nil, chosen: nil, publicPlace: nil, region: "ZZ") == nil)
        #expect(MapHome.resolve(locationServices: nil, chosen: nil, publicPlace: nil, region: nil) == nil)
    }
}
