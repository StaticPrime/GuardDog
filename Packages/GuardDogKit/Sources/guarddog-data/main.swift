// Turns the offline data GuardDog ships with into the compact forms it reads, for Tools/fetch-data.sh:
//
//   guarddog-data geo <dbip-city.csv> <ip2asn.tsv> <geo.dat>
//   guarddog-data places <dbip-city.csv> <places.dat>
//   guarddog-data lookup <geo.dat> [<places.dat>] <address>…
//
// geo also reads DB-IP's country list ("IP to Country Lite") in place of its city list.
import Foundation
import GuardDogKit

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("guarddog-data: \(message)\n".utf8))
    exit(1)
}

/// A large file, read where it is rather than into memory.
func mapped(_ path: String) -> Data {
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .alwaysMapped) else { fail("can't read \(path)") }
    return data
}

func lines(_ path: String) -> [Substring] {
    guard let data = FileManager.default.contents(atPath: path) else { fail("can't read \(path)") }
    return String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
}

let arguments = CommandLine.arguments.dropFirst()
switch arguments.first {
case "geo":
    let paths = Array(arguments.dropFirst())
    guard paths.count == 3 else { fail("usage: guarddog-data geo <dbip-city.csv> <ip2asn.tsv> <geo.dat>") }
    var builder = GeoDatabaseBuilder()
    var networks = 0
    // DB-IP: first, last, continent, country, region, city, latitude, longitude (or first, last, country).
    let countries = builder.addDBIP(mapped(paths[0]))
    // IPtoASN: first, last, AS number, country, description (tab-separated).
    for line in lines(paths[1]) {
        let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard fields.count >= 5, let asn = UInt32(fields[2]) else { continue }
        builder.addNetwork(from: fields[0], to: fields[1], asn: asn, organization: fields[4])
        networks += 1
    }
    let data = builder.build()
    // Written whole and then moved into place, so a build copying Data/App never takes half a file.
    do { try data.write(to: URL(fileURLWithPath: paths[2]), options: .atomic) } catch { fail("can't write \(paths[2]): \(error)") }
    let database = try GeoDatabase(data: data)
    print("geo: \(countries) country ranges and \(networks) network ranges → \(database.rangeCount) entries, \(data.count / 1024) KB")
case "places":
    let paths = Array(arguments.dropFirst())
    guard paths.count == 2 else { fail("usage: guarddog-data places <dbip-city.csv> <places.dat>") }
    let started = Date()
    var builder = PlaceDatabaseBuilder()
    let rows = builder.addDBIP(mapped(paths[0]))
    let data = builder.build()
    do { try data.write(to: URL(fileURLWithPath: paths[1]), options: .atomic) } catch { fail("can't write \(paths[1]): \(error)") }
    let database = try PlaceDatabase(data: data)
    guard database.placeCount > 0 else { fail("\(paths[0]) has no towns or cities: is it DB-IP's IP to City Lite?") }
    print("places: \(rows) ranges → \(database.rangeCount) entries, \(database.locationCount) points in \(database.placeCount) towns "
        + "and cities, \(data.count / 1024) KB in \(String(format: "%.1f", Date().timeIntervalSince(started))) s")
case "lookup":
    let values = Array(arguments.dropFirst())
    guard values.count >= 2 else { fail("usage: guarddog-data lookup <geo.dat> [<places.dat>] <address>…") }
    let database = try GeoDatabase(contentsOf: URL(fileURLWithPath: values[0]))
    let places = values[1].hasSuffix(".dat") ? try PlaceDatabase(contentsOf: URL(fileURLWithPath: values[1])) : nil
    for address in values.dropFirst(places == nil ? 1 : 2) {
        let info = database.lookup(address)
        var line = "\(address): \(info.country ?? "-") AS\(info.asn.map(String.init) ?? "-") \(info.organization ?? "-")"
        if let places {
            line += places.lookup(address).map { " · \($0.title) (\($0.latitude), \($0.longitude))" } ?? " · -"
        }
        print(line)
    }
default:
    fail("usage: guarddog-data geo|places|lookup …")
}
