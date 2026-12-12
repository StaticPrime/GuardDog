import Foundation

// How a rule is matched against a connection, and how the rules that match rank against each other.

/// An entry of an address list: one address, a range, or a network.
public enum AddressPattern: Hashable, Sendable {
    case single(IPAddress)
    /// From the first address to the last, both included.
    case range(IPAddress, IPAddress)

    /// "192.0.2.1", "192.0.2.1-192.0.2.50", "192.0.2.0/24", "2001:db8::/32": nil for anything else.
    public init?(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespaces)
        if let slash = text.firstIndex(of: "/") {
            guard let base = IPAddress(String(text[..<slash])), let bits = Int(text[text.index(after: slash)...]),
                  bits >= 0, bits <= base.bytes.count * 8 else { return nil }
            self = .range(base.masked(bits, filling: 0), base.masked(bits, filling: 0xFF))
            if bits == base.bytes.count * 8 { self = .single(base) }
        } else if let dash = text.firstIndex(of: "-"), !text.hasPrefix("-") {
            guard let low = IPAddress(String(text[..<dash]).trimmingCharacters(in: .whitespaces)),
                  let high = IPAddress(String(text[text.index(after: dash)...]).trimmingCharacters(in: .whitespaces)),
                  low.isIPv4 == high.isIPv4, low.bytes.lexicographicallyPrecedes(high.bytes) || low == high else { return nil }
            self = low == high ? .single(low) : .range(low, high)
        } else if let address = IPAddress(text) {
            self = .single(address)
        } else {
            return nil
        }
    }

    public func contains(_ address: IPAddress) -> Bool {
        switch self {
        case let .single(single):
            return single == address
        case let .range(low, high):
            guard low.isIPv4 == address.isIPv4 else { return false }
            return !address.bytes.lexicographicallyPrecedes(low.bytes) && !high.bytes.lexicographicallyPrecedes(address.bytes)
        }
    }

    /// How many bits of the address the pattern leaves open: 0 for one address, 8 for a /24, and so on. Narrower
    /// patterns rank first.
    public var openBits: Int {
        switch self {
        case .single: return 0
        case let .range(low, high):
            // The span's size, rounded up to a power of two.
            var bits = 0
            var borrow = false
            var difference = [UInt8](repeating: 0, count: low.bytes.count)
            for index in stride(from: low.bytes.count - 1, through: 0, by: -1) {
                let value = Int(high.bytes[index]) - Int(low.bytes[index]) - (borrow ? 1 : 0)
                borrow = value < 0
                difference[index] = UInt8((value + 256) % 256)
            }
            if let first = difference.firstIndex(where: { $0 != 0 }) {
                bits = (difference.count - first - 1) * 8 + (8 - difference[first].leadingZeroBitCount)
            }
            return bits
        }
    }
}

extension IPAddress {
    /// The address with every bit after the first `bits` set to `filling` (0 for a network's first address, 0xFF for its
    /// last).
    func masked(_ bits: Int, filling: UInt8) -> IPAddress {
        var bytes = self.bytes
        for index in 0..<bytes.count {
            let kept = max(0, min(8, bits - index * 8))
            let mask: UInt8 = kept == 8 ? 0xFF : ~(0xFF >> kept)
            bytes[index] = (bytes[index] & mask) | (filling & ~mask)
        }
        return IPAddress(bytes: bytes)
    }

    init(bytes: [UInt8]) {
        self.bytes = bytes
    }
}

/// Names the way rules compare them: lower case, without the root's trailing dot or a leading "*.".
public enum HostName {
    public static func normalized(_ name: String) -> String {
        var name = name.trimmingCharacters(in: .whitespaces).lowercased()
        if name.hasPrefix("*.") { name.removeFirst(2) }
        if name.hasPrefix(".") { name.removeFirst() }
        if name.hasSuffix(".") { name.removeLast() }
        return name
    }

    /// The name and every domain it sits in: "a.b.example.com", "b.example.com", "example.com", "com".
    public static func suffixes(of name: String) -> [Substring] {
        var result: [Substring] = [Substring(name)]
        var index = name.startIndex
        while let dot = name[index...].firstIndex(of: ".") {
            index = name.index(after: dot)
            result.append(name[index...])
        }
        return result
    }

    public static func labelCount(_ name: String) -> Int {
        name.split(separator: ".").count
    }
}

/// How specific a match is, for each kind of remote: a higher score ranks first. One address or an exact host name ranks
/// first, then address ranges (narrower first), then domains (more labels first), then Bonjour, broadcast, multicast,
/// the local network, and any server last.
public enum RemoteScore {
    public static let exact = 1_000_000
    public static func range(openBits: Int) -> Int { 500_000 + (128 - openBits) }
    public static func domain(labels: Int) -> Int { 300_000 + labels }
    public static let bonjour = 40
    public static let broadcast = 30
    public static let multicast = 20
    public static let localNetwork = 10
    public static let any = 0

    /// Bonjour's multicast DNS groups.
    static let bonjourAddresses: Set<IPAddress> = [IPAddress("224.0.0.251")!, IPAddress("ff02::fb")!]
}

extension RemoteMatch {
    /// The score of the entry that matches the connection's other end, or nil when none does.
    public func score(host: String?, address: IPAddress?) -> Int? {
        switch self {
        case .any:
            return RemoteScore.any
        case let .hosts(list):
            guard let host else { return nil }
            return list.contains { HostName.normalized($0) == host } ? RemoteScore.exact : nil
        case let .domains(list):
            guard let host else { return nil }
            let best = list.map(HostName.normalized).filter { host == $0 || host.hasSuffix("." + $0) }.map(HostName.labelCount).max()
            return best.map(RemoteScore.domain)
        case let .addresses(list):
            guard let address else { return nil }
            let best = list.compactMap(AddressPattern.init).filter { $0.contains(address) }.map(\.openBits).min()
            return best.map { $0 == 0 ? RemoteScore.exact : RemoteScore.range(openBits: $0) }
        case .localNetwork:
            return address?.scope == .localNetwork ? RemoteScore.localNetwork : nil
        case .multicast:
            return address?.scope == .multicast ? RemoteScore.multicast : nil
        case .broadcast:
            return address?.scope == .broadcast ? RemoteScore.broadcast : nil
        case .bonjour:
            return address.map { RemoteScore.bonjourAddresses.contains($0) } == true ? RemoteScore.bonjour : nil
        }
    }

    /// The score of the most specific entry: how the rule ranks with no one connection at hand, as when the rules
    /// are listed in order of precedence.
    public var standingScore: Int {
        switch self {
        case .any:
            return RemoteScore.any
        case .hosts:
            return RemoteScore.exact
        case let .domains(list):
            return RemoteScore.domain(labels: list.map { HostName.labelCount(HostName.normalized($0)) }.max() ?? 1)
        case let .addresses(list):
            let open = list.compactMap(AddressPattern.init).map(\.openBits).min()
            return open.map { $0 == 0 ? RemoteScore.exact : RemoteScore.range(openBits: $0) } ?? RemoteScore.any
        case .localNetwork:
            return RemoteScore.localNetwork
        case .multicast:
            return RemoteScore.multicast
        case .broadcast:
            return RemoteScore.broadcast
        case .bonjour:
            return RemoteScore.bonjour
        }
    }
}

extension ProcessIdentity {
    /// Whether a rule about this program, checking its signature, is about `other`: the same program signed the same
    /// way, or another program of the same app by the same developer (`appKey`).
    public func covers(_ other: ProcessIdentity) -> Bool {
        if key == other.key { return true }
        guard let appKey else { return false }
        return appKey == other.appKey
    }
}

extension ProcessMatch {
    /// Whether the rule is about the program that made a connection (`app`, connecting through `via` when another
    /// process did the work).
    public func matches(app: ProcessIdentity, via: ProcessIdentity?) -> Bool {
        switch self {
        case .any:
            return true
        case .anySigned:
            return app.signer.isTrusted && (via?.signer.isTrusted ?? true)
        case .macOS:
            return app.isMacOSComponent && (via?.isMacOSComponent ?? true)
        case .macOSServices:
            return Self.isBackgroundService(app) && (via.map(Self.isBackgroundService) ?? true)
        case .simulator:
            return app.isSimulator && (via?.isSimulator ?? true)
        case let .program(program):
            guard program.checksIdentity ? program.identity.covers(app) : program.identity.location == app.location else { return false }
            guard let wanted = program.via else { return true }
            guard let via else { return false }
            return program.checksViaIdentity ? wanted.key == via.key : wanted.location == via.location
        }
    }

    /// A part of macOS outside its apps, other than a general-purpose tool.
    static func isBackgroundService(_ identity: ProcessIdentity) -> Bool {
        guard identity.isMacOSComponent, !generalPurposeTools.contains(identity.executableName) else { return false }
        // macOS's own apps (Mail, Safari, Terminal…) ask like any other app.
        return !(identity.appPath?.contains("/Applications/") ?? false)
    }

    /// How specific the match is: a program through a given process ranks first, then a program, then macOS, then
    /// signed processes, then any process.
    public var specificity: Int {
        switch self {
        case .any: 0
        case .anySigned: 1
        case .macOS, .macOSServices, .simulator: 2
        case let .program(program): program.via == nil ? 3 : 4
        }
    }
}

/// How a rule that matches a connection ranks against the others that match it. The first difference decides:
///
/// 1. Priority: override, then high, then normal.
/// 2. The remote: one address or an exact host, then address ranges (narrower first), then domains (more labels first),
///    then Bonjour, broadcast, multicast, the local network, and any server (`RemoteScore`).
/// 3. Fewer ports.
/// 4. A protocol named over any protocol.
/// 5. The process: a program through a given process, then a program, then macOS, then signed processes, then any.
/// 6. A rule for one person's programs, or the system's, over one for everyone's.
/// 7. One direction over both.
/// 8. Deny, then Ask, then Allow.
/// 9. The newer rule.
public struct RuleRank: Comparable, Codable, Sendable {
    public var priority: Int
    public var remote: Int
    public var portCount: Int
    public var namesProtocol: Bool
    public var process: Int
    public var owner: Int
    public var oneDirection: Bool
    public var action: Int
    public var created: Date
    public var id: UUID

    public init(priority: Int, remote: Int, portCount: Int, namesProtocol: Bool, process: Int, owner: Int = 0, oneDirection: Bool,
                action: Int, created: Date, id: UUID) {
        self.priority = priority
        self.remote = remote
        self.portCount = portCount
        self.namesProtocol = namesProtocol
        self.process = process
        self.owner = owner
        self.oneDirection = oneDirection
        self.action = action
        self.created = created
        self.id = id
    }

    public init(rule: Rule, remoteScore: Int) {
        priority = rule.priority.rank
        remote = remoteScore
        portCount = rule.ports.count
        namesProtocol = rule.transport != nil
        process = rule.process.specificity
        owner = rule.owner.specificity
        oneDirection = rule.direction != .both
        action = switch rule.action {
        case .deny: 2
        case .ask: 1
        case .allow, .hide, .notify, .playSound: 0
        }
        created = rule.created
        id = rule.id
    }

    /// How a rule ranks by its most specific entry, with no one connection at hand.
    public init(standing rule: Rule) {
        self.init(rule: rule, remoteScore: rule.remote.standingScore)
    }

    /// `a < b` when `b` ranks first: the best rule is the greatest.
    public static func < (a: RuleRank, b: RuleRank) -> Bool {
        if a.priority != b.priority { return a.priority < b.priority }
        if a.remote != b.remote { return a.remote < b.remote }
        if a.portCount != b.portCount { return a.portCount > b.portCount }
        if a.namesProtocol != b.namesProtocol { return !a.namesProtocol }
        if a.process != b.process { return a.process < b.process }
        if a.owner != b.owner { return a.owner < b.owner }
        if a.oneDirection != b.oneDirection { return !a.oneDirection }
        if a.action != b.action { return a.action < b.action }
        if a.created != b.created { return a.created < b.created }
        return a.id.uuidString < b.id.uuidString
    }

    public static func == (a: RuleRank, b: RuleRank) -> Bool { !(a < b) && !(b < a) }
}

extension FlowFacts {
    /// The port the connection is about: the other end's for an outgoing connection, this Mac's for an incoming one
    /// (the service that was reached).
    public var servicePort: UInt16? {
        direction == .incoming ? local?.port : remote?.port
    }

    /// The other end's address, parsed.
    public var remoteAddress: IPAddress? {
        remote.flatMap { IPAddress($0.address) }
    }
}

extension Rule {
    /// Whether the rule matches a connection, leaving out whether it's enabled and still lasts; with the remote's
    /// score when it does.
    public func matchScore(_ facts: FlowFacts) -> Int? {
        guard direction.matches(facts.direction), transport == nil || transport == facts.transport,
              ports.contains(facts.servicePort), owner.matches(facts.userID), process.matches(app: facts.app, via: facts.via)
        else { return nil }
        return remote.score(host: facts.remoteHostname, address: facts.remoteAddress)
    }
}
