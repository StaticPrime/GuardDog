import Foundation
import GuardDogKit

/// Where Location Services says the Mac is, as GuardDog Helper hands it to GuardDog's app for the map (Settings ▸ Monitor
/// ▸ Use Location Services): a place rounded to a tenth of a degree, kept in the defaults the two share, and never sent
/// anywhere. While the setting is off, nothing is kept.
enum ServicesLocation {
    /// What GuardDog Helper last found.
    enum Standing: Equatable {
        /// Not asked yet, or waiting for Location Services.
        case waiting
        case located(CoarseLocation)
        /// macOS doesn't let GuardDog Helper use Location Services.
        case notAllowed
    }

    private static let placeKey = LocationServicesPlace.key
    private static let notAllowedKey = LocationServicesPlace.notAllowedKey
    /// Posted (with no details: the sandbox drops them) when GuardDog Helper finds a place, or can't, or it's forgotten
    /// (`guarddog settings` forgets it too).
    static let changedNotification = LocationServicesPlace.changedNotification

    static func load(from defaults: UserDefaults = HelperPreferences.sharedDefaults) -> Standing {
        if let place = (defaults.array(forKey: placeKey) as? [Double]).flatMap(CoarseLocation.init) { return .located(place) }
        return defaults.bool(forKey: notAllowedKey) ? .notAllowed : .waiting
    }

    /// Keeps what GuardDog Helper found (nil: forget it), and tells the app.
    static func save(_ standing: Standing, to defaults: UserDefaults = HelperPreferences.sharedDefaults) {
        guard load(from: defaults) != standing else { return }
        switch standing {
        case .waiting:
            defaults.removeObject(forKey: placeKey)
            defaults.removeObject(forKey: notAllowedKey)
        case let .located(place):
            defaults.set(place.pair, forKey: placeKey)
            defaults.removeObject(forKey: notAllowedKey)
        case .notAllowed:
            defaults.removeObject(forKey: placeKey)
            defaults.set(true, forKey: notAllowedKey)
        }
        DistributedNotificationCenter.default().postNotificationName(changedNotification, object: nil, userInfo: nil, deliverImmediately: true)
    }
}
