import Foundation
import os

// What GuardDog's DNS proxy has done: how each server is doing (and which to try first), the lookups it answered, and
// how it's doing overall.

/// A connection to a DNS server, as it was last made: from where to where, when, and how it was secured.
public struct DNSConnectionDetails: Codable, Hashable, Sendable {
    /// This Mac's end: "192.168.1.20:52114".
    public var local: String?
    /// The server's end: "9.9.9.9:443".
    public var remote: String?
    public var connectedAt: Date?
    /// DNS over HTTPS: "HTTP/2".
    public var httpVersion: String?
    /// "TLS 1.3"; nil for plain DNS.
    public var tlsVersion: String?

    public init(local: String? = nil, remote: String? = nil, connectedAt: Date? = nil, httpVersion: String? = nil, tlsVersion: String? = nil) {
        self.local = local
        self.remote = remote
        self.connectedAt = connectedAt
        self.httpVersion = httpVersion
        self.tlsVersion = tlsVersion
    }

    /// An address and port as they're written together: "9.9.9.9:443", "[2620:fe::fe]:443".
    public static func endpoint(_ address: String, port: UInt16) -> String {
        address.contains(":") ? "[\(address)]:\(port)" : "\(address):\(port)"
    }

    /// "TLS 1.3" for the version a handshake agreed on, as TLS numbers it (0x0304); nil for one GuardDog doesn't know.
    public static func tlsVersion(_ number: UInt16) -> String? {
        switch number {
        case 0x0301: "TLS 1.0"
        case 0x0302: "TLS 1.1"
        case 0x0303: "TLS 1.2"
        case 0x0304: "TLS 1.3"
        case 0xFEFF: "DTLS 1.0"
        case 0xFEFD: "DTLS 1.2"
        default: nil
        }
    }

    /// "HTTP/2" for what a URL session calls "h2", "HTTP/3" for "h3", "HTTP/1.1" for "http/1.1".
    public static func httpVersion(_ protocolName: String?) -> String? {
        guard let name = protocolName?.lowercased(), !name.isEmpty else { return nil }
        switch name {
        case "h2": return "HTTP/2"
        case "h3": return "HTTP/3"
        case "http/1.1": return "HTTP/1.1"
        case "http/1.0": return "HTTP/1.0"
        default: return name.uppercased()
        }
    }
}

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
    /// When it last answered, or failed to.
    public var lastLookupAt: Date?
    /// Lookups sent on a connection already open, and those that needed a new one.
    public var reusedConnections: Int = 0
    public var newConnections: Int = 0
    /// Its connection, as last made.
    public var connection: DNSConnectionDetails?

    public init() {}

    public func isDemoted(at now: Date) -> Bool { demotedUntil.map { $0 > now } ?? false }

    /// Lookups it answered or failed.
    public var lookups: Int { successes + failures }

    /// The share it answered; nil before its first.
    public var successRate: Double? { lookups == 0 ? nil : Double(successes) / Double(lookups) }

    /// The share of lookups sent on a connection already open; nil before the first.
    public var reuseRate: Double? {
        let total = reusedConnections + newConnections
        return total == 0 ? nil : Double(reusedConnections) / Double(total)
    }

    public func status(at now: Date) -> DNSServerStatus {
        if isDemoted(at: now) { return .setAside }
        if consecutiveFailures > 0 { return .failing }
        return lookups == 0 ? .unused : .answering
    }

    mutating func succeeded(milliseconds: Double, at now: Date) {
        successes += 1
        consecutiveFailures = 0
        demotedUntil = nil
        lastLookupAt = now
        averageMilliseconds = averageMilliseconds.map { $0 * 0.8 + milliseconds * 0.2 } ?? milliseconds
    }

    mutating func failed(_ reason: String, at now: Date) {
        failures += 1
        consecutiveFailures += 1
        lastFailure = reason
        lastFailureAt = now
        lastLookupAt = now
    }

    /// A lookup was sent: on the connection that was open, or on a new one (with what's known of it).
    mutating func sent(reused: Bool, connection details: DNSConnectionDetails?) {
        if reused { reusedConnections += 1 } else { newConnections += 1 }
        if let details { connection = details }
    }

    /// A new connection is ready: what's known of it.
    mutating func connected(_ details: DNSConnectionDetails) {
        connection = details
    }
}

/// How a server is doing, as a word.
public enum DNSServerStatus: String, Codable, Sendable {
    /// Not asked anything yet.
    case unused
    /// Its last lookup was answered.
    case answering
    /// Its last lookup failed.
    case failing
    /// It failed several times in a row: asked after the other for a while.
    case setAside

    public var title: String {
        switch self {
        case .unused: "Not asked yet"
        case .answering: "Answering"
        case .failing: "Failing"
        case .setAside: "Set aside"
        }
    }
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
        health[index].succeeded(milliseconds: milliseconds, at: now)
    }

    public mutating func failed(_ index: Int, reason: String, at now: Date) {
        guard health.indices.contains(index) else { return }
        health[index].failed(reason, at: now)
        if health[index].consecutiveFailures >= Self.failuresToDemote, health.count > 1 {
            health[index].demotedUntil = now.addingTimeInterval(Self.demotion)
        }
    }

    /// A lookup was sent to a server, on its open connection or a new one.
    public mutating func sent(_ index: Int, reused: Bool, connection: DNSConnectionDetails?) {
        guard health.indices.contains(index) else { return }
        health[index].sent(reused: reused, connection: connection)
    }

    /// A server's new connection is ready.
    public mutating func connected(_ index: Int, _ details: DNSConnectionDetails) {
        guard health.indices.contains(index) else { return }
        health[index].connected(details)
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

/// A lookup's status in the log, as a word and a light.
public enum DNSLookupStatus: String, Codable, Sendable, CaseIterable {
    /// The server found it.
    case answered
    /// The server said there's no such name.
    case noSuchName
    /// A blocklist has it.
    case blocked
    /// The server answered with an error (it couldn't find an answer, or refused).
    case serverError
    /// No server answered.
    case failed

    public var title: String {
        switch self {
        case .answered: "Answered"
        case .noSuchName: "No such domain"
        case .blocked: "Blocked"
        case .serverError: "Server error"
        case .failed: "Failed"
        }
    }

    /// The lookups the log's Errors shows.
    public var isError: Bool { self == .serverError || self == .failed }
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
    /// How long it took, from the app's asking to its answer.
    public var milliseconds: Double?
    /// The server's response code (0: no error, 2: it couldn't find an answer, 3: no such name, 5: it refused…); nil
    /// when no server answered, or GuardDog answered itself.
    public var responseCode: UInt8?
    /// The address of the server that answered unencrypted (one of the network's, a VPN's or an exception's own).
    public var server: String?
    /// The user the app ran as, for Settings ▸ Security's "Hide other users' connections"; nil when macOS didn't say
    /// which app asked, and for lookups logged before GuardDog noted it, which belong to no one (`OtherUsers`).
    public var userID: UInt32?

    public init(id: UUID = UUID(), date: Date, app: ProcessIdentity?, name: String, type: String, outcome: DNSOutcome, answeredBy: String,
                encrypted: Bool, milliseconds: Double?, responseCode: UInt8? = nil, server: String? = nil, userID: UInt32? = nil) {
        self.id = id
        self.date = date
        self.app = app
        self.name = name
        self.type = type
        self.outcome = outcome
        self.answeredBy = answeredBy
        self.encrypted = encrypted
        self.milliseconds = milliseconds
        self.responseCode = responseCode
        self.server = server
        self.userID = userID
    }

    public var status: DNSLookupStatus {
        switch outcome {
        case .answered: responseCode.map { $0 == 0 || $0 == 3 } ?? true ? .answered : .serverError
        case .noSuchName: .noSuchName
        case .blocked: .blocked
        case .failed: .failed
        }
    }

    /// What the log says came back: the addresses, or what went wrong.
    public var message: String {
        switch outcome {
        case let .answered(addresses):
            if status == .serverError, let code = responseCode { return DNSResponseCode.explanation(code) }
            if !addresses.isEmpty { return addresses.joined(separator: ", ") }
            return type == "A" || type == "AAAA" ? "No addresses" : "Answered"
        case .noSuchName: return "The domain doesn’t exist."
        case let .blocked(entry): return "On a blocklist: \(entry)"
        case let .failed(reason): return reason
        }
    }

    /// Who answered, with the address of an unencrypted server: "Exception’s server · 192.168.1.53".
    public var answeredByTitle: String {
        guard let server, !answeredBy.contains(server) else { return answeredBy }
        return "\(answeredBy) · \(server)"
    }
}

/// Which lookups to list.
public struct DNSLogQuery: Codable, Hashable, Sendable {
    public enum Show: String, Codable, Sendable, CaseIterable {
        case all, blocked, errors, unencrypted
    }

    public var search: String
    public var show: Show
    public var limit: Int
    /// Only lookups logged after this (the log was cleared then); nil: all of them.
    public var after: Date?

    public init(search: String = "", show: Show = .all, limit: Int = 500, after: Date? = nil) {
        self.search = search
        self.show = show
        self.limit = limit
        self.after = after
    }

    public func includes(_ entry: DNSLogEntry) -> Bool {
        if let after, entry.date <= after { return false }
        switch show {
        case .all: break
        case .blocked: guard entry.outcome.isBlocked else { return false }
        case .errors: guard entry.status.isError else { return false }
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

    /// A server lookups went to unencrypted, apart from the chosen ones: one of the network's (or a VPN's), or an
    /// exception's own.
    public struct PlainServer: Codable, Hashable, Sendable, Identifiable {
        public enum Role: String, Codable, Sendable {
            case network, vpn, exception

            public var title: String {
                switch self {
                case .network: "Network’s DNS"
                case .vpn: "VPN’s DNS"
                case .exception: "Exception’s server"
                }
            }

            /// The role of the servers a lookup was sent to for this reason.
            public init(_ reason: DNSRouteReason) {
                switch reason {
                case .splitDNS: self = .vpn
                case .exceptionServer: self = .exception
                default: self = .network
                }
            }
        }

        public var address: String
        public var role: Role
        public var health: DNSServerHealth

        public init(address: String, role: Role, health: DNSServerHealth) {
            self.address = address
            self.role = role
            self.health = health
        }

        public var id: String { "\(role.rawValue) \(address)" }
        /// "Network’s DNS · 192.168.1.1"
        public var title: String { "\(role.title) · \(address)" }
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
    /// The servers lookups went to unencrypted lately, most recently used first.
    public var plainServers: [PlainServer]
    /// Of the lookups the chosen servers answered, how many the second answered (first, or alone).
    public var secondaryAnswers: Int
    public var chosenAnswers: Int
    /// How long answered lookups took on average, since the proxy started.
    public var answeredMilliseconds: Double?
    public var lastLookupAt: Date?

    public init(state: DNSState, isRunning: Bool, startedAt: Date? = nil, servers: [Server] = [], lookups: Int = 0, blocked: Int = 0,
                failed: Int = 0, fellBack: Int = 0, recentLookups: Int = 0, recentFailures: Int = 0, averageMilliseconds: Double? = nil,
                networkServers: [String] = [], plainServers: [PlainServer] = [], secondaryAnswers: Int = 0, chosenAnswers: Int = 0,
                answeredMilliseconds: Double? = nil, lastLookupAt: Date? = nil) {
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
        self.plainServers = plainServers
        self.secondaryAnswers = secondaryAnswers
        self.chosenAnswers = chosenAnswers
        self.answeredMilliseconds = answeredMilliseconds
        self.lastLookupAt = lastLookupAt
    }

    public static let off = DNSStatusReport(state: .off, isRunning: false)

    /// Successful lookups of the last 5 minutes, as a share; nil with none.
    public var recentSuccessRate: Double? {
        recentLookups == 0 ? nil : Double(recentLookups - recentFailures) / Double(recentLookups)
    }

    /// The lookups answered (by a server, or by GuardDog for a listed name) of all of them since the proxy started; nil
    /// with none.
    public var successRate: Double? {
        lookups == 0 ? nil : Double(lookups - failed) / Double(lookups)
    }

    /// The share of the chosen servers' answers the second one gave; nil with fewer than two servers, or no answers.
    public var secondaryShare: Double? {
        servers.count < 2 || chosenAnswers == 0 ? nil : Double(secondaryAnswers) / Double(chosenAnswers)
    }
}

/// What testing a server found.
public struct DNSTestResult: Codable, Hashable, Sendable {
    public var succeeded: Bool
    public var milliseconds: Double?
    public var addresses: [String]
    public var message: String
    /// The name looked up.
    public var name: String
    /// The server said there's no such name (as it should for a made-up one).
    public var noSuchName: Bool

    public init(succeeded: Bool, milliseconds: Double? = nil, addresses: [String] = [], message: String, name: String = DNSTestName.wellKnown,
                noSuchName: Bool = false) {
        self.succeeded = succeeded
        self.milliseconds = milliseconds
        self.addresses = addresses
        self.message = message
        self.name = name
        self.noSuchName = noSuchName
    }

    /// What a server's answer to a test says: its addresses, that the name doesn't exist (which, for a made-up name, is
    /// as it should be), an error, or no address where one was expected.
    public static func reading(_ answer: Data, name: String, milliseconds: Double, expectsName: Bool) -> DNSTestResult {
        guard let summary = DNSAnswerSummary(answer) else {
            return DNSTestResult(succeeded: false, message: "The server’s answer isn’t a DNS message.", name: name)
        }
        switch summary.rawCode {
        case 0:
            let addresses = summary.addresses.map(\.address)
            return DNSTestResult(succeeded: !addresses.isEmpty || !expectsName, milliseconds: milliseconds, addresses: addresses,
                                 message: addresses.isEmpty ? "The server answered, but gave no address for \(name)." : "The server answered.",
                                 name: name)
        case 3:
            return DNSTestResult(succeeded: !expectsName, milliseconds: milliseconds, message: "The server says \(name) doesn’t exist.", name: name,
                                 noSuchName: true)
        default:
            return DNSTestResult(succeeded: false, milliseconds: milliseconds, message: DNSResponseCode.explanation(summary.rawCode), name: name)
        }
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
    private var answeredTime = 0.0
    private var answeredTimed = 0
    private var lastLookupAt: Date?
    /// The lookups each chosen server answered first, by index.
    private var winners: [Int] = []
    /// When each recent lookup ended, and whether it failed or fell back: for the last 5 minutes' figures.
    private var recent: [(date: Date, failed: Bool, fellBack: Bool, milliseconds: Double?)] = []
    private var running = false
    private var startedAt: Date?
    private var servers: [DNSServer] = []
    private var pool = ResolverPool(count: 0)
    private var networkServers: [String] = []
    /// The servers lookups went to unencrypted, by role and address.
    private var plain: [String: DNSStatusReport.PlainServer] = [:]

    public static let window: TimeInterval = 300
    /// How long a server lookups went to unencrypted is listed after its last.
    public static let plainKept: TimeInterval = 3_600
    /// How many of them are listed, at most.
    public static let plainLimit = 8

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

    /// The servers changed: their health starts over. They're kept without their passwords, as reports carry them.
    public func setServers(_ servers: [DNSServer]) {
        let servers = servers.map(\.withholdingPassword)
        lock.withLock {
            guard servers != self.servers else { return }
            self.servers = servers
            pool = ResolverPool(count: servers.count)
            winners = Array(repeating: 0, count: servers.count)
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

    /// A lookup was sent to one of the chosen servers: on the connection that was open, or on a new one, with what's
    /// known of it. The server is named, not numbered, so a note from a connection made before the servers changed is
    /// let go.
    public func sent(to server: DNSServer, reused: Bool, connection: DNSConnectionDetails?) {
        lock.withLock {
            guard let index = servers.firstIndex(of: server.withholdingPassword) else { return }
            pool.sent(index, reused: reused, connection: connection)
        }
    }

    /// One of the chosen servers' new connections is ready: what's known of it.
    public func connected(_ server: DNSServer, _ details: DNSConnectionDetails) {
        lock.withLock {
            guard let index = servers.firstIndex(of: server.withholdingPassword) else { return }
            pool.connected(index, details)
        }
    }

    /// A lookup to a server outside the chosen ones, unencrypted, was answered (nil `failure`) or wasn't. Each goes on a
    /// connection of its own.
    public func plainLookup(_ address: String, role: DNSStatusReport.PlainServer.Role, milliseconds: Double?, failure: String?,
                            connection: DNSConnectionDetails?) {
        lock.withLock {
            let now = clock()
            let key = "\(role.rawValue) \(address)"
            var server = plain[key] ?? DNSStatusReport.PlainServer(address: address, role: role, health: DNSServerHealth())
            server.health.sent(reused: false, connection: connection)
            if let failure {
                server.health.failed(failure, at: now)
            } else {
                server.health.succeeded(milliseconds: milliseconds ?? 0, at: now)
            }
            plain[key] = server
            // Servers not used for an hour are let go; so are the least lately used beyond a handful.
            let cutoff = now.addingTimeInterval(-Self.plainKept)
            plain = plain.filter { ($0.value.health.lastLookupAt ?? now) >= cutoff }
            if plain.count > Self.plainLimit {
                for stale in plain.values.sorted(by: { ($0.health.lastLookupAt ?? .distantPast) > ($1.health.lastLookupAt ?? .distantPast) })
                    .dropFirst(Self.plainLimit) {
                    plain[stale.id] = nil
                }
            }
        }
    }

    /// A lookup was answered (or not): it's logged and counted. `answeredBy` is the chosen server whose answer was taken,
    /// when one's was.
    public func record(_ entry: DNSLogEntry, fellBack didFallBack: Bool = false, answeredBy index: Int? = nil) {
        lock.withLock {
            lookups += 1
            if entry.outcome.isBlocked { blocked += 1 }
            if entry.outcome.isFailure { failed += 1 }
            if didFallBack { fellBack += 1 }
            if !entry.outcome.isBlocked, !entry.outcome.isFailure, let time = entry.milliseconds {
                answeredTime += time
                answeredTimed += 1
            }
            if let index, winners.indices.contains(index) { winners[index] += 1 }
            if log.count < capacity {
                log.append(entry)
            } else {
                log[logStart] = entry
                logStart = (logStart + 1) % capacity
            }
            let now = clock()
            lastLookupAt = now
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

    /// The lookups, newest first. With `viewer` (Settings ▸ Security hides other people's connections from them), only
    /// those of their own programs and macOS's (`OtherUsers`), before the query's limit is counted.
    public func entries(_ query: DNSLogQuery, hidingOthersFrom viewer: UInt32? = nil) -> [DNSLogEntry] {
        lock.withLock {
            let ordered = Array(log[logStart...]) + Array(log[..<logStart])
            return Array(ordered.reversed().lazy.filter { !OtherUsers.isHidden($0.userID, from: viewer) && query.includes($0) }
                .prefix(max(0, min(query.limit, capacity))))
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
            let cutoff = now.addingTimeInterval(-Self.plainKept)
            let plainServers = plain.values.filter { ($0.health.lastLookupAt ?? now) >= cutoff }
                .sorted { ($0.health.lastLookupAt ?? .distantPast, $1.id) > ($1.health.lastLookupAt ?? .distantPast, $0.id) }
            return DNSStatusReport(state: state, isRunning: running, startedAt: startedAt,
                                   servers: zip(servers, pool.health).map { DNSStatusReport.Server(server: $0, health: $1) },
                                   lookups: lookups, blocked: blocked, failed: failed, fellBack: fellBack, recentLookups: recent.count,
                                   recentFailures: recentFailures, averageMilliseconds: times.isEmpty ? nil : times.reduce(0, +) / Double(times.count),
                                   networkServers: networkServers, plainServers: plainServers,
                                   secondaryAnswers: winners.count > 1 ? winners[1] : 0, chosenAnswers: winners.reduce(0, +),
                                   answeredMilliseconds: answeredTimed == 0 ? nil : answeredTime / Double(answeredTimed),
                                   lastLookupAt: lastLookupAt)
        }
    }
}
