import Foundation
import GuardDogKit

/// How GuardDog Helper shows itself in the menu bar, and what it tells people about: set in GuardDog's Settings, kept in
/// the defaults the app and the helper share (their app group), and read again by the helper when the app says they
/// changed.
struct HelperPreferences: Codable, Equatable {
    enum IconStyle: String, Codable, CaseIterable {
        /// The shield alone.
        case glyph
        /// The shield, with the last five minutes as a small chart: sent above the line, received below.
        case glyphAndChart
        /// The shield, with two small bars for how fast data is going out and coming in now.
        case glyphAndBars
        /// The shield, with how fast data is coming and going in figures. (Saved under its first name.)
        case glyphAndRates = "glyphAndMeter"

        var title: String {
            switch self {
            case .glyph: "Shield"
            case .glyphAndChart: "Shield and Chart"
            case .glyphAndBars: "Shield and Meter"
            case .glyphAndRates: "Shield and Rates"
            }
        }

        /// Whether the icon shows traffic, and changes as it flows.
        var showsTraffic: Bool { self != .glyph }
    }

    /// Whether the panel shows how fast data is coming and going above its chart.
    enum PanelRates: String, Codable, CaseIterable {
        /// While data flows.
        case automatic
        case always
        case never

        var title: String {
            switch self {
            case .automatic: "Automatic"
            case .always: "Always"
            case .never: "Never"
            }
        }

        /// Whether the rates show, at these rates (bytes a second).
        func shows(sent: Double, received: Double) -> Bool {
            switch self {
            case .automatic: sent > 0 || received > 0
            case .always: true
            case .never: false
            }
        }
    }

    var showsIcon = true
    var iconStyle = IconStyle.glyph
    /// The icon flashes red when a connection is denied.
    var flashesOnDeny = true
    /// A notification when a connection is denied (at most one a minute for each app).
    var notifiesDenied = false
    /// A notification when a connection is decided without asking, in a silent mode, and listed for review.
    var notifiesSilent = false
    /// A notification when a network turns a profile on or off.
    var notifiesProfileSwitch = true
    /// A notification when a blocklist or a subscribed group couldn't be updated.
    var notifiesUpdateFailures = true
    /// A notification each time a blocklist or a subscribed group is updated.
    var notifiesUpdates = false
    /// Networks are named by their Wi-Fi name, which needs Location Services.
    var showsWiFiNames = false
    /// "Play Sound" rules play their sounds (the panel's sound switch turns this off and on too).
    var playsSoundRules = true
    /// "Show Notification" rules show their notifications.
    var showsRuleNotifications = true
    /// How loud sounds play, from 0 to 1.
    var soundVolume = 0.7
    /// The sound a connection alert plays as it appears (`RuleSound.id`); nil for none.
    var alertSound: String?
    /// Return allows and Esc denies; otherwise alerts are answered only by clicking (or ⌘.).
    var confirmsWithReturnAndEscape = true
    /// While an app is full screen (a film, a presentation, a game), alerts don't appear: the fallback decides, and the
    /// connection is listed for review.
    var skipsAlertsInFullScreen = false
    /// Apps whose developers' "if you deny it" warnings were turned off, by app key.
    var silencedDenyWarnings: [String] = []
    /// The icon's chart, meter or rates in GuardDog's colors (sent in orange, received in blue) rather than the menu bar's
    /// black or white.
    var iconInColor = false
    /// Whether the panel shows how fast data is coming and going above its chart.
    var panelRates = PanelRates.automatic
    /// Keyboard shortcuts that work in every app: one opens or closes the panel, one brings up GuardDog's Monitor.
    var panelHotKey: HotKey?
    var monitorHotKey: HotKey?
    /// The map's lines start where Location Services says the Mac is (GuardDog Helper asks, and hands GuardDog a place
    /// rounded to a tenth of a degree).
    var usesLocationServices = false
    /// The widgets in the panel, as the person arranged them ("Edit Widgets…").
    var panelWidgets = PanelWidgetLayout.standard

    init() {}

    init(from decoder: Decoder) throws {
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

    private static let key = "HelperPreferences"
    /// Posted (with no details: the sandbox drops them) when the app changes the preferences.
    static let changedNotification = Notification.Name("com.pugglesoft.GuardDog.HelperPreferencesChanged")

    /// Sample runs keep their preferences apart from the person's real ones.
    static var sampleDefaults: UserDefaults?

    /// The defaults GuardDog's app and its helper share: their app group's, when they're signed by a team.
    static var sharedDefaults: UserDefaults {
        if let sampleDefaults { return sampleDefaults }
        if let team = CodeIdentityResolver.ownTeamID, GuardDogBundles.isTeamID(team),
           let defaults = UserDefaults(suiteName: "\(team).\(GuardDogBundles.appIdentifier)") {
            return defaults
        }
        return .standard
    }

    static func load(from defaults: UserDefaults = sharedDefaults) -> HelperPreferences {
        guard let data = defaults.data(forKey: key), let preferences = try? JSONDecoder().decode(HelperPreferences.self, from: data) else {
            return HelperPreferences()
        }
        return preferences
    }

    func save(to defaults: UserDefaults = sharedDefaults) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.key)
        DistributedNotificationCenter.default().postNotificationName(Self.changedNotification, object: nil, userInfo: nil,
                                                                     deliverImmediately: true)
    }
}
