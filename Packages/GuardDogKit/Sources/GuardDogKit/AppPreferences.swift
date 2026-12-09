import Foundation

/// The choices people make in GuardDog's Settings window that are GuardDog's own (not the filter's, nor GuardDog
/// Helper's): kept as JSON in the defaults the app, its helper and the `guarddog` command share, so `guarddog settings`
/// reaches them, and read again by the app when they change. What the windows remember by themselves (the sidebar, the
/// layout, the inspector, the order) stays in the app's own defaults.
public struct AppPreferences: Codable, Equatable, Sendable {
    /// GuardDog Helper opens at login, for the menu bar and the alerts. Only GuardDog changes it: it registers the helper
    /// with macOS.
    public var helperAtLogin = true
    /// The Monitor lists connections to the local network (the filter bar's switch starts from this).
    public var showsLocalNetwork = true
    /// What the list's traffic meters show.
    public var meterStyle = MeterStyle.rate
    /// Rates in bytes or bits a second.
    public var rateUnit = RateUnit.bytes
    /// Where the map's lines start: a place chosen on the map, or a country's middle chosen in Settings (longitude,
    /// latitude); nil finds this Mac by its public address (Automatic).
    public var myLocation: [Double]?
    /// How the map is drawn.
    public var mapStyle = MonitorMapStyle.standard

    public init() {}

    public enum CodingKeys: String, CodingKey, CaseIterable {
        case helperAtLogin, showsLocalNetwork, meterStyle, rateUnit, myLocation, mapStyle
    }

    /// Reads preferences kept by any version: what can't be read takes its default.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AppPreferences()
        helperAtLogin = (try? values.decodeIfPresent(Bool.self, forKey: .helperAtLogin)) ?? defaults.helperAtLogin
        showsLocalNetwork = (try? values.decodeIfPresent(Bool.self, forKey: .showsLocalNetwork)) ?? defaults.showsLocalNetwork
        meterStyle = (try? values.decodeIfPresent(MeterStyle.self, forKey: .meterStyle)) ?? defaults.meterStyle
        rateUnit = (try? values.decodeIfPresent(RateUnit.self, forKey: .rateUnit)) ?? defaults.rateUnit
        myLocation = ((try? values.decodeIfPresent([Double].self, forKey: .myLocation)) ?? nil).flatMap(Self.place)
        mapStyle = (try? values.decodeIfPresent(MonitorMapStyle.self, forKey: .mapStyle)) ?? defaults.mapStyle
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(helperAtLogin, forKey: .helperAtLogin)
        try values.encode(showsLocalNetwork, forKey: .showsLocalNetwork)
        try values.encode(meterStyle, forKey: .meterStyle)
        try values.encode(rateUnit, forKey: .rateUnit)
        // Automatic is kept as null, so it's never taken for a choice not made yet.
        try values.encode(myLocation, forKey: .myLocation)
        try values.encode(mapStyle, forKey: .mapStyle)
    }

    /// A place as longitude and latitude, when it is one.
    public static func place(_ pair: [Double]) -> [Double]? {
        guard pair.count == 2, pair.allSatisfy(\.isFinite), (-180...180).contains(pair[0]), (-90...90).contains(pair[1]) else { return nil }
        return pair
    }

    // MARK: Where they're kept

    /// The key they're kept under, as JSON, in the defaults the app and its helper share.
    public static let key = "AppPreferences"
    /// Posted (with no details: the sandbox drops them) when the preferences change, Automatic Updates included, so the
    /// app reads them again.
    public static let changedNotification = Notification.Name("com.pugglesoft.GuardDog.AppPreferencesChanged")
    /// Automatic Updates (GuardDog ▸ Settings ▸ General), kept as true or false beside them: on unless turned off.
    public static let automaticUpdatesKey = "AutomaticUpdates"

    /// Where GuardDog kept each choice before, in its own defaults.
    public static let earlierKeys: [CodingKeys: String] = [
        .helperAtLogin: "HelperAtLogin", .showsLocalNetwork: "MonitorShowsLocalNetwork", .meterStyle: "MonitorMeterStyle",
        .rateUnit: "MonitorRateUnit", .myLocation: "MonitorMyLocation", .mapStyle: "MonitorMapStyle",
    ]

    /// The preferences kept in `defaults`. A choice they don't hold yet (GuardDog kept it in its own defaults before, or
    /// `guarddog settings` set only some) is read over once from `earlier`, GuardDog's own defaults, where an earlier
    /// version kept it; the whole is then kept, so it's never read from there again.
    public static func load(from defaults: UserDefaults, earlier: UserDefaults? = nil) -> AppPreferences {
        let stored = defaults.data(forKey: key)
        var preferences = stored.flatMap { try? JSONDecoder().decode(AppPreferences.self, from: $0) } ?? AppPreferences()
        guard let earlier else { return preferences }
        let held = stored.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }.map { Set($0.keys) } ?? []
        let missing = CodingKeys.allCases.filter { !held.contains($0.rawValue) }
        guard !missing.isEmpty else { return preferences }
        for field in missing {
            guard let old = earlierKeys[field] else { continue }
            switch field {
            case .helperAtLogin: if let value = earlier.object(forKey: old) as? Bool { preferences.helperAtLogin = value }
            case .showsLocalNetwork: if let value = earlier.object(forKey: old) as? Bool { preferences.showsLocalNetwork = value }
            case .meterStyle: if let value = earlier.string(forKey: old).flatMap(MeterStyle.init) { preferences.meterStyle = value }
            case .rateUnit: if let value = earlier.string(forKey: old).flatMap(RateUnit.init) { preferences.rateUnit = value }
            case .myLocation: if let value = (earlier.array(forKey: old) as? [Double]).flatMap(place) { preferences.myLocation = value }
            case .mapStyle: if let value = earlier.string(forKey: old).flatMap(MonitorMapStyle.init) { preferences.mapStyle = value }
            }
        }
        preferences.keep(in: defaults)
        return preferences
    }

    /// Keeps the preferences, and tells GuardDog they changed.
    public func save(to defaults: UserDefaults) {
        keep(in: defaults)
        DistributedNotificationCenter.default().postNotificationName(Self.changedNotification, object: nil, userInfo: nil,
                                                                     deliverImmediately: true)
    }

    private func keep(in defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.key)
    }

    /// Whether GuardDog downloads and installs new versions as it opens: on unless turned off.
    public static func automaticUpdates(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: automaticUpdatesKey) as? Bool ?? true
    }

    /// Reads Automatic Updates over from where GuardDog kept it before (its own defaults), when `defaults` doesn't hold it
    /// yet; from then on it's kept in `defaults`.
    public static func moveAutomaticUpdates(to defaults: UserDefaults, from earlier: UserDefaults) {
        guard defaults.object(forKey: automaticUpdatesKey) == nil, let value = earlier.object(forKey: automaticUpdatesKey) as? Bool else { return }
        defaults.set(value, forKey: automaticUpdatesKey)
    }
}

/// What a row's traffic meter shows.
public enum MeterStyle: String, Codable, CaseIterable, Sendable {
    /// Data coming and going now.
    case rate
    /// All the data of the time shown.
    case total

    public var title: String {
        switch self {
        case .rate: "Current Rate"
        case .total: "Total"
        }
    }
}

/// Rates in bytes or bits a second.
public enum RateUnit: String, Codable, CaseIterable, Sendable {
    case bytes, bits

    public var title: String {
        switch self {
        case .bytes: "Bytes per Second"
        case .bits: "Bits per Second"
        }
    }

    /// "1.2 MB/s" or "9.6 Mbit/s".
    public func string(_ bytesPerSecond: Double) -> String {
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

/// How the Monitor's map is drawn (the map's right-click menu and Settings ▸ Monitor choose it). Named apart from
/// MapKit's own `MapStyle`, which SwiftUI views of maps see too.
public enum MonitorMapStyle: String, Codable, CaseIterable, Sendable {
    /// Apple Maps' standard, colorful look, with the land's relief.
    case standard
    /// The same, quieter, so the lines stand out more.
    case muted
    /// Pictures from above, with the names of places on them.
    case satellite

    public var title: String {
        switch self {
        case .standard: "Standard"
        case .muted: "Muted"
        case .satellite: "Satellite"
        }
    }
}

/// Where Location Services says the Mac is, as GuardDog Helper hands it to GuardDog for the map (Settings ▸ Monitor ▸
/// Use Location Services): kept in the defaults the two share while the setting is on, and forgotten when it's turned off.
public enum LocationServicesPlace {
    /// The place, as [longitude, latitude] rounded to a tenth of a degree.
    public static let key = "ServicesLocation"
    /// True when macOS doesn't let GuardDog Helper use Location Services.
    public static let notAllowedKey = "ServicesLocationNotAllowed"
    /// Posted (with no details: the sandbox drops them) when GuardDog Helper finds a place, or can't, or it's forgotten.
    public static let changedNotification = Notification.Name("com.pugglesoft.GuardDog.ServicesLocationChanged")
}

/// The defaults GuardDog's app and its helper share, for `guarddog`: its preferences as `PreferencesStore` reaches them.
public final class DefaultsPreferences: PreferencesStore, @unchecked Sendable {
    private let defaults: UserDefaults

    public init(_ defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// The app group's defaults, for the team that signed this program; nil when it isn't signed by a team (a build signed
    /// to run on this Mac only), whose app group can't be known.
    public static func shared() -> DefaultsPreferences? {
        SharedDefaults.own.map(DefaultsPreferences.init)
    }

    public func data(forKey key: String) -> Data? { defaults.data(forKey: key) }

    public func set(_ data: Data?, forKey key: String) {
        if let data { defaults.set(data, forKey: key) } else { defaults.removeObject(forKey: key) }
    }

    public func bool(forKey key: String) -> Bool? { defaults.object(forKey: key) as? Bool }

    public func set(_ value: Bool?, forKey key: String) {
        if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
    }

    public func announce(_ notification: String) {
        // Written out first, so GuardDog's app and its helper read what was just set.
        defaults.synchronize()
        DistributedNotificationCenter.default().postNotificationName(Notification.Name(notification), object: nil, userInfo: nil,
                                                                     deliverImmediately: true)
    }
}
