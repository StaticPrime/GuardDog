import Foundation

/// Where an address is: its country, the town or city in it, and the network (autonomous system) and organization it
/// belongs to.
public struct GeoInfo: Hashable, Sendable, Codable {
    /// The ISO 3166 code of the country, such as "FR".
    public var country: String?
    public var asn: UInt32?
    public var organization: String?
    /// The town or city, with where it is; nil when the database knows only the country (or nothing).
    public var place: GeoPlace?

    public init(country: String? = nil, asn: UInt32? = nil, organization: String? = nil, place: GeoPlace? = nil) {
        self.country = country
        self.asn = asn
        self.organization = organization
        self.place = place
    }

    public var isEmpty: Bool { country == nil && asn == nil && place == nil }
}

/// Where an address is, more closely than its country: the town or city the location database puts it in, and the
/// longitude and latitude it gives, which can be a part of a city. Approximate: a network can be registered in one
/// place and used in another, and some are known only to their region.
public struct GeoPlace: Hashable, Sendable, Codable {
    public var city: String
    /// The state, province or region; nil when the database has none.
    public var region: String?
    public var latitude: Double
    public var longitude: Double

    public init(city: String, region: String? = nil, latitude: Double, longitude: Double) {
        self.city = city
        self.region = region
        self.latitude = latitude
        self.longitude = longitude
    }

    /// "Frankfurt am Main, Hesse": the city, and its region when that says something more.
    public var title: String {
        guard let region, !region.isEmpty, region != city else { return city }
        return "\(city), \(region)"
    }
}

/// The offline database of where addresses are, built from the countries in DB-IP's list of towns and cities and from
/// IPtoASN's network list by `Tools/fetch-data.sh`, and shipped inside GuardDog. Nothing is looked up online. The towns
/// and cities themselves are in `PlaceDatabase`.
///
/// The file is a set of sorted tables of where ranges start, each with what the range is; a lookup is a binary search
/// in memory-mapped data, so opening it costs nothing and looking up costs microseconds. IPv6 ranges are kept by
/// their first 64 bits, which is as finely as networks are handed out.
///
/// Layout, little-endian:
///
///     "GDGEO001"                      8 bytes
///     built                           Int64, seconds since 1970
///     v4 country, v6 country,
///     v4 network, v6 network, orgs    UInt32 counts
///     org bytes                       UInt32 length
///     v4 country starts               UInt32 × count, then country UInt16 × count ("FR" as two ASCII bytes, 0 for none)
///     v6 country starts               UInt64 × count, then UInt16 × count
///     v4 network starts               UInt32 × count, then ASN UInt32 × count, then org index UInt32 × count
///     v6 network starts               UInt64 × count, then ASN UInt32 × count, then org index UInt32 × count
///     org offsets                     UInt32 × (orgs + 1), into the org bytes
///     org bytes                       UTF-8
public final class GeoDatabase: Sendable {
    static let magic = Array("GDGEO001".utf8)

    private let data: Data
    public let built: Date
    private let v4Country: Table
    private let v6Country: Table
    private let v4Network: Table
    private let v6Network: Table
    private let orgOffsets: Int
    private let orgCount: Int
    private let orgBytes: Int

    /// Where a table's parts start in the file.
    private struct Table: Sendable {
        var count: Int
        var starts: Int
        var wide: Bool
        var values: Int
        var orgs: Int
    }

    public struct FormatError: Error, LocalizedError {
        public var errorDescription: String? { "The location database is damaged or from another version." }
    }

    public convenience init(contentsOf url: URL) throws {
        try self.init(data: Data(contentsOf: url, options: .alwaysMapped))
    }

    public init(data: Data) throws {
        self.data = data
        guard data.count >= 40, Array(data.prefix(8)) == Self.magic else { throw FormatError() }
        func u32(_ offset: Int) -> Int { Int(data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }) }
        built = Date(timeIntervalSince1970: Double(data.withUnsafeBytes { Int64(littleEndian: $0.loadUnaligned(fromByteOffset: 8, as: Int64.self)) }))
        let counts = (0..<5).map { u32(16 + $0 * 4) }
        let orgLength = u32(36)
        var offset = 40
        func table(_ count: Int, wide: Bool, network: Bool) -> Table {
            let starts = offset
            offset += count * (wide ? 8 : 4)
            let values = offset
            offset += count * (network ? 4 : 2)
            let orgs = offset
            if network { offset += count * 4 }
            return Table(count: count, starts: starts, wide: wide, values: values, orgs: orgs)
        }
        v4Country = table(counts[0], wide: false, network: false)
        v6Country = table(counts[1], wide: true, network: false)
        v4Network = table(counts[2], wide: false, network: true)
        v6Network = table(counts[3], wide: true, network: true)
        orgCount = counts[4]
        orgOffsets = offset
        offset += (orgCount + 1) * 4
        orgBytes = offset
        offset += orgLength
        guard offset <= data.count else { throw FormatError() }
    }

    /// The database shipped inside GuardDog, opened once; nil when the build has none.
    public static func bundled(in bundle: Bundle = .main) -> GeoDatabase? {
        guard let url = bundle.url(forResource: "geo", withExtension: "dat") else { return nil }
        return try? GeoDatabase(contentsOf: url)
    }

    public var rangeCount: Int { v4Country.count + v6Country.count + v4Network.count + v6Network.count }

    public func lookup(_ text: String) -> GeoInfo {
        guard let address = IPAddress(text) else { return GeoInfo() }
        return lookup(address)
    }

    public func lookup(_ address: IPAddress) -> GeoInfo {
        guard address.scope == .internet else { return GeoInfo() }
        let key = Self.key(address)
        var info = GeoInfo()
        let countryTable = address.isIPv4 ? v4Country : v6Country
        if let index = find(key, in: countryTable) {
            let code: UInt16 = load(countryTable.values + index * 2)
            if code != 0 {
                let letters = [UInt8(code >> 8), UInt8(code & 0xFF)]
                info.country = String(decoding: letters, as: UTF8.self)
            }
        }
        let networkTable = address.isIPv4 ? v4Network : v6Network
        if let index = find(key, in: networkTable) {
            let asn: UInt32 = load(networkTable.values + index * 4)
            if asn != 0 {
                info.asn = asn
                let org = Int(load(networkTable.orgs + index * 4) as UInt32)
                info.organization = organization(org)
            }
        }
        return info
    }

    /// The address as tables keep it: IPv4 as its 32 bits, IPv6 as its first 64.
    static func key(_ address: IPAddress) -> UInt64 {
        let bytes = address.isIPv4 ? address.bytes : Array(address.bytes.prefix(8))
        return bytes.reduce(0) { $0 << 8 | UInt64($1) }
    }

    /// The last range starting at or before the key.
    private func find(_ key: UInt64, in table: Table) -> Int? {
        var low = 0, high = table.count
        while low < high {
            let middle = (low + high) / 2
            if start(table, middle) <= key { low = middle + 1 } else { high = middle }
        }
        return low == 0 ? nil : low - 1
    }

    private func start(_ table: Table, _ index: Int) -> UInt64 {
        table.wide ? load(table.starts + index * 8) : UInt64(load(table.starts + index * 4) as UInt32)
    }

    private func organization(_ index: Int) -> String? {
        guard index > 0, index <= orgCount else { return nil }
        let from = Int(load(orgOffsets + index * 4) as UInt32), to = Int(load(orgOffsets + (index + 1) * 4) as UInt32)
        guard from < to, orgBytes + to <= data.count else { return nil }
        return String(decoding: data[(data.startIndex + orgBytes + from)..<(data.startIndex + orgBytes + to)], as: UTF8.self)
    }

    private func load<T: FixedWidthInteger>(_ offset: Int) -> T {
        data.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: T.self)) }
    }
}

/// Builds the location database from ranges, as `Tools/fetch-data.sh` does.
public struct GeoDatabaseBuilder {
    private var v4Country: [(start: UInt64, end: UInt64, value: UInt16)] = []
    private var v6Country: [(start: UInt64, end: UInt64, value: UInt16)] = []
    private var v4Network: [(start: UInt64, end: UInt64, asn: UInt32, org: UInt32)] = []
    private var v6Network: [(start: UInt64, end: UInt64, asn: UInt32, org: UInt32)] = []
    private var orgs: [String] = [""]
    private var orgIndex: [String: UInt32] = ["": 0]

    public init() {}

    /// A range of addresses in a country ("FR"). "ZZ" and other codes that aren't two letters mean none.
    public mutating func addCountry(from first: String, to last: String, country: String) {
        guard let first = IPAddress(first), let last = IPAddress(last), first.isIPv4 == last.isIPv4 else { return }
        let letters = Array(country.uppercased().utf8)
        guard letters.count == 2, letters.allSatisfy({ (65...90).contains($0) }), country.uppercased() != "ZZ" else { return }
        let value = UInt16(letters[0]) << 8 | UInt16(letters[1])
        let range = (GeoDatabase.key(first), GeoDatabase.key(last), value)
        if first.isIPv4 { v4Country.append(range) } else { v6Country.append(range) }
    }

    /// DB-IP's ranges, each with its country: from its list of towns and cities ("IP to City Lite", whose fourth column
    /// is the country) or of countries ("IP to Country Lite", the third). The city list splits a country into thousands
    /// of ranges, so neighbouring ranges in one country become one as they're read. Returns how many rows were read.
    @discardableResult
    public mutating func addDBIP(_ csv: Data) -> Int {
        var rows = 0
        DBIPCSV.forEachRow(in: csv) { row in
            let column = row.count >= 8 ? 3 : row.count == 3 ? 2 : nil
            guard let column, let first = row.address(0), let last = row.address(1), first.isIPv4 == last.isIPv4 else { return }
            rows += 1
            let country = row.country(column)
            guard country != 0 else { return }
            let range = (first.key, last.key, country)
            if first.isIPv4 { Self.append(range, to: &v4Country) } else { Self.append(range, to: &v6Country) }
        }
        return rows
    }

    /// Adds a range, or stretches the one before it when that one says the same and ends where this starts.
    static func append<Value: Equatable>(_ range: (start: UInt64, end: UInt64, value: Value),
                                         to ranges: inout [(start: UInt64, end: UInt64, value: Value)]) {
        if let last = ranges.last, last.value == range.value, range.start >= last.start, range.start == 0 || range.start - 1 <= last.end {
            ranges[ranges.count - 1].end = max(last.end, range.end)
        } else {
            ranges.append(range)
        }
    }

    /// A range of addresses in a network. ASN 0 means none.
    public mutating func addNetwork(from first: String, to last: String, asn: UInt32, organization: String) {
        guard asn != 0, let first = IPAddress(first), let last = IPAddress(last), first.isIPv4 == last.isIPv4 else { return }
        let name = organization.trimmingCharacters(in: .whitespaces)
        let org: UInt32
        if let known = orgIndex[name] {
            org = known
        } else {
            org = UInt32(orgs.count)
            orgs.append(name)
            orgIndex[name] = org
        }
        let range = (GeoDatabase.key(first), GeoDatabase.key(last), asn, org)
        if first.isIPv4 { v4Network.append(range) } else { v6Network.append(range) }
    }

    /// Sorted range starts with what each range is, gaps between ranges marked as none, and neighbours that say the
    /// same merged. Where ranges overlap (IPv6 ranges narrower than 64 bits), the first one wins.
    static func flatten<Value: Equatable>(_ ranges: [(start: UInt64, end: UInt64, value: Value)], none: Value, max: UInt64)
        -> [(UInt64, Value)] {
        var result: [(UInt64, Value)] = []
        func push(_ start: UInt64, _ value: Value) {
            if result.last?.1 == value { return }
            result.append((start, value))
        }
        // The last address covered so far.
        var covered: UInt64?
        for range in ranges.sorted(by: { $0.start < $1.start }) where range.start <= range.end {
            var start = range.start
            if let covered {
                if range.end <= covered { continue }
                if start <= covered {
                    start = covered + 1
                } else if start > covered + 1 {
                    push(covered + 1, none)
                }
            }
            push(start, range.value)
            covered = range.end
        }
        if let covered, covered < max { push(covered + 1, none) }
        return result
    }

    private struct Network: Equatable {
        var asn: UInt32
        var org: UInt32
    }

    public func build(date: Date = Date()) -> Data {
        let v4c = Self.flatten(v4Country, none: UInt16(0), max: UInt64(UInt32.max))
        let v6c = Self.flatten(v6Country, none: UInt16(0), max: UInt64.max)
        let v4n = Self.flatten(v4Network.map { ($0.start, $0.end, Network(asn: $0.asn, org: $0.org)) }, none: Network(asn: 0, org: 0),
                               max: UInt64(UInt32.max))
        let v6n = Self.flatten(v6Network.map { ($0.start, $0.end, Network(asn: $0.asn, org: $0.org)) }, none: Network(asn: 0, org: 0),
                               max: UInt64.max)
        let orgData = orgs.map { Array($0.utf8) }
        var out = Data(GeoDatabase.magic)
        func put<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { out.append(contentsOf: $0) } }
        put(Int64(date.timeIntervalSince1970))
        for count in [v4c.count, v6c.count, v4n.count, v6n.count, orgs.count] { put(UInt32(count)) }
        put(UInt32(orgData.reduce(0) { $0 + $1.count }))
        for entry in v4c { put(UInt32(entry.0)) }
        for entry in v4c { put(entry.1) }
        for entry in v6c { put(entry.0) }
        for entry in v6c { put(entry.1) }
        for entry in v4n { put(UInt32(entry.0)) }
        for entry in v4n { put(entry.1.asn) }
        for entry in v4n { put(entry.1.org) }
        for entry in v6n { put(entry.0) }
        for entry in v6n { put(entry.1.asn) }
        for entry in v6n { put(entry.1.org) }
        var offset: UInt32 = 0
        put(offset)
        for org in orgData {
            offset += UInt32(org.count)
            put(offset)
        }
        for org in orgData { out.append(contentsOf: org) }
        return out
    }
}

/// Country names and flags.
public enum Countries {
    /// "🇫🇷" for "FR".
    public static func flag(_ code: String) -> String {
        let letters = code.uppercased().unicodeScalars
        guard letters.count == 2, letters.allSatisfy({ (65...90).contains($0.value) }) else { return "" }
        return String(String.UnicodeScalarView(letters.compactMap { UnicodeScalar(0x1F1E6 - 65 + $0.value) }))
    }

    /// The country's name in the person's language: "France" for "FR".
    public static func name(_ code: String, locale: Locale = .current) -> String {
        locale.localizedString(forRegionCode: code) ?? code
    }
}
