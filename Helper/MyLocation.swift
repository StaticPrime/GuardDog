import AppKit
import CoreLocation
import GuardDogKit

/// Roughly where the Mac is, for the map's lines, while Settings ▸ Monitor ▸ Use Location Services is on. GuardDog Helper
/// asks Location Services as it starts, when the Mac joins another network or wakes, rounds what it hears to a tenth of
/// a degree (a town, not a street), and hands that to GuardDog's app through the defaults they share
/// (`ServicesLocation`). It never leaves the Mac, and it's forgotten when the setting is turned off.
@MainActor
final class MyLocation: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private(set) var isWanted = false
    private var lastAsked: Date?
    /// How often it asks again at most, unless something says the Mac may have moved.
    private static let interval: TimeInterval = 10 * 60

    override init() {
        super.init()
        manager.delegate = self
        // A town is plenty: the coarsest accuracy there is.
        manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
    }

    func setWanted(_ wanted: Bool) {
        guard wanted != isWanted else { return }
        isWanted = wanted
        if wanted {
            refresh(force: true)
        } else {
            lastAsked = nil
            ServicesLocation.save(.waiting)
        }
    }

    /// Asks Location Services where the Mac is: at once when `force` (it may have moved), else at most every ten
    /// minutes. The first time, macOS asks the person.
    func refresh(force: Bool = false) {
        guard isWanted else { return }
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .restricted, .denied:
            ServicesLocation.save(.notAllowed)
        default:
            if !force, let lastAsked, Date().timeIntervalSince(lastAsked) < Self.interval { return }
            lastAsked = Date()
            manager.requestLocation()
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let coordinate = locations.last?.coordinate else { return }
        let longitude = coordinate.longitude, latitude = coordinate.latitude
        MainActor.assumeIsolated {
            guard isWanted, let place = CoarseLocation(longitude: longitude, latitude: latitude) else { return }
            ServicesLocation.save(.located(place))
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        // Not known just now (no Wi-Fi networks around, say): the last place stays, and it's asked again later. Turned
        // down is said.
        guard (error as? CLError)?.code == .denied else { return }
        MainActor.assumeIsolated {
            if isWanted { ServicesLocation.save(.notAllowed) }
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated { refresh(force: true) }
    }
}
