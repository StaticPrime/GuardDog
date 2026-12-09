import CoreLocation
import CoreWLAN
import Foundation

/// The name of the Wi-Fi network the Mac is on, for naming the networks GuardDog switches profiles by. macOS gives it only
/// to apps Location Services allows, so it's read only when Settings asks for Wi-Fi names, and macOS asks the person
/// the first time. Where the Mac is isn't asked for here (`MyLocation` asks, for the map, when Settings says to).
@MainActor
final class WiFiNames: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private(set) var isWanted = false
    /// The name, each time it may have changed (nil: not on Wi-Fi, or not allowed).
    var onName: ((String?) -> Void)?

    override init() {
        super.init()
        manager.delegate = self
    }

    func setWanted(_ wanted: Bool) {
        isWanted = wanted
        guard wanted else { return }
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        } else {
            report()
        }
    }

    private var isAllowed: Bool {
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorized: true
        default: false
        }
    }

    /// The Wi-Fi network's name now, when it may be read.
    var current: String? {
        guard isWanted, isAllowed else { return nil }
        return CWWiFiClient.shared().interface()?.ssid()
    }

    func report() {
        guard isWanted else { return }
        onName?(current)
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated { report() }
    }
}
