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
        let deciding = rules.filter { $0.isEnabled && library.applies($0, activeProfile: $0.profileID) && $0.action.decides }
        let active = deciding.filter { $0.action == .allow || $0.action == .deny }
        let broader = CoveringRules(active), around = OverlappingRules(deciding)
        var result: [UUID: UUID] = [:]
        for rule in active where rule.origin != .factory && library.group(rule.groupID)?.isRemote != true {
            // Whether nothing decides otherwise: worked out once, and only when it comes to that.
            var unopposed: Bool?
            for other in broader.covering(rule) where other.id != rule.id && other.action == rule.action {
                let mutual = covers(rule, other) && other.priority == rule.priority
                // Of two rules alike, only the older goes.
                if mutual, (other.created, other.id.uuidString) < (rule.created, rule.id.uuidString) { continue }
                if mutual, result[other.id] == rule.id { continue }
                let outranks = other.priority.rank > rule.priority.rank
                if !outranks, !mutual, unopposed == nil {
                    // A rule with another action could decide some connection this one covers.
                    let conflicts = around.contains(overlapping: rule) { $0.action != rule.action && $0.id != rule.id }
                    unopposed = !conflicts && !isBlocklisted(rule.remote)
                }
                if outranks || mutual || unopposed == true {
                    result[rule.id] = other.id
                    break
                }
            }
        }
        return result
    }

    /// Whether `broad` matches every connection `narrow` matches, in the same profile (or every profile) and for at least
    /// as long.
    public static func covers(_ broad: Rule, _ narrow: Rule) -> Bool {
        connections(of: broad, cover: narrow) && process(broad.process, covers: narrow.process)
    }

    /// `covers` but for the programs: comparing those takes far longer, so it's done last.
    fileprivate static func connections(of broad: Rule, cover narrow: Rule) -> Bool {
        if let profile = broad.profileID, profile != narrow.profileID { return false }
        guard broad.lifetime == .forever || broad.lifetime == narrow.lifetime else { return false }
        guard broad.direction == .both || broad.direction == narrow.direction else { return false }
        guard broad.transport == nil || broad.transport == narrow.transport else { return false }
        guard ports(broad.ports, cover: narrow.ports) else { return false }
        guard owner(broad.owner, covers: narrow.owner) else { return false }
        return remote(broad.remote, covers: narrow.remote)
    }

    /// A rule for everyone's programs covers a rule for anyone's; otherwise only the same owner does.
    static func owner(_ broad: RuleOwner, covers narrow: RuleOwner) -> Bool {
        broad == .anyone || broad == narrow
    }

    /// Whether two owners could both own one program: everyone with anyone, or the same owner.
    static func ownersOverlap(_ a: RuleOwner, _ b: RuleOwner) -> Bool {
        a == .anyone || b == .anyone || a == b
    }

    /// Whether two rules could match the same connection.
    public static func overlaps(_ a: Rule, _ b: Rule) -> Bool {
        connections(of: a, overlap: b) && processesOverlap(a.process, b.process)
    }

    /// `overlaps` but for the programs.
    fileprivate static func connections(of a: Rule, overlap b: Rule) -> Bool {
        if let one = a.profileID, let other = b.profileID, one != other { return false }
        guard a.direction == .both || b.direction == .both || a.direction == b.direction else { return false }
        guard a.transport == nil || b.transport == nil || a.transport == b.transport else { return false }
        guard a.ports.isAny || b.ports.isAny || a.ports.ranges.contains(where: { one in b.ports.ranges.contains { one.overlaps($0) } }) else { return false }
        guard ownersOverlap(a.owner, b.owner) else { return false }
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
            return via(wide, covers: small)
        default: return broad == narrow
        }
    }

    /// Whether the process `wide` connects through takes in the one `small` does.
    fileprivate static func via(_ wide: ProgramMatch, covers small: ProgramMatch) -> Bool {
        guard let via = wide.via else { return true }
        guard let smallVia = small.via else { return false }
        return samePrograms(via, smallVia, checks: wide.checksViaIdentity, small.checksViaIdentity)
    }

    private static func samePrograms(_ a: ProcessIdentity, _ b: ProcessIdentity, checks: Bool, _ otherChecks: Bool) -> Bool {
        // A rule that checks the program's signature covers only that signature; one that doesn't covers its path.
        if checks { return otherChecks && a.key == b.key }
        return a.location == b.location
    }

    static func processesOverlap(_ a: ProcessMatch, _ b: ProcessMatch) -> Bool {
        switch (a, b) {
        case let (.program(one), .program(other)):
            guard one.identity.location == other.identity.location || one.identity.key == other.identity.key else { return false }
            return viasOverlap(one, other)
        default:
            // The broad kinds (any, signed, macOS) may cover anything.
            return true
        }
    }

    /// Whether one process could connect for both.
    fileprivate static func viasOverlap(_ a: ProgramMatch, _ b: ProgramMatch) -> Bool {
        guard let first = a.via, let second = b.via else { return true }
        return first.location == second.location || first.key == second.key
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

    /// Rules that haven't decided a connection for `age` (three months unless asked), or ever, when made longer ago.
    public static func unused(_ rules: [Rule], now: Date, olderThan age: TimeInterval = unusedAfter) -> [Rule] {
        rules.filter { rule in
            rule.origin != .factory && rule.origin != .subscription && now.timeIntervalSince(rule.lastUsed ?? rule.created) >= age
        }
    }

    /// Rules that never decide anything: a rule that always ranks above them, with another action, covers every
    /// connection they'd decide. Each with the rule that covers it. A rule ranks above another for every connection
    /// when its priority is higher, or when the two cover the same connections and its action comes first (Deny, then
    /// Ask, then Allow). Rules from a subscribed group, and rules that come with GuardDog, aren't listed.
    public static func neverDeciding(_ rules: [Rule], library: RuleLibrary = RuleLibrary()) -> [UUID: UUID] {
        let deciding = rules.filter { $0.isEnabled && library.applies($0, activeProfile: $0.profileID) && $0.action.decides }
        let broader = CoveringRules(deciding)
        var result: [UUID: UUID] = [:]
        for rule in deciding where rule.origin != .factory && library.group(rule.groupID)?.isRemote != true {
            let above = broader.covering(rule).first { other in
                guard other.id != rule.id, other.action != rule.action else { return false }
                if other.priority.rank != rule.priority.rank { return other.priority.rank > rule.priority.rank }
                return covers(rule, other) && actionRank(other.action) > actionRank(rule.action)
            }
            if let above { result[rule.id] = above.id }
        }
        return result
    }

    static func actionRank(_ action: RuleAction) -> Int {
        switch action {
        case .deny: 2
        case .ask: 1
        case .allow, .hide, .notify, .playSound: 0
        }
    }

    /// High-priority rules whose priority changes nothing: no rule of lower priority with another action, and for an
    /// allow rule no blocklist entry (`isBlocklisted`), could decide any connection they cover. They'd decide the same
    /// at normal priority, ranking as narrowly as they cover.
    public static func unnecessaryPriority(_ rules: [Rule], library: RuleLibrary = RuleLibrary(),
                                           isBlocklisted: (RemoteMatch) -> Bool = { _ in false }) -> [Rule] {
        let deciding = rules.filter { $0.isEnabled && library.applies($0, activeProfile: $0.profileID) && $0.action.decides }
        let around = OverlappingRules(deciding)
        return deciding.filter { rule in
            guard rule.priority == .high, rule.origin != .factory, library.group(rule.groupID)?.isRemote != true else { return false }
            if rule.action == .allow, isBlocklisted(rule.remote) { return false }
            return !around.contains(overlapping: rule) { other in
                other.id != rule.id && other.priority.rank < rule.priority.rank && other.action != rule.action
            }
        }
    }

    /// Rules for programs that are no longer where the rule says (`exists` tells): deleted, or moved. A path GuardDog
    /// can't look at (`canLook` false: another person's home folder, say) isn't listed. Rules that keep a program
    /// across versions look for the version there is now, and rules from a subscription aren't listed.
    public static func programsGone(_ rules: [Rule], exists: (String) -> Bool, canLook: (String) -> Bool = { _ in true }) -> [Rule] {
        rules.filter { rule in
            guard rule.origin != .factory, rule.origin != .subscription, case let .program(program) = rule.process else { return false }
            let identity = program.identity
            guard !identity.path.isEmpty, identity.stablePath == nil, canLook(identity.path) else { return false }
            return !exists(identity.path)
        }
    }

    /// Why a rule decides nothing now, in plain sentences; empty when it's in effect. `rules`: every rule, to find one
    /// that always ranks above it.
    public static func whyNotInEffect(_ rule: Rule, rules: [Rule], library: RuleLibrary, settings: FilterSettings,
                                      now: Date = Date()) -> [String] {
        var reasons = whyInactive(rule, library: library, settings: settings, now: now)
        if reasons.isEmpty, rule.action.decides, let above = neverDeciding(rules, library: library)[rule.id],
           let other = rules.first(where: { $0.id == above }) {
            reasons.append("A rule that always comes first decides every connection it would: \(other.sentence).")
        }
        return reasons
    }

    /// The rules in order of precedence, first to last, each ranked by its most specific entry as `RuleRank` ranks
    /// the rules that match one connection.
    public static func precedence(_ rules: [Rule]) -> [Rule] {
        rules.map { (rule: $0, rank: RuleRank(standing: $0)) }.sorted { $1.rank < $0.rank }.map(\.rule)
    }

    /// Why a rule doesn't apply now, by itself: turned off, ended, its group or profile off, or the filter off. Unlike
    /// `whyNotInEffect` it leaves out the rules that always come first, so it's quick enough for every rule in a list.
    public static func whyInactive(_ rule: Rule, library: RuleLibrary, settings: FilterSettings, now: Date = Date()) -> [String] {
        var reasons: [String] = []
        if !rule.isEnabled {
            reasons.append(library.group(rule.groupID)?.isRemote == true ? "It’s turned off in its group." : "It’s turned off.")
        }
        if let end = rule.lifetime.endDate, end <= now { reasons.append("It ended \(end.formatted(date: .abbreviated, time: .shortened)).") }
        if let id = rule.groupID, let group = library.group(id) {
            if !group.isEnabled { reasons.append("Its group, “\(group.name)”, is off.") }
            if group.kind == .remote, group.ignoresAllowRules, rule.action == .allow {
                reasons.append("Its group, “\(group.name)”, is set to ignore its allow rules.")
            }
        }
        if let id = rule.profileID, id != settings.activeProfileID {
            let name = library.profile(id)?.name ?? "a profile"
            reasons.append("It’s in the profile “\(name)”, which isn’t on.")
        }
        if !settings.filterSwitch.isOn(at: now) { reasons.append("GuardDog’s network filter is off.") }
        return reasons
    }

    /// Rules for a program whose code is now signed differently: a program seen at the same path, signed another way.
    /// Each comes with the program as it is now. A program whose signature couldn't be read isn't signed differently as
    /// far as anyone knows, on either side.
    public static func identityMismatches(_ rules: [Rule], seen: [ProcessIdentity]) -> [(rule: Rule, current: ProcessIdentity)] {
        var byPath: [String: ProcessIdentity] = [:]
        for identity in seen where !identity.path.isEmpty && identity.signer != .unchecked { byPath[identity.location] = identity }
        return rules.compactMap { rule in
            guard case let .program(program) = rule.process, program.checksIdentity, program.identity.signer != .unchecked,
                  let current = byPath[program.identity.location], current.key != program.identity.key else { return nil }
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

/// Rules filed by their program, to find the ones that cover a rule without trying every rule against every other:
/// with hundreds of rules that held up the window for seconds.
private struct CoveringRules {
    /// What a rule's program takes in.
    private enum Reach: Hashable {
        case every
        case signature(String)
        case place(String)
        case only(ProcessMatch)
    }

    private let rules: [Rule]
    private var filed: [Reach: [Int]] = [:]

    init(_ rules: [Rule]) {
        self.rules = rules
        for (index, rule) in rules.enumerated() {
            let reach: Reach = switch rule.process {
            case .any: .every
            case let .program(program): program.checksIdentity ? .signature(program.identity.key) : .place(program.identity.location)
            default: .only(rule.process)
            }
            filed[reach, default: []].append(index)
        }
    }

    /// The rules that cover `narrow` (`RuleMaintenance.covers`), itself among them, in the order given.
    func covering(_ narrow: Rule) -> some Sequence<Rule> {
        var found = filed[.every] ?? []
        switch narrow.process {
        case .any: break
        case let .program(program):
            // A rule that checks the signature covers only one that does too.
            if program.checksIdentity { found += filed[.signature(program.identity.key)] ?? [] }
            found += filed[.place(program.identity.location)] ?? []
        default:
            found += filed[.only(narrow.process)] ?? []
        }
        found.sort()
        return found.lazy.map { rules[$0] }.filter { broad in
            guard RuleMaintenance.connections(of: broad, cover: narrow) else { return false }
            guard case let .program(wide) = broad.process, case let .program(small) = narrow.process else { return true }
            return RuleMaintenance.via(wide, covers: small)
        }
    }
}

/// Rules filed the same way, to find the ones that overlap a rule.
private struct OverlappingRules {
    private let rules: [Rule]
    /// The ones about no one program, which may overlap any.
    private var broad: [Int] = []
    private var places: [String: [Int]] = [:]
    private var signatures: [String: [Int]] = [:]

    init(_ rules: [Rule]) {
        self.rules = rules
        for (index, rule) in rules.enumerated() {
            if case let .program(program) = rule.process {
                places[program.identity.location, default: []].append(index)
                signatures[program.identity.key, default: []].append(index)
            } else {
                broad.append(index)
            }
        }
    }

    /// Whether one of the rules that overlap `rule` (`RuleMaintenance.overlaps`) is one `include` takes.
    func contains(overlapping rule: Rule, where include: (Rule) -> Bool) -> Bool {
        func overlaps(_ index: Int) -> Bool {
            let other = rules[index]
            guard include(other), RuleMaintenance.connections(of: other, overlap: rule) else { return false }
            guard case let .program(one) = other.process, case let .program(two) = rule.process else { return true }
            return RuleMaintenance.viasOverlap(one, two)
        }
        guard case let .program(program) = rule.process else { return rules.indices.contains(where: overlaps) }
        return broad.contains(where: overlaps)
            || places[program.identity.location]?.contains(where: overlaps) == true
            || signatures[program.identity.key]?.contains(where: overlaps) == true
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
