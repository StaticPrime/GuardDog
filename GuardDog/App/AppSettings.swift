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

    /// Where the map's lines start: a place chosen on the map, or a country's middle chosen in Settings (longitude,
    /// latitude); nil finds this Mac by its public address (Automatic). Choosing a place turns Use Location Services off.
    var myLocation: [Double]? {
        didSet {
            defaults.set(myLocation, forKey: Keys.myLocation)
            if helper.usesLocationServices { helper.usesLocationServices = false }
        }
    }

    /// Where Location Services says the Mac is, as GuardDog Helper last heard (Use Location Services).
    private(set) var servicesLocation: ServicesLocation.Standing = .waiting

    /// Where this Mac's public address puts it, for My location ▸ Automatic, as `MyPlace` last found. A place found is
    /// kept (its point and names, never the address), so the map starts there the next time GuardDog opens; an answer
    /// that places nothing forgets it.
    var publicPlace: MyPlace.Standing {
        didSet {
            switch publicPlace {
            case let .found(place): defaults.set(try? JSONEncoder().encode(place), forKey: Keys.publicPlace)
            case .unknown: defaults.removeObject(forKey: Keys.publicPlace)
            case .notLooked, .looking: break
            }
        }
    }

    /// Where the map's lines start, and what put them there: where Location Services says the Mac is while Use Location
    /// Services is on and it has said, else the place chosen on the map or the country chosen in Settings, else where
    /// this Mac's public address puts it, else the middle of the country set in macOS's Language & Region settings.
    var mapHome: MapHome? {
        var services: CoarseLocation?
        if helper.usesLocationServices, case let .located(place) = servicesLocation { services = place }
        return MapHome.resolve(locationServices: services, chosen: myLocation, publicPlace: publicPlace.place,
                               region: Locale.current.region?.identifier)
    }

    /// Where the map's lines start, as longitude and latitude (`mapHome`); nil for the country set in macOS.
    var mapLocation: [Double]? {
        guard let home = mapHome, home.source != .region else { return nil }
        return [home.longitude, home.latitude]
    }

    /// Whether the log under the Details list is open: open until someone closes it.
    var drawer: DrawerTab? {
        didSet { defaults.set(drawer?.rawValue ?? Self.closedDrawer, forKey: Keys.drawer) }
    }

    /// What the Monitor's main area shows for connections: the map, the details (chart, list and drawer) or the
    /// statistics. The map until someone chooses otherwise.
    var monitorLayout: MonitorLayout {
        didSet { defaults.set(monitorLayout.rawValue, forKey: Keys.monitorLayout) }
    }

    /// What `drawer` is kept as while the drawer is closed, so a closed drawer stays closed.
    private static let closedDrawer = "closed"

    /// How the map is drawn: Apple Maps' standard look, a muted one, or satellite pictures with the names on them.
    var mapStyle: MapStyle {
        didSet { defaults.set(mapStyle.rawValue, forKey: Keys.mapStyle) }
    }

    /// How far back the Monitor's Statistics look: the last 24 hours until someone chooses otherwise.
    var statisticsRange: StatisticsRange {
        didSet { defaults.set(statisticsRange.rawValue, forKey: Keys.statisticsRange) }
    }

    /// Whether the main window floats above other apps' windows (Window ▸ Float on Top).
    var floatsOnTop: Bool {
        didSet { defaults.set(floatsOnTop, forKey: Keys.floatsOnTop) }
    }

    /// How the main window's sidebar shows: its icons alone, in a narrow rail (until someone chooses otherwise), or its
    /// icons with their names and counts. The toolbar's Sidebar button switches between them.
    var sidebarStyle: SidebarStyle {
        didSet { defaults.set(sidebarStyle.rawValue, forKey: Keys.sidebarStyle) }
    }

    /// How wide the full sidebar was, so it comes back as wide after the rail.
    var sidebarWidth: Double {
        didSet { defaults.set(sidebarWidth, forKey: Keys.sidebarWidth) }
    }

    /// Whether View ▸ Hide Sidebar hid the sidebar: it stays hidden the next time GuardDog opens, until it's shown again.
    var sidebarHidden: Bool {
        didSet { defaults.set(sidebarHidden, forKey: Keys.sidebarHidden) }
    }

    /// Whether the inspector is open: closed until someone opens it, then open or closed as it was left, the next time
    /// GuardDog opens too.
    var inspectorShown: Bool {
        didSet { defaults.set(inspectorShown, forKey: Keys.inspectorShown) }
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
        static let publicPlace = "MonitorPublicPlace"
        static let drawer = "MonitorDrawer"
        static let monitorLayout = "MonitorLayout"
        static let mapStyle = "MonitorMapStyle"
        static let statisticsRange = "MonitorStatisticsRange"
        static let floatsOnTop = "MainWindowFloatsOnTop"
        static let sidebarStyle = "MainWindowSidebarStyle"
        static let sidebarWidth = "MainWindowSidebarWidth"
        static let sidebarHidden = "MainWindowSidebarHidden"
        static let inspectorShown = "MainWindowInspectorShown"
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
        publicPlace = defaults.data(forKey: Keys.publicPlace).flatMap { try? JSONDecoder().decode(PublicPlace.self, from: $0) }
            .map { .found($0) } ?? .notLooked
        // Never set: open. Closed: "closed", which isn't a tab. A drawer left at the map (before the map had a view of its
        // own) opens at the log.
        drawer = defaults.string(forKey: Keys.drawer) == Self.closedDrawer ? nil : DrawerTab.log
        monitorLayout = defaults.string(forKey: Keys.monitorLayout).flatMap(MonitorLayout.init) ?? MonitorLayout.map
        mapStyle = defaults.string(forKey: Keys.mapStyle).flatMap(MapStyle.init) ?? MapStyle.standard
        statisticsRange = defaults.string(forKey: Keys.statisticsRange).flatMap(StatisticsRange.init) ?? StatisticsRange.day
        floatsOnTop = defaults.bool(forKey: Keys.floatsOnTop)
        sidebarStyle = defaults.string(forKey: Keys.sidebarStyle).flatMap(SidebarStyle.init) ?? SidebarStyle.minimized
        sidebarWidth = defaults.object(forKey: Keys.sidebarWidth) as? Double ?? Double(SidebarController.initialWidth)
        sidebarHidden = defaults.bool(forKey: Keys.sidebarHidden)
        inspectorShown = defaults.bool(forKey: Keys.inspectorShown)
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

/// What the Monitor's main area shows while the sidebar shows connections.
enum MonitorLayout: String, CaseIterable {
    /// The map, with the apps and their connections beside it.
    case map
    /// The chart, the list of apps and connections, and the log under it.
    case details
    /// Charts of the traffic and what was decided.
    case statistics

    var title: String {
        switch self {
        case .map: "Map"
        case .details: "Details"
        case .statistics: "Statistics"
        }
    }

    var symbol: String {
        switch self {
        case .map: "map"
        case .details: "list.bullet.below.rectangle"
        case .statistics: "chart.bar.xaxis"
        }
    }
}

/// The main window's sidebar: its icons alone, or its icons with their names.
enum SidebarStyle: String, CaseIterable {
    /// A narrow rail of icons, each named in its tooltip.
    case minimized
    /// The icons with their names and counts.
    case full
}

/// The drawer under the Details list: the log. (The map has a view of its own.)
enum DrawerTab: String, CaseIterable {
    case log

    var title: String { "Log" }
}
