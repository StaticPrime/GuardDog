import Foundation

// How rules are organized: profiles (rules for a situation, one on at a time), the networks the Mac joins (each can
// turn a profile on), rule groups (local, built in, or subscribed to at an address) and blocklists. The filter keeps them
// all in one library, which it sends its clients whole whenever it changes.

/// A set of rules for a situation ("Presenting", "Public Wi-Fi"), with a mode of its own if it needs one. At most one
/// profile is on at a time; rules in no profile apply in every one.
public struct Profile: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    /// The mode while the profile is on; nil keeps the mode set in GuardDog.
    public var mode: FilterMode?
    public var notes: String
    public var created: Date

    public init(id: UUID = UUID(), name: String, mode: FilterMode? = nil, notes: String = "", created: Date = Date()) {
        self.id = id
        self.name = name
        self.mode = mode
        self.notes = notes
        self.created = created
    }
}

/// What happens when the Mac joins a network GuardDog knows.
public enum NetworkAction: Codable, Hashable, Sendable {
    /// Nothing: the profile on stays on.
    case nothing
    /// Turns a profile on, or (nil) every profile off.
    case activate(UUID?)

    /// The profile it turns on, when it turns one on.
    public var profileID: UUID?? {
        if case let .activate(id) = self { id } else { nil }
    }
}

/// What happens when the Mac joins a network GuardDog hasn't seen before.
public enum UnknownNetworkAction: Codable, Hashable, Sendable {
    case nothing
    /// Asks, with a New Network alert, what to call it and what to do when it's joined.
    case ask
    /// Turns a profile on, or (nil) every profile off.
    case activate(UUID?)

    public var title: String {
        switch self {
        case .nothing: "Do nothing"
        case .ask: "Ask what to do"
        case .activate: "Turn on a profile"
        }
    }
}

/// A network the Mac has joined, known by its router's hardware (MAC) address, which every device on it sees the same.
public struct KnownNetwork: Codable, Hashable, Sendable, Identifiable {
    /// The router's MAC address, lower case with colons ("a4:2b:b0:12:34:56").
    public var id: String
    public var name: String
    /// The Wi-Fi network's name, when GuardDog Helper may read it (it needs Location Services).
    public var wifiName: String?
    public var action: NetworkAction
    public var firstSeen: Date
    public var lastSeen: Date

    public init(id: String, name: String, wifiName: String? = nil, action: NetworkAction = .nothing, firstSeen: Date = Date(),
                lastSeen: Date? = nil) {
        self.id = id
        self.name = name
        self.wifiName = wifiName
        self.action = action
        self.firstSeen = firstSeen
        self.lastSeen = lastSeen ?? firstSeen
    }

    /// A hardware address written the one way GuardDog keeps them: six pairs of lower-case hex digits with colons,
    /// leading zeros filled in ("0:1b:2:aa:3:4" becomes "00:1b:02:aa:03:04"). Nil for anything else, or for an address
    /// of all zeros or all ones.
    public static func normalizedMAC(_ text: String) -> String? {
        let parts = text.trimmingCharacters(in: .whitespaces).lowercased().split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 6 else { return nil }
        var bytes: [UInt8] = []
        for part in parts {
            guard (1...2).contains(part.count), let byte = UInt8(part, radix: 16) else { return nil }
            bytes.append(byte)
        }
        guard bytes.contains(where: { $0 != 0 }), bytes.contains(where: { $0 != 0xFF }) else { return nil }
        return bytes.map { String(format: "%02x", $0) }.joined(separator: ":")
    }
}

/// The network the Mac is on, as the filter tells it.
public struct NetworkSighting: Codable, Hashable, Sendable {
    /// The router's MAC address (`KnownNetwork.normalizedMAC`).
    public var routerMAC: String
    /// The router's IP address.
    public var routerAddress: String?
    /// The network interface ("en0").
    public var interface: String?

    public init(routerMAC: String, routerAddress: String? = nil, interface: String? = nil) {
        self.routerMAC = routerMAC
        self.routerAddress = routerAddress
        self.interface = interface
    }
}

/// How often a subscription is downloaded again.
public enum UpdateInterval: String, Codable, Sendable, CaseIterable {
    case hourly, daily, weekly

    public var seconds: TimeInterval {
        switch self {
        case .hourly: 3_600
        case .daily: 86_400
        case .weekly: 7 * 86_400
        }
    }

    public var title: String {
        switch self {
        case .hourly: "Every hour"
        case .daily: "Every day"
        case .weekly: "Every week"
        }
    }
}

/// A list kept up to date from an address: where it comes from, how often it's downloaded, and how the last download
/// went. The filter downloads it, so it stays up to date when no one is logged in.
public struct Subscription: Codable, Hashable, Sendable {
    /// An https address: the server must have a certificate macOS trusts.
    public var url: URL
    public var interval: UpdateInterval
    /// When it was last downloaded and read.
    public var lastUpdated: Date?
    /// When a download was last tried, whether or not it worked.
    public var lastChecked: Date?
    /// Why the last try failed; nil when it worked.
    public var lastError: String?

    public init(url: URL, interval: UpdateInterval = .daily, lastUpdated: Date? = nil, lastChecked: Date? = nil, lastError: String? = nil) {
        self.url = url
        self.interval = interval
        self.lastUpdated = lastUpdated
        self.lastChecked = lastChecked
        self.lastError = lastError
    }

    /// How long to wait after a failed try before trying again: an hour, or the interval when it's shorter.
    public static let retryAfter: TimeInterval = 3_600

    /// Whether it's time to download it again: it never was, its interval has passed since the last time it worked, or
    /// the last try failed an hour ago.
    public func isDue(at now: Date) -> Bool {
        guard let checked = lastChecked else { return true }
        if lastError != nil { return now.timeIntervalSince(checked) >= min(Self.retryAfter, interval.seconds) }
        guard let updated = lastUpdated else { return true }
        return now.timeIntervalSince(updated) >= interval.seconds
    }

    /// Whether an address can be subscribed to: https, with a host.
    public static func isValid(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && !(url.host ?? "").isEmpty
    }
}

/// A group of rules, which can be turned off as a whole.
public struct RuleGroup: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        /// Made here: its rules are kept and edited like any other.
        case local
        /// Comes with GuardDog.
        case factory
        /// Downloaded from an address and kept up to date: its rules can be turned off one by one, but not changed.
        case remote
    }

    public var id: UUID
    public var name: String
    public var kind: Kind
    public var isEnabled: Bool
    public var notes: String
    /// Where a remote group comes from.
    public var subscription: Subscription?
    /// A remote group's allow rules are left out: only what it denies applies.
    public var ignoresAllowRules: Bool
    /// A remote group's rules turned off one by one (they keep their identifiers across updates while they don't
    /// change).
    public var disabledRules: Set<UUID>
    /// A remote group's rules that came in an update and wait to be looked at (Settings ▸ Advanced); nil for none.
    public var rulesToReview: Set<UUID>?
    /// How many blocklist entries a remote group's last download held.
    public var entryCount: Int
    /// The description a remote group gave itself.
    public var summary: String
    public var created: Date

    public init(id: UUID = UUID(), name: String, kind: Kind = .local, isEnabled: Bool = true, notes: String = "",
                subscription: Subscription? = nil, ignoresAllowRules: Bool = false, disabledRules: Set<UUID> = [], entryCount: Int = 0,
                summary: String = "", created: Date = Date()) {
        self.id = id
        self.name = name
        self.kind = kind
        self.isEnabled = isEnabled
        self.notes = notes
        self.subscription = subscription
        self.ignoresAllowRules = ignoresAllowRules
        self.disabledRules = disabledRules
        self.entryCount = entryCount
        self.summary = summary
        self.created = created
    }

    public var isRemote: Bool { kind == .remote }
}

/// The groups that come with GuardDog.
public enum FactoryGroups {
    public static let macOSServicesID = UUID(uuidString: "6775A7D0-0100-4000-8000-000000000100")!
    public static let iCloudServicesID = UUID(uuidString: "6775A7D0-0101-4000-8000-000000000101")!

    public static func all(now: Date = Date()) -> [RuleGroup] {
        [RuleGroup(id: macOSServicesID, name: "macOS Services", kind: .factory,
                   notes: "Lets the parts of macOS that work in the background connect, leaving out the general-purpose tools a script could use.",
                   created: now),
         RuleGroup(id: iCloudServicesID, name: "iCloud Services", kind: .factory,
                   notes: "Lets macOS’s background services reach iCloud’s servers, so mail, contacts, calendars, photos, iCloud Drive and Keychain keep syncing even with the macOS Services group off.",
                   created: now)]
    }

    /// The group a rule that comes with GuardDog is filed in.
    public static func group(ofFactoryRule id: UUID) -> UUID? {
        switch id {
        case FactoryRules.macOSServicesID, FactoryRules.macOSLocalIncomingID: macOSServicesID
        case FactoryRules.iCloudID: iCloudServicesID
        default: nil
        }
    }

    /// The rules of the factory groups a library gained (`added`), for a library from before they came with GuardDog
    /// (`hadFactoryGroups`); a new library gets every factory rule from the start. None that `rules` has already.
    static func rulesJoining(_ rules: [Rule], added: Set<UUID>, hadFactoryGroups: Bool, now: Date) -> [Rule] {
        guard hadFactoryGroups, !added.isEmpty else { return [] }
        let ids = Set(rules.map(\.id))
        return FactoryRules.all(teamID: nil, now: now).filter { rule in
            rule.groupID.map(added.contains) == true && !ids.contains(rule.id)
        }
    }
}

/// The forms a blocklist can come in.
public enum BlocklistFormat: String, Codable, Sendable, CaseIterable {
    /// Told from the content.
    case automatic
    /// A hosts file: "0.0.0.0 ads.example.net". Each name is blocked exactly.
    case hosts
    /// One domain per line: each is blocked with every name under it.
    case domains
    /// Addresses, ranges and networks ("203.0.113.0/24"), one per line.
    case addresses
    /// Ad-blocking filter lines: only "||example.net^" (a domain and every name under it) is read.
    case adblock
    /// A rule group in JSON: the names and addresses it denies.
    case json

    public var title: String {
        switch self {
        case .automatic: "Automatic"
        case .hosts: "Hosts file"
        case .domains: "Domain list"
        case .addresses: "Addresses and networks"
        case .adblock: "Ad-blocking filter"
        case .json: "Rule group (JSON)"
        }
    }
}

/// A blocklist: every name and address it lists is denied for every app, as a rule of normal priority would deny it.
/// Either subscribed to at an address, and downloaded again as its interval says, or kept on this Mac, its entries read
/// from a file the person chose (no subscription).
public struct Blocklist: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    /// The catalog entry it was chosen from, if it was.
    public var catalogID: String?
    public var format: BlocklistFormat
    public var isEnabled: Bool
    /// Where it's downloaded from; nil for a list kept on this Mac.
    public var subscription: Subscription?
    /// How many entries its last download (or its file) held.
    public var entryCount: Int
    public var created: Date
    /// A list kept on this Mac: when its entries were last read from a file.
    public var imported: Date?

    public init(id: UUID = UUID(), name: String, catalogID: String? = nil, format: BlocklistFormat = .automatic, isEnabled: Bool = true,
                subscription: Subscription?, entryCount: Int = 0, created: Date = Date(), imported: Date? = nil) {
        self.id = id
        self.name = name
        self.catalogID = catalogID
        self.format = format
        self.isEnabled = isEnabled
        self.subscription = subscription
        self.entryCount = entryCount
        self.created = created
        self.imported = imported
    }

    /// Whether it's kept on this Mac, from a file, rather than downloaded.
    public var isLocal: Bool { subscription == nil }

    /// The largest list GuardDog reads, downloaded or from a file: 64 MB.
    public static let sizeLimit = 64 * 1024 * 1024
}

/// Everything that organizes the rules: profiles, networks, groups and blocklists. Kept by the filter in
/// `library.json`, and sent to its clients whole when it changes.
public struct RuleLibrary: Codable, Hashable, Sendable {
    public var profiles: [Profile]
    public var groups: [RuleGroup]
    public var blocklists: [Blocklist]
    public var networks: [KnownNetwork]
    /// Blocklist entries turned off, in every list that has them ("ads.example.net", "203.0.113.0/24").
    public var disabledEntries: Set<String>
    /// The network the Mac is on now, when it's one GuardDog knows by its router.
    public var currentNetworkID: String?

    public init(profiles: [Profile] = [], groups: [RuleGroup] = [], blocklists: [Blocklist] = [], networks: [KnownNetwork] = [],
                disabledEntries: Set<String> = [], currentNetworkID: String? = nil) {
        self.profiles = profiles
        self.groups = groups
        self.blocklists = blocklists
        self.networks = networks
        self.disabledEntries = disabledEntries
        self.currentNetworkID = currentNetworkID
    }

    private enum CodingKeys: String, CodingKey {
        case profiles, groups, blocklists, networks, disabledEntries, currentNetworkID
    }

    /// Reads a library kept by an earlier version too: what it didn't keep is empty.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        profiles = try values.decodeIfPresent([Profile].self, forKey: .profiles) ?? []
        groups = try values.decodeIfPresent([RuleGroup].self, forKey: .groups) ?? []
        blocklists = try values.decodeIfPresent([Blocklist].self, forKey: .blocklists) ?? []
        networks = try values.decodeIfPresent([KnownNetwork].self, forKey: .networks) ?? []
        disabledEntries = try values.decodeIfPresent(Set<String>.self, forKey: .disabledEntries) ?? []
        currentNetworkID = try values.decodeIfPresent(String.self, forKey: .currentNetworkID)
    }

    public func profile(_ id: UUID?) -> Profile? { id.flatMap { id in profiles.first { $0.id == id } } }
    public func group(_ id: UUID?) -> RuleGroup? { id.flatMap { id in groups.first { $0.id == id } } }
    public func blocklist(_ id: UUID?) -> Blocklist? { id.flatMap { id in blocklists.first { $0.id == id } } }
    public func network(_ id: String?) -> KnownNetwork? { id.flatMap { id in networks.first { $0.id == id } } }

    public var currentNetwork: KnownNetwork? { network(currentNetworkID) }

    /// The factory groups added when they're missing (a library from before they existed, or a new one), after the ones
    /// it has, ahead of the others. The ones added.
    @discardableResult
    mutating func addFactoryGroups(now: Date) -> Set<UUID> {
        var added = Set<UUID>()
        for group in FactoryGroups.all(now: now) where !groups.contains(where: { $0.id == group.id }) {
            let index = groups.lastIndex { $0.kind == .factory }.map { $0 + 1 } ?? 0
            groups.insert(group, at: index)
            added.insert(group.id)
        }
        return added
    }

    /// Whether a rule applies with these profiles, groups and settings: it's in no profile or the one that's on, and in
    /// no group, or in one that's on (a remote group that ignores allow rules leaves its allow rules out). Whether the
    /// rule itself is on is the compiled rules' to check.
    public func applies(_ rule: Rule, activeProfile: UUID?) -> Bool {
        if let profile = rule.profileID, profile != activeProfile { return false }
        guard let id = rule.groupID, let group = group(id) else { return true }
        if !group.isEnabled { return false }
        if group.kind == .remote, group.ignoresAllowRules, rule.action == .allow { return false }
        return true
    }
}

/// Something the filter tells its clients about, which GuardDog Helper may show as a notification or an alert.
public enum FilterNotice: Codable, Hashable, Sendable {
    /// A profile was turned on (nil: every profile off) because the Mac joined a network (by name).
    case profileSwitched(profile: String?, network: String?)
    /// The Mac joined a network GuardDog hadn't seen: what should it be called, and what should happen?
    case newNetwork(KnownNetwork)
    /// A subscription (a blocklist or a remote group, by name) couldn't be downloaded or read.
    case subscriptionFailed(name: String, reason: String)
    /// A subscription was downloaded and read, with how many entries and rules it holds.
    case subscriptionUpdated(name: String, entries: Int, rules: Int)
}

/// A temporary rule that has ended, kept for a while so it can be brought back.
public struct EndedRule: Codable, Hashable, Sendable, Identifiable {
    public var rule: Rule
    public var ended: Date

    public init(rule: Rule, ended: Date) {
        self.rule = rule
        self.ended = ended
    }

    public var id: UUID { rule.id }
}

/// Several changes to the rules made at once, or none of them: an import, a change to many rules, a rule dragged to a
/// group.
public struct RuleChanges: Codable, Hashable, Sendable {
    /// Groups added (or changed) first, for the rules to be filed in.
    public var groups: [RuleGroup]
    public var add: [Rule]
    public var update: [Rule]
    public var delete: [UUID]

    public init(groups: [RuleGroup] = [], add: [Rule] = [], update: [Rule] = [], delete: [UUID] = []) {
        self.groups = groups
        self.add = add
        self.update = update
        self.delete = delete
    }

    public var isEmpty: Bool { groups.isEmpty && add.isEmpty && update.isEmpty && delete.isEmpty }
}
