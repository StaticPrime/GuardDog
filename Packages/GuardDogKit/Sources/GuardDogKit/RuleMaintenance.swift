import Foundation

/// Looking after the rules: which are redundant, which haven't been used for a long time, and which are about programs
/// whose code changed or isn't checked.
public enum RuleMaintenance {
    /// Rules unused this long are listed as unused.
    public static let unusedAfter: TimeInterval = 90 * 86_400

    /// The rules that could be deleted without changing any decision, each with the rule that makes it redundant.
    ///
    /// A rule is redundant when another rule that's on does the same thing to every connection it covers (and more),
    /// in the same profile or in every profile, lasting at least as long; and either that rule always ranks above it
    /// (a higher priority), or nothing that decides otherwise could come between them: no rule with another action, and
    /// no blocklist entry, covers any of the same connections. Of two rules that are the same but for when they were
    /// made, the older is the redundant one. Rules from a subscribed group, and rules that come with GuardDog, are
    /// never listed: they aren't deleted here.
    public static func redundant(_ rules: [Rule], library: RuleLibrary = RuleLibrary(),
                                 isBlocklisted: (RemoteMatch) -> Bool = { _ in false }) -> [UUID: UUID] {
        let deciding = rules.filter { $0.isEnabled && library.applies($0, activeProfile: $0.profileID) && $0.action != .hide }
        let active = deciding.filter { $0.action == .allow || $0.action == .deny }
        var result: [UUID: UUID] = [:]
        for rule in active where rule.origin != .factory && library.group(rule.groupID)?.isRemote != true {
            for other in active where other.id != rule.id && other.action == rule.action && covers(other, rule) {
                let mutual = covers(rule, other) && other.priority == rule.priority
                // Of two rules alike, only the older goes.
                if mutual, (other.created, other.id.uuidString) < (rule.created, rule.id.uuidString) { continue }
                if mutual, result[other.id] == rule.id { continue }
                let outranks = other.priority.rank > rule.priority.rank
                if outranks || mutual || (!conflicts(rule, in: deciding) && !isBlocklisted(rule.remote)) {
                    result[rule.id] = other.id
                    break
                }
            }
        }
        return result
    }

    /// Whether a rule with another action could decide some connection the rule covers.
    private static func conflicts(_ rule: Rule, in rules: [Rule]) -> Bool {
        rules.contains { $0.action != rule.action && $0.id != rule.id && overlaps($0, rule) }
    }

    /// Whether `broad` matches every connection `narrow` matches, in the same profile (or every profile) and for at least
    /// as long.
    public static func covers(_ broad: Rule, _ narrow: Rule) -> Bool {
        if let profile = broad.profileID, profile != narrow.profileID { return false }
        guard broad.lifetime == .forever || broad.lifetime == narrow.lifetime else { return false }
        guard broad.direction == .both || broad.direction == narrow.direction else { return false }
        guard broad.transport == nil || broad.transport == narrow.transport else { return false }
        guard ports(broad.ports, cover: narrow.ports) else { return false }
        guard process(broad.process, covers: narrow.process) else { return false }
        return remote(broad.remote, covers: narrow.remote)
    }

    /// Whether two rules could match the same connection.
    public static func overlaps(_ a: Rule, _ b: Rule) -> Bool {
        if let one = a.profileID, let other = b.profileID, one != other { return false }
        guard a.direction == .both || b.direction == .both || a.direction == b.direction else { return false }
        guard a.transport == nil || b.transport == nil || a.transport == b.transport else { return false }
        guard a.ports.isAny || b.ports.isAny || a.ports.ranges.contains(where: { one in b.ports.ranges.contains { one.overlaps($0) } }) else { return false }
        guard processesOverlap(a.process, b.process) else { return false }
        return remotesOverlap(a.remote, b.remote)
    }

    static func ports(_ broad: PortSet, cover narrow: PortSet) -> Bool {
        if broad.isAny { return true }
        if narrow.isAny { return false }
        return narrow.ranges.allSatisfy { range in broad.ranges.contains { $0.lowerBound <= range.lowerBound && $0.upperBound >= range.upperBound } }
    }

    static func process(_ broad: ProcessMatch, covers narrow: ProcessMatch) -> Bool {
        switch (broad, narrow) {
        case (.any, _): return true
        case let (.program(wide), .program(small)):
            guard samePrograms(wide.identity, small.identity, checks: wide.checksIdentity, small.checksIdentity) else { return false }
            guard let via = wide.via else { return true }
            guard let smallVia = small.via else { return false }
            return samePrograms(via, smallVia, checks: wide.checksIdentity, small.checksIdentity)
        default: return broad == narrow
        }
    }

    private static func samePrograms(_ a: ProcessIdentity, _ b: ProcessIdentity, checks: Bool, _ otherChecks: Bool) -> Bool {
        // A rule that checks the program's signature covers only that signature; one that doesn't covers its path.
        if checks { return otherChecks && a.key == b.key }
        return a.path == b.path
    }

    static func processesOverlap(_ a: ProcessMatch, _ b: ProcessMatch) -> Bool {
        switch (a, b) {
        case let (.program(one), .program(other)):
            guard one.identity.path == other.identity.path || one.identity.key == other.identity.key else { return false }
            if let first = one.via, let second = other.via { return first.path == second.path || first.key == second.key }
            return true
        default:
            // The broad kinds (any, signed, macOS) may cover anything.
            return true
        }
    }

    static func remote(_ broad: RemoteMatch, covers narrow: RemoteMatch) -> Bool {
        switch (broad, narrow) {
        case (.any, _): return true
        case let (.domains(domains), .domains(names)), let (.domains(domains), .hosts(names)):
            let wide = domains.map(HostName.normalized)
            return names.map(HostName.normalized).allSatisfy { name in wide.contains { name == $0 || name.hasSuffix("." + $0) } }
        case let (.hosts(hosts), .hosts(names)):
            return Set(names.map(HostName.normalized)).isSubset(of: Set(hosts.map(HostName.normalized)))
        case let (.addresses(wide), .addresses(small)):
            let patterns = wide.compactMap(AddressPattern.init)
            return small.compactMap(AddressPattern.init).allSatisfy { pattern in patterns.contains { $0.covers(pattern) } }
        default: return broad == narrow
        }
    }

    static func remotesOverlap(_ a: RemoteMatch, _ b: RemoteMatch) -> Bool {
        switch (a, b) {
        case (.any, _), (_, .any): return true
        case let (.addresses(one), .addresses(other)):
            let first = one.compactMap(AddressPattern.init), second = other.compactMap(AddressPattern.init)
            return first.contains { pattern in second.contains { $0.overlaps(pattern) } }
        case (.addresses, _), (_, .addresses):
            // A name may be at any address, and an address in any of the kinds.
            return true
        case (.hosts, _), (.domains, _), (_, .hosts), (_, .domains):
            guard a.entries.count > 0, b.entries.count > 0 else { return remote(a, covers: b) || remote(b, covers: a) }
            let first = a.entries.map(HostName.normalized), second = b.entries.map(HostName.normalized)
            return first.contains { x in second.contains { y in x == y || x.hasSuffix("." + y) || y.hasSuffix("." + x) } }
        default:
            return a == b || a == .localNetwork || b == .localNetwork
        }
    }

    /// Rules that haven't decided a connection for three months (or ever, when made more than three months ago).
    public static func unused(_ rules: [Rule], now: Date) -> [Rule] {
        rules.filter { rule in
            rule.origin != .factory && rule.origin != .subscription && now.timeIntervalSince(rule.lastUsed ?? rule.created) >= unusedAfter
        }
    }

    /// Rules for a program whose code is now signed differently: a program seen at the same path, signed another way.
    /// Each comes with the program as it is now.
    public static func identityMismatches(_ rules: [Rule], seen: [ProcessIdentity]) -> [(rule: Rule, current: ProcessIdentity)] {
        var byPath: [String: ProcessIdentity] = [:]
        for identity in seen where !identity.path.isEmpty { byPath[identity.path] = identity }
        return rules.compactMap { rule in
            guard case let .program(program) = rule.process, program.checksIdentity, let current = byPath[program.identity.path],
                  current.key != program.identity.key else { return nil }
            return (rule, current)
        }
    }

    /// Rules for programs whose signature isn't checked: they match whatever is at the program's path.
    public static func withoutIdentityCheck(_ rules: [Rule]) -> [Rule] {
        rules.filter { rule in
            guard case let .program(program) = rule.process else { return false }
            return !program.checksIdentity
        }
    }
}

extension AddressPattern {
    var bounds: (low: IPAddress, high: IPAddress) {
        switch self {
        case let .single(address): (address, address)
        case let .range(low, high): (low, high)
        }
    }

    /// Whether every address of `other` is in this pattern.
    func covers(_ other: AddressPattern) -> Bool {
        let (low, high) = other.bounds
        return contains(low) && contains(high)
    }

    func overlaps(_ other: AddressPattern) -> Bool {
        let (low, high) = bounds, (otherLow, otherHigh) = other.bounds
        guard low.isIPv4 == otherLow.isIPv4 else { return false }
        return !high.bytes.lexicographicallyPrecedes(otherLow.bytes) && !otherHigh.bytes.lexicographicallyPrecedes(low.bytes)
    }
}
