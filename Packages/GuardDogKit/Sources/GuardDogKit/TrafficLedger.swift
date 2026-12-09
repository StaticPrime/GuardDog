import Foundation

/// One connection as the Monitor keeps it: what the filter said about it as it started, and its traffic since.
public struct LiveFlow: Sendable, Equatable, Identifiable {
    public var facts: FlowFacts
    public var received: UInt64
    public var sent: UInt64
    public var lastActivity: Date
    /// When it closed; nil while it's open.
    public var closed: Date?
    public var verdict: FlowVerdict

    public var id: UUID { facts.id }
    public var isOpen: Bool { closed == nil }

    public init(facts: FlowFacts, received: UInt64 = 0, sent: UInt64 = 0, lastActivity: Date? = nil, closed: Date? = nil,
                verdict: FlowVerdict = .watching) {
        self.facts = facts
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

    public init() {}

    init(_ flows: [LiveFlow]) {
        var rules = Set<UUID>()
        for flow in flows {
            switch flow.verdict.action {
            case .allowed: allowed += 1
            case .denied: denied += 1
            case .waiting: waiting += 1
            }
            if let rule = flow.verdict.ruleID, rules.insert(rule).inserted { ruleIDs.append(rule) }
        }
    }
}

/// The connections to one host (or address) from one app, in one direction.
public struct HostSummary: Sendable, Equatable, Identifiable {
    public var id: String
    /// The host's name, or its address when its name isn't known.
    public var name: String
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
}

/// How the Monitor orders apps and hosts.
public enum TrafficOrder: String, Sendable, CaseIterable {
    case name, traffic, connections, lastActivity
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
        case .status, .rules, .settings, .alerts:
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

    // MARK: Summing up

    /// Bytes sent and received, and connections open, across every app.
    public var totals: (sent: UInt64, received: UInt64, open: Int) {
        flows.values.reduce((0, 0, 0)) { ($0.0 + $1.sent, $0.1 + $1.received, $0.2 + ($1.isOpen ? 1 : 0)) }
    }

    /// The apps and their hosts. With `search`, only what matches it: an app whose name, path or signing identifier
    /// matches keeps every host; otherwise an app keeps the hosts whose name or address matches, and goes if none do.
    public func summaries(matching search: String = "", order: TrafficOrder = .name) -> [AppSummary] {
        let term = search.trimmingCharacters(in: .whitespaces).lowercased()
        var byApp: [String: [LiveFlow]] = [:]
        for flow in flows.values { byApp[flow.facts.app.key, default: []].append(flow) }
        var apps: [AppSummary] = []
        for (key, appFlows) in byApp {
            let identity = appFlows.max { $0.facts.started < $1.facts.started }!.facts.app
            let appMatches = term.isEmpty || Self.matches(identity, term)
            var byHost: [String: [LiveFlow]] = [:]
            for flow in appFlows {
                byHost[flow.facts.direction.rawValue + "|" + flow.facts.remoteName, default: []].append(flow)
            }
            var hosts = byHost.map { hostKey, hostFlows in Self.host(key + "|" + hostKey, hostFlows) }
            if !appMatches {
                hosts = hosts.filter { host in host.name.lowercased().contains(term) || host.addresses.contains { $0.contains(term) } }
                if hosts.isEmpty { continue }
            }
            let kept = appMatches ? appFlows : appFlows.filter { flow in hosts.contains { $0.name == flow.facts.remoteName && $0.direction == flow.facts.direction } }
            apps.append(AppSummary(id: key, identity: identity, hosts: Self.sorted(hosts, order), verdicts: VerdictTally(kept),
                                   openConnections: kept.count { $0.isOpen }, totalConnections: kept.count,
                                   sent: kept.reduce(0) { $0 + $1.sent }, received: kept.reduce(0) { $0 + $1.received },
                                   firstSeen: kept.map(\.facts.started).min() ?? .distantPast,
                                   lastActivity: kept.map(\.lastActivity).max() ?? .distantPast))
        }
        return Self.sorted(apps, order)
    }

    private static func matches(_ identity: ProcessIdentity, _ term: String) -> Bool {
        identity.displayName.lowercased().contains(term) || identity.path.lowercased().contains(term)
            || (identity.signingID?.lowercased().contains(term) ?? false)
    }

    private static func host(_ id: String, _ flows: [LiveFlow]) -> HostSummary {
        let first = flows[0].facts
        let addresses = Set(flows.compactMap(\.facts.remote?.address))
        let scope = addresses.compactMap { IPAddress($0)?.scope }.first
        return HostSummary(id: id, name: first.remoteName, direction: first.direction, addresses: addresses.sorted(),
                           ports: Set(flows.compactMap(\.facts.remote?.port)).sorted(),
                           transports: Set(flows.map(\.facts.transport)).sorted { $0.rawValue < $1.rawValue },
                           scope: scope, viaNames: Set(flows.compactMap(\.facts.via?.displayName)).sorted(), verdicts: VerdictTally(flows),
                           openConnections: flows.count { $0.isOpen }, totalConnections: flows.count,
                           sent: flows.reduce(0) { $0 + $1.sent }, received: flows.reduce(0) { $0 + $1.received },
                           firstSeen: flows.map(\.facts.started).min()!, lastActivity: flows.map(\.lastActivity).max()!)
    }

    private static func sorted(_ apps: [AppSummary], _ order: TrafficOrder) -> [AppSummary] {
        apps.sorted { a, b in
            switch order {
            case .traffic where a.sent + a.received != b.sent + b.received: a.sent + a.received > b.sent + b.received
            case .connections where a.totalConnections != b.totalConnections: a.totalConnections > b.totalConnections
            case .lastActivity where a.lastActivity != b.lastActivity: a.lastActivity > b.lastActivity
            default: byName(a.identity.displayName, b.identity.displayName, a.id, b.id)
            }
        }
    }

    private static func sorted(_ hosts: [HostSummary], _ order: TrafficOrder) -> [HostSummary] {
        hosts.sorted { a, b in
            switch order {
            case .traffic where a.sent + a.received != b.sent + b.received: a.sent + a.received > b.sent + b.received
            case .connections where a.totalConnections != b.totalConnections: a.totalConnections > b.totalConnections
            case .lastActivity where a.lastActivity != b.lastActivity: a.lastActivity > b.lastActivity
            default: byName(a.name, b.name, a.id, b.id)
            }
        }
    }

    /// By name as Finder orders names, then by key so equal names keep one order.
    private static func byName(_ a: String, _ b: String, _ idA: String, _ idB: String) -> Bool {
        let result = a.localizedStandardCompare(b)
        return result == .orderedSame ? idA < idB : result == .orderedAscending
    }
}
