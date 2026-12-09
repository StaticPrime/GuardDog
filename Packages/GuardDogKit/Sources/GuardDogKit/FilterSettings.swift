import Foundation

/// What the filter does with a connection no rule decides.
public enum FilterMode: String, Codable, Sendable, CaseIterable {
    /// Ask, with a connection alert.
    case ask
    /// Allow it, and list the rule made for it under To Review.
    case allowSilently
    /// Deny it, and list the rule made for it under To Review.
    case denySilently

    public var title: String {
        switch self {
        case .ask: "Ask"
        case .allowSilently: "Allow Silently"
        case .denySilently: "Deny Silently"
        }
    }

    /// A sentence for the setup and Settings.
    public var explanation: String {
        switch self {
        case .ask: "When an app makes a connection no rule covers, GuardDog asks you whether to allow it."
        case .allowSilently: "Connections no rule covers are allowed without asking, and listed under To Review for you to look over."
        case .denySilently: "Connections no rule covers are denied without asking, and listed under To Review for you to look over."
        }
    }
}

/// Whether the rules apply.
public enum FilterSwitch: Codable, Hashable, Sendable {
    case on
    /// Every connection is allowed, and still shown.
    case off
    /// Off until a time, then on again.
    case offUntil(Date)

    public func isOn(at date: Date) -> Bool {
        switch self {
        case .on: true
        case .off: false
        case let .offUntil(end): date >= end
        }
    }
}

/// What happens to a connection that would be asked about when no one can answer: no one is logged in, GuardDog Helper
/// and the app are both closed, or the connection belongs to someone else's session.
public enum FallbackAction: String, Codable, Sendable, CaseIterable {
    case allow, deny

    public var title: String {
        switch self {
        case .allow: "Allow, and list for review"
        case .deny: "Deny, and list for review"
        }
    }

    public var action: RuleAction { self == .allow ? .allow : .deny }
}

/// How long the answer to an alert lasts.
public enum AlertLifetime: String, Codable, Sendable, CaseIterable {
    case once, oneMinute, fiveMinutes, oneHour, oneDay, untilQuit, untilLogout, untilRestart, forever

    public func title(appName: String) -> String {
        switch self {
        case .once: "Once"
        case .oneMinute: "For 1 Minute"
        case .fiveMinutes: "For 5 Minutes"
        case .oneHour: "For 1 Hour"
        case .oneDay: "For 24 Hours"
        case .untilQuit: "Until \(appName) Quits"
        case .untilLogout: "Until Logout"
        case .untilRestart: "Until Restart"
        case .forever: "Forever"
        }
    }

    /// The time it lasts, for the ones that last a time.
    public var duration: TimeInterval? {
        switch self {
        case .oneMinute: 60
        case .fiveMinutes: 5 * 60
        case .oneHour: 60 * 60
        case .oneDay: 24 * 60 * 60
        default: nil
        }
    }
}

/// What an alert offers first for where the connection goes.
public enum AlertRemoteDefault: String, Codable, Sendable, CaseIterable {
    /// The domain ("example.com" for www.example.com).
    case domain
    /// The host name exactly.
    case host

    public var title: String {
        switch self {
        case .domain: "The domain"
        case .host: "The exact host"
        }
    }
}

/// Answering an alert by itself when no one has for a while.
public struct AutoAnswer: Codable, Hashable, Sendable {
    public var after: TimeInterval
    /// Allow or Deny.
    public var action: RuleAction

    public init(after: TimeInterval, action: RuleAction) {
        self.after = after
        self.action = action
    }
}

/// Settings ▸ Advanced: rules to review, and the networks that count as the local network.
public struct AdvancedSettings: Codable, Hashable, Sendable {
    /// Rules made by answering alerts are listed under To Review, to look at again later.
    public var marksNewRulesForReview: Bool
    /// Rules a subscribed group adds when it's updated are listed under To Review.
    public var marksSubscribedRulesForReview: Bool
    /// Networks besides the private ranges that count as the local network (a VPN's, a company's own addresses):
    /// addresses, ranges or networks, as rules write them.
    public var extraLocalNetworks: [String]

    public init(marksNewRulesForReview: Bool = false, marksSubscribedRulesForReview: Bool = false, extraLocalNetworks: [String] = []) {
        self.marksNewRulesForReview = marksNewRulesForReview
        self.marksSubscribedRulesForReview = marksSubscribedRulesForReview
        self.extraLocalNetworks = extraLocalNetworks
    }

    private enum CodingKeys: String, CodingKey {
        case marksNewRulesForReview, marksSubscribedRulesForReview, extraLocalNetworks
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        marksNewRulesForReview = (try? values.decodeIfPresent(Bool.self, forKey: .marksNewRulesForReview)) ?? false
        marksSubscribedRulesForReview = (try? values.decodeIfPresent(Bool.self, forKey: .marksSubscribedRulesForReview)) ?? false
        extraLocalNetworks = (try? values.decodeIfPresent([String].self, forKey: .extraLocalNetworks)) ?? []
    }
}

/// The filter's settings, kept by the filter and changed by GuardDog's app and its helper.
public struct FilterSettings: Codable, Hashable, Sendable {
    public var mode: FilterMode
    public var filterSwitch: FilterSwitch
    public var fallback: FallbackAction
    public var defaultLifetime: AlertLifetime
    public var defaultRemote: AlertRemoteDefault
    /// Nil: alerts wait for an answer.
    public var autoAnswer: AutoAnswer?
    /// Whether the person has chosen a mode yet (GuardDog asks once, when its filter first runs).
    public var hasChosenMode: Bool
    /// How long the history of connections is kept.
    public var historyRetention: HistoryRetention
    /// The profile that's on; nil when none is.
    public var activeProfileID: UUID?
    /// What happens when the Mac joins a network GuardDog hasn't seen.
    public var unknownNetwork: UnknownNetworkAction
    /// GuardDog's DNS proxy.
    public var dns: DNSSettings
    /// Settings ▸ Security.
    public var security: SecuritySettings
    /// Settings ▸ Advanced.
    public var advanced = AdvancedSettings()
    /// An alert starts with "Only <protocol> port <n>" chosen.
    public var alertPreselectsPort = false
    /// An alert starts with the rule going in the profile that's on (rather than every profile), when one is.
    public var alertPreselectsActiveProfile = true

    public init(mode: FilterMode = .allowSilently, filterSwitch: FilterSwitch = .on, fallback: FallbackAction = .allow,
                defaultLifetime: AlertLifetime = .forever, defaultRemote: AlertRemoteDefault = .domain, autoAnswer: AutoAnswer? = nil,
                hasChosenMode: Bool = false, historyRetention: HistoryRetention = .month, activeProfileID: UUID? = nil,
                unknownNetwork: UnknownNetworkAction = .nothing, dns: DNSSettings = DNSSettings(),
                security: SecuritySettings = SecuritySettings()) {
        self.mode = mode
        self.filterSwitch = filterSwitch
        self.fallback = fallback
        self.defaultLifetime = defaultLifetime
        self.defaultRemote = defaultRemote
        self.autoAnswer = autoAnswer
        self.hasChosenMode = hasChosenMode
        self.historyRetention = historyRetention
        self.activeProfileID = activeProfileID
        self.unknownNetwork = unknownNetwork
        self.dns = dns
        self.security = security
    }

    private enum CodingKeys: String, CodingKey {
        case mode, filterSwitch, fallback, defaultLifetime, defaultRemote, autoAnswer, hasChosenMode, historyRetention, activeProfileID,
             unknownNetwork, dns, security, advanced, alertPreselectsPort, alertPreselectsActiveProfile
    }

    /// Reads settings kept by an earlier version too: what it didn't keep takes its default.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = FilterSettings()
        mode = (try? values.decodeIfPresent(FilterMode.self, forKey: .mode)) ?? defaults.mode
        filterSwitch = (try? values.decodeIfPresent(FilterSwitch.self, forKey: .filterSwitch)) ?? defaults.filterSwitch
        fallback = (try? values.decodeIfPresent(FallbackAction.self, forKey: .fallback)) ?? defaults.fallback
        defaultLifetime = (try? values.decodeIfPresent(AlertLifetime.self, forKey: .defaultLifetime)) ?? defaults.defaultLifetime
        defaultRemote = (try? values.decodeIfPresent(AlertRemoteDefault.self, forKey: .defaultRemote)) ?? defaults.defaultRemote
        autoAnswer = try? values.decodeIfPresent(AutoAnswer.self, forKey: .autoAnswer)
        hasChosenMode = (try? values.decodeIfPresent(Bool.self, forKey: .hasChosenMode)) ?? defaults.hasChosenMode
        historyRetention = (try? values.decodeIfPresent(HistoryRetention.self, forKey: .historyRetention)) ?? defaults.historyRetention
        activeProfileID = try? values.decodeIfPresent(UUID.self, forKey: .activeProfileID)
        unknownNetwork = (try? values.decodeIfPresent(UnknownNetworkAction.self, forKey: .unknownNetwork)) ?? defaults.unknownNetwork
        dns = (try? values.decodeIfPresent(DNSSettings.self, forKey: .dns)) ?? defaults.dns
        security = (try? values.decodeIfPresent(SecuritySettings.self, forKey: .security)) ?? defaults.security
        advanced = (try? values.decodeIfPresent(AdvancedSettings.self, forKey: .advanced)) ?? defaults.advanced
        alertPreselectsPort = (try? values.decodeIfPresent(Bool.self, forKey: .alertPreselectsPort)) ?? defaults.alertPreselectsPort
        alertPreselectsActiveProfile = (try? values.decodeIfPresent(Bool.self, forKey: .alertPreselectsActiveProfile))
            ?? defaults.alertPreselectsActiveProfile
    }
}
