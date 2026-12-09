import Foundation
import GuardDogKit
import Observation

/// GuardDog's own settings: the choices made in its Settings window, kept where GuardDog Helper and the `guarddog`
/// command reach them too, and what its windows remember, kept in its own defaults.
@Observable
@MainActor
final class AppSettings {
    /// GuardDog's own defaults: what its windows remember.
    @ObservationIgnored private let defaults: UserDefaults
    /// The defaults GuardDog shares with GuardDog Helper and `guarddog`: the choices made in Settings.
    @ObservationIgnored private let sharedDefaults: UserDefaults
    /// While a change made elsewhere (`guarddog settings`) is read: it's kept already.
    @ObservationIgnored private var readingChange = false
    /// Called when `guarddog settings` (or another copy of GuardDog) changed the choices made in Settings, with what they
    /// were and what they are now.
    @ObservationIgnored var preferencesChangedElsewhere: ((AppPreferences, AppPreferences) -> Void)?

    /// How the Monitor orders apps and hosts.
    var order: TrafficOrder {
        didSet { defaults.set(order.rawValue, forKey: Keys.order) }
    }

    /// How the Monitor's list is arranged.
    var grouping: TrafficGrouping {
        didSet { defaults.set(grouping.rawValue, forKey: Keys.grouping) }
    }

    /// The choices made in Settings that are GuardDog's own (not the filter's, nor GuardDog Helper's).
    var preferences: AppPreferences {
        didSet { if !readingChange, preferences != oldValue { preferences.save(to: sharedDefaults) } }
    }

    /// Whether GuardDog downloads and installs new versions as it opens (Settings ▸ General ▸ Automatic Updates).
    var automaticUpdates: Bool {
        didSet {
            guard !readingChange, automaticUpdates != oldValue else { return }
            sharedDefaults.set(automaticUpdates, forKey: AppPreferences.automaticUpdatesKey)
            DistributedNotificationCenter.default().postNotificationName(AppPreferences.changedNotification, object: nil, userInfo: nil,
                                                                         deliverImmediately: true)
        }
    }

    /// Whether GuardDog Helper opens at login, for the menu bar and the alerts.
    var helperAtLogin: Bool {
        get { preferences.helperAtLogin }
        set { preferences.helperAtLogin = newValue }
    }

    /// Whether the Monitor lists connections to the local network (the filter bar's switch starts from this).
    var showsLocalNetwork: Bool {
        get { preferences.showsLocalNetwork }
        set { preferences.showsLocalNetwork = newValue }
    }

    /// What the list's traffic meters show.
    var meterStyle: MeterStyle {
        get { preferences.meterStyle }
        set { preferences.meterStyle = newValue }
    }

    /// Rates in bytes or bits a second.
    var rateUnit: RateUnit {
        get { preferences.rateUnit }
        set { preferences.rateUnit = newValue }
    }

    /// Where the map's lines start: a place chosen on the map, or a country's middle chosen in Settings (longitude,
    /// latitude); nil finds this Mac by its public address (Automatic). Choosing a place turns Use Location Services off.
    var myLocation: [Double]? {
        get { preferences.myLocation }
        set {
            preferences.myLocation = newValue.flatMap(AppPreferences.place)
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
    var mapStyle: MonitorMapStyle {
        get { preferences.mapStyle }
        set { preferences.mapStyle = newValue }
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
            if helper != oldValue { helper.save(to: sharedDefaults) }
            // Turned off, where the Mac is is forgotten at once (GuardDog Helper forgets it too, if it's running).
            if oldValue.usesLocationServices, !helper.usesLocationServices { ServicesLocation.save(.waiting, to: sharedDefaults) }
        }
    }

    /// What GuardDog's windows remember, in its own defaults. (The choices made in Settings were kept here too, before
    /// `AppPreferences`: see `AppPreferences.earlierKeys`.)
    private enum Keys {
        static let order = "MonitorOrder"
        static let grouping = "MonitorGrouping"
        static let publicPlace = "MonitorPublicPlace"
        static let drawer = "MonitorDrawer"
        static let monitorLayout = "MonitorLayout"
        static let statisticsRange = "MonitorStatisticsRange"
        static let floatsOnTop = "MainWindowFloatsOnTop"
        static let sidebarStyle = "MainWindowSidebarStyle"
        static let sidebarWidth = "MainWindowSidebarWidth"
        static let sidebarHidden = "MainWindowSidebarHidden"
        static let inspectorShown = "MainWindowInspectorShown"
    }

    /// `sharedDefaults`: where the choices made in Settings are kept, GuardDog Helper's included, if not the defaults the
    /// app, the helper and `guarddog` share. The choices an earlier GuardDog kept in `defaults` are read over once.
    init(defaults: UserDefaults, sharedDefaults: UserDefaults? = nil) {
        let shared = sharedDefaults ?? HelperPreferences.sharedDefaults
        self.defaults = defaults
        self.sharedDefaults = shared
        helper = HelperPreferences.load(from: shared)
        preferences = AppPreferences.load(from: shared, earlier: defaults)
        AppPreferences.moveAutomaticUpdates(to: shared, from: defaults)
        automaticUpdates = AppPreferences.automaticUpdates(in: shared)
        order = defaults.string(forKey: Keys.order).flatMap(TrafficOrder.init) ?? .name
        grouping = defaults.string(forKey: Keys.grouping).flatMap(TrafficGrouping.init) ?? .app
        publicPlace = defaults.data(forKey: Keys.publicPlace).flatMap { try? JSONDecoder().decode(PublicPlace.self, from: $0) }
            .map { .found($0) } ?? .notLooked
        // Never set: open. Closed: "closed", which isn't a tab. A drawer left at the map (before the map had a view of its
        // own) opens at the log.
        drawer = defaults.string(forKey: Keys.drawer) == Self.closedDrawer ? nil : DrawerTab.log
        monitorLayout = defaults.string(forKey: Keys.monitorLayout).flatMap(MonitorLayout.init) ?? MonitorLayout.map
        statisticsRange = defaults.string(forKey: Keys.statisticsRange).flatMap(StatisticsRange.init) ?? StatisticsRange.day
        floatsOnTop = defaults.bool(forKey: Keys.floatsOnTop)
        sidebarStyle = defaults.string(forKey: Keys.sidebarStyle).flatMap(SidebarStyle.init) ?? SidebarStyle.minimized
        sidebarWidth = defaults.object(forKey: Keys.sidebarWidth) as? Double ?? Double(SidebarController.initialWidth)
        sidebarHidden = defaults.bool(forKey: Keys.sidebarHidden)
        inspectorShown = defaults.bool(forKey: Keys.inspectorShown)
        servicesLocation = ServicesLocation.load(from: shared)
        DistributedNotificationCenter.default().addObserver(forName: ServicesLocation.changedNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let stored = ServicesLocation.load(from: self.sharedDefaults)
                if stored != self.servicesLocation { self.servicesLocation = stored }
            }
        }
        // GuardDog Helper changes them too (its panel's sound switch), and so does `guarddog settings`.
        DistributedNotificationCenter.default().addObserver(forName: HelperPreferences.changedNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let stored = HelperPreferences.load(from: self.sharedDefaults)
                if stored != self.helper { self.helper = stored }
            }
        }
        DistributedNotificationCenter.default().addObserver(forName: AppPreferences.changedNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.readPreferences() }
        }
    }

    /// Reads the choices made in Settings again, after `guarddog settings` changed them: they're kept already, so they
    /// aren't written again.
    func readPreferences() {
        let stored = AppPreferences.load(from: sharedDefaults)
        let updates = AppPreferences.automaticUpdates(in: sharedDefaults)
        guard stored != preferences || updates != automaticUpdates else { return }
        let old = preferences
        readingChange = true
        if stored != preferences { preferences = stored }
        if updates != automaticUpdates { automaticUpdates = updates }
        readingChange = false
        if stored != old { preferencesChangedElsewhere?(old, stored) }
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
