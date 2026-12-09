import Foundation
import GuardDogKit
import Observation

/// GuardDog's own settings, kept in its defaults.
@Observable
@MainActor
final class AppSettings {
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let helperDefaults: UserDefaults

    /// How the Monitor orders apps and hosts.
    var order: TrafficOrder {
        didSet { defaults.set(order.rawValue, forKey: Keys.order) }
    }

    /// How the Monitor's list is arranged.
    var grouping: TrafficGrouping {
        didSet { defaults.set(grouping.rawValue, forKey: Keys.grouping) }
    }

    /// Whether GuardDog Helper opens at login, for the menu bar and the alerts.
    var helperAtLogin: Bool {
        didSet { defaults.set(helperAtLogin, forKey: Keys.helperAtLogin) }
    }

    /// Whether the Monitor lists connections to the local network (the filter bar's switch starts from this).
    var showsLocalNetwork: Bool {
        didSet { defaults.set(showsLocalNetwork, forKey: Keys.showsLocalNetwork) }
    }

    /// What the list's traffic meters show.
    var meterStyle: MeterStyle {
        didSet { defaults.set(meterStyle.rawValue, forKey: Keys.meterStyle) }
    }

    /// Rates in bytes or bits a second.
    var rateUnit: RateUnit {
        didSet { defaults.set(rateUnit.rawValue, forKey: Keys.rateUnit) }
    }

    /// Where the map's lines start: a place chosen on the map (longitude, latitude), else the country set in macOS's
    /// Language & Region settings. Choosing a place turns Use Location Services off.
    var myLocation: [Double]? {
        didSet {
            defaults.set(myLocation, forKey: Keys.myLocation)
            if helper.usesLocationServices { helper.usesLocationServices = false }
        }
    }

    /// Where Location Services says the Mac is, as GuardDog Helper last heard (Use Location Services).
    private(set) var servicesLocation: ServicesLocation.Standing = .waiting

    /// Where the map's lines start: where Location Services says the Mac is while Use Location Services is on and it
    /// has said, else the place chosen on the map (nil: the country set in macOS).
    var mapLocation: [Double]? {
        if helper.usesLocationServices, case let .located(place) = servicesLocation { return place.pair }
        return myLocation
    }

    /// Whether the drawer under the list (the map or the log) is open, and which it shows.
    var drawer: DrawerTab? {
        didSet { defaults.set(drawer?.rawValue, forKey: Keys.drawer) }
    }

    /// Whether the main window floats above other apps' windows (Window ▸ Float on Top).
    var floatsOnTop: Bool {
        didSet { defaults.set(floatsOnTop, forKey: Keys.floatsOnTop) }
    }

    /// How GuardDog Helper shows itself and what it tells people about: kept where the helper reads it.
    var helper: HelperPreferences {
        didSet {
            if helper != oldValue { helper.save(to: helperDefaults) }
            // Turned off, where the Mac is is forgotten at once (GuardDog Helper forgets it too, if it's running).
            if oldValue.usesLocationServices, !helper.usesLocationServices { ServicesLocation.save(.waiting, to: helperDefaults) }
        }
    }

    private enum Keys {
        static let order = "MonitorOrder"
        static let grouping = "MonitorGrouping"
        static let helperAtLogin = "HelperAtLogin"
        static let showsLocalNetwork = "MonitorShowsLocalNetwork"
        static let meterStyle = "MonitorMeterStyle"
        static let rateUnit = "MonitorRateUnit"
        static let myLocation = "MonitorMyLocation"
        static let drawer = "MonitorDrawer"
        static let floatsOnTop = "MainWindowFloatsOnTop"
    }

    /// `helperDefaults`: where GuardDog Helper's preferences are kept, if not the defaults the app and the helper share.
    init(defaults: UserDefaults, helperDefaults: UserDefaults? = nil) {
        self.defaults = defaults
        self.helperDefaults = helperDefaults ?? HelperPreferences.sharedDefaults
        helper = HelperPreferences.load(from: helperDefaults ?? HelperPreferences.sharedDefaults)
        order = defaults.string(forKey: Keys.order).flatMap(TrafficOrder.init) ?? .name
        grouping = defaults.string(forKey: Keys.grouping).flatMap(TrafficGrouping.init) ?? .app
        helperAtLogin = defaults.object(forKey: Keys.helperAtLogin) as? Bool ?? true
        showsLocalNetwork = defaults.object(forKey: Keys.showsLocalNetwork) as? Bool ?? true
        meterStyle = defaults.string(forKey: Keys.meterStyle).flatMap(MeterStyle.init) ?? .rate
        rateUnit = defaults.string(forKey: Keys.rateUnit).flatMap(RateUnit.init) ?? .bytes
        myLocation = (defaults.array(forKey: Keys.myLocation) as? [Double]).flatMap { $0.count == 2 ? $0 : nil }
        drawer = defaults.string(forKey: Keys.drawer).flatMap(DrawerTab.init)
        floatsOnTop = defaults.bool(forKey: Keys.floatsOnTop)
        servicesLocation = ServicesLocation.load(from: self.helperDefaults)
        DistributedNotificationCenter.default().addObserver(forName: ServicesLocation.changedNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let stored = ServicesLocation.load(from: self.helperDefaults)
                if stored != self.servicesLocation { self.servicesLocation = stored }
            }
        }
        // GuardDog Helper changes them too (its panel's sound switch).
        DistributedNotificationCenter.default().addObserver(forName: HelperPreferences.changedNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let stored = HelperPreferences.load(from: self.helperDefaults)
                if stored != self.helper { self.helper = stored }
            }
        }
    }
}

/// What a row's traffic meter shows.
enum MeterStyle: String, CaseIterable {
    /// Data coming and going now.
    case rate
    /// All the data of the time shown.
    case total

    var title: String {
        switch self {
        case .rate: "Current Rate"
        case .total: "Total"
        }
    }
}

enum RateUnit: String, CaseIterable {
    case bytes, bits

    var title: String {
        switch self {
        case .bytes: "Bytes per Second"
        case .bits: "Bits per Second"
        }
    }

    /// "1.2 MB/s" or "9.6 Mbit/s".
    func string(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond >= 1 else { return "–" }
        switch self {
        case .bytes:
            return ByteCountFormatter.string(fromByteCount: Int64(bytesPerSecond), countStyle: .file) + "/s"
        case .bits:
            let bits = bytesPerSecond * 8
            let units = ["bit/s", "kbit/s", "Mbit/s", "Gbit/s"]
            var value = bits
            var unit = 0
            while value >= 1000, unit < units.count - 1 {
                value /= 1000
                unit += 1
            }
            return (value < 10 && unit > 0 ? String(format: "%.1f", value) : String(Int(value.rounded()))) + " " + units[unit]
        }
    }
}

/// The drawer under the Monitor's list.
enum DrawerTab: String, CaseIterable {
    case map, log

    var title: String {
        switch self {
        case .map: "Map"
        case .log: "Log"
        }
    }
}
