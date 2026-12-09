import Foundation
import Testing
@testable import GuardDogKit

/// The offline database of towns and cities: DB-IP's city list read, built into compressed blocks, and looked up.
struct PlaceDatabaseTests {
    /// A row as DB-IP's "IP to City Lite" has it.
    struct Row {
        var first, last, country, region, city, latitude, longitude: String

        init(_ first: String, _ last: String, _ country: String, _ region: String, _ city: String, _ latitude: String, _ longitude: String) {
            (self.first, self.last, self.country, self.region, self.city, self.latitude, self.longitude) =
                (first, last, country, region, city, latitude, longitude)
        }
    }

    /// The cases the real list has: names with spaces, commas and quotes, UTF-8, IPv4 and IPv6, a gap, rows without a
    /// city, the reserved ranges marked ZZ, neighbours in one place, a city with two points, IPv6 ranges narrower than
    /// 64 bits, a private range (never looked up), a last IPv4 range short of the end and a last IPv6 one that reaches it.
    static let rows: [Row] = [
        Row("0.0.0.0", "1.255.255.255", "ZZ", "", "", "0", "0"),
        Row("2.0.0.0", "2.0.0.255", "AU", "Queensland", "South Brisbane", "-27.4767", "153.017"),
        Row("2.0.1.0", "2.0.3.255", "CH", "Zurich", "Zürich", "47.3769", "8.5417"),
        Row("2.0.4.0", "2.0.7.255", "BR", "São Paulo", "São Paulo", "-23.5475", "-46.6361"),
        Row("2.0.8.0", "2.0.8.127", "JP", "Saitama", "Misato, Saitama", "35.8437", "139.883"),
        Row("2.0.8.128", "2.0.8.255", "MZ", "Maputo City", "Maputo (Polana Cimento\"A\")", "-25.9769", "32.5939"),
        // A gap, from 2.0.9.0, and then a row without a city.
        Row("2.0.10.0", "2.0.10.255", "HM", "", "", "-53.1032", "73.5161"),
        Row("2.0.11.0", "2.0.11.255", "SG", "", "Singapore (Orchard)", "1.29888", "103.838"),
        Row("2.0.12.0", "2.0.12.255", "GR", "Central Macedonia", "Ampelokipoi, Thessaloniki", "40.653", "22.9262"),
        Row("2.0.13.0", "2.0.13.255", "GR", "Central Macedonia", "Ampelokipoi, Thessaloniki", "40.653", "22.9262"),
        Row("2.0.14.0", "2.0.14.255", "DE", "Hesse", "Frankfurt am Main", "50.1109", "8.6821"),
        Row("2.0.15.0", "2.0.15.255", "DE", "Hesse", "Frankfurt am Main", "50.1155", "8.6842"),
        Row("10.0.0.0", "10.255.255.255", "US", "California", "Cupertino", "37.323", "-122.0322"),
        Row("203.0.113.0", "203.0.113.255", "FR", "Île-de-France", "Paris", "48.8566", "2.3522"),
        Row("223.255.255.0", "223.255.255.255", "NZ", "Auckland", "Auckland", "-36.8485", "174.7633"),
        Row("2001:db8::", "2001:db8:0:4:ffff:ffff:ffff:ffff", "NL", "North Holland", "Amsterdam", "52.374", "4.8897"),
        Row("2001:db8:0:5::", "2001:db8:0:5::ffff", "SE", "Stockholm County", "Stockholm", "59.3293", "18.0686"),
        Row("2001:db8:0:5::1:0", "2001:db8:0:5:ffff:ffff:ffff:ffff", "NO", "Oslo", "Oslo", "59.9139", "10.7522"),
        Row("2001:db8:0:6::", "2001:db8:ffff:ffff:ffff:ffff:ffff:ffff", "GB", "England", "London", "51.5074", "-0.1278"),
        Row("fec0::", "ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff", "CH", "Fribourg", "Murten/Morat", "46.9219", "7.1659"),
    ]

    /// The rows as DB-IP writes them: a field with a space, a comma or a quote is quoted, and a quote written twice.
    static func csv(_ rows: [Row]) -> String {
        func quoted(_ field: String) -> String {
            guard field.contains(where: { $0 == " " || $0 == "," || $0 == "\"" }) else { return field }
            return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return rows.map { row in
            [row.first, row.last, "EU", row.country, quoted(row.region), quoted(row.city), row.latitude, row.longitude].joined(separator: ",")
        }.joined(separator: "\n") + "\n"
    }

    static let built = Date(timeIntervalSince1970: 1_700_000_000)

    static func file(blockSize: Int = 1024) -> Data {
        var builder = PlaceDatabaseBuilder(blockSize: blockSize)
        builder.addDBIP(Data(csv(rows).utf8))
        return builder.build(date: built)
    }

    static func database(blockSize: Int = 1024) throws -> PlaceDatabase {
        try PlaceDatabase(data: file(blockSize: blockSize))
    }

    /// What the database should say, worked out from the rows one at a time: the first row holding the address (by its
    /// first 64 bits, for IPv6), if the address is on the internet and the row has a city.
    static func expected(_ text: String) -> GeoPlace? {
        guard let address = IPAddress(text), address.scope == .internet else { return nil }
        let key = GeoDatabase.key(address)
        for row in rows {
            let first = IPAddress(row.first)!, last = IPAddress(row.last)!
            guard first.isIPv4 == address.isIPv4, GeoDatabase.key(first) <= key, key <= GeoDatabase.key(last) else { continue }
            guard !row.city.isEmpty else { return nil }
            func degrees(_ text: String) -> Double { (Double(text)! * 10_000).rounded() / 10_000 }
            return GeoPlace(city: row.city, region: row.region.isEmpty ? nil : row.region, latitude: degrees(row.latitude),
                            longitude: degrees(row.longitude))
        }
        return nil
    }

    /// The address one after or before, or nil past either end.
    static func step(_ address: IPAddress, _ step: Int) -> IPAddress? {
        var bytes = address.bytes
        var index = bytes.count - 1
        while index >= 0 {
            let wraps = step > 0 ? bytes[index] == 255 : bytes[index] == 0
            bytes[index] = step > 0 ? bytes[index] &+ 1 : bytes[index] &- 1
            if !wraps { break }
            index -= 1
        }
        guard index >= 0 else { return nil }
        let text = bytes.count == 4 ? bytes.map(String.init).joined(separator: ".")
            : stride(from: 0, to: 16, by: 2).map { String(Int(bytes[$0]) << 8 | Int(bytes[$0 + 1]), radix: 16) }.joined(separator: ":")
        return IPAddress(text)
    }

    /// Every row's first and last addresses and those just outside them, and a few more.
    static func probes() -> [String] {
        var probes = ["1.2.3.4", "2.0.9.1", "240.0.0.1", "2001:db7::1", "2001:db8:0:5::9", "2001:db8:0:5:8000::1", "2001:db9::1",
                      "feff:ffff:ffff:ffff::1", "ff02::1", "fe80::1", "::1", "not an address"]
        for row in rows {
            for edge in [IPAddress(row.first)!, IPAddress(row.last)!] {
                probes.append(edge.description)
                probes += [step(edge, -1), step(edge, 1)].compactMap { $0?.description }
            }
        }
        return probes
    }

    @Test("every address around every range is found as the rows say, whatever the block size: catches a range lost at a block's edge",
          arguments: [1, 2, 3, 5, 1024])
    func roundTrip(blockSize: Int) throws {
        let database = try Self.database(blockSize: blockSize)
        #expect(database.built == Self.built)
        for probe in Self.probes() {
            #expect(database.lookup(probe) == Self.expected(probe), "\(probe)")
        }
        // Looked up again, now from the blocks kept.
        for probe in Self.probes().reversed() {
            #expect(database.lookup(probe) == Self.expected(probe), "\(probe), again")
        }
    }

    @Test("names come out as they went in: quoted, with commas, quotes and accents, and the region left out when there's none")
    func names() throws {
        let database = try Self.database(blockSize: 2)
        #expect(database.lookup("2.0.1.1") == GeoPlace(city: "Zürich", region: "Zurich", latitude: 47.3769, longitude: 8.5417))
        #expect(database.lookup("2.0.4.1")?.title == "São Paulo")
        #expect(database.lookup("2.0.8.1")?.title == "Misato, Saitama, Saitama")
        #expect(database.lookup("2.0.8.200")?.city == #"Maputo (Polana Cimento"A")"#)
        #expect(database.lookup("2.0.11.1") == GeoPlace(city: "Singapore (Orchard)", latitude: 1.2989, longitude: 103.838),
                "no region, and the fifth decimal rounded")
        #expect(database.lookup("203.0.113.9") == GeoPlace(city: "Paris", region: "Île-de-France", latitude: 48.8566, longitude: 2.3522))
    }

    @Test("gaps, rows without a city, private addresses, and addresses before the first range or after the last have no place")
    func nowhere() throws {
        let database = try Self.database(blockSize: 3)
        #expect(database.lookup("2.0.9.1") == nil, "a gap between ranges")
        #expect(database.lookup("2.0.10.1") == nil, "a row without a city")
        #expect(database.lookup("1.2.3.4") == nil, "before the first range")
        #expect(database.lookup("2001:db7::1") == nil, "before the first IPv6 range")
        #expect(database.lookup("240.0.0.1") == nil, "after the last IPv4 range")
        #expect(database.lookup("223.255.255.255")?.city == "Auckland", "the last IPv4 range's last address")
        #expect(database.lookup("fec0::1")?.city == "Murten/Morat" && database.lookup("feff:ffff:ffff:ffff::1")?.city == "Murten/Morat",
                "the last IPv6 range, to the end")
        #expect(database.lookup("10.1.2.3") == nil, "a private address, though a range has it")
        #expect(database.lookup("ff02::1") == nil && database.lookup("::1") == nil && database.lookup("fe80::1") == nil)
        #expect(database.lookup("not an address") == nil)
    }

    @Test("IPv6 is kept by its first 64 bits: a range narrower than that gives its whole /64 to the first row there")
    func ipv6() throws {
        let database = try Self.database(blockSize: 2)
        #expect(database.lookup("2001:db8::1")?.city == "Amsterdam")
        #expect(database.lookup("2001:db8:0:4:ffff::1")?.city == "Amsterdam")
        #expect(database.lookup("2001:db8:0:5::9")?.city == "Stockholm")
        #expect(database.lookup("2001:db8:0:5:8000::1")?.city == "Stockholm", "the second row in the same /64 loses")
        #expect(database.lookup("2001:db8:0:6::1")?.city == "London")
        #expect(database.lookup("2001:db9::1") == nil)
        #expect(database.lookup("::ffff:2.0.1.1")?.city == "Zürich", "an IPv4 address carried in IPv6 is looked up as IPv4")
    }

    @Test("ranges, points and places are each kept once: neighbours in one place merge, and a city with two points has one place")
    func counts() throws {
        let database = try Self.database(blockSize: 4)
        // IPv4: AU, CH, BR, JP, MZ, the gap and the row without a city, SG, GR's two rows, DE's two points, nothing,
        // the private range, nothing, FR, nothing, NZ, nothing; IPv6: NL, SE (which hides NO), GB, nothing, CH.
        #expect(database.rangeCount == 22)
        #expect(database.placeCount == 16)
        #expect(database.locationCount == 17)
    }

    @Test("the same rows build the same file, and a range added by hand reads as one from the list")
    func builder() throws {
        #expect(Self.file(blockSize: 3) == Self.file(blockSize: 3))
        var builder = PlaceDatabaseBuilder(blockSize: 2)
        builder.add(from: "2.0.0.0", to: "2.0.0.255", country: "au", region: "Queensland", city: " South Brisbane ", latitude: -27.47672,
                    longitude: 153.017)
        builder.add(from: "2.0.1.0", to: "2.0.1.255", country: "AU", city: "Nowhere", latitude: 95, longitude: 0)
        builder.add(from: "2.0.2.0", to: "2001:db8::", country: "AU", city: "Both", latitude: 0, longitude: 0)
        builder.add(from: "2.0.3.0", to: "2.0.3.255", country: "AU", city: "", latitude: 1, longitude: 1)
        let database = try PlaceDatabase(data: builder.build())
        #expect(database.lookup("2.0.0.1") == GeoPlace(city: "South Brisbane", region: "Queensland", latitude: -27.4767, longitude: 153.017))
        #expect(database.lookup("2.0.1.1") == nil, "a point off the globe")
        #expect(database.lookup("2.0.2.1") == nil, "a range from IPv4 to IPv6")
        #expect(database.lookup("2.0.3.1") == nil, "no city")
        #expect(try PlaceDatabase(data: PlaceDatabaseBuilder().build()).lookup("2.0.0.1") == nil, "an empty database")
    }

    @Test("DB-IP's CSV: quotes, quotes inside quotes, CRLF line ends, a byte order mark, blank lines and rows that aren't ranges")
    func csvReading() {
        let text = "\u{FEFF}1.0.0.0,1.0.0.255,OC,AU,Queensland,\"South Brisbane\",-27.4767,153.017\r\n\r\nfirst,last,continent\r\n"
            + "2001:db8::,2001:db8::ffff,EU,CH, Zurich ,\"Zürich, \"\"Altstadt\"\"\",47.3769,8.5417"
        var rows: [[String]] = []
        DBIPCSV.forEachRow(in: Data(text.utf8)) { row in rows.append((0..<row.count).map { row.text($0) }) }
        #expect(rows == [["1.0.0.0", "1.0.0.255", "OC", "AU", "Queensland", "South Brisbane", "-27.4767", "153.017"],
                         ["first", "last", "continent"],
                         ["2001:db8::", "2001:db8::ffff", "EU", "CH", "Zurich", "Zürich, \"Altstadt\"", "47.3769", "8.5417"]])
        var builder = PlaceDatabaseBuilder()
        #expect(builder.addDBIP(Data(text.utf8)) == 2, "a row that isn't a range isn't counted")
        let database = try? PlaceDatabase(data: builder.build())
        #expect(database?.lookup("2001:db8::5")?.title == "Zürich, \"Altstadt\", Zurich")
    }

    static func coordinate(_ text: String) -> Int32? {
        var value: Int32?
        DBIPCSV.forEachRow(in: Data("x,\(text)".utf8)) { value = $0.tenThousandths(1) }
        return value
    }

    @Test("coordinates are read in ten-thousandths of a degree, the fifth decimal rounded",
          arguments: [("-27.4767", -274_767), ("153.017", 1_530_170), ("6.53995", 65_400), ("-6.53995", -65_400), ("1.29884", 12_988),
                      ("0", 0), ("180", 1_800_000), ("+3.5", 35_000), (".5", 5_000)] as [(String, Int32)])
    func coordinates(_ text: String, _ expected: Int32) {
        #expect(Self.coordinate(text) == expected)
    }

    @Test("what isn't a plain decimal number isn't a coordinate", arguments: ["", "-", ".", "1e-05", "1.2.3", "12a", "1000001", "--1"])
    func notCoordinates(_ text: String) {
        #expect(Self.coordinate(text) == nil)
    }

    @Test("a damaged, cut short or foreign file is refused")
    func refused() throws {
        let data = Self.file(blockSize: 3)
        #expect(throws: PlaceDatabase.FormatError.self) { try PlaceDatabase(data: Data()) }
        #expect(throws: PlaceDatabase.FormatError.self) { try PlaceDatabase(data: Data("not a database".utf8)) }
        #expect(throws: PlaceDatabase.FormatError.self) { try PlaceDatabase(data: data.prefix(47)) }
        for cut in [1, 10, 100, data.count - 48] {
            #expect(throws: PlaceDatabase.FormatError.self, "\(cut) bytes cut") { try PlaceDatabase(data: data.dropLast(cut)) }
        }
        #expect(throws: PlaceDatabase.FormatError.self, "a byte too many") { try PlaceDatabase(data: data + [0]) }
        #expect(throws: PlaceDatabase.FormatError.self, "the country database") { try PlaceDatabase(data: GeoDatabaseBuilder().build()) }
        func patched(_ offset: Int, _ value: some FixedWidthInteger) -> Data {
            var data = data
            withUnsafeBytes(of: value.littleEndian) { data.replaceSubrange(offset..<(offset + $0.count), with: $0) }
            return data
        }
        #expect(throws: PlaceDatabase.FormatError.self, "blocks of no ranges") { try PlaceDatabase(data: patched(16, UInt32(0))) }
        #expect(throws: PlaceDatabase.FormatError.self, "blocks too large") { try PlaceDatabase(data: patched(16, UInt32(100_000))) }
        #expect(throws: PlaceDatabase.FormatError.self, "more ranges than the index has") { try PlaceDatabase(data: patched(20, UInt32(1_000))) }
        #expect(throws: PlaceDatabase.FormatError.self, "a count past 32 bits' worth of bytes") { try PlaceDatabase(data: patched(28, UInt32.max)) }
        // IPv4's index starts right after the header: its first two blocks' starts swapped are out of order.
        let first: UInt32 = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 48, as: UInt32.self) }
        let second: UInt32 = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 52, as: UInt32.self) }
        var swapped = patched(48, second)
        withUnsafeBytes(of: first) { swapped.replaceSubrange(52..<56, with: $0) }
        #expect(throws: PlaceDatabase.FormatError.self, "the index out of order") { try PlaceDatabase(data: swapped) }
    }

    @Test("a file read from the middle of a larger one works the same: catches offsets taken from the wrong end")
    func slice() throws {
        let data = Self.file(blockSize: 3)
        let database = try PlaceDatabase(data: (Data([1, 2, 3]) + data).dropFirst(3))
        #expect(database.lookup("2.0.1.1")?.city == "Zürich" && database.lookup("2001:db8:0:6::1")?.city == "London")
    }

    @Test("damaged blocks and tables answer nothing, and never crash")
    func damagedContents() throws {
        let data = Self.file(blockSize: 3)
        let header: [UInt32] = data.withUnsafeBytes { file in (0..<8).map { file.loadUnaligned(fromByteOffset: 16 + $0 * 4, as: UInt32.self) } }
        // The blocks fill the end of the file: garbage in their place leaves the index sound but every lookup empty.
        var garbled = data
        let blocks = data.count - Int(header[7])
        garbled.replaceSubrange(blocks..<data.count, with: [UInt8](repeating: 0xA5, count: Int(header[7])))
        let database = try PlaceDatabase(data: garbled)
        for probe in Self.probes() {
            #expect(database.lookup(probe) == nil, "\(probe)")
        }
        // Random bytes changed anywhere: the file is refused, or looked up without crashing.
        var random = SplitMix(seed: 7)
        var refused = 0
        for _ in 0..<150 {
            var damaged = data
            for _ in 0..<Int(random.next() % 3 + 1) {
                let at = Int(random.next() % UInt64(data.count))
                damaged[at] = UInt8(truncatingIfNeeded: random.next())
            }
            guard let database = try? PlaceDatabase(data: damaged) else {
                refused += 1
                continue
            }
            for probe in Self.probes() { _ = database.lookup(probe) }
        }
        #expect(refused < 150, "some damage is only found by looking up")
    }

    /// A small random number generator that gives the same numbers each run.
    struct SplitMix: RandomNumberGenerator {
        var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    @Test("lookups from many threads at once agree with the list, while blocks come and go: catches the kept blocks shared unsafely")
    func concurrent() async throws {
        var builder = PlaceDatabaseBuilder(blockSize: 4)
        for index in 0..<2_000 {
            builder.add(from: "20.\(index / 256).\(index % 256).0", to: "20.\(index / 256).\(index % 256).255", country: "US",
                        region: "Region \(index % 7)", city: "Town \(index)", latitude: Double(index % 90), longitude: Double(index % 180))
        }
        let database = try PlaceDatabase(data: builder.build())
        let addresses = (0..<2_000).map { "20.\($0 / 256).\($0 % 256).\($0 % 250 + 1)" }
        // Four at once, each through a quarter of the addresses in its own order: far more blocks than are kept.
        let wrong = await withTaskGroup(of: Int.self) { group in
            for worker in 0..<4 {
                group.addTask {
                    var wrong = 0
                    for step in 0..<500 {
                        let index = (step * 7 + worker * 251) % 2_000
                        if database.lookup(addresses[index])?.city != "Town \(index)" { wrong += 1 }
                    }
                    return wrong
                }
            }
            return await group.reduce(0, +)
        }
        #expect(wrong == 0)
    }

    /// The database Tools/fetch-data.sh builds into Data/App, when this copy of the project has one.
    static let fetched = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Data/App/places.dat")

    @Test("the real database, when fetch-data.sh has built it: most internet addresses are placed, private ones aren't",
          .enabled(if: FileManager.default.fileExists(atPath: fetched.path)))
    func fetchedDatabase() throws {
        let database = try PlaceDatabase(contentsOf: Self.fetched)
        #expect(database.rangeCount > 1_000_000 && database.placeCount > 100_000)
        // An address in each /8 on the internet, and a few IPv6 networks of hosting companies and DNS services.
        let addresses = ((1...223).map { "\($0).1.2.3" } + ["2400:cb00::1", "2606:4700::1", "2620:fe::fe", "2a01:4f8::1", "2a02:26f0::1"])
            .filter { IPAddress($0)?.scope == .internet }
        let placed = addresses.filter { database.lookup($0) != nil }
        #expect(placed.count * 10 >= addresses.count * 8, "\(placed.count) of \(addresses.count) placed")
        #expect(database.lookup("1.1.1.1").map { !$0.city.isEmpty && abs($0.latitude) <= 90 && abs($0.longitude) <= 180 } == true)
        #expect(database.lookup("192.168.1.1") == nil && database.lookup("fd00::1") == nil)
    }
}
