import Foundation

/// A notification or sound rule covered a connection once the deciding rules were done with it: GuardDog Helper (or the
/// app, while the helper isn't running) shows the notification or plays the sound. The filter only says so; whether to, and
/// how loud, is each person's to set.
public struct ConnectionCue: Codable, Sendable, Equatable {
    public enum Kind: Codable, Sendable, Equatable {
        case notification
        /// The rule's sound; nil for the default.
        case sound(String?)
    }

    public var ruleID: UUID
    public var kind: Kind
    public var facts: FlowFacts
    /// What the deciding rules did: allowed it, or denied it.
    public var allowed: Bool

    public init(ruleID: UUID, kind: Kind, facts: FlowFacts, allowed: Bool) {
        self.ruleID = ruleID
        self.kind = kind
        self.facts = facts
        self.allowed = allowed
    }

    /// The most cues the filter sends in a second, so a rule that covers every connection can't flood the people
    /// listening: beyond it, cues are dropped until the next second.
    public static let perSecond = 30
}

extension FlowFacts {
    /// The same connection facts for another connection of the same kind (one of several waiting on one alert).
    public func withID(_ id: UUID) -> FlowFacts {
        var copy = FlowFacts(id: id, started: started, direction: direction, transport: transport, remote: remote, local: local,
                             remoteHostname: remoteHostname, app: app, via: via, pid: pid, appInstance: appInstance, userID: userID,
                             hostnameSource: hostnameSource)
        copy.remoteHostname = remoteHostname
        copy.hostnameSource = hostnameSource
        return copy
    }
}

/// A sound a rule can play: one of GuardDog's own tones, made as it plays, or one of macOS's alert sounds. Rules keep
/// its `id`; a rule without one plays the standard sound.
public struct RuleSound: Hashable, Sendable, Identifiable {
    /// "bell" for a tone of GuardDog's own, "system:Glass" for a macOS sound.
    public let id: String
    public let title: String
    /// Whether it keeps sounding while the connection moves data, faster and higher the more it moves, rather than
    /// once as the connection starts.
    public let followsTraffic: Bool

    public init(id: String, title: String, followsTraffic: Bool = false) {
        self.id = id
        self.title = title
        self.followsTraffic = followsTraffic
    }

    /// GuardDog's own tones, in the order the menus list them.
    public static let tones: [RuleSound] = [
        RuleSound(id: "woof", title: "Woof"),
        RuleSound(id: "bell", title: "Bell"),
        RuleSound(id: "blip", title: "Blip"),
        RuleSound(id: "pluck", title: "Pluck"),
        RuleSound(id: "knock", title: "Knock"),
        RuleSound(id: "chirp", title: "Chirp"),
        RuleSound(id: "drip", title: "Drip", followsTraffic: true),
        RuleSound(id: "ticker", title: "Ticker", followsTraffic: true),
        RuleSound(id: "swell", title: "Swell", followsTraffic: true),
    ]

    /// macOS's alert sounds (System Settings ▸ Sound), by name.
    public static let systemNames = ["Basso", "Blow", "Bottle", "Frog", "Funk", "Glass", "Hero", "Morse", "Ping", "Pop",
                                     "Purr", "Sosumi", "Submarine", "Tink"]

    public static let systemPrefix = "system:"

    public static var system: [RuleSound] {
        systemNames.map { RuleSound(id: systemPrefix + $0, title: $0) }
    }

    public static var all: [RuleSound] { tones + system }

    /// The sound a rule without one of its own plays.
    public static let standard = tones[0]

    /// The sound a rule names, or the standard one when it names none, or one this version doesn't have.
    public static func named(_ id: String?) -> RuleSound {
        guard let id else { return standard }
        return all.first { $0.id == id } ?? standard
    }

    /// The macOS sound's name, for a system sound.
    public var systemName: String? {
        id.hasPrefix(Self.systemPrefix) ? String(id.dropFirst(Self.systemPrefix.count)) : nil
    }
}

/// Who plays a sound or shows a notification: one listener for each, so nothing sounds twice.
public enum CueRouting {
    /// A client that could: its role and the user it runs as.
    public struct Listener: Hashable, Sendable {
        public var role: ClientRole
        public var userID: UInt32

        public init(role: ClientRole, userID: UInt32) {
            self.role = role
            self.userID = userID
        }
    }

    /// Whether `listener` plays or shows `cue`: the GuardDog Helper of the person whose program connected (of the
    /// person at the screen, for macOS's own programs), or their GuardDog app while their helper isn't running.
    public static func isFor(_ cue: ConnectionCue, listener: Listener, among listeners: Set<Listener>, console: UInt32?) -> Bool {
        guard listener.role == .helper || listener.role == .app else { return false }
        let person = cue.facts.userID.flatMap { $0 >= OtherUsers.firstPerson ? $0 : nil } ?? console
        guard let person, listener.userID == person else { return false }
        if listener.role == .app { return !listeners.contains(Listener(role: .helper, userID: person)) }
        return true
    }
}
