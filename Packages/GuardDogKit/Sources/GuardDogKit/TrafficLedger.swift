import Foundation

/// One connection as the Monitor keeps it: what the filter said about it as it started, and its traffic since.
public struct LiveFlow: Sendable, Equatable, Identifiable {
    public var facts: FlowFacts { didSet { keys = Keys(facts) } }
    public var received: UInt64
    public var sent: UInt64
    public var lastActivity: Date
    /// When it closed; nil while it's open.
    public var closed: Date?
    public var verdict: FlowVerdict

    public var id: UUID { facts.id }
    public var isOpen: Bool { closed == nil }
    /// `facts.app.key`, kept with the connection.
    public var appKey: String { keys.app }
    /// `HostKey(facts).id`, kept with the connection.
    public var hostID: String { keys.host }
    /// The name of the process that made it for its app, kept with the connection.
    public var viaName: String? { keys.via }

    /// Its app's key and its host's id, worked out as its facts are set rather than each time they're asked for: the
    /// Monitor sums up many thousands of connections by them every second, and making them is the costly part of that.
    private var keys: Keys

    private struct Keys: Sendable, Equatable {
        var app: String
        var host: String
        var via: String?

        init(_ facts: FlowFacts) {
            app = facts.app.key
            host = HostKey(app: app, direction: facts.direction, name: facts.remoteName).id
            via = facts.via?.displayName
        }
    }

    public init(facts: FlowFacts, received: UInt64 = 0, sent: UInt64 = 0, lastActivity: Date? = nil, closed: Date? = nil,
                verdict: FlowVerdict = .watching) {
        self.facts = facts
        keys = Keys(facts)
        self.received = received
        self.sent = sent
        self.lastActivity = lastActivity ?? facts.started
        self.verdict = verdict
        // A denied connection never opens.
        self.closed = closed ?? (verdict.action == .denied ? facts.started : nil)
    }
}

/// How many connections were allowed, denied, and are waiting for an answer; and the rules that decided them.
public struct VerdictTally: Sendable, Equatable {
    public var allowed = 0
    public var denied = 0
    public var waiting = 0
    /// The rules that decided the connections, each once.
    public var ruleIDs: [UUID] = []
    /// The blocklist entries that denied connections, each once.
    public var entries: [String] = []

    public init() {}

    init(_ flows: [LiveFlow]) {
        for flow in flows { add(flow.verdict) }
    }

    /// Counts one more connection's verdict.
    mutating func add(_ verdict: FlowVerdict) {
        if let entry = verdict.entry, !entries.contains(entry) { entries.append(entry) }
        switch verdict.action {
        case .allowed: allowed += 1
        case .denied: denied += 1
        case .waiting: waiting += 1
        }
        if let rule = verdict.ruleID, !ruleIDs.contains(rule) { ruleIDs.append(rule) }
    }
}

/// The connections to one host (or address) from one app, in one direction: live ones from the filter's reports, or
/// past ones from its history.
public struct HostSummary: Sendable, Equatable, Identifiable {
    /// The same as `HostKey.id`.
    public var id: String
    /// The app's key (`ProcessIdentity.key`).
    public var app: String
    /// The host's name, or its address when its name isn't known.
    public var name: String
    /// The domain the name belongs to ("example.com" for "www.example.com"); the address itself for an address.
    public var domain: String
    public var direction: FlowDirection
    public var addresses: [String]
    public var ports: [UInt16]
    public var transports: [TransportProtocol]
    /// Where the addresses are: the internet, the local network…
    public var scope: IPAddress.Scope?
    /// The processes that connected for the app, when any did ("WebKit Networking").
    public var viaNames: [String]
    public var verdicts: VerdictTally
    public var openConnections: Int
    public var totalConnections: Int
    public var sent: UInt64
    public var received: UInt64
    public var firstSeen: Date
    public var lastActivity: Date
    /// The users whose processes made the connections, when the filter said.
    public var userIDs: [UInt32] = []
    /// Where the host's address is (from the location database), filled in by the Monitor.
    public var geo: GeoInfo?

    public var key: HostKey { HostKey(app: app, direction: direction, name: name) }

    /// Incoming connections, and those to the local network, are grouped on their own under their app.
    public var group: TrafficGroup? {
        if direction == .incoming { return .incoming }
        if let scope, scope != .internet { return .localNetwork }
        return nil
    }

    /// The first of its addresses on the internet: the one the location database is asked about.
    public var internetAddress: String? {
        addresses.first { IPAddress($0)?.scope == .internet }
    }

    public init(id: String, app: String, name: String, direction: FlowDirection, addresses: [String], ports: [UInt16],
                transports: [TransportProtocol], scope: IPAddress.Scope?, viaNames: [String], verdicts: VerdictTally,
                openConnections: Int, totalConnections: Int, sent: UInt64, received: UInt64, firstSeen: Date, lastActivity: Date,
                userIDs: [UInt32] = []) {
        self.id = id
        self.app = app
        self.name = name
        self.domain = IPAddress(name) == nil ? DomainName.registrable(name) : name
        self.direction = direction
        self.addresses = addresses
        self.ports = ports
        self.transports = transports
        self.scope = scope
        self.viaNames = viaNames
        self.verdicts = verdicts
        self.openConnections = openConnections
        self.totalConnections = totalConnections
        self.sent = sent
        self.received = received
        self.firstSeen = firstSeen
        self.lastActivity = lastActivity
        self.userIDs = userIDs
    }

    /// A host as the history keeps it.
    public init(_ history: HistoryHost) {
        var verdicts = VerdictTally()
        verdicts.denied = history.counts.denied
        verdicts.allowed = max(0, history.counts.connections - history.counts.denied)
        verdicts.ruleIDs = history.ruleIDs
        self.init(id: history.key.id, app: history.key.app, name: history.key.name, direction: history.key.direction,
                  addresses: history.addresses, ports: history.ports, transports: history.transports,
                  scope: history.addresses.compactMap { IPAddress($0)?.scope }.first, viaNames: history.viaNames, verdicts: verdicts,
                  openConnections: 0, totalConnections: history.counts.connections, sent: history.counts.sent,
                  received: history.counts.received, firstSeen: history.firstSeen, lastActivity: history.lastActivity)
    }
}

/// Everything one app did: its connections, host by host.
public struct AppSummary: Sendable, Equatable, Identifiable {
    /// The app's key (`ProcessIdentity.key`).
    public var id: String
    public var identity: ProcessIdentity
    public var hosts: [HostSummary]
    public var verdicts: VerdictTally
    public var openConnections: Int
    public var totalConnections: Int
    public var sent: UInt64
    public var received: UInt64
    public var firstSeen: Date
    public var lastActivity: Date

    /// Sums up hosts app by app; `identities` gives each app's program.
    public static func build(_ hosts: [HostSummary], identities: [String: ProcessIdentity], order: TrafficOrder = .name) -> [AppSummary] {
        var byApp: [String: [HostSummary]] = [:]
        for host in hosts { byApp[host.app, default: []].append(host) }
        let apps = byApp.compactMap { key, hosts -> AppSummary? in
            guard let identity = identities[key] else { return nil }
            var verdicts = VerdictTally()
            var rules = Set<UUID>()
            var entries = Set<String>()
            for host in hosts {
                verdicts.allowed += host.verdicts.allowed
                verdicts.denied += host.verdicts.denied
                verdicts.waiting += host.verdicts.waiting
                for rule in host.verdicts.ruleIDs where rules.insert(rule).inserted { verdicts.ruleIDs.append(rule) }
                for entry in host.verdicts.entries where entries.insert(entry).inserted { verdicts.entries.append(entry) }
            }
            return AppSummary(id: key, identity: identity, hosts: TrafficLedger.sorted(hosts, order), verdicts: verdicts,
                              openConnections: hosts.reduce(0) { $0 + $1.openConnections },
                              totalConnections: hosts.reduce(0) { $0 + $1.totalConnections },
                              sent: hosts.reduce(0) { $0 + $1.sent }, received: hosts.reduce(0) { $0 + $1.received },
                              firstSeen: hosts.map(\.firstSeen).min() ?? .distantPast,
                              lastActivity: hosts.map(\.lastActivity).max() ?? .distantPast)
        }
        return TrafficLedger.sorted(apps, order)
    }
}

/// How the Monitor orders apps and hosts.
public enum TrafficOrder: String, Sendable, CaseIterable {
    case name, traffic, connections, lastActivity
    /// The most connections denied first.
    case denials
}

/// A moment the Monitor counts from ("From Now"), with how much each connection had sent and received by then, so
/// only what came after it is shown.
public struct LedgerMark: Sendable, Equatable {
    public let at: Date
    let counted: [UUID: Counted]

    struct Counted: Sendable, Equatable {
        var sent: UInt64
        var received: UInt64
    }
}

/// The connections the Monitor shows, kept up to date from the filter's events, and summed up by app and host.
public struct TrafficLedger: Sendable {
    public private(set) var flows: [UUID: LiveFlow] = [:]
    /// How long a closed connection stays listed.
    public var keepClosedFor: TimeInterval
    /// The most connections kept; the ones closed longest ago go first when there are more.
    public var capacity: Int

    public init(keepClosedFor: TimeInterval = 60 * 60, capacity: Int = 20_000) {
        self.keepClosedFor = keepClosedFor
        self.capacity = capacity
    }

    /// Takes in what a snapshot lists: the connections open now and those closed lately.
    public mutating func load(_ records: [FlowRecord]) {
        for record in records {
            flows[record.facts.id] = LiveFlow(facts: record.facts, received: record.traffic.received, sent: record.traffic.sent,
                                              lastActivity: max(record.traffic.at, record.facts.started), closed: record.closed,
                                              verdict: record.verdict)
        }
    }

    /// Takes in one event. Traffic for a connection the ledger doesn't know (one that opened before it started listening,
    /// and wasn't in the snapshot) is left out.
    public mutating func apply(_ event: FilterEvent) {
        switch event {
        case let .opened(facts, verdict):
            if flows[facts.id] == nil { flows[facts.id] = LiveFlow(facts: facts, verdict: verdict) }
        case let .verdict(id, verdict):
            guard var flow = flows[id] else { return }
            flow.verdict = verdict
            if verdict.action == .denied, flow.closed == nil { flow.closed = flow.lastActivity }
            flows[id] = flow
        case let .traffic(traffic):
            update(traffic, closing: false)
        case let .closed(traffic):
            update(traffic, closing: true)
        case .status, .rules, .settings, .alerts, .library, .notice, .cue, .capture:
            break
        }
    }

    public mutating func apply(_ events: [FilterEvent]) {
        for event in events { apply(event) }
    }

    private mutating func update(_ traffic: FlowTraffic, closing: Bool) {
        guard var flow = flows[traffic.id] else { return }
        // Counts only grow: a report that arrives late never takes traffic away.
        if traffic.received > flow.received || traffic.sent > flow.sent { flow.lastActivity = max(flow.lastActivity, traffic.at) }
        flow.received = max(flow.received, traffic.received)
        flow.sent = max(flow.sent, traffic.sent)
        if closing, flow.closed == nil { flow.closed = traffic.at }
        flows[traffic.id] = flow
    }

    /// Lets go of connections closed longer ago than `keepClosedFor`, and of the oldest closed ones beyond `capacity`.
    public mutating func prune(now: Date) {
        let cutoff = now.addingTimeInterval(-keepClosedFor)
        flows = flows.filter { $0.value.closed.map { $0 >= cutoff } ?? true }
        if flows.count > capacity {
            let closed = flows.values.filter { !$0.isOpen }.sorted { ($0.closed ?? .distantPast) < ($1.closed ?? .distantPast) }
            for flow in closed.prefix(flows.count - capacity) { flows.removeValue(forKey: flow.id) }
        }
    }

    public mutating func removeAll() { flows = [:] }

    /// Lets go of the closed connections of some hosts ("Remove from List"); open ones stay, as they're still going.
    public mutating func forget(_ scope: HistoryScope) {
        flows = flows.filter { $0.value.isOpen || !scope.contains(HostKey($0.value.facts)) }
    }

    // MARK: Summing up

    /// Bytes sent and received, and connections open, across every app.
    public var totals: (sent: UInt64, received: UInt64, open: Int) {
        flows.values.reduce((0, 0, 0)) { ($0.0 + $1.sent, $0.1 + $1.received, $0.2 + ($1.isOpen ? 1 : 0)) }
    }

    /// Every host the connections went to, summed up.
    public func hosts() -> [HostSummary] {
        Self.hosts(flows.values)
    }

    // MARK: From a moment on

    /// The moment to count from, with every connection's traffic so far.
    public func mark(at date: Date = Date()) -> LedgerMark {
        LedgerMark(at: date, counted: flows.mapValues { LedgerMark.Counted(sent: $0.sent, received: $0.received) })
    }

    /// The connections since a mark: those that started after it whole, and those already going then with only their
    /// traffic since. One that did nothing since is left out. With no mark, every connection.
    public func flows(since mark: LedgerMark?) -> [LiveFlow] {
        guard let mark else { return Array(flows.values) }
        return flows.values.compactMap { flow in
            if flow.facts.started >= mark.at { return flow }
            guard let before = mark.counted[flow.id] else {
                // Already going, but only heard of after the mark (from a later snapshot): kept if it was busy since.
                return flow.lastActivity >= mark.at ? flow : nil
            }
            guard flow.sent > before.sent || flow.received > before.received else { return nil }
            var since = flow
            since.sent -= min(before.sent, flow.sent)
            since.received -= min(before.received, flow.received)
            return since
        }
    }

    /// The hosts the connections since a mark went to, summed up; with no mark, every host.
    public func hosts(since mark: LedgerMark?) -> [HostSummary] {
        mark == nil ? hosts() : Self.hosts(flows(since: mark))
    }

    /// `totals`, since a mark.
    public func totals(since mark: LedgerMark?) -> (sent: UInt64, received: UInt64, open: Int) {
        guard mark != nil else { return totals }
        return flows(since: mark).reduce((0, 0, 0)) { ($0.0 + $1.sent, $0.1 + $1.received, $0.2 + ($1.isOpen ? 1 : 0)) }
    }

    private static func hosts(_ flows: some Sequence<LiveFlow>) -> [HostSummary] {
        // In one pass, each connection added to its host's running sums: the Monitor does this every second, for every
        // connection it holds.
        var sums: [String: HostSums] = [:]
        for flow in flows { sums[flow.hostID, default: HostSums(flow)].add(flow) }
        return sums.map { id, sums in sums.summary(id) }
    }

    /// Each app's program, as its newest connection gave it.
    public var identities: [String: ProcessIdentity] {
        var newest: [String: FlowFacts] = [:]
        for flow in flows.values where (newest[flow.appKey]?.started ?? .distantPast) <= flow.facts.started {
            newest[flow.appKey] = flow.facts
        }
        return newest.mapValues(\.app)
    }

    /// The apps and their hosts. With `search` (see `SearchQuery`), only what matches it: an app whose name, path or
    /// signing identifier matches keeps every host; otherwise an app keeps the hosts that match, and goes if none do.
    public func summaries(matching search: String = "", order: TrafficOrder = .name) -> [AppSummary] {
        let identities = identities
        let filter = MonitorFilter(search: SearchQuery(search))
        return AppSummary.build(filter.apply(hosts(), identities: identities), identities: identities, order: order)
    }

    /// One host's connections, summed up as they're added.
    private struct HostSums {
        /// The first connection added: its app, name and direction are every one's.
        let first: FlowFacts
        let app: String
        var addresses = Set<String>()
        var ports = Set<UInt16>()
        var transports = Set<TransportProtocol>()
        var viaNames = Set<String>()
        var userIDs = Set<UInt32>()
        var verdicts = VerdictTally()
        var open = 0
        var total = 0
        var sent: UInt64 = 0
        var received: UInt64 = 0
        var firstSeen = Date.distantFuture
        var lastActivity = Date.distantPast

        init(_ first: LiveFlow) {
            self.first = first.facts
            app = first.appKey
        }

        mutating func add(_ flow: LiveFlow) {
            if let remote = flow.facts.remote {
                addresses.insert(remote.address)
                ports.insert(remote.port)
            }
            transports.insert(flow.facts.transport)
            if let via = flow.viaName { viaNames.insert(via) }
            if let user = flow.facts.userID { userIDs.insert(user) }
            verdicts.add(flow.verdict)
            if flow.isOpen { open += 1 }
            total += 1
            sent += flow.sent
            received += flow.received
            firstSeen = min(firstSeen, flow.facts.started)
            lastActivity = max(lastActivity, flow.lastActivity)
        }

        func summary(_ id: String) -> HostSummary {
            HostSummary(id: id, app: app, name: first.remoteName, direction: first.direction, addresses: addresses.sorted(),
                        ports: ports.sorted(), transports: transports.sorted { $0.rawValue < $1.rawValue },
                        scope: addresses.lazy.compactMap { IPAddress($0)?.scope }.first, viaNames: viaNames.sorted(), verdicts: verdicts,
                        openConnections: open, totalConnections: total, sent: sent, received: received, firstSeen: firstSeen,
                        lastActivity: lastActivity, userIDs: userIDs.sorted())
        }
    }

    static func sorted(_ apps: [AppSummary], _ order: TrafficOrder) -> [AppSummary] {
        // Each app's name once, rather than twice at every comparison: it's read from the program's path.
        let named = apps.map { (app: $0, name: $0.identity.displayName) }
        return named.sorted { first, second in
            let a = first.app, b = second.app
            switch order {
            case .traffic where a.sent + a.received != b.sent + b.received: return a.sent + a.received > b.sent + b.received
            case .connections where a.totalConnections != b.totalConnections: return a.totalConnections > b.totalConnections
            case .lastActivity where a.lastActivity != b.lastActivity: return a.lastActivity > b.lastActivity
            case .denials where a.verdicts.denied != b.verdicts.denied: return a.verdicts.denied > b.verdicts.denied
            default: return byName(first.name, second.name, a.id, b.id)
            }
        }.map(\.app)
    }

    static func sorted(_ hosts: [HostSummary], _ order: TrafficOrder) -> [HostSummary] {
        hosts.sorted { a, b in
            switch order {
            case .traffic where a.sent + a.received != b.sent + b.received: a.sent + a.received > b.sent + b.received
            case .connections where a.totalConnections != b.totalConnections: a.totalConnections > b.totalConnections
            case .lastActivity where a.lastActivity != b.lastActivity: a.lastActivity > b.lastActivity
            case .denials where a.verdicts.denied != b.verdicts.denied: a.verdicts.denied > b.verdicts.denied
            default: byName(a.name, b.name, a.id, b.id)
            }
        }
    }

    /// By name as Finder orders names, then by key so equal names keep one order.
    static func byName(_ a: String, _ b: String, _ idA: String, _ idB: String) -> Bool {
        let result = a.localizedStandardCompare(b)
        return result == .orderedSame ? idA < idB : result == .orderedAscending
    }
}
