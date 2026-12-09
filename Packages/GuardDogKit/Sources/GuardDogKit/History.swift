import Foundation

/// How long GuardDog keeps the history of connections.
public enum HistoryRetention: String, Codable, Sendable, CaseIterable {
    case week, month, threeMonths, year

    public var days: Int {
        switch self {
        case .week: 7
        case .month: 31
        case .threeMonths: 92
        case .year: 366
        }
    }

    public var title: String {
        switch self {
        case .week: "1 Week"
        case .month: "1 Month"
        case .threeMonths: "3 Months"
        case .year: "1 Year"
        }
    }
}

/// A host as the Monitor lists it: one app's connections to one name (or address), one way.
public struct HostKey: Codable, Hashable, Sendable {
    /// The app's key (`ProcessIdentity.key`).
    public var app: String
    public var direction: FlowDirection
    public var name: String

    public init(app: String, direction: FlowDirection, name: String) {
        self.app = app
        self.direction = direction
        self.name = name
    }

    public init(_ facts: FlowFacts) {
        self.init(app: facts.app.key, direction: facts.direction, name: facts.remoteName)
    }

    /// The Monitor's id for the host, the same as `HostSummary.id`.
    public var id: String { app + "|" + direction.rawValue + "|" + name }
}

/// Which connections a question about the history covers: every one, or those of some apps and some hosts.
public struct HistoryScope: Codable, Hashable, Sendable {
    public var apps: [String]
    public var hosts: [HostKey]

    public init(apps: [String] = [], hosts: [HostKey] = []) {
        self.apps = apps
        self.hosts = hosts
    }

    public static let everything = HistoryScope()

    public var isEverything: Bool { apps.isEmpty && hosts.isEmpty }

    public func contains(_ key: HostKey) -> Bool {
        isEverything || apps.contains(key.app) || hosts.contains(key)
    }
}

/// Bytes and connections, summed over some time.
public struct HistoryCounts: Codable, Hashable, Sendable {
    public var sent: UInt64 = 0
    public var received: UInt64 = 0
    public var connections = 0
    public var denied = 0

    public init(sent: UInt64 = 0, received: UInt64 = 0, connections: Int = 0, denied: Int = 0) {
        self.sent = sent
        self.received = received
        self.connections = connections
        self.denied = denied
    }

    public static func + (a: HistoryCounts, b: HistoryCounts) -> HistoryCounts {
        HistoryCounts(sent: a.sent + b.sent, received: a.received + b.received, connections: a.connections + b.connections,
                      denied: a.denied + b.denied)
    }

    public static func += (a: inout HistoryCounts, b: HistoryCounts) { a = a + b }
}

/// A host's connections over some time, as the history keeps them.
public struct HistoryHost: Codable, Hashable, Sendable {
    public var key: HostKey
    public var app: ProcessIdentity
    public var addresses: [String]
    public var ports: [UInt16]
    public var transports: [TransportProtocol]
    public var viaNames: [String]
    public var counts: HistoryCounts
    /// The rules that decided its connections (kept for the last week only).
    public var ruleIDs: [UUID]
    public var firstSeen: Date
    public var lastActivity: Date

    public init(key: HostKey, app: ProcessIdentity, addresses: [String], ports: [UInt16], transports: [TransportProtocol],
                viaNames: [String], counts: HistoryCounts, ruleIDs: [UUID], firstSeen: Date, lastActivity: Date) {
        self.key = key
        self.app = app
        self.addresses = addresses
        self.ports = ports
        self.transports = transports
        self.viaNames = viaNames
        self.counts = counts
        self.ruleIDs = ruleIDs
        self.firstSeen = firstSeen
        self.lastActivity = lastActivity
    }
}

/// A question for the Monitor's list or map: the hosts that had connections or traffic in a time.
public struct HistoryQuery: Codable, Hashable, Sendable {
    public var interval: DateInterval
    public var scope: HistoryScope

    public init(interval: DateInterval, scope: HistoryScope = .everything) {
        self.interval = interval
        self.scope = scope
    }
}

/// A question for the chart: traffic in steps of `step` seconds across a time.
public struct ChartQuery: Codable, Hashable, Sendable {
    public var interval: DateInterval
    public var step: TimeInterval
    public var scope: HistoryScope

    public init(interval: DateInterval, step: TimeInterval, scope: HistoryScope = .everything) {
        self.interval = interval
        self.step = step
        self.scope = scope
    }

    /// Where each step starts: from the interval's start, `step` apart, the last one starting before its end.
    public var starts: [Date] {
        guard step > 0 else { return [] }
        let count = max(0, Int((interval.duration / step).rounded(.up)))
        return (0..<count).map { interval.start.addingTimeInterval(Double($0) * step) }
    }
}

/// One step of the chart.
public struct ChartBucket: Codable, Hashable, Sendable {
    public var start: Date
    public var counts: HistoryCounts

    public init(start: Date, counts: HistoryCounts) {
        self.start = start
        self.counts = counts
    }
}

/// A question for the connection log: the connections that started in a time, newest first.
public struct LogQuery: Codable, Hashable, Sendable {
    public var interval: DateInterval
    public var scope: HistoryScope
    public var limit: Int

    public init(interval: DateInterval, scope: HistoryScope = .everything, limit: Int = 1_000) {
        self.interval = interval
        self.scope = scope
        self.limit = limit
    }
}

/// One connection as the log lists it.
public struct LoggedConnection: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var started: Date
    public var ended: Date?
    public var app: ProcessIdentity
    /// The process that connected for the app ("WebKit Networking"), when one did.
    public var viaName: String?
    public var key: HostKey
    public var remote: NetworkEndpoint?
    public var transport: TransportProtocol
    public var sent: UInt64
    public var received: UInt64
    public var verdict: FlowVerdict

    public init(id: UUID, started: Date, ended: Date?, app: ProcessIdentity, viaName: String?, key: HostKey, remote: NetworkEndpoint?,
                transport: TransportProtocol, sent: UInt64, received: UInt64, verdict: FlowVerdict) {
        self.id = id
        self.started = started
        self.ended = ended
        self.app = app
        self.viaName = viaName
        self.key = key
        self.remote = remote
        self.transport = transport
        self.sent = sent
        self.received = received
        self.verdict = verdict
    }
}

// MARK: - Recording

/// What happened since the history was last written: connections that started, what changed about the ones open, and
/// the traffic minute by minute, host by host.
public struct HistoryBatch: Sendable {
    public struct Started: Sendable {
        public var facts: FlowFacts
        public var verdict: FlowVerdict
    }

    public struct Change: Sendable {
        public var sent: UInt64
        public var received: UInt64
        public var ended: Date?
        public var verdict: FlowVerdict?
    }

    public var started: [Started] = []
    public var changes: [UUID: Change] = [:]
    /// Traffic by minute (seconds since 1970, divided by 60), then by host.
    public var minutes: [Int: [HostKey: HistoryCounts]] = [:]
    /// The programs of the hosts in `minutes`, by key.
    public var apps: [String: ProcessIdentity] = [:]

    public init() {}

    public var isEmpty: Bool { started.isEmpty && changes.isEmpty && minutes.isEmpty }

    mutating func add(_ counts: HistoryCounts, to key: HostKey, at date: Date) {
        minutes[Int(date.timeIntervalSince1970 / 60), default: [:]][key, default: HistoryCounts()] += counts
    }
}

/// Turns the filter's reports into the history: each connection as it starts, and the traffic its reports add since
/// the last one, minute by minute. It also keeps the last 15 minutes second by second, for the chart's shortest pages.
/// It isn't safe to use from two threads at once: its owner keeps it behind a lock.
public struct HistoryRecorder: Sendable {
    private struct Tracked: Sendable {
        var key: HostKey
        var sent: UInt64 = 0
        var received: UInt64 = 0
        var verdict: FlowVerdict
    }

    private var tracked: [UUID: Tracked] = [:]
    private var batch = HistoryBatch()
    /// The last 15 minutes, by second (seconds since 1970), then by host.
    private var seconds: [Int: [HostKey: HistoryCounts]] = [:]
    public static let recentSpan: TimeInterval = 15 * 60
    /// The most connections tracked at once: one that never closes can't grow this forever.
    public static let trackedLimit = 50_000

    public init() {}

    public mutating func started(_ facts: FlowFacts, verdict: FlowVerdict) {
        let key = HostKey(facts)
        let denied = verdict.action == .denied
        batch.started.append(.init(facts: facts, verdict: verdict))
        batch.apps[key.app] = facts.app
        add(HistoryCounts(connections: 1, denied: denied ? 1 : 0), to: key, at: facts.started)
        guard !denied else { return }
        if tracked.count >= Self.trackedLimit, let oldest = tracked.keys.first { tracked.removeValue(forKey: oldest) }
        tracked[facts.id] = Tracked(key: key, verdict: verdict)
    }

    /// A held connection was decided: a denied one counts as denied, and is done.
    public mutating func decided(_ id: UUID, verdict: FlowVerdict, at date: Date) {
        guard let flow = tracked[id] else { return }
        var change = batch.changes[id] ?? .init(sent: flow.sent, received: flow.received)
        change.verdict = verdict
        if verdict.action == .denied {
            add(HistoryCounts(denied: 1), to: flow.key, at: date)
            change.ended = date
            tracked.removeValue(forKey: id)
        } else {
            tracked[id]?.verdict = verdict
        }
        batch.changes[id] = change
    }

    /// A report of a connection's traffic so far: what it adds since the last is counted now.
    public mutating func traffic(_ id: UUID, received: UInt64, sent: UInt64, at date: Date, closed: Bool) {
        guard var flow = tracked[id] else { return }
        let added = HistoryCounts(sent: sent > flow.sent ? sent - flow.sent : 0, received: received > flow.received ? received - flow.received : 0)
        flow.sent = max(flow.sent, sent)
        flow.received = max(flow.received, received)
        if added.sent > 0 || added.received > 0 { add(added, to: flow.key, at: date) }
        var change = batch.changes[id] ?? .init(sent: flow.sent, received: flow.received)
        change.sent = flow.sent
        change.received = flow.received
        if closed {
            change.ended = date
            tracked.removeValue(forKey: id)
        } else {
            tracked[id] = flow
        }
        batch.changes[id] = change
    }

    private mutating func add(_ counts: HistoryCounts, to key: HostKey, at date: Date) {
        batch.add(counts, to: key, at: date)
        seconds[Int(date.timeIntervalSince1970), default: [:]][key, default: HistoryCounts()] += counts
    }

    /// What happened since the last call, to be written; and seconds older than 15 minutes let go.
    public mutating func takeBatch(now: Date) -> HistoryBatch {
        let taken = batch
        batch = HistoryBatch()
        let cutoff = Int(now.timeIntervalSince1970 - Self.recentSpan)
        if seconds.keys.contains(where: { $0 < cutoff }) { seconds = seconds.filter { $0.key >= cutoff } }
        return taken
    }

    /// Everything recorded in the seconds from `start` up to (not including) `end`, within the last 15 minutes, for the
    /// hosts `including` takes: for the rate the widgets show.
    public func recentCounts(from start: Date, to end: Date, including: (HostKey) -> Bool = { _ in true }) -> HistoryCounts {
        let first = Int(start.timeIntervalSince1970.rounded(.down)), last = Int(end.timeIntervalSince1970.rounded(.down))
        var total = HistoryCounts()
        for second in first..<max(first, last) {
            for (key, counts) in seconds[second] ?? [:] where including(key) { total += counts }
        }
        return total
    }

    /// The chart's steps from the last 15 minutes, second by second.
    public func recentChart(_ query: ChartQuery) -> [ChartBucket] {
        let starts = query.starts
        var buckets = starts.map { ChartBucket(start: $0, counts: HistoryCounts()) }
        guard query.step > 0, !buckets.isEmpty else { return buckets }
        let from = query.interval.start.timeIntervalSince1970
        for (second, hosts) in seconds {
            let offset = Double(second) - from
            guard offset >= 0, offset < query.interval.duration else { continue }
            let index = min(buckets.count - 1, Int(offset / query.step))
            for (key, counts) in hosts where query.scope.contains(key) { buckets[index].counts += counts }
        }
        return buckets
    }

    /// Lets go of what's recorded about some hosts, for "Remove from List".
    public mutating func forget(_ scope: HistoryScope) {
        tracked = tracked.filter { !scope.contains($0.value.key) }
        seconds = seconds.mapValues { $0.filter { !scope.contains($0.key) } }
        batch.minutes = batch.minutes.mapValues { $0.filter { !scope.contains($0.key) } }
        batch.started.removeAll { scope.contains(HostKey($0.facts)) }
    }
}
