import Foundation
import GuardDogKit
import os

/// What the filter knows and who it tells: the connections open now and those closed lately, the programs behind them,
/// and the clients (GuardDog's app) that want to hear what happens. What happens is sent in batches, twice a second, so a
/// busy Mac doesn't flood the app: a connection's traffic reports in one batch become one.
///
/// The filter's queue calls in for every connection; the XPC connections call in from theirs. Everything here is behind
/// one lock, held briefly.
final class FilterService: @unchecked Sendable {
    static let shared = FilterService()

    private let log = Logger(subsystem: "com.pugglesoft.GuardDog.Filter", category: "Filter")
    private let identities = IdentityCache()
    private let lock = NSLock()
    private let flushQueue = DispatchQueue(label: "com.pugglesoft.GuardDog.Filter.events")
    private var flushTimer: DispatchSourceTimer?

    /// How many closed connections a snapshot lists, at most.
    private static let closedKept = 2_000
    /// How many open connections are tracked, at most: one that never says it closed can't grow this forever.
    private static let openKept = 50_000

    // Behind `lock`:
    private var open: [UUID: FlowRecord] = [:]
    private var closedLately: [FlowRecord] = []
    private var pendingOpened: [FlowFacts] = []
    private var pendingTraffic: [UUID: FlowTraffic] = [:]
    private var pendingClosed: [FlowTraffic] = []
    private var clients: [ObjectIdentifier: FilterClientSession] = [:]
    private var connectionsSeen = 0
    private var identityHealth: IdentityHealth = .untested
    private var identityLookups = 0
    private var identityTime: TimeInterval = 0
    private var rate: ReportRate = .low
    private var lastStatusSent = Date.distantPast

    let startedAt = Date()

    private init() {}

    // MARK: The filter's side

    func filterStarted() {
        lock.withLock {
            guard flushTimer == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: flushQueue)
            timer.schedule(deadline: .now() + 0.5, repeating: 0.5, leeway: .milliseconds(100))
            timer.setEventHandler { [weak self] in self?.flush() }
            timer.resume()
            flushTimer = timer
        }
    }

    func filterStopped() {
        flush()
    }

    /// How often new connections report their traffic: about every second while someone watches, else every five.
    var reportRate: ReportRate { lock.withLock { rate } }

    /// The app a connection is for and the process that made it, from their audit tokens: from the cache, or read from
    /// their code signatures and kept. A process that can't be identified is `ProcessIdentity.unknown`.
    func identify(appToken: Data?, processToken: Data?) -> (app: ProcessIdentity, via: ProcessIdentity?, pid: Int32) {
        let app = appToken.flatMap(AuditToken.init).flatMap(resolve)
        let process = processToken.flatMap(AuditToken.init).flatMap(resolve)
        guard let app else {
            return (process?.identity ?? .unknown, nil, process?.pid ?? 0)
        }
        guard let process, process.identity.key != app.identity.key || process.identity.path != app.identity.path else {
            return (app.identity, nil, app.pid)
        }
        return (app.identity, process.identity, process.pid)
    }

    private func resolve(_ token: AuditToken) -> ResolvedProcess? {
        if let known = identities.lookup(token) { return known }
        let start = Date()
        let resolved = CodeIdentityResolver.resolve(auditToken: token)
        let took = Date().timeIntervalSince(start)
        let (health, report): (IdentityHealth?, (count: Int, average: Double)?) = lock.withLock {
            identityLookups += 1
            identityTime += took
            let before = identityHealth
            if resolved?.identity.path.isEmpty == false { identityHealth = .working }
            else if identityHealth != .working { identityHealth = .failing("The code signature of process \(token.pid) couldn’t be read.") }
            // Now and then, how long reading a signature takes.
            let report = identityLookups % 200 == 1 ? (identityLookups, identityTime / Double(identityLookups) * 1000) : nil
            return (before == identityHealth ? nil : identityHealth, report)
        }
        if let health { log.info("Identifying programs: \(String(describing: health), privacy: .public)") }
        if let report { log.info("Identified \(report.count) processes, \(report.average, format: .fixed(precision: 2)) ms each on average") }
        guard let resolved else { return nil }
        identities.store(resolved, for: token)
        return resolved
    }

    func opened(_ facts: FlowFacts) {
        lock.withLock {
            connectionsSeen += 1
            if open.count >= Self.openKept, let oldest = open.values.min(by: { $0.facts.started < $1.facts.started }) {
                open.removeValue(forKey: oldest.facts.id)
            }
            open[facts.id] = FlowRecord(facts: facts, traffic: FlowTraffic(id: facts.id, received: 0, sent: 0, at: facts.started), closed: nil)
            if !clients.isEmpty { pendingOpened.append(facts) }
        }
    }

    func traffic(id: UUID, received: UInt64, sent: UInt64, closed: Bool) {
        let now = Date()
        let traffic = FlowTraffic(id: id, received: received, sent: sent, at: now)
        lock.withLock {
            guard var record = open[id] else { return }
            record.traffic = traffic
            if closed {
                open.removeValue(forKey: id)
                record.closed = now
                closedLately.append(record)
                if closedLately.count > Self.closedKept + 200 { closedLately.removeFirst(closedLately.count - Self.closedKept) }
                if !clients.isEmpty {
                    pendingTraffic.removeValue(forKey: id)
                    pendingClosed.append(traffic)
                }
            } else {
                open[id] = record
                if !clients.isEmpty { pendingTraffic[id] = traffic }
            }
        }
    }

    // MARK: The clients' side

    func add(_ client: FilterClientSession) {
        lock.withLock { clients[ObjectIdentifier(client)] = client }
    }

    func remove(_ client: FilterClientSession) {
        lock.withLock {
            clients.removeValue(forKey: ObjectIdentifier(client))
            if !clients.values.contains(where: \.wantsLiveTraffic) { rate = .low }
        }
    }

    /// Traffic is reported every second while any client asks for it, else every five.
    func clientChangedRate() {
        lock.withLock { rate = clients.values.contains(where: \.wantsLiveTraffic) ? .medium : .low }
    }

    func status() -> FilterStatus {
        lock.withLock { statusLocked() }
    }

    private func statusLocked() -> FilterStatus {
        let info = Bundle.main.infoDictionary ?? [:]
        return FilterStatus(version: info["CFBundleShortVersionString"] as? String ?? "", build: info["CFBundleVersion"] as? String ?? "",
                            startedAt: startedAt, mode: .watching, connectionsSeen: connectionsSeen, connectionsOpen: open.count,
                            identity: identityHealth, isSandboxed: ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil)
    }

    /// The connections open now and those closed lately, newest last.
    func snapshot() -> [FlowRecord] {
        lock.withLock { closedLately.suffix(Self.closedKept) + open.values.sorted { $0.facts.started < $1.facts.started } }
    }

    /// Sends what happened since the last batch to every subscribed client, and the status every five seconds.
    private func flush() {
        let (events, receivers): ([FilterEvent], [FilterClientSession]) = lock.withLock {
            var events = pendingOpened.map(FilterEvent.opened) + pendingTraffic.values.sorted { $0.at < $1.at }.map(FilterEvent.traffic)
                + pendingClosed.map(FilterEvent.closed)
            pendingOpened = []
            pendingTraffic = [:]
            pendingClosed = []
            if Date().timeIntervalSince(lastStatusSent) >= 5 {
                lastStatusSent = Date()
                events.append(.status(statusLocked()))
            }
            return (events, clients.values.filter(\.isSubscribed))
        }
        guard !events.isEmpty, !receivers.isEmpty else { return }
        let data = XPCCodec.encode(events)
        for client in receivers { client.deliver(data) }
    }
}
