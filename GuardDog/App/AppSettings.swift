import Foundation
import GuardDogKit
import Observation

/// GuardDog's own settings, kept in its defaults.
@Observable
@MainActor
final class AppSettings {
    @ObservationIgnored private let defaults: UserDefaults

    /// How the Monitor orders apps and hosts.
    var order: TrafficOrder {
        didSet { defaults.set(order.rawValue, forKey: Keys.order) }
    }

    /// Whether GuardDog Helper opens at login, for the menu bar and the alerts.
    var helperAtLogin: Bool {
        didSet { defaults.set(helperAtLogin, forKey: Keys.helperAtLogin) }
    }

    private enum Keys {
        static let order = "MonitorOrder"
        static let helperAtLogin = "HelperAtLogin"
    }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        order = defaults.string(forKey: Keys.order).flatMap(TrafficOrder.init) ?? .name
        helperAtLogin = defaults.object(forKey: Keys.helperAtLogin) as? Bool ?? true
    }
}
