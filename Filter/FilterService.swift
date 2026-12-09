import Foundation
import GuardDogKit
import NetworkExtension
import os

/// What the filter knows and who it tells: the rules and the decisions (`FilterCore`), the connections open now and
/// those closed lately, the programs behind them, the connections held for an answer, the names DNS gave addresses, the
/// history, and the clients (GuardDog's app and its helper) that want to hear what happens. What happens is sent in
/// batches, twice a second, so a busy Mac doesn't flood the clients; a new alert goes out at once. The history is
/// written every two seconds, on a queue of its own.
///
/// The filter's queue calls in for every connection; the XPC connections call in from theirs; a timer ticks on its own
/// queue. Everything here is behind one lock, held briefly, and never held while the decisions' own lock is taken.
final class FilterService: @unchecked Sendable {
    static let shared = FilterService()

    private let log = Logger(subsystem: "com.pugglesoft.GuardDog.Filter", category: "Filter")
    private let rulesLog = Logger(subsystem: "com.pugglesoft.GuardDog.Filter", category: "Rules")
    private let identities = IdentityCache()
    private let lock = NSLock()
    private let flushQueue = DispatchQueue(label: "com.pugglesoft.GuardDog.Filter.events")
    private var flushTimer: DispatchSourceTimer?
    private let historyLog = Logger(subsystem: "com.pugglesoft.GuardDog.Filter", category: "History")
    private let historyQueue = DispatchQueue(label: "com.pugglesoft.GuardDog.Filter.history")
    /// Only used on `historyQueue`; nil when the history couldn't be opened.
    private var history: HistoryStore?
    private var lastPrune = Date.distantPast

    /// The names DNS answers gave addresses, seen in macOS's resolver's lookups.
    let names = NameCache()

    let environment = SystemEnvironment()
    let core: FilterCore
    private let store: RuleStore

    /// How many closed connections a snapshot lists, at most.
    private static let closedKept = 2_000
    /// How many open connections are tracked, at most: one that never says it closed can't grow this forever.
    private static let openKept = 50_000
    /// Rules are written to disk at most this often (their use changes with every connection); settings at once.
    private static let rulesSaveInterval: TimeInterval = 10

    /// The provider that holds the connections waiting for an answer, to resume them.
    weak var provider: NEFilterDataProvider?

    // Behind `lock`:
    private var open: [UUID: FlowRecord] = [:]
    private var closedLately: [FlowRecord] = []
    private var held: [UUID: NEFilterFlow] = [:]
    /// Held connections that were paused from a data callback, which are resumed with a data verdict.
    private var heldFromData: Set<UUID> = []
    /// Connections waiting for their first bytes, to be named by them before they're decided.
    private var peeking: [UUID: FlowFacts] = [:]
    /// The resolver's lookups, whose answers are read for names.
    private var lookups: Set<UUID> = []
    private var recorder = HistoryRecorder()
    private var pendingEvents: [FilterEvent] = []
    private var pendingTraffic: [UUID: FlowTraffic] = [:]
    private var clients: [ObjectIdentifier: FilterClientSession] = [:]
    private var connectionsSeen = 0
    private var connectionsDenied = 0
    private var identityHealth: IdentityHealth = .untested
    private var identityLookups = 0
    private var identityTime: TimeInterval = 0
    private var rate: ReportRate = .low
    private var lastStatusSent = Date.distantPast
    private var ticks = 0
    private var consoleUser: UInt32?
    private var unsavedRules: [Rule]?
    private var lastRulesSave = Date.distantPast

    let startedAt = Date()

    private init() {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: "/Library/Application Support", isDirectory: true)
        store = RuleStore(directory: folder.appendingPathComponent("GuardDog", isDirectory: true))
        var contents = store.load()
        for problem in contents.problems { rulesLog.error("\(problem, privacy: .public)") }
        if contents.isNew {
            // The first run: GuardDog's own rules.
            contents.rules = FactoryRules.all(teamID: CodeIdentityResolver.ownTeamID)
            try? store.save(rules: contents.rules)
        }
        core = FilterCore(rules: contents.rules, settings: contents.settings, environment: environment)
        consoleUser = environment.consoleUser()
        rulesLog.info("\(contents.rules.count) rules, mode \(contents.settings.mode.rawValue, privacy: .public), kept in \(self.store.directory.path, privacy: .public)")
        if !PublicSuffixList.load(from: .main) { rulesLog.info("No Public Suffix List: domains come from the built-in list") }
        let file = store.directory.appendingPathComponent("history.sqlite")
        historyQueue.sync {
            do {
                history = try HistoryStore(file: file)
            } catch {
                historyLog.error("The history couldn’t be opened: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    // MARK: The filter's side

    func filterStarted() {
        lock.withLock {
            guard flushTimer == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: flushQueue)
            timer.schedule(deadline: .now() + 0.5, repeating: 0.5, leeway: .milliseconds(100))
            timer.setEventHandler { [weak self] in self?.flush(timer: true) }
            timer.resume()
            flushTimer = timer
        }
    }

    /// The filter is stopping: what's held is let go by the fallback, and the rules are written down.
    func filterStopped() {
        core.releaseAll()
        flushQueue.sync { flush(timer: false) }
        saveRules(force: true)
        historyQueue.sync { writeHistory() }
    }

    /// How often new connections report their traffic: about every second while someone watches, else every five.
    var reportRate: ReportRate { lock.withLock { rate } }

    /// The app a connection is for and the process that made it, from their audit tokens: from the cache, or read from
    /// their code signatures and kept. A process that can't be identified is `ProcessIdentity.unknown`.
    func identify(appToken: Data?, processToken: Data?) -> Identified {
        let appAudit = appToken.flatMap(AuditToken.init)
        let processAudit = processToken.flatMap(AuditToken.init)
        let app = appAudit.flatMap(resolve)
        let process = processAudit.flatMap(resolve)
        let instance = appAudit.map { ProcessInstance(pid: $0.pid, pidVersion: $0.pidVersion) }
        let user = (processAudit ?? appAudit)?.effectiveUserID
        guard let app else {
            return Identified(app: process?.identity ?? .unknown, via: nil, pid: process?.pid ?? 0, instance: instance, userID: user)
        }
        guard let process, process.identity.key != app.identity.key || process.identity.path != app.identity.path else {
            return Identified(app: app.identity, via: nil, pid: app.pid, instance: instance, userID: user)
        }
        return Identified(app: app.identity, via: process.identity, pid: process.pid, instance: instance, userID: user)
    }

    struct Identified {
        var app: ProcessIdentity
        var via: ProcessIdentity?
        var pid: Int32
        var instance: ProcessInstance?
        var userID: UInt32?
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

    /// Decides a new connection, and keeps it: held (with `flow`, to resume it), open, or closed as it's denied. One a
    /// Hide rule covers is decided as usual, but kept out of the list, the clients' events and the history. `fromData`:
    /// it's decided from a data callback (once its first bytes named it), so if it's held it's resumed with a data verdict.
    func decide(_ facts: FlowFacts, flow: NEFilterFlow, fromData: Bool = false) -> CoreDecision {
        // Kept before deciding, so an answer that comes at once finds it.
        lock.withLock {
            held[facts.id] = flow
            if fromData { heldFromData.insert(facts.id) }
            peeking.removeValue(forKey: facts.id)
        }
        let hidden = core.hides(facts)
        let decision = core.decide(facts, presenter: presenter(for: facts))
        var newAlert = false
        lock.withLock {
            connectionsSeen += 1
            let verdict: FlowVerdict
            switch decision {
            case let .allow(allowed):
                held.removeValue(forKey: facts.id)
                heldFromData.remove(facts.id)
                verdict = allowed
            case let .deny(denied):
                held.removeValue(forKey: facts.id)
                heldFromData.remove(facts.id)
                verdict = denied
                connectionsDenied += 1
            case let .pause(_, isNew):
                verdict = .waiting
                newAlert = isNew
            }
            guard !hidden else { return }
            recorder.started(facts, verdict: verdict)
            let record = FlowRecord(facts: facts, traffic: FlowTraffic(id: facts.id, received: 0, sent: 0, at: facts.started),
                                    closed: verdict.action == .denied ? facts.started : nil, verdict: verdict)
            if record.closed == nil {
                if open.count >= Self.openKept, let oldest = open.values.min(by: { $0.facts.started < $1.facts.started }) {
                    open.removeValue(forKey: oldest.facts.id)
                }
                open[facts.id] = record
            } else {
                keepClosed(record)
            }
            if !clients.isEmpty { pendingEvents.append(.opened(facts, verdict)) }
        }
        if newAlert { flushQueue.async { self.flush(timer: false) } }
        return decision
    }

    func traffic(id: UUID, received: UInt64, sent: UInt64, closed: Bool) {
        let now = Date()
        let traffic = FlowTraffic(id: id, received: received, sent: sent, at: now)
        lock.withLock {
            recorder.traffic(id, received: received, sent: sent, at: now, closed: closed)
            if closed {
                lookups.remove(id)
                peeking.removeValue(forKey: id)
            }
            guard var record = open[id] else { return }
            record.traffic = traffic
            if closed {
                open.removeValue(forKey: id)
                record.closed = now
                keepClosed(record)
                if !clients.isEmpty {
                    pendingTraffic.removeValue(forKey: id)
                    pendingEvents.append(.closed(traffic))
                }
            } else {
                open[id] = record
                if !clients.isEmpty { pendingTraffic[id] = traffic }
            }
        }
    }

    private func keepClosed(_ record: FlowRecord) {
        closedLately.append(record)
        if closedLately.count > Self.closedKept + 200 { closedLately.removeFirst(closedLately.count - Self.closedKept) }
    }

    /// Who could show an alert for a connection: GuardDog Helper for the person at the Mac, else the app, else no one.
    /// A connection from another person's programs (someone logged in in the background) isn't asked about.
    private func presenter(for facts: FlowFacts) -> ClientRole? {
        lock.withLock {
            let console = consoleUser
            if let console, let user = facts.userID, user >= 500, user != console { return nil }
            let candidates = clients.values.compactMap(\.greeting).filter { console == nil || $0.userID == console }
            if candidates.contains(where: { $0.role == .helper }) { return .helper }
            if candidates.contains(where: { $0.role == .app }) { return .app }
            return nil
        }
    }

    // MARK: Answers and resolutions

    /// Resumes the connections the decisions let go of, and tells the clients.
    private func apply(_ resolutions: [FlowResolution]) {
        guard !resolutions.isEmpty else { return }
        let fast = reportRate == .medium
        var resumes: [(flow: NEFilterFlow, verdict: FlowVerdict, fromData: Bool)] = []
        let now = Date()
        lock.withLock {
            for resolution in resolutions {
                let fromData = heldFromData.remove(resolution.flowID) != nil
                if let flow = held.removeValue(forKey: resolution.flowID), resolution.resume {
                    resumes.append((flow, resolution.verdict, fromData))
                }
                recorder.decided(resolution.flowID, verdict: resolution.verdict, at: now)
                guard var record = open[resolution.flowID] else { continue }
                record.verdict = resolution.verdict
                if resolution.verdict.action == .denied {
                    open.removeValue(forKey: resolution.flowID)
                    record.closed = Date()
                    connectionsDenied += 1
                    keepClosed(record)
                } else {
                    open[resolution.flowID] = record
                }
                if !clients.isEmpty { pendingEvents.append(.verdict(resolution.flowID, resolution.verdict)) }
            }
        }
        guard let provider else { return }
        for resume in resumes {
            let allowed = resume.verdict.action == .allowed
            if resume.fromData {
                provider.resumeFlow(resume.flow, with: allowed ? Self.allowData(fast: fast) : NEFilterDataVerdict.drop())
            } else if allowed {
                let resumed = NEFilterNewFlowVerdict.allow()
                resumed.shouldReport = true
                resumed.statisticsReportFrequency = fast ? .medium : .low
                provider.resumeFlow(resume.flow, with: resumed)
            } else {
                provider.resumeFlow(resume.flow, with: NEFilterNewFlowVerdict.drop())
            }
        }
    }

    /// Lets the rest of a connection through once its data has been looked at, still reporting its traffic.
    static func allowData(fast: Bool) -> NEFilterDataVerdict {
        let verdict = NEFilterDataVerdict.allow()
        verdict.shouldReport = true
        verdict.statisticsReportFrequency = fast ? .medium : .low
        return verdict
    }

    // MARK: Names

    /// Keeps a connection to be named by its first bytes, and decided then.
    func peek(_ facts: FlowFacts) {
        lock.withLock { peeking[facts.id] = facts }
    }

    /// The connection waiting for its first bytes, if this one is.
    func peeking(_ id: UUID) -> FlowFacts? {
        lock.withLock { peeking[id] }
    }

    /// Notes one of the resolver's lookups, so its answers are read.
    func watchLookup(_ id: UUID) {
        lock.withLock { _ = lookups.insert(id) }
    }

    func isLookup(_ id: UUID) -> Bool {
        lock.withLock { lookups.contains(id) }
    }

    /// Something changed the decisions (an answer, a rule, a setting): act on it now rather than at the next tick.
    func decisionsChanged() {
        flushQueue.async { self.flush(timer: false) }
    }

    // MARK: The clients' side

    func add(_ client: FilterClientSession) {
        lock.withLock { clients[ObjectIdentifier(client)] = client }
        core.reroute { self.presenter(for: $0) }
        decisionsChanged()
    }

    func remove(_ client: FilterClientSession) {
        lock.withLock {
            clients.removeValue(forKey: ObjectIdentifier(client))
            if !clients.values.contains(where: \.wantsLiveTraffic) { rate = .low }
        }
        core.reroute { self.presenter(for: $0) }
        decisionsChanged()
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
                            startedAt: startedAt, connectionsSeen: connectionsSeen, connectionsOpen: open.count,
                            connectionsDenied: connectionsDenied, identity: identityHealth,
                            isSandboxed: ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil)
    }

    /// The connections open now and those closed lately, newest last.
    func snapshot() -> [FlowRecord] {
        lock.withLock { closedLately.suffix(Self.closedKept) + open.values.sorted { $0.facts.started < $1.facts.started } }
    }

    // MARK: History

    /// Writes what was recorded since the last time, on the history's queue (in order, as each batch is taken there);
    /// once a day, deletes what's older than the history keeps.
    private func writeHistory() {
        dispatchPrecondition(condition: .onQueue(historyQueue))
        let batch = lock.withLock { recorder.takeBatch(now: Date()) }
        guard let history else { return }
        do {
            try history.write(batch)
            if Date().timeIntervalSince(lastPrune) > 86_400 {
                lastPrune = Date()
                try history.prune(retention: core.currentSettings.historyRetention)
            }
        } catch {
            historyLog.error("The history couldn’t be written: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Answers a question about the history, with everything recorded until now written first.
    private func askHistory(_ body: (HistoryStore) throws -> FilterResponse) -> FilterResponse {
        historyQueue.sync {
            writeHistory()
            guard let history else { return .failure("GuardDog’s history couldn’t be opened.") }
            do { return try body(history) } catch { return .failure(error.localizedDescription) }
        }
    }

    func history(_ query: HistoryQuery) -> FilterResponse {
        askHistory { .history(try $0.hosts(query)) }
    }

    /// Steps under a minute come from the last 15 minutes kept second by second; longer ones from the history.
    func chart(_ query: ChartQuery) -> FilterResponse {
        if query.step < 60 { return .chart(lock.withLock { recorder.recentChart(query) }) }
        return askHistory { .chart(try $0.chart(query)) }
    }

    func log(_ query: LogQuery) -> FilterResponse {
        askHistory { .log(try $0.log(query)) }
    }

    /// Deletes some hosts' history, and lets go of their connections closed lately.
    func forgetHistory(_ scope: HistoryScope) -> FilterResponse {
        lock.withLock {
            recorder.forget(scope)
            closedLately.removeAll { scope.contains(HostKey($0.facts)) }
        }
        return askHistory {
            try $0.forget(scope)
            return .ok
        }
    }

    // MARK: Every half second

    /// Lets time pass for the decisions (every second), acts on what they decided, writes down what changed, and sends
    /// what happened since the last batch to every subscribed client, with the status every five seconds.
    private func flush(timer: Bool) {
        if timer {
            ticks += 1
            if ticks % 2 == 0 { core.tick() }
            if ticks % 4 == 0 { historyQueue.async { self.writeHistory() } }
            if ticks % 10 == 0 {
                let console = environment.consoleUser()
                let changed = lock.withLock { () -> Bool in
                    defer { consoleUser = console }
                    return consoleUser != console
                }
                if changed { core.reroute { self.presenter(for: $0) } }
            }
        }
        let (coreEvents, resolutions) = core.drain()
        apply(resolutions)
        let changes = core.takeChanges()
        if let settings = changes.settings {
            do { try store.save(settings: settings) } catch { rulesLog.error("The settings couldn’t be saved: \(error.localizedDescription, privacy: .public)") }
        }
        if let rules = changes.rules { lock.withLock { unsavedRules = rules } }
        saveRules(force: false)

        let (events, receivers): ([FilterEvent], [FilterClientSession]) = lock.withLock {
            var events = pendingEvents + pendingTraffic.values.sorted { $0.at < $1.at }.map(FilterEvent.traffic) + coreEvents
            pendingEvents = []
            pendingTraffic = [:]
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

    private func saveRules(force: Bool) {
        let rules: [Rule]? = lock.withLock {
            guard let unsaved = unsavedRules, force || Date().timeIntervalSince(lastRulesSave) >= Self.rulesSaveInterval else { return nil }
            unsavedRules = nil
            lastRulesSave = Date()
            return unsaved
        }
        guard let rules else { return }
        do { try store.save(rules: rules) } catch { rulesLog.error("The rules couldn’t be saved: \(error.localizedDescription, privacy: .public)") }
    }
}
