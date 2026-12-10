import Foundation

/// What happened to a connection: allowed, denied, or waiting for an answer; and why.
public struct FlowVerdict: Codable, Hashable, Sendable {
    public enum Action: String, Codable, Sendable {
        case allowed, denied, waiting
    }

    public enum Reason: String, Codable, Sendable {
        /// A rule decided (`ruleID`).
        case rule
        /// A blocklist's entry denied it (`entry`).
        case blocklist
        /// GuardDog was set to allow or deny silently: a rule was made for review (`ruleID`).
        case silentMode
        /// No one could answer: a rule was made for review (`ruleID`).
        case fallback
        /// Someone answered the alert (with a rule, `ruleID`, or just this once).
        case answered
        /// No one answered in the time set in Settings: a rule was made for review (`ruleID`).
        case autoAnswered
        /// The network filter was off.
        case filterOff
        /// A lookup by macOS's own name resolver, which is never held up: everything else depends on it.
        case exempt
        /// macOS gave up on the connection while it waited for an answer (it waits 10 seconds for UDP).
        case expired
        /// Waiting for an answer.
        case waiting
        /// Seen while GuardDog only watched, before it decided anything.
        case watching
    }

    public var action: Action
    public var reason: Reason
    public var ruleID: UUID?
    /// The blocklist entry that denied it ("ads.example.net", "203.0.113.0/24").
    public var entry: String?

    public init(_ action: Action, _ reason: Reason, rule: UUID? = nil, entry: String? = nil) {
        self.action = action
        self.reason = reason
        ruleID = rule
        self.entry = entry
    }

    public static let waiting = FlowVerdict(.waiting, .waiting)
    public static let watching = FlowVerdict(.allowed, .watching)
    public static let filterOff = FlowVerdict(.allowed, .filterOff)
    public static let exempt = FlowVerdict(.allowed, .exempt)
}

/// Something an alert points out about a connection before it's answered.
public enum AlertWarning: Codable, Hashable, Sendable {
    /// The program's signature doesn't prove who made it: ad hoc, unsigned, broken, or a development build.
    case signature(SignerKind)
    /// macOS moved the app to a random place before opening it (App Translocation): it was opened from where it was
    /// downloaded, and its path says little.
    case translocated
    /// The server's name is an international name, shown as people read it: it may imitate another name.
    case internationalName(String)
    /// GuardDog only knows the server's address, not the name the app asked for.
    case noHostname
    /// The program's code changed since rules were made for it: they no longer apply.
    case codeChanged(previous: ProcessIdentity)
    /// The server's name came from the connection's own first bytes, and no DNS answer gave the address for it. With
    /// Settings ▸ Security's "Verify server names", rules for the name can deny it but not allow it.
    case unverifiedName(String)

    public var title: String {
        switch self {
        case let .signature(signer):
            switch signer {
            case .development: "Development build"
            case .unchecked: "Signature not checked"
            default: signer.title
            }
        case .translocated: "Opened from a download"
        case .internationalName: "International name"
        case .noHostname: "No host name"
        case .codeChanged: "Code changed"
        case .unverifiedName: "Unverified name"
        }
    }

    public var message: String {
        switch self {
        case .signature(.development):
            "The program is signed with a development certificate: a developer's own build, not one meant to be shared."
        case .signature(.invalid):
            "The program's signature doesn't match its code: it was changed after it was signed, or it's damaged."
        case .signature(.unsigned):
            "The program isn't signed, so there's no telling who made it."
        case .signature(.unchecked):
            "GuardDog couldn't read the program's signature, so there's no telling who made it. Its rules know it by where it is."
        case .signature:
            "The program is signed without an identity (ad hoc), so there's no telling who made it."
        case .translocated:
            "macOS opened the app from a temporary place because it hasn't been moved out of the folder it was downloaded to."
        case let .internationalName(name):
            "The server's name is written with international letters (\(name)). Such names can look like other, familiar ones."
        case .noHostname:
            "GuardDog knows only the server's address, not the name the app asked for."
        case let .codeChanged(previous):
            "\(previous.displayName)'s code is no longer signed the way it was when its rules were made (it was \(previous.signer.title.lowercased())), so they don't apply. If you didn't just update it, it may have been tampered with."
        case let .unverifiedName(name):
            "The app named the server \(name) itself, and no DNS lookup gave this address for that name. Because Verify server names is on, rules for the name can deny this connection but not allow it."
        }
    }

    /// Whether it's about something that may be harmful, rather than just worth knowing.
    public var isSerious: Bool {
        switch self {
        case .signature(.invalid), .codeChanged, .internationalName: true
        default: false
        }
    }
}

/// A connection waiting for someone to decide it, with any more like it (same app, same server, same port and
/// protocol) that came while it waited.
public struct PendingAlert: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    /// The first connection.
    public var facts: FlowFacts
    public var firstSeen: Date
    public var lastSeen: Date
    /// Connections that asked so far.
    public var connectionCount: Int
    /// Connections still held up waiting (macOS lets a UDP connection wait 10 seconds at most).
    public var waitingCount: Int
    /// The other ends' addresses seen so far.
    public var addresses: [String]
    public var warnings: [AlertWarning]
    /// Who shows the alert: GuardDog Helper, or the app when the helper isn't running.
    public var presenter: ClientRole?
    /// The Ask rule that sent the connection here, if one did.
    public var askRuleID: UUID?

    public init(id: UUID = UUID(), facts: FlowFacts, firstSeen: Date, lastSeen: Date? = nil, connectionCount: Int = 1,
                waitingCount: Int = 1, addresses: [String] = [], warnings: [AlertWarning] = [], presenter: ClientRole? = nil,
                askRuleID: UUID? = nil) {
        self.id = id
        self.facts = facts
        self.firstSeen = firstSeen
        self.lastSeen = lastSeen ?? firstSeen
        self.connectionCount = connectionCount
        self.waitingCount = waitingCount
        self.addresses = addresses
        self.warnings = warnings
        self.presenter = presenter
        self.askRuleID = askRuleID
    }

    /// The program's code before it changed, when it did.
    public var previousIdentity: ProcessIdentity? {
        for case let .codeChanged(previous) in warnings { return previous }
        return nil
    }

    /// What an answer can cover, broadest first: any connection, the server's domain, the server itself (by name, or by
    /// address when its name isn't known).
    public var remoteChoices: [AlertRemoteScope] {
        var choices: [AlertRemoteScope] = [.any]
        if let host = facts.remoteHostname {
            let domain = DomainName.registrable(host)
            if domain != host, facts.direction == .outgoing { choices.append(.domain(domain)) }
            choices.append(.host(host))
        } else if let address = facts.remote?.address {
            choices.append(.address(address))
        }
        return choices
    }

    /// What an answer covers unless the person chooses otherwise.
    public func defaultRemote(_ preference: AlertRemoteDefault) -> AlertRemoteScope {
        let choices = remoteChoices
        switch preference {
        case .domain:
            if let domain = choices.first(where: { if case .domain = $0 { true } else { false } }) { return domain }
            return choices.last ?? .any
        case .host:
            return choices.last ?? .any
        }
    }
}

/// What an answer to an alert covers.
public enum AlertRemoteScope: Codable, Hashable, Sendable {
    case any
    case domain(String)
    case host(String)
    case address(String)

    public var title: String {
        switch self {
        case .any: "Any Connection"
        case let .domain(domain): domain
        case let .host(host): host
        case let .address(address): address
        }
    }

    var remote: RemoteMatch {
        switch self {
        case .any: .any
        case let .domain(domain): .domains([domain])
        case let .host(host): .hosts([host])
        case let .address(address): .addresses([address])
        }
    }
}

/// What to do about a program whose code changed.
public enum IdentityChoice: String, Codable, Sendable {
    /// Deny every connection from the changed program, above every other rule.
    case denyAny
    /// Take the change: the rules made for the program apply to its new code.
    case acceptChange
    /// Stop checking the program's signature: its rules match whatever is at its path.
    case turnOffCheck
}

/// Someone's answer to an alert.
public struct AlertAnswer: Codable, Hashable, Sendable {
    public var alertID: UUID
    /// Allow or Deny.
    public var action: RuleAction
    public var remote: AlertRemoteScope
    /// Only the connection's protocol and port.
    public var onlyPort: Bool
    public var lifetime: AlertLifetime
    public var notes: String
    /// For a program whose code changed: what to do about the change instead.
    public var identity: IdentityChoice?
    /// The profile the rule goes in: nil for every profile.
    public var profileID: UUID?

    public init(alertID: UUID, action: RuleAction, remote: AlertRemoteScope, onlyPort: Bool = false, lifetime: AlertLifetime = .forever,
                notes: String = "", identity: IdentityChoice? = nil, profileID: UUID? = nil) {
        self.alertID = alertID
        self.action = action
        self.remote = remote
        self.onlyPort = onlyPort
        self.lifetime = lifetime
        self.notes = notes
        self.identity = identity
        self.profileID = profileID
    }
}
