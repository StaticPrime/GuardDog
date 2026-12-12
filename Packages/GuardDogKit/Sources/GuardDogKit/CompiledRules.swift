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

    /// Rules filed by the programs they're about.
    private struct Index: Sendable {
        /// By the program's key (`ProcessIdentity.key`), for a program that isn't one of an app's (`appKey`).
        var byKey: [String: Bucket] = [:]
        /// By the app the program is one of (`ProcessIdentity.appKey`): its rules cover the app's other programs.
        var byApp: [String: Bucket] = [:]
        /// The apps filed in `byApp` each program key is in, for the same program run from another copy of the app.
        var appsByKey: [String: [String]] = [:]
        /// By where the program is (`ProcessIdentity.location`), for rules that don’t check its signature.
        var byPath: [String: Bucket] = [:]
        /// Rules about any process, signed processes, or macOS.
        var general = Bucket()
        var isEmpty = true
    }

    /// The rules that decide: Allow, Deny and Ask.
    private var deciding = Index()
    /// Hide rules, which decide nothing: they keep connections out of the history and the Monitor.
    private var hiding = Index()
    /// Notification and sound rules, which decide nothing either: they tell the person about connections the deciding
    /// rules decided.
    private var notifying = Index()
    private var sounding = Index()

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
            switch rule.action {
            case .hide: Self.file(rule, index, into: &hiding)
            case .notify: Self.file(rule, index, into: &notifying)
            case .playSound: Self.file(rule, index, into: &sounding)
            case .allow, .deny, .ask: Self.file(rule, index, into: &deciding)
            }
        }
    }

    private static func file(_ rule: Rule, _ index: Int32, into rules: inout Index) {
        rules.isEmpty = false
        switch rule.process {
        case let .program(program) where program.checksIdentity:
            // Each rule in one bucket only, so none is looked at twice.
            if let app = program.identity.appKey {
                file(rule, index, into: &rules.byApp[app, default: Bucket()])
                if rules.appsByKey[program.identity.key]?.contains(app) != true { rules.appsByKey[program.identity.key, default: []].append(app) }
            } else {
                file(rule, index, into: &rules.byKey[program.identity.key, default: Bucket()])
            }
        case let .program(program):
            file(rule, index, into: &rules.byPath[program.identity.location, default: Bucket()])
        default:
            file(rule, index, into: &rules.general)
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
        forEachCandidate(facts, in: deciding) { index, score in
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
        forEachCandidate(facts, in: deciding) { index, score in
            let rule = rules[Int(index)]
            guard Self.matchesBesidesRemote(rule, facts), isActive(rule) else { return }
            let rank = RuleRank(rule: rule, remoteScore: score)
            if let existing = found[index], !(existing.rank < rank) { return }
            found[index] = RuleMatch(rule: rule, rank: rank)
        }
        return found.values.sorted { $1.rank < $0.rank }
    }

    /// Whether an enabled Hide rule that still lasts covers a connection: it's then kept out of the history and the
    /// Monitor, though it's still decided as usual.
    public func hides(_ facts: FlowFacts, isActive: (Rule) -> Bool = { _ in true }) -> Bool {
        guard !hiding.isEmpty else { return false }
        var found = false
        forEachCandidate(facts, in: hiding) { index, _ in
            guard !found else { return }
            let rule = rules[Int(index)]
            if Self.matchesBesidesRemote(rule, facts), isActive(rule) { found = true }
        }
        return found
    }

    /// The Hide rules that cover a connection.
    public func hidingRules(_ facts: FlowFacts, isActive: (Rule) -> Bool = { _ in true }) -> [Rule] {
        var found: [Int32] = []
        forEachCandidate(facts, in: hiding) { index, _ in
            let rule = rules[Int(index)]
            if !found.contains(index), Self.matchesBesidesRemote(rule, facts), isActive(rule) { found.append(index) }
        }
        return found.map { rules[Int($0)] }
    }

    /// The notification or sound rule (`kind`: `.notify` or `.playSound`) that tells about a connection the deciding
    /// rules allowed (or denied): the best of those that match it, still last, and cover what was done with it. Each kind
    /// ranks on its own, as the deciding rules do.
    public func telling(_ kind: RuleAction, _ facts: FlowFacts, allowed: Bool, isActive: (Rule) -> Bool = { _ in true }) -> Rule? {
        let index = kind == .notify ? notifying : sounding
        guard kind.tells, !index.isEmpty else { return nil }
        var best: RuleMatch?
        forEachCandidate(facts, in: index) { index, score in
            let rule = rules[Int(index)]
            guard rule.noticeScope.covers(allowed: allowed), Self.matchesBesidesRemote(rule, facts), isActive(rule) else { return }
            let rank = RuleRank(rule: rule, remoteScore: score)
            if best == nil || best!.rank < rank { best = RuleMatch(rule: rule, rank: rank) }
        }
        return best?.rule
    }

    /// Whether there are notification or sound rules at all, so connections needn't be looked up for them otherwise.
    public var tells: Bool { !notifying.isEmpty || !sounding.isEmpty }

    private static func matchesBesidesRemote(_ rule: Rule, _ facts: FlowFacts) -> Bool {
        rule.direction.matches(facts.direction) && (rule.transport == nil || rule.transport == facts.transport)
            && rule.ports.contains(facts.servicePort) && rule.owner.matches(facts.userID)
            && rule.process.matches(app: facts.app, via: facts.via)
    }

    /// Calls `body` with each rule that could match the connection's other end, and the score of the entry that does.
    /// A rule may come more than once (a host under two of its domains), each time with its score.
    private func forEachCandidate(_ facts: FlowFacts, in index: Index, _ body: (Int32, Int) -> Void) {
        let host = facts.remoteHostname
        let address = facts.remoteAddress
        var buckets: [Bucket] = [index.general]
        if let bucket = index.byKey[facts.app.key] { buckets.append(bucket) }
        if !index.byApp.isEmpty {
            let app = facts.app.appKey
            if let app, let bucket = index.byApp[app] { buckets.append(bucket) }
            // The same program, from a copy of its app somewhere else: its rules still cover it by its signature.
            for other in index.appsByKey[facts.app.key] ?? [] where other != app {
                if let bucket = index.byApp[other] { buckets.append(bucket) }
            }
        }
        if !facts.app.path.isEmpty, let bucket = index.byPath[facts.app.location] { buckets.append(bucket) }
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
