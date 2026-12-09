import Foundation
import os

// What GuardDog's DNS proxy has done: how each server is doing (and which to try first), the lookups it answered, and
// how it's doing overall.

/// How one server has been doing.
public struct DNSServerHealth: Codable, Hashable, Sendable {
    public var successes: Int = 0
    public var failures: Int = 0
    public var consecutiveFailures: Int = 0
    /// How long its answers take, smoothed; nil before its first.
    public var averageMilliseconds: Double?
    public var lastFailure: String?
    public var lastFailureAt: Date?
    /// While set and in the future, the other server is tried first.
    public var demotedUntil: Date?

    public init() {}

    public func isDemoted(at now: Date) -> Bool { demotedUntil.map { $0 > now } ?? false }
}

/// Failing over between the servers: the first is asked first; if it hasn't answered after a moment, the next is asked
/// too, and the first answer wins. A server that fails several times in a row is tried after the others for a while.
public struct ResolverPool: Sendable, Equatable {
    /// How long a server has to answer before the next one is asked as well.
    public static let hedgeDelay: TimeInterval = 0.2
    /// How long a server has to answer at all.
    public static let timeout: TimeInterval = 4
    public static let failuresToDemote = 3
    public static let demotion: TimeInterval = 60

    public private(set) var health: [DNSServerHealth]

    public init(count: Int) {
        health = Array(repeating: DNSServerHealth(), count: count)
    }

    /// The servers to ask, by index, in order: those doing well as they're set, then the ones set aside.
    public func order(at now: Date) -> [Int] {
        let indices = Array(health.indices)
        return indices.filter { !health[$0].isDemoted(at: now) } + indices.filter { health[$0].isDemoted(at: now) }
    }

    public mutating func succeeded(_ index: Int, milliseconds: Double, at now: Date) {
        guard health.indices.contains(index) else { return }
        health[index].successes += 1
        health[index].consecutiveFailures = 0
        health[index].demotedUntil = nil
        let previous = health[index].averageMilliseconds
        health[index].averageMilliseconds = previous.map { $0 * 0.8 + milliseconds * 0.2 } ?? milliseconds
    }

    public mutating func failed(_ index: Int, reason: String, at now: Date) {
        guard health.indices.contains(index) else { return }
        health[index].failures += 1
        health[index].consecutiveFailures += 1
        health[index].lastFailure = reason
        health[index].lastFailureAt = now
        if health[index].consecutiveFailures >= Self.failuresToDemote, health.count > 1 {
            health[index].demotedUntil = now.addingTimeInterval(Self.demotion)
        }
    }
}

/// How a lookup ended.
public enum DNSOutcome: Codable, Hashable, Sendable {
    /// The server answered, with these addresses (none for other kinds of records, or none found).
    case answered([String])
    /// The server said there's no such name.
    case noSuchName
    /// A blocklist has the name: answered "no such name" without asking anyone. The entry.
    case blocked(String)
    /// No server answered: why.
    case failed(String)

    public var isFailure: Bool { if case .failed = self { true } else { false } }
    public var isBlocked: Bool { if case .blocked = self { true } else { false } }
}

/// One lookup the proxy handled.
public struct DNSLogEntry: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var date: Date
    /// The app the lookup was for.
    public var app: ProcessIdentity?
    public var name: String
    /// "A", "AAAA", "HTTPS"…
    public var type: String
    public var outcome: DNSOutcome
    /// Who answered: a server's title, or the network's servers and why.
    public var answeredBy: String
    /// Whether it went encrypted.
    public var encrypted: Bool
    public var milliseconds: Double?

    public init(id: UUID = UUID(), date: Date, app: ProcessIdentity?, name: String, type: String, outcome: DNSOutcome, answeredBy: String,
                encrypted: Bool, milliseconds: Double?) {
        self.id = id
        self.date = date
        self.app = app
        self.name = name
        self.type = type
        self.outcome = outcome
        self.answeredBy = answeredBy
        self.encrypted = encrypted
        self.milliseconds = milliseconds
    }
}

/// Which lookups to list.
public struct DNSLogQuery: Codable, Hashable, Sendable {
    public enum Show: String, Codable, Sendable, CaseIterable {
        case all, blocked, failed, unencrypted
    }

    public var search: String
    public var show: Show
    public var limit: Int

    public init(search: String = "", show: Show = .all, limit: Int = 500) {
        self.search = search
        self.show = show
        self.limit = limit
    }

    public func includes(_ entry: DNSLogEntry) -> Bool {
        switch show {
        case .all: break
        case .blocked: guard entry.outcome.isBlocked else { return false }
        case .failed: guard entry.outcome.isFailure else { return false }
        case .unencrypted: guard !entry.encrypted, !entry.outcome.isBlocked else { return false }
        }
        let term = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !term.isEmpty else { return true }
        return entry.name.contains(term) || (entry.app?.displayName.lowercased().contains(term) ?? false) || entry.type.lowercased() == term
    }
}

/// The DNS proxy's state, as a light: off, idle, active, degraded (a server failing, or lookups sent to the network's
/// servers because the chosen ones didn't answer), failing (most lookups fail).
public enum DNSState: String, Codable, Sendable {
    case off, idle, active, degraded, failing

    public var title: String {
        switch self {
        case .off: "Off"
        case .idle: "Idle"
        case .active: "Active"
        case .degraded: "Degraded"
        case .failing: "Failing"
        }
    }
}

/// How the DNS proxy is doing, for Settings, the DNS page and the menu bar panel.
public struct DNSStatusReport: Codable, Hashable, Sendable {
    public struct Server: Codable, Hashable, Sendable {
        public var server: DNSServer
        public var health: DNSServerHealth

        public init(server: DNSServer, health: DNSServerHealth) {
            self.server = server
            self.health = health
        }
    }

    public var state: DNSState
    public var isRunning: Bool
    public var startedAt: Date?
    public var servers: [Server]
    /// Since the proxy started.
    public var lookups: Int
    public var blocked: Int
    public var failed: Int
    /// Sent to the network's servers because the chosen ones didn't answer.
    public var fellBack: Int
    /// Of the last 5 minutes.
    public var recentLookups: Int
    public var recentFailures: Int
    public var averageMilliseconds: Double?
    /// The network's own servers, as the proxy last heard them.
    public var networkServers: [String]

    public init(state: DNSState, isRunning: Bool, startedAt: Date? = nil, servers: [Server] = [], lookups: Int = 0, blocked: Int = 0,
                failed: Int = 0, fellBack: Int = 0, recentLookups: Int = 0, recentFailures: Int = 0, averageMilliseconds: Double? = nil,
                networkServers: [String] = []) {
        self.state = state
        self.isRunning = isRunning
        self.startedAt = startedAt
        self.servers = servers
        self.lookups = lookups
        self.blocked = blocked
        self.failed = failed
        self.fellBack = fellBack
        self.recentLookups = recentLookups
        self.recentFailures = recentFailures
        self.averageMilliseconds = averageMilliseconds
        self.networkServers = networkServers
    }

    public static let off = DNSStatusReport(state: .off, isRunning: false)

    /// Successful lookups of the last 5 minutes, as a share; nil with none.
    public var recentSuccessRate: Double? {
        recentLookups == 0 ? nil : Double(recentLookups - recentFailures) / Double(recentLookups)
    }
}

/// What testing a server found.
public struct DNSTestResult: Codable, Hashable, Sendable {
    public var succeeded: Bool
    public var milliseconds: Double?
    public var addresses: [String]
    public var message: String

    public init(succeeded: Bool, milliseconds: Double? = nil, addresses: [String] = [], message: String) {
        self.succeeded = succeeded
        self.milliseconds = milliseconds
        self.addresses = addresses
        self.message = message
    }
}

/// Keeps what the proxy did: the last lookups, counts, and the servers' health. Safe to use from any queue.
public final class DNSActivity: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock()
    private let clock: @Sendable () -> Date
    private let capacity: Int
    private var log: [DNSLogEntry] = []
    private var logStart = 0
    private var lookups = 0
    private var blocked = 0
    private var failed = 0
    private var fellBack = 0
    /// When each recent lookup ended, and whether it failed or fell back: for the last 5 minutes' figures.
    private var recent: [(date: Date, failed: Bool, fellBack: Bool, milliseconds: Double?)] = []
    private var running = false
    private var startedAt: Date?
    private var servers: [DNSServer] = []
    private var pool = ResolverPool(count: 0)
    private var networkServers: [String] = []

    public static let window: TimeInterval = 300

    public init(capacity: Int = 2_000, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.capacity = capacity
        self.clock = clock
    }

    /// The proxy started (or stopped).
    public func setRunning(_ running: Bool) {
        lock.withLock {
            self.running = running
            startedAt = running ? clock() : nil
        }
    }

    /// The servers changed: their health starts over.
    public func setServers(_ servers: [DNSServer]) {
        lock.withLock {
            guard servers != self.servers else { return }
            self.servers = servers
            pool = ResolverPool(count: servers.count)
        }
    }

    public func setNetworkServers(_ servers: [String]) {
        lock.withLock { networkServers = servers }
    }

    /// The servers to ask, by index, in order.
    public func order() -> [Int] {
        lock.withLock { pool.order(at: clock()) }
    }

    public func succeeded(_ index: Int, milliseconds: Double) {
        lock.withLock { pool.succeeded(index, milliseconds: milliseconds, at: clock()) }
    }

    public func failed(_ index: Int, reason: String) {
        lock.withLock { pool.failed(index, reason: reason, at: clock()) }
    }

    /// A lookup was answered (or not): it's logged and counted.
    public func record(_ entry: DNSLogEntry, fellBack didFallBack: Bool = false) {
        lock.withLock {
            lookups += 1
            if entry.outcome.isBlocked { blocked += 1 }
            if entry.outcome.isFailure { failed += 1 }
            if didFallBack { fellBack += 1 }
            if log.count < capacity {
                log.append(entry)
            } else {
                log[logStart] = entry
                logStart = (logStart + 1) % capacity
            }
            let now = clock()
            recent.append((now, entry.outcome.isFailure, didFallBack, entry.outcome.isBlocked ? nil : entry.milliseconds))
            prune(now)
        }
    }

    private func prune(_ now: Date) {
        let cutoff = now.addingTimeInterval(-Self.window)
        if let first = recent.firstIndex(where: { $0.date >= cutoff }) {
            if first > 0 { recent.removeFirst(first) }
        } else {
            recent.removeAll()
        }
    }

    /// The lookups, newest first.
    public func entries(_ query: DNSLogQuery) -> [DNSLogEntry] {
        lock.withLock {
            let ordered = Array(log[logStart...]) + Array(log[..<logStart])
            return Array(ordered.reversed().lazy.filter(query.includes).prefix(max(0, min(query.limit, capacity))))
        }
    }

    public func report() -> DNSStatusReport {
        lock.withLock {
            let now = clock()
            prune(now)
            let times = recent.compactMap(\.milliseconds)
            let recentFailures = recent.count { $0.failed }
            let recentFallbacks = recent.count { $0.fellBack }
            // The last two minutes say how it's doing now; the last five, how it has done lately.
            let lately = recent.filter { $0.date >= now.addingTimeInterval(-120) }
            let state: DNSState
            if !running {
                state = .off
            } else if lately.isEmpty {
                state = .idle
            } else if lately.count >= 5, Double(lately.count { $0.failed }) / Double(lately.count) >= 0.5 {
                state = .failing
            } else if recentFailures > 0 || recentFallbacks > 0 || pool.health.contains(where: { $0.isDemoted(at: now) }) {
                state = .degraded
            } else {
                state = .active
            }
            return DNSStatusReport(state: state, isRunning: running, startedAt: startedAt,
                                   servers: zip(servers, pool.health).map { DNSStatusReport.Server(server: $0, health: $1) },
                                   lookups: lookups, blocked: blocked, failed: failed, fellBack: fellBack, recentLookups: recent.count,
                                   recentFailures: recentFailures, averageMilliseconds: times.isEmpty ? nil : times.reduce(0, +) / Double(times.count),
                                   networkServers: networkServers)
        }
    }
}
