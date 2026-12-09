// Turns the offline data GuardDog ships with into the compact forms it reads, for Tools/fetch-data.sh:
//
//   guarddog-data geo <dbip-country.csv> <ip2asn.tsv> <geo.dat>
//   guarddog-data map <countries.geojson> <world.json> [<detailed countries.geojson>]
//   guarddog-data lookup <geo.dat> <address>…
import Foundation
import GuardDogKit

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("guarddog-data: \(message)\n".utf8))
    exit(1)
}

func lines(_ path: String) -> [Substring] {
    guard let data = FileManager.default.contents(atPath: path) else { fail("can't read \(path)") }
    return String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
}

let arguments = CommandLine.arguments.dropFirst()
switch arguments.first {
case "geo":
    let paths = Array(arguments.dropFirst())
    guard paths.count == 3 else { fail("usage: guarddog-data geo <dbip-country.csv> <ip2asn.tsv> <geo.dat>") }
    var builder = GeoDatabaseBuilder()
    var countries = 0, networks = 0
    // DB-IP: first,last,country
    for line in lines(paths[0]) {
        let fields = line.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\" ")) }
        guard fields.count >= 3 else { continue }
        builder.addCountry(from: fields[0], to: fields[1], country: fields[2])
        countries += 1
    }
    // IPtoASN: first, last, AS number, country, description (tab-separated).
    for line in lines(paths[1]) {
        let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard fields.count >= 5, let asn = UInt32(fields[2]) else { continue }
        builder.addNetwork(from: fields[0], to: fields[1], asn: asn, organization: fields[4])
        networks += 1
    }
    let data = builder.build()
    do { try data.write(to: URL(fileURLWithPath: paths[2])) } catch { fail("can't write \(paths[2]): \(error)") }
    let database = try GeoDatabase(data: data)
    print("geo: \(countries) country ranges and \(networks) network ranges → \(database.rangeCount) entries, \(data.count / 1024) KB")
case "map":
    let paths = Array(arguments.dropFirst())
    guard paths.count == 2 || paths.count == 3 else { fail("usage: guarddog-data map <countries.geojson> <world.json> [<detailed countries.geojson>]") }
    guard let data = FileManager.default.contents(atPath: paths[0]) else { fail("can't read \(paths[0])") }
    var map = try WorldMap.fromNaturalEarth(data)
    // The small countries the coarse map leaves out, from the detailed one.
    if paths.count == 3 {
        guard let detailed = FileManager.default.contents(atPath: paths[2]) else { fail("can't read \(paths[2])") }
        map = map.filledIn(from: try WorldMap.fromNaturalEarth(detailed))
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let json = try encoder.encode(map)
    do { try json.write(to: URL(fileURLWithPath: paths[1])) } catch { fail("can't write \(paths[1]): \(error)") }
    print("map: \(map.countries.count) countries, \(json.count / 1024) KB")
case "lookup":
    let values = Array(arguments.dropFirst())
    guard values.count >= 2 else { fail("usage: guarddog-data lookup <geo.dat> <address>…") }
    let database = try GeoDatabase(contentsOf: URL(fileURLWithPath: values[0]))
    for address in values.dropFirst() {
        let info = database.lookup(address)
        print("\(address): \(info.country ?? "-") AS\(info.asn.map(String.init) ?? "-") \(info.organization ?? "-")")
    }
default:
    fail("usage: guarddog-data geo|map|lookup …")
}
