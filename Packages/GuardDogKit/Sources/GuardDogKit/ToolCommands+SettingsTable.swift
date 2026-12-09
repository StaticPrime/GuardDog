import Foundation

// Every setting `guarddog settings` reaches, in one table: its key, where it's kept, the pane of GuardDog's Settings
// window it's in, what it does in a line, and the words it takes. The filter's keep the keys they always had ("mode",
// "dns.isOn"), so scripts go on working; GuardDog Helper's and GuardDog's own are named for their pane
// ("menuBar.iconStyle"). A setting added later and left out of the table fails a test, so it gets described here.

/// A pane of GuardDog's Settings window: where `guarddog settings` lists each setting.
public enum SettingsPane: String, CaseIterable, Sendable {
    case general, alerts, notifications, monitor, profiles, dns, menuBar, security, advanced

    public var title: String {
        switch self {
        case .general: "General"
        case .alerts: "Alerts"
        case .notifications: "Notifications"
        case .monitor: "Monitor"
        case .profiles: "Profiles & Networks"
        case .dns: "DNS"
        case .menuBar: "Menu Bar"
        case .security: "Security"
        case .advanced: "Advanced"
        }
    }

    /// The word `--pane` takes, and JSON gives: "menu-bar".
    public var word: String { self == .menuBar ? "menu-bar" : rawValue }

    /// The pane a word names: "menu-bar", "menuBar" or "Menu Bar", apart from capitals.
    public init?(word: String) {
        let typed = word.trimmingCharacters(in: .whitespaces)
        guard let pane = Self.allCases.first(where: { pane in
            [pane.word, pane.rawValue, pane.title].contains { $0.caseInsensitiveCompare(typed) == .orderedSame }
        }) else { return nil }
        self = pane
    }
}

/// Where a setting is kept.
public enum SettingsStorage: String, Sendable {
    /// The network filter's settings (`FilterSettings`), changed through the filter, as Settings ▸ Security allows.
    case filter
    /// GuardDog Helper's preferences (`HelperPreferences`), each person's own, in the defaults GuardDog's app and its
    /// helper share.
    case helper
    /// GuardDog's own preferences (`AppPreferences`), each person's own, in the same defaults.
    case app
    /// Automatic Updates, kept as true or false in the same defaults.
    case updates

    /// Whether it's each person's own, rather than the filter's.
    public var isPersonal: Bool { self != .filter }
}

/// A setting, described: its key, where it's kept, its pane, what it does, and the words it takes.
public struct SettingsItem: Sendable {
    /// How a setting is read from what's typed, and shown, beyond true or false, numbers, words and JSON.
    public enum Kind: Sendable, Equatable {
        case plain
        /// ask, allow or deny too; changing it marks the mode chosen, as GuardDog's own windows do.
        case mode
        /// Only GuardDog's Settings window changes it, for this reason.
        case readOnly(String)
        /// on, off, a time to be off for (15m), or a time to be off until.
        case filterSwitch
        /// off, on, or how and when: "deny after 2m".
        case autoAnswer
        /// A number of seconds, or a time such as 2m.
        case seconds
        /// A profile by its name or ID, or none; switched as GuardDog switches profiles.
        case profile
        /// Profiles by their names or IDs, separated by commas, or none.
        case profiles
        /// nothing, ask, off, or a profile to turn on.
        case unknownNetwork
        /// Addresses, ranges or networks, separated by commas, or none.
        case localNetworks
        /// From 0 to 1, or a percentage.
        case volume
        /// One of the sounds, by its name, or none.
        case sound
        /// automatic, a country, or a place.
        case location
        /// A keyboard shortcut ("⌃⌥G", "control-option-g", "F5"), or none.
        case hotKey
        /// The panel's widgets in order, each small or wide, or standard.
        case widgets
        /// A list of apps, as JSON, or none.
        case apps
        /// DNS servers, as JSON, or none.
        case servers
        /// DNS exceptions, as JSON, or none.
        case exceptions
    }

    public var key: String
    public var storage: SettingsStorage
    /// Where it is in what's kept: "iconStyle" in GuardDog Helper's preferences.
    public var path: String
    public var pane: SettingsPane
    /// What it does, in a line.
    public var summary: String
    /// The words it takes, when it takes only some, each with what it means.
    public var choices: [OptionSpec.Choice]
    public var kind: Kind

    public init(key: String, storage: SettingsStorage, path: String, pane: SettingsPane, summary: String, choices: [OptionSpec.Choice] = [],
                kind: Kind = .plain) {
        self.key = key
        self.storage = storage
        self.path = path
        self.pane = pane
        self.summary = summary
        self.choices = choices
        self.kind = kind
    }

    /// Why `guarddog settings` may not change it; nil when it may.
    public var readOnlyReason: String? {
        if case let .readOnly(reason) = kind { return reason }
        return nil
    }

    /// A filter setting, under the key it always had.
    static func filter(_ path: String, _ pane: SettingsPane, _ summary: String, choices: [OptionSpec.Choice] = [],
                       kind: Kind = .plain) -> SettingsItem {
        SettingsItem(key: path, storage: .filter, path: path, pane: pane, summary: summary, choices: choices, kind: kind)
    }

    /// A preference of GuardDog Helper's, under its pane's name.
    static func helper(_ path: String, _ pane: SettingsPane, _ summary: String, choices: [OptionSpec.Choice] = [],
                       kind: Kind = .plain) -> SettingsItem {
        SettingsItem(key: "\(pane.rawValue).\(path)", storage: .helper, path: path, pane: pane, summary: summary, choices: choices, kind: kind)
    }

    /// One of GuardDog's own preferences, under its pane's name.
    static func app(_ path: String, _ pane: SettingsPane, _ summary: String, choices: [OptionSpec.Choice] = [],
                    kind: Kind = .plain) -> SettingsItem {
        SettingsItem(key: "\(pane.rawValue).\(path)", storage: .app, path: path, pane: pane, summary: summary, choices: choices, kind: kind)
    }
}

/// Every setting `guarddog settings` reaches.
public enum SettingsTable {
    /// Why `guarddog settings` can't change GuardDog Helper opening at login.
    public static let helperAtLoginReason = "Only GuardDog’s Settings ▸ General changes it, as it registers GuardDog Helper with macOS."

    /// The sounds an alert can play as it appears: GuardDog's own that sound once, and macOS's.
    static let alertSounds: [OptionSpec.Choice] = RuleSound.tones.filter { !$0.followsTraffic }.map { OptionSpec.Choice($0.id, $0.title) }
        + RuleSound.system.map { OptionSpec.Choice($0.id, $0.title) }

    /// Every setting, pane by pane in the Settings window's order, each pane's in the order it shows them.
    public static let items: [SettingsItem] = [
        // General
        .filter("mode", .general, "What happens to a connection no rule covers (also ask, allow or deny)",
                choices: words(FilterMode.self, \.title), kind: .mode),
        .filter("filterSwitch", .general, "Whether the rules apply: on, off, off for a time (15m) or off until one",
                kind: .filterSwitch),
        .filter("fallback", .general, "What happens to a connection that would be asked about while no one can answer",
                choices: words(FallbackAction.self, \.title)),
        .filter("hasChosenMode", .general, "Whether the mode was chosen: off, GuardDog asks for it again when it opens"),
        .app("helperAtLogin", .general, "GuardDog Helper opens at login, for the menu bar and the alerts; only GuardDog’s Settings window "
             + "changes it", kind: .readOnly(helperAtLoginReason)),
        SettingsItem(key: "general.automaticUpdates", storage: .updates, path: AppPreferences.automaticUpdatesKey, pane: .general,
                     summary: "GuardDog installs a new version as it opens; off, a banner says when there is one"),

        // Alerts
        .filter("defaultLifetime", .alerts, "How long an alert’s answer lasts, as the alert starts",
                choices: words(AlertLifetime.self) { $0.title(appName: "the App") }),
        .filter("defaultRemote", .alerts, "What an alert’s rule covers at first: the domain, or the exact host",
                choices: words(AlertRemoteDefault.self, \.title)),
        .filter("alertPreselectsPort", .alerts, "An alert starts with only the connection’s port and protocol chosen"),
        .filter("alertPreselectsActiveProfile", .alerts, "An alert’s rule goes in the profile that’s on, when one is"),
        .filter("autoAnswer", .alerts, "Answer an alert no one answers in time: off, on, or how and when (deny after 2m)",
                kind: .autoAnswer),
        .filter("autoAnswer.after", .alerts, "How long an alert waits before it’s answered by itself: 30s, 2m, or seconds",
                kind: .seconds),
        .filter("autoAnswer.action", .alerts, "How an alert no one answers is answered",
                choices: [OptionSpec.Choice("allow", "Allow"), OptionSpec.Choice("deny", "Deny")]),
        .helper("confirmsWithReturnAndEscape", .alerts, "Return allows and Esc denies; off, alerts are answered by clicking (⌘. still denies)"),
        .helper("skipsAlertsInFullScreen", .alerts, "Don’t interrupt full-screen apps: the fallback decides, and lists the connection to review"),
        .helper("silencedDenyWarnings", .alerts, "Apps whose developers’ warnings about denying them are off: none shows them all again",
                kind: .apps),

        // Notifications
        .helper("playsSoundRules", .notifications, "Play the sounds of “Play Sound” rules"),
        .helper("soundVolume", .notifications, "How loud sounds play: from 0 to 1, or a percentage (70%)", kind: .volume),
        .helper("alertSound", .notifications, "The sound an alert plays as it appears, or none", choices: alertSounds, kind: .sound),
        .helper("showsRuleNotifications", .notifications, "Show the notifications of “Show Notification” rules"),
        .helper("notifiesDenied", .notifications, "Notify when a connection is denied, at most once a minute for each app"),
        .helper("notifiesSilent", .notifications, "Notify when a silent mode decides a connection without asking"),
        .helper("notifiesProfileSwitch", .notifications, "Notify when a network turns a profile on or off"),
        .helper("notifiesUpdateFailures", .notifications, "Notify when a blocklist or a subscribed group couldn’t be updated"),
        .helper("notifiesUpdates", .notifications, "Notify each time a blocklist or a subscribed group is updated"),

        // Monitor
        .app("showsLocalNetwork", .monitor, "List connections to the local network (the filter bar’s switch starts from this)"),
        .app("meterStyle", .monitor, "What the list’s traffic meters show", choices: words(MeterStyle.self, \.title)),
        .app("rateUnit", .monitor, "Rates in bytes or bits a second", choices: words(RateUnit.self, \.title)),
        .filter("historyRetention", .monitor, "How long the history of traffic is kept, hour by hour",
                choices: words(HistoryRetention.self, \.title)),
        .helper("usesLocationServices", .monitor, "The map’s lines start where Location Services says this Mac is, to about a town"),
        .app("myLocation", .monitor, "Where the map’s lines start: automatic, a country (CH or Switzerland), or a place (47.37°N, 8.54°E)",
             kind: .location),
        .app("mapStyle", .monitor, "How the map is drawn", choices: words(MonitorMapStyle.self, \.title)),

        // Profiles & Networks
        .filter("activeProfileID", .profiles, "The profile that’s on: a profile’s name or ID, or none", kind: .profile),
        .filter("unknownNetwork", .profiles, "When the Mac joins a network GuardDog hasn’t seen: nothing, ask, off, or a profile to turn on",
                kind: .unknownNetwork),
        .helper("showsWiFiNames", .profiles, "Name networks by their Wi-Fi name (GuardDog Helper needs Location Services for it)"),

        // DNS
        .filter("dns.isOn", .dns, "GuardDog answers every app’s DNS lookups, through the servers chosen"),
        .filter("dns.servers", .dns, "The servers lookups go to, the first tried first, as JSON; none for the network’s own",
                kind: .servers),
        .filter("dns.whenUnreachable", .dns, "What happens to lookups while the servers don’t answer", choices: words(DNSUnreachable.self, \.title)),
        .filter("dns.blocksListedNames", .dns, "Names on a blocklist are answered “no such domain”"),
        .filter("dns.exceptions", .dns, "Domains whose lookups go to the network’s DNS servers, or a server of their own, as JSON",
                kind: .exceptions),
        .filter("dns.unencryptedProfiles", .dns, "Profiles in which lookups aren’t encrypted: their names or IDs, or none", kind: .profiles),

        // Menu Bar
        .helper("showsIcon", .menuBar, "Show GuardDog in the menu bar (alerts still show without it)"),
        .helper("iconStyle", .menuBar, "What shows beside the shield", choices: words(HelperPreferences.IconStyle.self, \.title)),
        .helper("iconInColor", .menuBar, "The icon’s traffic in GuardDog’s colors (sent orange, received blue) rather than the menu bar’s"),
        .helper("flashesOnDeny", .menuBar, "Flash the icon red when a connection is denied"),
        .helper("panelRates", .menuBar, "Show the traffic rates above the panel’s chart", choices: words(HelperPreferences.PanelRates.self, \.title)),
        .helper("panelHotKey", .menuBar, "The keyboard shortcut that opens or closes the panel in every app (⌃⌥G, F5), or none",
                kind: .hotKey),
        .helper("monitorHotKey", .menuBar, "The keyboard shortcut that brings up the Monitor in every app (⌃⌥M, F6), or none",
                kind: .hotKey),
        .helper("panelWidgets", .menuBar, "The panel’s widgets in order, each small or wide (denied, blocked, trafficRing wide), or standard",
                kind: .widgets),

        // Security
        .filter("security.locksRules", .security, "Changing rules, groups, blocklists and profiles needs an administrator"),
        .filter("security.locksGlobalRules", .security, "Changing rules for everyone (not one person’s own programs) needs an administrator"),
        .filter("security.locksSwitching", .security, "Switching the mode, the filter or the profile needs an administrator"),
        .filter("security.locksSettings", .security, "Changing other settings needs an administrator"),
        .filter("security.verifiesServerNames", .security, "A name only a connection’s first bytes give can deny it, never allow it, unless DNS agrees"),
        .filter("security.allowsGUIScripting", .security, "Alerts take clicks and keys other programs make up (scripts, remote control)"),
        .filter("security.hidesOtherUsers", .security, "Each person sees only their own programs’ connections, and macOS’s"),
        .filter("security.allowsCommandLine", .security, "The guarddog command may be used; off, it works only with sudo"),

        // Advanced
        .filter("advanced.marksNewRulesForReview", .advanced, "Rules made by answering alerts are listed under To Review"),
        .filter("advanced.marksSubscribedRulesForReview", .advanced, "Rules a subscribed group adds when it’s updated are listed under To Review"),
        .filter("advanced.extraLocalNetworks", .advanced, "Networks that count as the local network too: addresses, ranges or networks, or none",
                kind: .localNetworks),
    ]

    /// The setting with this key, exactly.
    public static func item(_ key: String) -> SettingsItem? { byKey[key] }

    /// The setting kept at `path` in `storage`.
    public static func item(_ storage: SettingsStorage, path: String) -> SettingsItem? { byPlace["\(storage.rawValue):\(path)"] }

    /// The settings `reset --all` (and a reset of a pane or a group) leaves as they are, unless named: GuardDog Helper
    /// opening at login (only GuardDog changes it), whether the mode was chosen (the setup would ask again), and the
    /// guarddog command being allowed (it would lock guarddog out).
    public static let keptByResets: Set<String> = ["general.helperAtLogin", "hasChosenMode", "security.allowsCommandLine"]

    /// The settings kept whole in each place, rather than walked into: a keyboard shortcut, the panel's widgets.
    static func whole(_ storage: SettingsStorage) -> Set<String> {
        Set(items.filter { $0.storage == storage && [.hotKey, .widgets].contains($0.kind) }.map(\.path))
    }

    private static let byKey = Dictionary(items.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
    private static let byPlace = Dictionary(items.map { ("\($0.storage.rawValue):\($0.path)", $0) }, uniquingKeysWith: { first, _ in first })

    /// An enumeration's words, each with its title.
    private static func words<Choice: CaseIterable & RawRepresentable>(_ type: Choice.Type, _ title: (Choice) -> String) -> [OptionSpec.Choice]
        where Choice.RawValue == String {
        type.allCases.map { OptionSpec.Choice($0.rawValue, title($0)) }
    }
}
