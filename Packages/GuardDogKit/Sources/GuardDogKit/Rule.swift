import Foundation

// A rule says what to do with the connections it matches: which program, which way, to where, on which ports and with
// which protocol. When more than one rule matches a connection, the most specific one decides (see `RuleRank`).

/// What a rule does with the connections it matches.
public enum RuleAction: String, Codable, Sendable, CaseIterable {
    case allow, deny, ask
    /// Decides nothing: the connections it covers are decided by the other rules as usual, and kept out of the
    /// history and the Monitor.
    case hide

    public var title: String {
        switch self {
        case .allow: "Allow"
        case .deny: "Deny"
        case .ask: "Ask"
        case .hide: "Hide"
        }
    }
}

/// How a rule ranks against others that match the same connection, before anything else is compared.
public enum RulePriority: String, Codable, Sendable, CaseIterable {
    case normal, high
    /// Above every other rule: set by GuardDog when a program's code changed and the person chose to deny it.
    case override

    public var title: String {
        switch self {
        case .normal: "Normal"
        case .high: "High"
        case .override: "Override"
        }
    }

    var rank: Int {
        switch self {
        case .normal: 0
        case .high: 1
        case .override: 2
        }
    }
}

/// Which way the connections a rule matches go.
public enum DirectionMatch: String, Codable, Sendable, CaseIterable {
    case outgoing, incoming, both

    public init(_ direction: FlowDirection) {
        self = direction == .incoming ? .incoming : .outgoing
    }

    public func matches(_ direction: FlowDirection) -> Bool {
        switch self {
        case .both: true
        case .outgoing: direction == .outgoing
        case .incoming: direction == .incoming
        }
    }

    public var title: String {
        switch self {
        case .outgoing: "Outgoing"
        case .incoming: "Incoming"
        case .both: "Both directions"
        }
    }
}

/// One program a rule is about: the app, and optionally the process that connects for it.
public struct ProgramMatch: Codable, Hashable, Sendable {
    /// The app, as GuardDog knew it when the rule was made.
    public var identity: ProcessIdentity
    /// The process that connects for the app; nil for any (the app itself included).
    public var via: ProcessIdentity?
    /// Whether the program must still be signed as it was (by its key, `ProcessIdentity.key`). Off, the rule matches any
    /// program at the same path, whatever its signature.
    public var checksIdentity: Bool

    public init(identity: ProcessIdentity, via: ProcessIdentity? = nil, checksIdentity: Bool = true) {
        self.identity = identity
        self.via = via
        self.checksIdentity = checksIdentity
    }
}

/// Which programs a rule is about.
public enum ProcessMatch: Codable, Hashable, Sendable {
    /// Every program.
    case any
    /// Every program whose signature proves who made it (Apple, the App Store or an identified developer).
    case anySigned
    /// Every part of macOS.
    case macOS
    /// The parts of macOS that work in the background, outside the apps people open: macOS without its apps and
    /// without the general-purpose tools a script could use to reach anywhere (`generalPurposeTools`).
    case macOSServices
    /// One program.
    case program(ProgramMatch)

    /// Programs of macOS that run what they're told to (a shell, a scripting language, a download tool), so a rule
    /// for macOS's background services leaves them out: anything could use them.
    public static let generalPurposeTools: Set<String> = [
        "curl", "nc", "ncat", "netcat", "ssh", "scp", "sftp", "telnet", "ftp", "tftp", "nscurl", "python", "python3",
        "perl", "perl5.34", "perl5.30", "ruby", "php", "osascript", "sh", "bash", "zsh", "dash", "ksh", "tcsh", "csh",
        "tclsh", "wish", "expect", "swift", "node", "rsync", "openssl", "socat", "jsc", "lua", "awk", "screen", "tmux",
    ]

    public var title: String {
        switch self {
        case .any: "Any process"
        case .anySigned: "Any validly signed process"
        case .macOS: "Any macOS process"
        case .macOSServices: "macOS services"
        case let .program(program):
            program.via.map { "\(program.identity.displayName) via \($0.displayName)" } ?? program.identity.displayName
        }
    }

    /// The title as it reads inside a sentence: "any process", "Safari".
    public var phrase: String {
        switch self {
        case .any: "any process"
        case .anySigned: "any validly signed process"
        case .macOS: "any macOS process"
        case .macOSServices, .program: title
        }
    }

    /// The program, when the rule is about one.
    public var program: ProgramMatch? {
        if case let .program(program) = self { program } else { nil }
    }
}

/// Where the connections a rule matches go (or, for incoming ones, come from).
public enum RemoteMatch: Codable, Hashable, Sendable {
    case any
    /// These host names exactly.
    case hosts([String])
    /// These domains, and every name under them.
    case domains([String])
    /// These addresses: single addresses, ranges ("192.0.2.1-192.0.2.50") and networks ("192.0.2.0/24").
    case addresses([String])
    /// Devices on the same network as the Mac.
    case localNetwork
    /// Many devices at once.
    case multicast
    /// Every device on the network.
    case broadcast
    /// Bonjour, how devices on the network find each other (multicast DNS).
    case bonjour

    /// The entries of a list, for the kinds that have one.
    public var entries: [String] {
        switch self {
        case let .hosts(list), let .domains(list), let .addresses(list): list
        default: []
        }
    }

    public var title: String {
        switch self {
        case .any: "Any server"
        case let .hosts(list): Self.list(list)
        case let .domains(list): Self.list(list)
        case let .addresses(list): Self.list(list)
        case .localNetwork: "The local network"
        case .multicast: "Multicast"
        case .broadcast: "Broadcast"
        case .bonjour: "Bonjour"
        }
    }

    /// The title as it reads inside a sentence: "any server", "the local network", "example.com".
    public var phrase: String {
        switch self {
        case .any: "any server"
        case .localNetwork: "the local network"
        case .multicast: "multicast addresses"
        case .broadcast: "broadcast addresses"
        default: title
        }
    }

    private static func list(_ entries: [String]) -> String {
        switch entries.count {
        case 0: "Nothing"
        case 1: entries[0]
        case 2: entries.joined(separator: ", ")
        default: "\(entries[0]) and \(entries.count - 1) more"
        }
    }
}

/// The ports a rule matches: any, or a list of ports and ranges.
public struct PortSet: Codable, Hashable, Sendable, CustomStringConvertible {
    /// Empty for any port.
    public var ranges: [ClosedRange<UInt16>]

    public init(_ ranges: [ClosedRange<UInt16>] = []) {
        self.ranges = ranges
    }

    public static let any = PortSet()

    public static func single(_ port: UInt16) -> PortSet { PortSet([port...port]) }

    /// "443", "80, 443", "8000-8100": nil when the text isn't a list of ports. Empty text is any port.
    public init?(parsing text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty || trimmed.lowercased() == "any" {
            ranges = []
            return
        }
        var ranges: [ClosedRange<UInt16>] = []
        for part in trimmed.split(whereSeparator: { $0 == "," || $0 == " " }) where !part.isEmpty {
            let bounds = part.split(separator: "-", maxSplits: 1).map { UInt16($0.trimmingCharacters(in: .whitespaces)) }
            if bounds.count == 1, let port = bounds[0] {
                ranges.append(port...port)
            } else if bounds.count == 2, let low = bounds[0], let high = bounds[1], low <= high {
                ranges.append(low...high)
            } else {
                return nil
            }
        }
        self.ranges = ranges
    }

    public var isAny: Bool { ranges.isEmpty }

    /// How many ports the set holds.
    public var count: Int {
        isAny ? 65_536 : ranges.reduce(0) { $0 + Int($1.upperBound) - Int($1.lowerBound) + 1 }
    }

    public func contains(_ port: UInt16?) -> Bool {
        if isAny { return true }
        guard let port else { return false }
        return ranges.contains { $0.contains(port) }
    }

    public var description: String {
        isAny ? "Any port" : ranges.map { $0.lowerBound == $0.upperBound ? "\($0.lowerBound)" : "\($0.lowerBound)-\($0.upperBound)" }
            .joined(separator: ", ")
    }
}

/// A running program: its process ID, and the version of that ID, which tells it apart from a later process given the
/// same ID.
public struct ProcessInstance: Codable, Hashable, Sendable {
    public var pid: Int32
    public var pidVersion: Int32

    public init(pid: Int32, pidVersion: Int32) {
        self.pid = pid
        self.pidVersion = pidVersion
    }
}

/// A person's time logged in to the Mac, from logging in to logging out.
public struct LoginSession: Codable, Hashable, Sendable {
    public var userID: UInt32
    /// macOS's identifier of the session; empty when it couldn't be told (the rule then lasts until the Mac restarts).
    public var sessionID: String

    public init(userID: UInt32, sessionID: String) {
        self.userID = userID
        self.sessionID = sessionID
    }
}

/// How long a rule lasts.
public enum RuleLifetime: Codable, Hashable, Sendable {
    case forever
    case until(Date)
    /// Until the app quits: the one running when the rule was made.
    case untilQuit(ProcessInstance, bootSession: String)
    case untilLogout(LoginSession, bootSession: String)
    case untilRestart(bootSession: String)

    public var isTemporary: Bool { self != .forever }

    /// The time it ends, for a rule that lasts until one.
    public var endDate: Date? {
        if case let .until(date) = self { date } else { nil }
    }
}

/// Where a rule came from.
public enum RuleOrigin: String, Codable, Sendable, CaseIterable {
    /// Made in the rules editor.
    case user
    /// An answer to a connection alert.
    case alert
    /// Made from the Monitor (Allow or Deny on a row).
    case monitor
    /// Made because GuardDog was set to allow or deny silently.
    case silentMode
    /// Made because no one could answer an alert.
    case fallback
    /// Made when an alert went unanswered for the time set in Settings.
    case autoAnswer
    /// Comes with GuardDog.
    case factory
    /// Made when a program's code changed and the person chose to deny it.
    case identityChange
    /// Read from a rule file.
    case imported
    /// From a rule group subscribed to at an address.
    case subscription
}

/// A rule.
public struct Rule: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var process: ProcessMatch
    public var direction: DirectionMatch
    public var remote: RemoteMatch
    public var ports: PortSet
    /// Nil for any protocol.
    public var transport: TransportProtocol?
    public var action: RuleAction
    public var priority: RulePriority
    public var lifetime: RuleLifetime
    public var isEnabled: Bool
    /// Made without asking (silently, as a fallback, or by a timeout): listed under To Review until someone approves it.
    public var needsReview: Bool
    public var notes: String
    public var origin: RuleOrigin
    /// The rule's own name, for the ones that come with GuardDog ("macOS services").
    public var name: String?
    public var created: Date
    public var modified: Date
    public var lastUsed: Date?
    public var useCount: Int
    /// The profile the rule belongs to: it applies only while that profile is on. Nil: it applies in every profile.
    public var profileID: UUID?
    /// The rule group it's filed in, if any: a group can be turned off as a whole.
    public var groupID: UUID?

    public init(id: UUID = UUID(), process: ProcessMatch, direction: DirectionMatch = .outgoing, remote: RemoteMatch = .any,
                ports: PortSet = .any, transport: TransportProtocol? = nil, action: RuleAction, priority: RulePriority = .normal,
                lifetime: RuleLifetime = .forever, isEnabled: Bool = true, needsReview: Bool = false, notes: String = "",
                origin: RuleOrigin = .user, name: String? = nil, created: Date = Date(), modified: Date? = nil,
                lastUsed: Date? = nil, useCount: Int = 0, profileID: UUID? = nil, groupID: UUID? = nil) {
        self.id = id
        self.process = process
        self.direction = direction
        self.remote = remote
        self.ports = ports
        self.transport = transport
        self.action = action
        self.priority = priority
        self.lifetime = lifetime
        self.isEnabled = isEnabled
        self.needsReview = needsReview
        self.notes = notes
        self.origin = origin
        self.name = name
        self.created = created
        self.modified = modified ?? created
        self.lastUsed = lastUsed
        self.useCount = useCount
        self.profileID = profileID
        self.groupID = groupID
    }

    private enum CodingKeys: String, CodingKey {
        case id, process, direction, remote, ports, transport, action, priority, lifetime, isEnabled, needsReview, notes, origin,
             name, created, modified, lastUsed, useCount, profileID, groupID
    }

    /// Reads a rule kept by an earlier version too: what it didn't keep takes its default.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        process = try values.decode(ProcessMatch.self, forKey: .process)
        direction = try values.decodeIfPresent(DirectionMatch.self, forKey: .direction) ?? .outgoing
        remote = try values.decodeIfPresent(RemoteMatch.self, forKey: .remote) ?? .any
        ports = try values.decodeIfPresent(PortSet.self, forKey: .ports) ?? .any
        transport = try values.decodeIfPresent(TransportProtocol.self, forKey: .transport)
        action = try values.decode(RuleAction.self, forKey: .action)
        priority = try values.decodeIfPresent(RulePriority.self, forKey: .priority) ?? .normal
        lifetime = try values.decodeIfPresent(RuleLifetime.self, forKey: .lifetime) ?? .forever
        isEnabled = try values.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        needsReview = try values.decodeIfPresent(Bool.self, forKey: .needsReview) ?? false
        notes = try values.decodeIfPresent(String.self, forKey: .notes) ?? ""
        origin = try values.decodeIfPresent(RuleOrigin.self, forKey: .origin) ?? .user
        name = try values.decodeIfPresent(String.self, forKey: .name)
        created = try values.decodeIfPresent(Date.self, forKey: .created) ?? Date()
        modified = try values.decodeIfPresent(Date.self, forKey: .modified) ?? created
        lastUsed = try values.decodeIfPresent(Date.self, forKey: .lastUsed)
        useCount = try values.decodeIfPresent(Int.self, forKey: .useCount) ?? 0
        profileID = try values.decodeIfPresent(UUID.self, forKey: .profileID)
        groupID = try values.decodeIfPresent(UUID.self, forKey: .groupID)
    }

    /// Whether two rules are the same rule, apart from when it was last used and how often.
    public func sameSettings(as other: Rule) -> Bool {
        var a = self, b = other
        a.lastUsed = nil
        b.lastUsed = nil
        a.useCount = 0
        b.useCount = 0
        return a == b
    }

    /// What the rule does, in a sentence: "Allow Safari to connect to example.com on TCP port 443".
    public var sentence: String {
        if let name { return "\(action.title) \(name)" }
        let who = process.phrase
        var line: String
        switch direction {
        case .outgoing: line = "\(action.title) \(who) to connect to \(remote.phrase)"
        case .incoming: line = "\(action.title) \(remote.phrase) to connect to \(who)"
        case .both: line = "\(action.title) \(who) to connect to and from \(remote.phrase)"
        }
        let protocolName = transport?.title ?? ""
        if !ports.isAny {
            let word = ports.count == 1 ? "port" : "ports"
            line += " on \(protocolName.isEmpty ? "" : protocolName + " ")\(word) \(ports)"
        } else if !protocolName.isEmpty {
            line += " over \(protocolName)"
        }
        return line
    }
}
