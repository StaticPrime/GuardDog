import Foundation
import GuardDogKit

/// How GuardDog Helper shows itself in the menu bar, and what it tells people about: set in GuardDog's Settings, kept in
/// the defaults the app and the helper share (their app group), and read again by the helper when the app says they
/// changed.
struct HelperPreferences: Codable, Equatable {
    enum IconStyle: String, Codable, CaseIterable {
        /// The shield alone.
        case glyph
        /// The shield, with how fast data is coming and going beside it.
        case glyphAndMeter

        var title: String {
            switch self {
            case .glyph: "Shield"
            case .glyphAndMeter: "Shield and Traffic"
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
    }

    private static let key = "HelperPreferences"
    /// Posted (with no details: the sandbox drops them) when the app changes the preferences.
    static let changedNotification = Notification.Name("com.pugglesoft.GuardDog.HelperPreferencesChanged")

    /// The defaults GuardDog's app and its helper share: their app group's, when they're signed by a team.
    static var sharedDefaults: UserDefaults {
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
