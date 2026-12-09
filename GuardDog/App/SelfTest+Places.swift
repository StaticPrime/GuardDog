#if DEBUG
import GuardDogKit

extension SelfTest {
    /// Towns and cities: the sample's addresses keep the places it made up for them, and, when the build has places.dat
    /// (Tools/fetch-data.sh makes it), real addresses are placed from it as in a run without the sample traffic.
    static func checkPlaces(_ app: AppModel) {
        let sample = app.monitor.geo.lookup("198.51.100.40")
        check("the sample's addresses keep their made-up places", sample.place?.city == "Frankfurt am Main", sample.place?.title ?? "none")
        // A copy built without the offline data has nothing more to check.
        guard PlaceDatabase.bundled() != nil else { return }
        let geo = GeoLookup.bundled(sample: false)
        let placed = ["1.1.1.1", "9.9.9.9", "2606:4700:4700::1111"].compactMap { address in
            geo.lookup(address).place.map { "\(address) \($0.title)" }
        }
        check("without the sample, real addresses are placed in towns and cities from the bundled places.dat", placed.count >= 2,
              placed.joined(separator: "; "))
        check("a private address has no town or city", geo.lookup("192.168.1.1").place == nil)
    }
}
#endif
