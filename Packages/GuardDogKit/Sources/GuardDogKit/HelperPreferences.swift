import Foundation

/// How GuardDog Helper shows itself in the menu bar, and what it tells people about: set in GuardDog's Settings (or with
/// `guarddog settings`), kept in the defaults the app and the helper share (their app group), and read again by the
/// helper when the app says they changed.
public struct HelperPreferences: Codable, Equatable, Sendable {
    public enum IconStyle: String, Codable, CaseIterable, Sendable {
        /// The shield alone.
        case glyph
        /// The shield, with the last five minutes as a small chart: sent above the line, received below.
        case glyphAndChart
        /// The shield, with two small bars for how fast data is going out and coming in now.
        case glyphAndBars
        /// The shield, with how fast data is coming and going in figures. (Saved under its first name.)
        case glyphAndRates = "glyphAndMeter"

        public var title: String {
            switch self {
            case .glyph: "Shield"
            case .glyphAndChart: "Shield and Chart"
            case .glyphAndBars: "Shield and Meter"
            case .glyphAndRates: "Shield and Rates"
            }
        }

        /// Whether the icon shows traffic, and changes as it flows.
        public var showsTraffic: Bool { self != .glyph }
    }

    /// Whether the panel shows how fast data is coming and going above its chart.
    public enum PanelRates: String, Codable, CaseIterable, Sendable {
        /// While data flows.
        case automatic
        case always
        case never

        public var title: String {
            switch self {
            case .automatic: "Automatic"
            case .always: "Always"
            case .never: "Never"
            }
        }

        /// Whether the rates show, at these rates (bytes a second).
        public func shows(sent: Double, received: Double) -> Bool {
            switch self {
            case .automatic: sent > 0 || received > 0
            case .always: true
            case .never: false
            }
        }
    }

    public var showsIcon = true
    public var iconStyle = IconStyle.glyph
    /// The icon flashes red when a connection is denied.
    public var flashesOnDeny = true
    /// A notification when a connection is denied (at most one a minute for each app).
    public var notifiesDenied = false
    /// A notification when a connection is decided without asking, in a silent mode, and listed for review.
    public var notifiesSilent = false
    /// A notification when a network turns a profile on or off.
    public var notifiesProfileSwitch = true
    /// A notification when a blocklist or a subscribed group couldn't be updated.
    public var notifiesUpdateFailures = true
    /// A notification each time a blocklist or a subscribed group is updated.
    public var notifiesUpdates = false
    /// Networks are named by their Wi-Fi name, which needs Location Services.
    public var showsWiFiNames = false
    /// "Play Sound" rules play their sounds (the panel's sound switch turns this off and on too).
    public var playsSoundRules = true
    /// "Show Notification" rules show their notifications.
    public var showsRuleNotifications = true
    /// How loud sounds play, from 0 to 1.
    public var soundVolume = 0.7
    /// The sound a connection alert plays as it appears (`RuleSound.id`); nil for none.
    public var alertSound: String?
    /// Return allows and Esc denies; otherwise alerts are answered only by clicking (or ⌘.).
    public var confirmsWithReturnAndEscape = true
    /// While an app is full screen (a film, a presentation, a game), alerts don't appear: the fallback decides, and the
    /// connection is listed for review.
    public var skipsAlertsInFullScreen = false
    /// Apps whose developers' "if you deny it" warnings were turned off, by app key.
    public var silencedDenyWarnings: [String] = []
    /// The icon's chart, meter or rates in GuardDog's colors (sent in orange, received in blue) rather than the menu bar's
    /// black or white.
    public var iconInColor = false
    /// Whether the panel shows how fast data is coming and going above its chart.
    public var panelRates = PanelRates.automatic
    /// Keyboard shortcuts that work in every app: one opens or closes the panel, one brings up GuardDog's Monitor.
    public var panelHotKey: HotKey?
    public var monitorHotKey: HotKey?
    /// The map's lines start where Location Services says the Mac is (GuardDog Helper asks, and hands GuardDog a place
    /// rounded to a tenth of a degree).
    public var usesLocationServices = false
    /// The widgets in the panel, as the person arranged them ("Edit Widgets…").
    public var panelWidgets = PanelWidgetLayout.standard

    public init() {}

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = HelperPreferences()
        showsIcon = (try? values.decodeIfPresent(Bool.self, forKey: .showsIcon)) ?? defaults.showsIcon
        iconStyle = (try? values.decodeIfPresent(IconStyle.self, forKey: .iconStyle)) ?? defaults.iconStyle
        flashesOnDeny = (try? values.decodeIfPresent(Bool.self, forKey: .flashesOnDeny)) ?? defaults.flashesOnDeny
        notifiesDenied = (try? values.decodeIfPresent(Bool.self, forKey: .notifiesDenied)) ?? defaults.notifiesDenied
        notifiesSilent = (try? values.decodeIfPresent(Bool.self, forKey: .notifiesSilent)) ?? defaults.notifiesSilent
        notifiesProfileSwitch = (try? values.decodeIfPresent(Bool.self, forKey: .notifiesProfileSwitch)) ?? defaults.notifiesProfileSwitch
        notifiesUpdateFailures = (try? values.decodeIfPresent(Bool.self, forKey: .notifiesUpdateFailures)) ?? defaults.notifiesUpdateFailures
        notifiesUpdates = (try? values.decodeIfPresent(Bool.self, forKey: .notifiesUpdates)) ?? defaults.notifiesUpdates
        showsWiFiNames = (try? values.decodeIfPresent(Bool.self, forKey: .showsWiFiNames)) ?? defaults.showsWiFiNames
        playsSoundRules = (try? values.decodeIfPresent(Bool.self, forKey: .playsSoundRules)) ?? defaults.playsSoundRules
        showsRuleNotifications = (try? values.decodeIfPresent(Bool.self, forKey: .showsRuleNotifications)) ?? defaults.showsRuleNotifications
        soundVolume = (try? values.decodeIfPresent(Double.self, forKey: .soundVolume)) ?? defaults.soundVolume
        alertSound = (try? values.decodeIfPresent(String.self, forKey: .alertSound)) ?? defaults.alertSound
        confirmsWithReturnAndEscape = (try? values.decodeIfPresent(Bool.self, forKey: .confirmsWithReturnAndEscape))
            ?? defaults.confirmsWithReturnAndEscape
        skipsAlertsInFullScreen = (try? values.decodeIfPresent(Bool.self, forKey: .skipsAlertsInFullScreen)) ?? defaults.skipsAlertsInFullScreen
        silencedDenyWarnings = (try? values.decodeIfPresent([String].self, forKey: .silencedDenyWarnings)) ?? defaults.silencedDenyWarnings
        iconInColor = (try? values.decodeIfPresent(Bool.self, forKey: .iconInColor)) ?? defaults.iconInColor
        panelRates = (try? values.decodeIfPresent(PanelRates.self, forKey: .panelRates)) ?? defaults.panelRates
        panelHotKey = (try? values.decodeIfPresent(HotKey.self, forKey: .panelHotKey)) ?? defaults.panelHotKey
        monitorHotKey = (try? values.decodeIfPresent(HotKey.self, forKey: .monitorHotKey)) ?? defaults.monitorHotKey
        usesLocationServices = (try? values.decodeIfPresent(Bool.self, forKey: .usesLocationServices)) ?? defaults.usesLocationServices
        panelWidgets = (try? values.decodeIfPresent(PanelWidgetLayout.self, forKey: .panelWidgets)) ?? defaults.panelWidgets
    }

    /// The key they're kept under, as JSON, in the defaults the app and the helper share.
    public static let key = "HelperPreferences"
    /// Posted (with no details: the sandbox drops them) when the preferences change, so the app and the helper read them
    /// again.
    public static let changedNotification = Notification.Name("com.pugglesoft.GuardDog.HelperPreferencesChanged")

    private static let sampleLock = NSLock()
    nonisolated(unsafe) private static var sample: UserDefaults?

    /// Sample runs keep their preferences apart from the person's real ones: set as a sample run starts, before anything
    /// reads them.
    public static var sampleDefaults: UserDefaults? {
        get { sampleLock.withLock { sample } }
        set { sampleLock.withLock { sample = newValue } }
    }

    /// The defaults GuardDog's app and its helper share: their app group's, when they're signed by a team (the sample's in
    /// sample runs).
    public static var sharedDefaults: UserDefaults {
        if let sampleDefaults { return sampleDefaults }
        return SharedDefaults.own ?? .standard
    }

    public static func load(from defaults: UserDefaults = sharedDefaults) -> HelperPreferences {
        guard let data = defaults.data(forKey: key), let preferences = try? JSONDecoder().decode(HelperPreferences.self, from: data) else {
            return HelperPreferences()
        }
        return preferences
    }

    public func save(to defaults: UserDefaults = Self.sharedDefaults) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.key)
        DistributedNotificationCenter.default().postNotificationName(Self.changedNotification, object: nil, userInfo: nil,
                                                                     deliverImmediately: true)
    }
}

/// The defaults GuardDog's app, its helper and the `guarddog` command share: their app group's, named for the team that
/// signs them.
public enum SharedDefaults {
    /// The app group's name for a team: "ABCDE12345.com.pugglesoft.GuardDog".
    public static func suiteName(team: String) -> String {
        "\(team).\(GuardDogBundles.appIdentifier)"
    }

    /// The app group's name for the team that signed this program; nil when it isn't signed by a team (a build signed to
    /// run on this Mac only).
    public static var ownSuiteName: String? {
        guard let team = CodeIdentityResolver.ownTeamID, GuardDogBundles.isTeamID(team) else { return nil }
        return suiteName(team: team)
    }

    /// The app group's defaults, for the team that signed this program; nil when it isn't signed by a team.
    public static var own: UserDefaults? {
        ownSuiteName.flatMap(UserDefaults.init(suiteName:))
    }
}
