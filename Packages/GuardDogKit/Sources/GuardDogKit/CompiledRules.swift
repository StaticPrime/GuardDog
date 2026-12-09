import Foundation

/// A rule that matches a connection, with how it ranks.
public struct RuleMatch: Sendable {
    public var rule: Rule
    public var rank: RuleRank
}

/// The rules, filed so the ones that could match a connection are found without going through every rule: by program,
/// then by host name, domain and address. A connection is decided in microseconds with thousands of rules.
public struct CompiledRules: Sendable {
    public private(set) var rules: [Rule] = []

    /// The rules of one program (or of every program), by where they go.
    private struct Bucket: Sendable {
        var hosts: [String: [Int32]] = [:]
        var domains: [String: [Int32]] = [:]
        var addresses: [IPAddress: [Int32]] = [:]
        var ranges: [(pattern: AddressPattern, score: Int, rule: Int32)] = []
        /// Any server, the local network, multicast, broadcast and Bonjour: checked for every connection.
        var others: [Int32] = []

        var isEmpty: Bool { hosts.isEmpty && domains.isEmpty && addresses.isEmpty && ranges.isEmpty && others.isEmpty }
    }

    /// By the program's key (`ProcessIdentity.key`).
    private var byKey: [String: Bucket] = [:]
    /// By the program's path, for rules that don't check its signature.
    private var byPath: [String: Bucket] = [:]
    /// Rules about any process, signed processes, or macOS.
    private var general = Bucket()

    /// Files the enabled rules; disabled ones are kept in `rules` but never match.
    public init(_ rules: [Rule]) {
        append(rules)
    }

    /// Files more rules, after the ones already filed.
    public mutating func append(_ new: [Rule]) {
        let start = rules.count
        rules.append(contentsOf: new)
        for (offset, rule) in new.enumerated() where rule.isEnabled {
            let index = Int32(start + offset)
            switch rule.process {
            case let .program(program) where program.checksIdentity:
                Self.file(rule, index, into: &byKey[program.identity.key, default: Bucket()])
            case let .program(program):
                Self.file(rule, index, into: &byPath[program.identity.path, default: Bucket()])
            default:
                Self.file(rule, index, into: &general)
            }
        }
    }

    private static func file(_ rule: Rule, _ index: Int32, into bucket: inout Bucket) {
        switch rule.remote {
        case let .hosts(list):
            for host in Set(list.map(HostName.normalized)) where !host.isEmpty { bucket.hosts[host, default: []].append(index) }
        case let .domains(list):
            for domain in Set(list.map(HostName.normalized)) where !domain.isEmpty { bucket.domains[domain, default: []].append(index) }
        case let .addresses(list):
            for pattern in Set(list.compactMap(AddressPattern.init)) {
                switch pattern {
                case let .single(address): bucket.addresses[address, default: []].append(index)
                case .range: bucket.ranges.append((pattern, RemoteScore.range(openBits: pattern.openBits), index))
                }
            }
        case .any, .localNetwork, .multicast, .broadcast, .bonjour:
            bucket.others.append(index)
        }
    }

    /// The rule that decides a connection: the best of the enabled rules that match it and still last (`isActive`).
    public func decide(_ facts: FlowFacts, isActive: (Rule) -> Bool = { _ in true }) -> RuleMatch? {
        var best: RuleMatch?
        forEachCandidate(facts) { index, score in
            let rule = rules[Int(index)]
            guard Self.matchesBesidesRemote(rule, facts), isActive(rule) else { return }
            let rank = RuleRank(rule: rule, remoteScore: score)
            if best == nil || best!.rank < rank { best = RuleMatch(rule: rule, rank: rank) }
        }
        return best
    }

    /// Every enabled rule that matches a connection and still lasts, the one that decides first.
    public func matching(_ facts: FlowFacts, isActive: (Rule) -> Bool = { _ in true }) -> [RuleMatch] {
        var found: [Int32: RuleMatch] = [:]
        forEachCandidate(facts) { index, score in
            let rule = rules[Int(index)]
            guard Self.matchesBesidesRemote(rule, facts), isActive(rule) else { return }
            let rank = RuleRank(rule: rule, remoteScore: score)
            if let existing = found[index], !(existing.rank < rank) { return }
            found[index] = RuleMatch(rule: rule, rank: rank)
        }
        return found.values.sorted { $1.rank < $0.rank }
    }

    private static func matchesBesidesRemote(_ rule: Rule, _ facts: FlowFacts) -> Bool {
        rule.direction.matches(facts.direction) && (rule.transport == nil || rule.transport == facts.transport)
            && rule.ports.contains(facts.servicePort) && rule.process.matches(app: facts.app, via: facts.via)
    }

    /// Calls `body` with each rule that could match the connection's other end, and the score of the entry that does.
    /// A rule may come more than once (a host under two of its domains), each time with its score.
    private func forEachCandidate(_ facts: FlowFacts, _ body: (Int32, Int) -> Void) {
        let host = facts.remoteHostname
        let address = facts.remoteAddress
        var buckets: [Bucket] = [general]
        if let bucket = byKey[facts.app.key] { buckets.append(bucket) }
        if !facts.app.path.isEmpty, let bucket = byPath[facts.app.path] { buckets.append(bucket) }
        for bucket in buckets {
            if let host {
                for index in bucket.hosts[host] ?? [] { body(index, RemoteScore.exact) }
                if !bucket.domains.isEmpty {
                    for suffix in HostName.suffixes(of: host) {
                        guard let indexes = bucket.domains[String(suffix)] else { continue }
                        let score = RemoteScore.domain(labels: HostName.labelCount(String(suffix)))
                        for index in indexes { body(index, score) }
                    }
                }
            }
            if let address {
                for index in bucket.addresses[address] ?? [] { body(index, RemoteScore.exact) }
                for (pattern, score, index) in bucket.ranges where pattern.contains(address) { body(index, score) }
            }
            for index in bucket.others {
                if let score = rules[Int(index)].remote.score(host: host, address: address) { body(index, score) }
            }
        }
    }
}
