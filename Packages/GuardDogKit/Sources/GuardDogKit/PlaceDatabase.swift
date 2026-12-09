import Compression
import Foundation
import os

/// The offline database of the towns and cities addresses are in, and where in them: built from DB-IP's "IP to City
/// Lite" list by `Tools/fetch-data.sh` and shipped inside GuardDog beside the country database (`GeoDatabase`), which
/// comes from the same list. Nothing is looked up online. What it says is approximate, as `GeoPlace` explains.
///
/// The list has seven and a half million ranges, too many to keep as they are, so they go in blocks of a thousand or so,
/// each compressed with LZFSE, under an uncompressed index of where each block starts. A lookup finds the block with a
/// binary search of the index (in memory-mapped data, so opening the file costs next to nothing), decompresses that
/// block alone and finds the range in it, in about ten microseconds. The last few blocks decompressed are kept, so a
/// lookup in one of those takes well under one. A range has a location, a point (a city can have many, one for each of
/// its parts); a location has its place, the town or city with its region and country, whose names are in a table of
/// their own. IPv6 ranges are kept by their first 64 bits, which is as finely as networks are handed out.
///
/// Layout, little-endian:
///
///     "GDPLC001"                      8 bytes
///     built                           Int64, seconds since 1970
///     block size                      UInt32, the ranges in a block (IPv4's or IPv6's last block can have fewer)
///     v4 ranges, v6 ranges,
///     locations, places, names        UInt32 counts (location 0 is none, name 0 is "")
///     name bytes, block bytes         UInt32 lengths
///     v4 index                        first start UInt32 × blocks, then block offset UInt32 × (blocks + 1)
///     v6 index                        first start UInt64 × blocks, then block offset UInt32 × (blocks + 1)
///     locations                       latitude, longitude Int32 (degrees × 10⁴), place UInt32, × locations
///     places                          country, region, city name indexes UInt32, × places
///     name offsets                    UInt32 × (names + 1), into the name bytes
///     name bytes                      UTF-8
///     blocks                          LZFSE, IPv4's then IPv6's, at the index's offsets from here
///
/// IPv4 and IPv6 each have as many blocks as their ranges fill. A block decompressed is its ranges' starts after the
/// first (which the index has), each as the difference from the one before, then every range's location, all as LEB128
/// numbers. A gap between ranges is a range of its own, with location 0.
public final class PlaceDatabase: Sendable {
    static let magic = Array("GDPLC001".utf8)
    static let headerSize = 48
    /// The most ranges a block may hold, which bounds what a damaged file can have a lookup decompress.
    static let largestBlock = 65_536
    /// How many decompressed blocks are kept: 32 blocks of 1,024 ranges take about 400 KB.
    static let keptBlocks = 32

    private let data: Data
    private let layout: Layout
    public let built: Date
    private let recent = OSAllocatedUnfairLock(initialState: RecentBlocks())

    /// Where the file's tables are, in bytes from its start.
    private struct Layout: Sendable {
        var blockSize: Int
        var v4: Family
        var v6: Family
        var locations: Int
        var locationCount: Int
        var places: Int
        var placeCount: Int
        var nameOffsets: Int
        var nameCount: Int
        var nameBytes: Int
        var nameLength: Int
        var blocks: Int
    }

    /// IPv4's or IPv6's ranges: how many, and where their index is.
    private struct Family: Sendable {
        var ranges: Int
        var blocks: Int
        /// Whether a start takes 8 bytes (IPv6) or 4.
        var wide: Bool
        var starts: Int
        var offsets: Int
        /// Its first block's number among all the file's blocks, which names blocks in the cache.
        var firstBlock: Int
    }

    /// A block's ranges, decompressed: where each starts, and its location.
    private struct Block: Sendable {
        var starts: [UInt64]
        var locations: [UInt32]
    }

    /// The blocks decompressed lately; the one used longest ago makes way.
    private struct RecentBlocks: Sendable {
        var blocks: [(number: Int, block: Block, used: UInt64)] = []
        var clock: UInt64 = 0
    }

    public struct FormatError: Error, LocalizedError {
        public var errorDescription: String? { "The database of towns and cities is damaged or from another version." }
    }

    public convenience init(contentsOf url: URL) throws {
        try self.init(data: Data(contentsOf: url, options: .alwaysMapped))
    }

    public init(data: Data) throws {
        self.data = data
        guard data.count >= Self.headerSize, Array(data.prefix(8)) == Self.magic else { throw FormatError() }
        (built, layout) = try data.withUnsafeBytes { try Self.read($0) }
    }

    /// The database shipped inside GuardDog; nil when the build has none.
    public static func bundled(in bundle: Bundle = .main) -> PlaceDatabase? {
        guard let url = bundle.url(forResource: "places", withExtension: "dat") else { return nil }
        return try? PlaceDatabase(contentsOf: url)
    }

    /// How many ranges (gaps included), locations and places it has.
    public var rangeCount: Int { layout.v4.ranges + layout.v6.ranges }
    public var locationCount: Int { max(layout.locationCount - 1, 0) }
    public var placeCount: Int { layout.placeCount }

    public func lookup(_ text: String) -> GeoPlace? {
        guard let address = IPAddress(text) else { return nil }
        return lookup(address)
    }

    /// The town or city an address is in, and the point the list gives it; nil for an address that isn't on the
    /// internet, or that the list places in no town or city.
    public func lookup(_ address: IPAddress) -> GeoPlace? {
        guard address.scope == .internet else { return nil }
        let key = GeoDatabase.key(address)
        let family = address.isIPv4 ? layout.v4 : layout.v6
        guard let index = blockIndex(key, in: family), let block = block(index, of: family) else { return nil }
        // The last range starting at or before the key. The block's first does, or the index wouldn't have chosen it.
        var low = 1, high = block.starts.count
        while low < high {
            let middle = (low + high) / 2
            if block.starts[middle] <= key { low = middle + 1 } else { high = middle }
        }
        return place(Int(block.locations[low - 1]))
    }

    /// Reads the header, and checks that the tables fill the file exactly and that the index is in order.
    private static func read(_ file: UnsafeRawBufferPointer) throws -> (Date, Layout) {
        let built = Date(timeIntervalSince1970: Double(Int64(littleEndian: file.loadUnaligned(fromByteOffset: 8, as: Int64.self))))
        let blockSize = u32(file, 16)
        guard (1...largestBlock).contains(blockSize) else { throw FormatError() }
        var offset = headerSize
        var firstBlock = 0
        func family(_ ranges: Int, wide: Bool) -> Family {
            let blocks = (ranges + blockSize - 1) / blockSize
            let family = Family(ranges: ranges, blocks: blocks, wide: wide, starts: offset, offsets: offset + blocks * (wide ? 8 : 4),
                                firstBlock: firstBlock)
            offset = family.offsets + (blocks + 1) * 4
            firstBlock += blocks
            return family
        }
        let v4 = family(u32(file, 20), wide: false)
        let v6 = family(u32(file, 24), wide: true)
        let locationCount = u32(file, 28), placeCount = u32(file, 32), nameCount = u32(file, 36)
        let places = offset + locationCount * 12
        let nameOffsets = places + placeCount * 12
        let nameBytes = nameOffsets + (nameCount + 1) * 4
        let blocks = nameBytes + u32(file, 40)
        guard blocks + u32(file, 44) == file.count else { throw FormatError() }
        // Each family's blocks start in order, and their offsets rise through the block bytes, IPv6's after IPv4's.
        var end = 0
        for family in [v4, v6] {
            func blockOffset(_ index: Int) -> Int { u32(file, family.offsets + index * 4) }
            guard blockOffset(0) == end else { throw FormatError() }
            for index in 0..<family.blocks {
                guard blockOffset(index) < blockOffset(index + 1),
                      index == 0 || start(file, family, index - 1) < start(file, family, index) else { throw FormatError() }
            }
            end = blockOffset(family.blocks)
        }
        guard end == u32(file, 44) else { throw FormatError() }
        return (built, Layout(blockSize: blockSize, v4: v4, v6: v6, locations: offset, locationCount: locationCount, places: places,
                              placeCount: placeCount, nameOffsets: nameOffsets, nameCount: nameCount, nameBytes: nameBytes,
                              nameLength: u32(file, 40), blocks: blocks))
    }

    /// The last block whose first range starts at or before the key; nil before the first.
    private func blockIndex(_ key: UInt64, in family: Family) -> Int? {
        data.withUnsafeBytes { file in
            var low = 0, high = family.blocks
            while low < high {
                let middle = (low + high) / 2
                if Self.start(file, family, middle) <= key { low = middle + 1 } else { high = middle }
            }
            return low == 0 ? nil : low - 1
        }
    }

    /// A block, from those kept, or decompressed now and kept.
    private func block(_ index: Int, of family: Family) -> Block? {
        let number = family.firstBlock + index
        let kept = recent.withLock { recent -> Block? in
            recent.clock += 1
            guard let slot = recent.blocks.firstIndex(where: { $0.number == number }) else { return nil }
            recent.blocks[slot].used = recent.clock
            return recent.blocks[slot].block
        }
        if let kept { return kept }
        // Outside the lock: two threads may both decompress a block, which does no harm.
        guard let block = decompress(index, of: family) else { return nil }
        recent.withLock { recent in
            recent.clock += 1
            guard !recent.blocks.contains(where: { $0.number == number }) else { return }
            if recent.blocks.count < Self.keptBlocks {
                recent.blocks.append((number, block, recent.clock))
            } else if let oldest = recent.blocks.indices.min(by: { recent.blocks[$0].used < recent.blocks[$1].used }) {
                recent.blocks[oldest] = (number, block, recent.clock)
            }
        }
        return block
    }

    /// Decompresses a block and reads its ranges; nil when it isn't what the index says it is.
    private func decompress(_ index: Int, of family: Family) -> Block? {
        let count = min(layout.blockSize, family.ranges - index * layout.blockSize)
        // A start's difference takes at most 10 bytes and a location 5; one byte more shows a block that's too long.
        let capacity = (count - 1) * 10 + count * 5 + 1
        let bytes = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: capacity)
        defer { bytes.deallocate() }
        return data.withUnsafeBytes { file -> Block? in
            let from = Self.u32(file, family.offsets + index * 4), to = Self.u32(file, family.offsets + index * 4 + 4)
            let compressed = file.baseAddress!.advanced(by: layout.blocks + from).assumingMemoryBound(to: UInt8.self)
            let size = compression_decode_buffer(bytes.baseAddress!, capacity, compressed, to - from, nil, COMPRESSION_LZFSE)
            guard size > 0, size < capacity else { return nil }
            var numbers = LEB128Reader(bytes: UnsafeBufferPointer(rebasing: bytes[..<size]))
            var start = Self.start(file, family, index)
            var starts = [start]
            starts.reserveCapacity(count)
            for _ in 1..<count {
                guard let step = numbers.next(), step > 0 else { return nil }
                let (next, overflow) = start.addingReportingOverflow(step)
                guard !overflow, family.wide || next <= UInt64(UInt32.max) else { return nil }
                start = next
                starts.append(start)
            }
            if index + 1 < family.blocks, start >= Self.start(file, family, index + 1) { return nil }
            var locations: [UInt32] = []
            locations.reserveCapacity(count)
            for _ in 0..<count {
                guard let number = numbers.next(), let location = UInt32(exactly: number) else { return nil }
                locations.append(location)
            }
            return numbers.atEnd ? Block(starts: starts, locations: locations) : nil
        }
    }

    /// A location's place and point; nil for location 0 (none), and for anything a damaged file says.
    private func place(_ location: Int) -> GeoPlace? {
        guard location > 0, location < layout.locationCount else { return nil }
        return data.withUnsafeBytes { file -> GeoPlace? in
            let entry = layout.locations + location * 12
            let latitude = Int32(littleEndian: file.loadUnaligned(fromByteOffset: entry, as: Int32.self))
            let longitude = Int32(littleEndian: file.loadUnaligned(fromByteOffset: entry + 4, as: Int32.self))
            let place = Self.u32(file, entry + 8)
            guard place < layout.placeCount, (-900_000...900_000).contains(latitude), (-1_800_000...1_800_000).contains(longitude) else {
                return nil
            }
            let names = layout.places + place * 12
            guard let city = name(file, Self.u32(file, names + 8)), !city.isEmpty else { return nil }
            let region = name(file, Self.u32(file, names + 4))
            return GeoPlace(city: city, region: region?.isEmpty == false ? region : nil,
                            latitude: Double(latitude) / 10_000, longitude: Double(longitude) / 10_000)
        }
    }

    private func name(_ file: UnsafeRawBufferPointer, _ index: Int) -> String? {
        guard index < layout.nameCount else { return nil }
        let from = Self.u32(file, layout.nameOffsets + index * 4), to = Self.u32(file, layout.nameOffsets + index * 4 + 4)
        guard from <= to, to <= layout.nameLength else { return nil }
        return String(decoding: UnsafeRawBufferPointer(rebasing: file[(layout.nameBytes + from)..<(layout.nameBytes + to)]), as: UTF8.self)
    }

    /// Where a family's block starts, from the index.
    private static func start(_ file: UnsafeRawBufferPointer, _ family: Family, _ index: Int) -> UInt64 {
        family.wide ? UInt64(littleEndian: file.loadUnaligned(fromByteOffset: family.starts + index * 8, as: UInt64.self))
            : UInt64(u32(file, family.starts + index * 4))
    }

    private static func u32(_ file: UnsafeRawBufferPointer, _ offset: Int) -> Int {
        Int(UInt32(littleEndian: file.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
    }
}

/// Reads LEB128 numbers: seven bits a byte, the lowest first, with the top bit set on every byte of a number but its last.
private struct LEB128Reader {
    let bytes: UnsafeBufferPointer<UInt8>
    var at = 0

    var atEnd: Bool { at == bytes.count }

    /// The next number; nil at the end, or for one longer than 64 bits.
    mutating func next() -> UInt64? {
        var value: UInt64 = 0
        var shift: UInt64 = 0
        while at < bytes.count {
            let byte = bytes[at]
            at += 1
            guard shift < 63 || byte <= 1 else { return nil }
            value |= UInt64(byte & 0x7F) << shift
            if byte & 0x80 == 0 { return value }
            shift += 7
        }
        return nil
    }
}

/// Builds the database of towns and cities, as `Tools/fetch-data.sh` does.
public struct PlaceDatabaseBuilder {
    /// How many ranges go in a block: more compress better, fewer decompress faster.
    public let blockSize: Int
    private var v4: [(start: UInt64, end: UInt64, value: UInt32)] = []
    private var v6: [(start: UInt64, end: UInt64, value: UInt32)] = []
    private var locations: [(latitude: Int32, longitude: Int32, place: UInt32)] = [(0, 0, 0)]
    private var locationIndex: [Location: UInt32] = [:]
    private var places: [(country: UInt32, region: UInt32, city: UInt32)] = []
    private var placeIndex: [Place: UInt32] = [:]
    private var names: [String] = [""]
    private var nameIndex: [String: UInt32] = ["": 0]

    /// A town or city: its country (two ASCII letters, as `DBIPCSV` reads them), region and name.
    private struct Place: Hashable {
        var country: UInt16
        var region: String
        var city: String
    }

    /// A point in a place, in degrees × 10⁴.
    private struct Location: Hashable {
        var place: Place
        var latitude: Int32
        var longitude: Int32
    }

    /// With 1,024 ranges a block is about 5 KB, and 2 KB compressed, which decompresses in a few microseconds.
    public init(blockSize: Int = 1024) {
        precondition((1...PlaceDatabase.largestBlock).contains(blockSize), "a block holds from 1 to 65,536 ranges")
        self.blockSize = blockSize
    }

    /// A range of addresses in a town or city ("FR", "Île-de-France", "Paris"), at a point given in degrees. A range
    /// without a city, or at a point off the globe, has no place, as a gap between ranges has none.
    public mutating func add(from first: String, to last: String, country: String, region: String = "", city: String,
                             latitude: Double, longitude: Double) {
        guard let first = IPAddress(first), let last = IPAddress(last), first.isIPv4 == last.isIPv4 else { return }
        let latitude = (latitude * 10_000).rounded(), longitude = (longitude * 10_000).rounded()
        guard abs(latitude) <= 900_000, abs(longitude) <= 1_800_000 else { return }
        let letters = Array(country.uppercased().utf8)
        let code = letters.count == 2 && letters.allSatisfy({ (65...90).contains($0) }) && letters != [90, 90]
            ? UInt16(letters[0]) << 8 | UInt16(letters[1]) : 0
        let place = Place(country: code, region: region.trimmingCharacters(in: .whitespaces), city: city.trimmingCharacters(in: .whitespaces))
        let location = location(Location(place: place, latitude: Int32(latitude), longitude: Int32(longitude)))
        add(isIPv4: first.isIPv4, first: GeoDatabase.key(first), last: GeoDatabase.key(last), location: location)
    }

    /// DB-IP's "IP to City Lite" list: first, last, continent, country, region, city, latitude and longitude. Rows
    /// without a city add nothing. Returns how many rows were read.
    @discardableResult
    public mutating func addDBIP(_ csv: Data) -> Int {
        var rows = 0
        DBIPCSV.forEachRow(in: csv) { row in
            guard row.count >= 8, let first = row.address(0), let last = row.address(1), first.isIPv4 == last.isIPv4 else { return }
            rows += 1
            guard let latitude = row.tenThousandths(6), let longitude = row.tenThousandths(7) else { return }
            let place = Place(country: row.country(3), region: row.text(4), city: row.text(5))
            let location = location(Location(place: place, latitude: latitude, longitude: longitude))
            add(isIPv4: first.isIPv4, first: first.key, last: last.key, location: location)
        }
        return rows
    }

    /// The location's number, given one when it's new; 0 (none) without a city, or off the globe.
    private mutating func location(_ location: Location) -> UInt32 {
        guard !location.place.city.isEmpty, (-900_000...900_000).contains(location.latitude),
              (-1_800_000...1_800_000).contains(location.longitude) else { return 0 }
        if let known = locationIndex[location] { return known }
        let place: UInt32
        if let known = placeIndex[location.place] {
            place = known
        } else {
            let code = location.place.country
            let country = code == 0 ? "" : String(decoding: [UInt8(code >> 8), UInt8(code & 0xFF)], as: UTF8.self)
            let entry = (name(country), name(location.place.region), name(location.place.city))
            place = UInt32(places.count)
            places.append(entry)
            placeIndex[location.place] = place
        }
        let number = UInt32(locations.count)
        locations.append((location.latitude, location.longitude, place))
        locationIndex[location] = number
        return number
    }

    private mutating func name(_ text: String) -> UInt32 {
        if let known = nameIndex[text] { return known }
        let number = UInt32(names.count)
        names.append(text)
        nameIndex[text] = number
        return number
    }

    /// Ranges without a place are left out: the gaps they leave say the same.
    private mutating func add(isIPv4: Bool, first: UInt64, last: UInt64, location: UInt32) {
        guard location != 0, first <= last else { return }
        if isIPv4 {
            GeoDatabaseBuilder.append((first, last, location), to: &v4)
        } else {
            GeoDatabaseBuilder.append((first, last, location), to: &v6)
        }
    }

    /// The file, saying when it was built.
    public func build(date: Date = Date()) -> Data {
        let v4Ranges = GeoDatabaseBuilder.flatten(v4, none: UInt32(0), max: UInt64(UInt32.max))
        let v6Ranges = GeoDatabaseBuilder.flatten(v6, none: UInt32(0), max: UInt64.max)
        let scratch = UnsafeMutableRawPointer.allocate(byteCount: max(compression_encode_scratch_buffer_size(COMPRESSION_LZFSE), 1), alignment: 16)
        defer { scratch.deallocate() }
        var blocks = Data()
        func compress(_ ranges: [(UInt64, UInt32)]) -> (starts: [UInt64], offsets: [UInt32]) {
            var starts: [UInt64] = []
            var offsets = [UInt32(blocks.count)]
            var bytes: [UInt8] = []
            for first in stride(from: 0, to: ranges.count, by: blockSize) {
                let block = ranges[first..<min(first + blockSize, ranges.count)]
                bytes.removeAll(keepingCapacity: true)
                var previous = block[first].0
                for range in block.dropFirst() {
                    Self.appendLEB128(range.0 - previous, to: &bytes)
                    previous = range.0
                }
                for range in block { Self.appendLEB128(UInt64(range.1), to: &bytes) }
                blocks.append(contentsOf: Self.lzfse(bytes, scratch: scratch))
                starts.append(block[first].0)
                offsets.append(UInt32(blocks.count))
            }
            return (starts, offsets)
        }
        let v4Index = compress(v4Ranges)
        let v6Index = compress(v6Ranges)
        let nameData = names.map { Array($0.utf8) }
        var out = Data(PlaceDatabase.magic)
        out.reserveCapacity(PlaceDatabase.headerSize + locations.count * 12 + places.count * 12 + names.count * 20 + blocks.count
                            + (v4Index.starts.count + v6Index.starts.count) * 12 + 8)
        func put<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { out.append(contentsOf: $0) } }
        put(Int64(date.timeIntervalSince1970))
        for count in [blockSize, v4Ranges.count, v6Ranges.count, locations.count, places.count, names.count,
                      nameData.reduce(0) { $0 + $1.count }, blocks.count] {
            put(UInt32(count))
        }
        for start in v4Index.starts { put(UInt32(start)) }
        for offset in v4Index.offsets { put(offset) }
        for start in v6Index.starts { put(start) }
        for offset in v6Index.offsets { put(offset) }
        for location in locations {
            put(location.latitude)
            put(location.longitude)
            put(location.place)
        }
        for place in places {
            put(place.country)
            put(place.region)
            put(place.city)
        }
        var end: UInt32 = 0
        put(end)
        for name in nameData {
            end += UInt32(name.count)
            put(end)
        }
        for name in nameData { out.append(contentsOf: name) }
        out.append(blocks)
        return out
    }

    private static func appendLEB128(_ value: UInt64, to bytes: inout [UInt8]) {
        var value = value
        while value >= 0x80 {
            bytes.append(UInt8(truncatingIfNeeded: value) | 0x80)
            value >>= 7
        }
        bytes.append(UInt8(value))
    }

    /// LZFSE never makes bytes much longer: what doesn't compress is stored as it is, with a few bytes around it.
    private static func lzfse(_ bytes: [UInt8], scratch: UnsafeMutableRawPointer) -> [UInt8] {
        var compressed = [UInt8](repeating: 0, count: bytes.count + 1024)
        let size = bytes.withUnsafeBufferPointer { input in
            compressed.withUnsafeMutableBufferPointer { output in
                compression_encode_buffer(output.baseAddress!, output.count, input.baseAddress!, input.count, scratch, COMPRESSION_LZFSE)
            }
        }
        precondition(size > 0, "LZFSE couldn't compress a block")
        return Array(compressed[..<size])
    }
}
