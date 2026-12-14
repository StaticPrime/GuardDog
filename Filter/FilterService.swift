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
    private let backups: BackupStore
    private let subscriptionsLog = Logger(subsystem: "com.pugglesoft.GuardDog.Filter", category: "Subscriptions")
    /// Subscriptions are downloaded and read here, and the blocklists filed, away from the connections' queue.
    private let workQueue = DispatchQueue(label: "com.pugglesoft.GuardDog.Filter.subscriptions", qos: .utility)
    private lazy var downloads: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 300
        configuration.httpAdditionalHeaders = ["User-Agent": "GuardDog"]
        return URLSession(configuration: configuration, delegate: HTTPSOnly(), delegateQueue: nil)
    }()
    private var networks: NetworkWatcher?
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
    /// The resolver's lookups, whose answers to the queries they sent are read for names.
    private var lookups: [UUID: ResolverLookup] = [:]
    /// The connections let through (or waiting for an answer) that are still open: looked at again whenever the rules
    /// change, and cut off when they now deny them.
    private var letThrough: [UUID: OpenFlow] = [:]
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
    private var unsavedUse: [String: BlocklistEntryUse]?
    private var unsavedListUse: [BlocklistUse]?
    private var lastRulesSave = Date.distantPast
    /// Subscriptions being downloaded now.
    private var downloading: Set<UUID> = []
    private var filing = false
    private var lastBackupCheck = Date.distantPast
    /// GuardDog is being uninstalled and its data was deleted: nothing is written again, though macOS may keep the
    /// filter running until the Mac restarts.
    private var isErased = false

    private struct OpenFlow {
        let flow: NEFilterSocketFlow
        let facts: FlowFacts
        /// The rules' `rulingGeneration` it was last decided by.
        var generation: Int
    }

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
        core = FilterCore(rules: contents.rules, settings: contents.settings, library: contents.library, ended: contents.ended,
                          entryUse: contents.entryUse, listUse: contents.listUse, environment: environment)
        backups = BackupStore(directory: store.backupsDirectory)
        core.exemptProcessID = ProcessInfo.processInfo.processIdentifier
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
        let started = lock.withLock { () -> Bool in
            guard flushTimer == nil else { return false }
            let timer = DispatchSource.makeTimerSource(queue: flushQueue)
            timer.schedule(deadline: .now() + 0.5, repeating: 0.5, leeway: .milliseconds(100))
            timer.setEventHandler { [weak self] in self?.flush(timer: true) }
            timer.resume()
            flushTimer = timer
            return true
        }
        guard started else { return }
        loadSubscriptions()
        let watcher = NetworkWatcher { [weak self] sighting in
            self?.core.noteNetwork(sighting)
            self?.decisionsChanged()
        }
        lock.withLock { networks = watcher }
        watcher.start()
    }

    // MARK: Subscriptions

    /// Reads the subscriptions' downloads kept from before, and the files of the lists kept on this Mac, and files their
    /// entries.
    private func loadSubscriptions() {
        workQueue.async { [self] in
            let library = core.currentLibrary
            var targets: [SubscriptionTarget] = []
            for list in library.blocklists {
                guard let subscription = list.subscription else {
                    guard let data = store.subscriptionData(list.id) else {
                        subscriptionsLog.error("\(list.name, privacy: .public)’s file is missing")
                        continue
                    }
                    do {
                        try core.blocklistFileLoaded(list.id, file: data)
                    } catch {
                        subscriptionsLog.error("\(list.name, privacy: .public)’s file couldn’t be read again: \(error.localizedDescription, privacy: .public)")
                    }
                    continue
                }
                targets.append(SubscriptionTarget(id: list.id, name: list.name, url: subscription.url, format: list.format))
            }
            for group in library.groups where group.isRemote {
                guard let subscription = group.subscription else { continue }
                targets.append(SubscriptionTarget(id: group.id, name: group.name, url: subscription.url, format: nil))
            }
            for target in targets {
                guard let data = store.subscriptionData(target.id) else { continue }
                do {
                    core.subscriptionLoaded(target.id, content: try SubscriptionContent.read(data, for: target))
                } catch {
                    subscriptionsLog.error("\(target.name, privacy: .public) couldn’t be read again: \(error.localizedDescription, privacy: .public)")
                }
            }
            core.rebuildBlocklistIndex()
            subscriptionsLog.info("Read \(targets.count) subscriptions")
            decisionsChanged()
        }
    }

    /// Downloads the subscriptions that are due, one request each, and reads them on the work queue.
    private func downloadDue() {
        let due = core.dueSubscriptions()
        let wanted: [SubscriptionTarget] = lock.withLock {
            let fresh = due.filter { !downloading.contains($0.id) }
            downloading.formUnion(fresh.map(\.id))
            return fresh
        }
        for target in wanted {
            subscriptionsLog.info("Downloading \(target.name, privacy: .public)")
            downloads.dataTask(with: URLRequest(url: target.url, cachePolicy: .reloadIgnoringLocalCacheData)) { [weak self] data, response, error in
                guard let service = self else { return }
                service.workQueue.async { service.downloaded(target, data: data, response: response, error: error) }
            }.resume()
        }
    }

    private func downloaded(_ target: SubscriptionTarget, data: Data?, response: URLResponse?, error: Error?) {
        defer {
            lock.withLock { _ = downloading.remove(target.id) }
            decisionsChanged()
        }
        let now = Date()
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let failure: String? = if let error {
            error.localizedDescription
        } else if status != 200 {
            "The server answered \(status) (\(HTTPURLResponse.localizedString(forStatusCode: status)))."
        } else if (data?.count ?? 0) > Blocklist.sizeLimit {
            "The list is larger than GuardDog reads (64 MB)."
        } else {
            nil
        }
        if let failure {
            subscriptionsLog.error("\(target.name, privacy: .public) couldn’t be downloaded: \(failure, privacy: .public)")
            core.subscriptionFailed(target.id, reason: failure, at: now)
            return
        }
        do {
            let data = data ?? Data()
            let content = try SubscriptionContent.read(data, for: target)
            if !lock.withLock({ isErased }) { try? store.saveSubscription(target.id, data: data) }
            core.subscriptionUpdated(target.id, content: content, at: now)
            core.rebuildBlocklistIndex()
        } catch {
            subscriptionsLog.error("\(target.name, privacy: .public) couldn’t be read: \(error.localizedDescription, privacy: .public)")
            core.subscriptionFailed(target.id, reason: error.localizedDescription, at: now)
        }
    }

    /// Update Now: these subscriptions (empty: all) are downloaded at once.
    func updateNow(_ ids: [UUID]) {
        core.requestUpdate(ids)
        flushQueue.async { self.downloadDue() }
    }

    /// Files the blocklists' entries again when they changed, without holding the connections up.
    private func fileBlocklistsIfNeeded() {
        guard core.needsBlocklistIndex else { return }
        let start = lock.withLock { () -> Bool in
            guard !filing else { return false }
            filing = true
            return true
        }
        guard start else { return }
        workQueue.async { [self] in
            core.rebuildBlocklistIndex()
            lock.withLock { filing = false }
            decisionsChanged()
        }
    }

    // MARK: Backups

    /// Everything to back up, as the app saves it.
    func backup() -> FilterBackup {
        core.backup(appVersion: Self.versionText)
    }

    func automaticBackups() -> [BackupInfo] { backups.list() }

    /// Puts a backup in place, when an administrator allowed it.
    func restore(_ backup: FilterBackup, authorization: Data) -> FilterResponse {
        guard AdminCheck.verify(authorization) else { return .failure(BackupError.needsAdministrator.localizedDescription) }
        return put(backup)
    }

    /// Puts one of the filter's own backups in place, when an administrator allowed it: asked before the file is read.
    func restoreAutomatic(_ name: String, authorization: Data) -> FilterResponse {
        guard AdminCheck.verify(authorization) else { return .failure(BackupError.needsAdministrator.localizedDescription) }
        do {
            return put(try backups.read(name))
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    /// Puts a backup an administrator allowed in place, keeping what was there first.
    private func put(_ backup: FilterBackup) -> FilterResponse {
        if !lock.withLock({ isErased }) {
            do {
                try backups.writeBeforeRestore(self.backup())
            } catch {
                rulesLog.error("What was in place before the restore couldn’t be kept: \(error.localizedDescription, privacy: .public)")
            }
        }
        core.restore(backup)
        rulesLog.info("A backup from \(backup.created, privacy: .public) was restored")
        decisionsChanged()
        return .ok
    }

    /// Once a day, a backup of its own; the last seven are kept.
    private func backUpIfDue() {
        let now = Date()
        guard !lock.withLock({ isErased }), !backups.hasBackup(on: now) else { return }
        do {
            try backups.write(backup(), now: now)
            rulesLog.info("Backed up the rules")
        } catch {
            rulesLog.error("The daily backup couldn’t be written: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static var versionText: String {
        let info = Bundle.main.infoDictionary ?? [:]
        return "\(info["CFBundleShortVersionString"] as? String ?? "") (\(info["CFBundleVersion"] as? String ?? ""))"
    }

    /// Uninstalling with "delete rules and history": stops writing, then deletes the folder with the rules, settings,
    /// lists, backups and history. What's in memory still decides until the filter is removed.
    func erase() -> FilterResponse {
        lock.withLock {
            isErased = true
            unsavedRules = nil
            unsavedUse = nil
            unsavedListUse = nil
        }
        historyQueue.sync { history = nil }
        // Anything being written there now finishes first.
        workQueue.sync {}
        do {
            if FileManager.default.fileExists(atPath: store.directory.path) { try FileManager.default.removeItem(at: store.directory) }
            rulesLog.info("Deleted the rules, settings and history for uninstalling")
            return .ok
        } catch {
            rulesLog.error("The rules and history couldn’t be deleted: \(error.localizedDescription, privacy: .public)")
            return .failure("GuardDog’s rules and history couldn’t be deleted: \(error.localizedDescription)")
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
    /// their code signatures and kept. A process whose signature can't be read is known by where its program is
    /// (`SignerKind.unchecked`), and one the kernel can't place either is `ProcessIdentity.unknown`.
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
        // A process whose signature couldn't be read is still named, by where its program is; it isn't kept, so the next
        // connection tries its signature again.
        guard let resolved else { return CodeIdentityResolver.unchecked(auditToken: token) }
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
        let generation = core.rulingGeneration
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
                if allowed.reason != .exempt { keepOpen(facts, flow, generation) }
            case let .deny(denied):
                held.removeValue(forKey: facts.id)
                heldFromData.remove(facts.id)
                verdict = denied
                connectionsDenied += 1
            case let .pause(_, isNew):
                verdict = .waiting
                newAlert = isNew
                keepOpen(facts, flow, generation)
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
                lookups.removeValue(forKey: id)
                peeking.removeValue(forKey: id)
                letThrough.removeValue(forKey: id)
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

    /// Keeps hold of a connection let through, or waiting, while it's open. Behind `lock`.
    private func keepOpen(_ facts: FlowFacts, _ flow: NEFilterFlow, _ generation: Int) {
        guard let socket = flow as? NEFilterSocketFlow else { return }
        if letThrough.count >= Self.openKept, let oldest = letThrough.values.min(by: { $0.facts.started < $1.facts.started }) {
            letThrough.removeValue(forKey: oldest.facts.id)
        }
        letThrough[facts.id] = OpenFlow(flow: socket, facts: facts, generation: generation)
    }

    /// Cuts off the open connections the rules now deny, once what decides connections has changed since they were
    /// decided: a rule that denies them, an Allow rule that ended or was turned off, a blocklist, a profile, or the filter
    /// coming back on. macOS drops each at once, both ways, and the app sees its connection fail. Only on `flushQueue`.
    private func cutOffDenied() {
        let current = core.rulingGeneration
        let open = lock.withLock { letThrough.values.filter { $0.generation != current && held[$0.facts.id] == nil } }
        guard !open.isEmpty, let provider else { return }
        let denied = core.reconsider(open.map(\.facts))
        let cut = open.compactMap { flow in denied[flow.facts.id].map { (flow, $0) } }
        for (flow, _) in cut { provider.update(flow.flow, using: .drop(), for: .any) }
        lock.withLock {
            for flow in open {
                if denied[flow.facts.id] != nil {
                    letThrough.removeValue(forKey: flow.facts.id)
                } else {
                    letThrough[flow.facts.id]?.generation = current
                }
            }
        }
        guard !cut.isEmpty else { return }
        apply(cut.map { FlowResolution(flowID: $0.0.facts.id, verdict: $0.1, resume: false) })
        log.info("Cut off \(cut.count) open connection(s) the rules now deny")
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
            // Each client's user as macOS says, not as its hello does.
            let candidates = clients.values.filter { console == nil || $0.userID == console }.compactMap(\.greeting)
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
                if resolution.verdict.action == .denied { letThrough.removeValue(forKey: resolution.flowID) }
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

    /// Notes one of the resolver's lookups (`isStream`: over TCP), so its queries and their answers are read.
    func watchLookup(_ id: UUID, isStream: Bool) {
        lock.withLock { lookups[id] = ResolverLookup(isStream: isStream) }
    }

    /// The resolver sent bytes on a lookup, `offset` bytes in: nil if it isn't one being read; else whether its bytes
    /// are still worth reading.
    func lookupSent(_ id: UUID, _ data: Data, at offset: Int) -> Bool? {
        lock.withLock {
            guard lookups[id] != nil else { return nil }
            lookups[id]?.sent(data, at: offset)
            return keepReading(id)
        }
    }

    /// The resolver received bytes on a lookup, `offset` bytes in: the names its answers to the queries it sent give
    /// are learned. Nil if it isn't one being read; else whether its bytes are still worth reading.
    func lookupReceived(_ id: UUID, _ data: Data, at offset: Int) -> Bool? {
        let read = lock.withLock { () -> (answers: [DNSMessage], keepReading: Bool)? in
            guard lookups[id] != nil else { return nil }
            let answers = lookups[id]?.received(data, at: offset) ?? []
            return (answers, keepReading(id))
        }
        guard let read else { return nil }
        let now = Date()
        for answer in read.answers { names.learn(answer, at: now) }
        return read.keepReading
    }

    /// Whether a lookup can still be read; one that can't is let go of. Called with the lock held.
    private func keepReading(_ id: UUID) -> Bool {
        guard lookups[id]?.isReadable == false else { return true }
        lookups.removeValue(forKey: id)
        return false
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
                            isSandboxed: ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil,
                            dns: DNSProxy.shared.activity.report().state)
    }

    /// The connections open now and those closed lately, newest last. With a `viewer`, other people's are left out.
    func snapshot(for viewer: uid_t? = nil) -> [FlowRecord] {
        let records: [FlowRecord] = lock.withLock { Array(closedLately.suffix(Self.closedKept)) + open.values.sorted { $0.facts.started < $1.facts.started } }
        guard let viewer else { return records }
        return records.filter { !OtherUsers.isHidden($0.facts.userID, from: viewer) }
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

    func history(_ query: HistoryQuery, for viewer: uid_t? = nil) -> FilterResponse {
        askHistory { .history(try $0.hosts(query, hidingOthersFrom: viewer)) }
    }

    /// Steps under a minute come from the last 15 minutes kept second by second; longer ones from the history.
    func chart(_ query: ChartQuery) -> FilterResponse {
        if query.step < 60 { return .chart(lock.withLock { recorder.recentChart(query) }) }
        return askHistory { .chart(try $0.chart(query)) }
    }

    func log(_ query: LogQuery, for viewer: uid_t? = nil) -> FilterResponse {
        askHistory { .log(try $0.log(query, hidingOthersFrom: viewer)) }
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

    // MARK: At a glance

    /// The latest summary for each viewer (-1 for everyone): widgets ask every few seconds, and the history needn't be
    /// read that often. Only used under `lock`.
    private var summaries: [Int64: ActivitySummary] = [:]
    /// The DNS proxy's lookups, and those it blocked, over the last day: it counts only since the filter started, so
    /// its totals are noted once a minute (and whenever a widget asks). Only used under `lock`.
    private var dnsLookups = RollingTally()
    private var dnsBlocked = RollingTally()
    private static let summaryKept: TimeInterval = 3

    /// GuardDog's figures at a glance, for its widgets: the day's figures, the last hour and the rate now, kept a few
    /// seconds; the filter's switch, mode and profile always as they are. With a `viewer`, other people's connections
    /// are left out.
    func summary(for viewer: uid_t? = nil) -> FilterResponse {
        let now = Date()
        let key = viewer.map(Int64.init) ?? -1
        let settings = core.currentSettings, library = core.currentLibrary
        if var kept = lock.withLock({ summaries[key] }), now.timeIntervalSince(kept.madeAt) < Self.summaryKept, kept.madeAt <= now {
            kept.describe(settings, library: library)
            return .summary(kept)
        }
        let read: Result<HistoryGlance, Error>? = historyQueue.sync {
            writeHistory()
            guard let history else { return nil }
            return Result { try history.glance(at: now, hidingOthersFrom: viewer) }
        }
        let glance: HistoryGlance
        switch read {
        case nil: return .failure("GuardDog’s history couldn’t be opened.")
        case let .failure(error)?: return .failure(error.localizedDescription)
        case let .success(found)?: glance = found
        }
        let report = DNSProxy.shared.activity.report()
        let summary = lock.withLock { () -> ActivitySummary in
            noteDNSLocked(report, at: now)
            // The rate over the last ten whole seconds; with a viewer, only for the hosts their connections reach.
            let end = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))
            var visible: Set<HostKey>?
            if let viewer {
                visible = Set((closedLately.suffix(Self.closedKept) + open.values)
                    .filter { !OtherUsers.isHidden($0.facts.userID, from: viewer) }.map { HostKey($0.facts) })
            }
            let counts = recorder.recentCounts(from: end.addingTimeInterval(-10), to: end) { visible?.contains($0) ?? true }
            let dns = report.isRunning ? (lookups: dnsLookups.count(at: now), blocked: dnsBlocked.count(at: now)) : nil
            let summary = ActivitySummary(glance: glance, sendRate: Double(counts.sent) / 10, receiveRate: Double(counts.received) / 10,
                                          dns: dns, settings: settings, library: library)
            summaries[key] = summary
            return summary
        }
        return .summary(summary)
    }

    /// Notes the DNS proxy's totals, for the day's figures.
    private func noteDNSLocked(_ report: DNSStatusReport, at date: Date) {
        dnsLookups.note(total: report.lookups, at: date)
        dnsBlocked.note(total: report.blocked, at: date)
    }

    // MARK: Every half second

    /// Lets time pass for the decisions (every second), acts on what they decided, writes down what changed, and sends
    /// what happened since the last batch to every subscribed client, with the status every five seconds.
    private func flush(timer: Bool) {
        if timer {
            ticks += 1
            if ticks % 2 == 0 { core.tick() }
            if ticks % 4 == 0 { historyQueue.async { self.writeHistory() } }
            // The DNS proxy's totals, once a minute, for the widgets' day of lookups.
            if ticks % 120 == 0 {
                let report = DNSProxy.shared.activity.report()
                lock.withLock { noteDNSLocked(report, at: Date()) }
            }
            // Subscriptions: a minute after starting (the network comes up), then every half minute.
            if ticks >= 120, ticks % 60 == 0 { downloadDue() }
            // The daily backup: checked five minutes after starting, then every ten.
            if ticks == 600 || ticks % 1_200 == 0 { workQueue.async { self.backUpIfDue() } }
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
        cutOffDenied()
        let changes = core.takeChanges()
        let erased = lock.withLock { isErased }
        if !erased, let settings = changes.settings {
            do { try store.save(settings: settings) } catch { rulesLog.error("The settings couldn’t be saved: \(error.localizedDescription, privacy: .public)") }
        }
        if !erased, let library = changes.library {
            do { try store.save(library: library) } catch { rulesLog.error("The library couldn’t be saved: \(error.localizedDescription, privacy: .public)") }
            let kept = Set(library.blocklists.map(\.id) + library.groups.filter(\.isRemote).map(\.id))
            workQueue.async { self.store.removeSubscriptions(except: kept) }
        }
        if !erased, let files = changes.listFiles {
            // The files of the lists kept on this Mac, after the library (on the same queue, so a list deleted since
            // isn't written back).
            workQueue.async {
                let kept = Set(self.core.currentLibrary.blocklists.filter(\.isLocal).map(\.id))
                for (id, data) in files where kept.contains(id) {
                    do {
                        try self.store.saveSubscription(id, data: data)
                    } catch {
                        self.subscriptionsLog.error("A blocklist’s file couldn’t be saved: \(error.localizedDescription, privacy: .public)")
                    }
                }
            }
        }
        if !erased, changes.library != nil {
            // A list added or changed is downloaded at once (once the filter has been up a moment).
            if ticks >= 20 { downloadDue() }
        }
        if !erased {
            if let ended = changes.ended { try? store.save(ended: ended) }
            if let rules = changes.rules { lock.withLock { unsavedRules = rules } }
            if let use = changes.entryUse { lock.withLock { unsavedUse = use } }
            if let use = changes.listUse { lock.withLock { unsavedListUse = use } }
            saveRules(force: false)
            fileBlocklistsIfNeeded()
        }

        let (events, receivers): ([FilterEvent], [FilterClientSession]) = lock.withLock {
            var events = pendingEvents + pendingTraffic.values.sorted { $0.at < $1.at }.map(FilterEvent.traffic) + coreEvents
            pendingEvents = []
            pendingTraffic = [:]
            if Date().timeIntervalSince(lastStatusSent) >= 5 {
                lastStatusSent = Date()
                events.append(.status(statusLocked()))
            }
            // DNS servers' passwords never leave the filter.
            events = events.map(\.withholdingDNSPasswords)
            return (events, clients.values.filter(\.isSubscribed))
        }
        guard !events.isEmpty, !receivers.isEmpty else { return }
        // Sounds and notifications go to one listener each (see `CueRouting`); everything else to everyone.
        let cues = events.compactMap { event -> ConnectionCue? in if case let .cue(cue) = event { cue } else { nil } }
        let shared = cues.isEmpty ? events : events.filter { if case .cue = $0 { false } else { true } }
        let hides = core.currentSettings.security.hidesOtherUsers
        guard hides || !cues.isEmpty else {
            let data = XPCCodec.encode(events)
            for client in receivers { client.deliver(data) }
            return
        }
        // Settings ▸ Security hides other people's connections: each person gets the events about their own, and only
        // their own alerts among those waiting.
        let users: [UUID: uid_t] = !hides ? [:] : lock.withLock {
            var users: [UUID: uid_t] = [:]
            for record in closedLately.suffix(Self.closedKept) + open.values { users[record.facts.id] = record.facts.userID }
            return users
        }
        let console = lock.withLock { consoleUser }
        let listeners = Set(receivers.compactMap { client in client.greeting.map { CueRouting.Listener(role: $0.role, userID: client.userID) } })
        var sent: [String: Data] = [:]
        for client in receivers {
            let listener = client.greeting.map { CueRouting.Listener(role: $0.role, userID: client.userID) }
            let mine = listener.map { listener in
                cues.filter { CueRouting.isFor($0, listener: listener, among: listeners, console: console) }
            } ?? []
            let key = "\(client.userID)/\(mine.isEmpty ? "-" : listener?.role.rawValue ?? "-")"
            let data = sent[key] ?? XPCCodec.encode((hides ? OtherUsers.visible(shared, to: client.userID) { users[$0] } : shared)
                + mine.map(FilterEvent.cue))
            sent[key] = data
            client.deliver(data)
        }
    }

    private func saveRules(force: Bool) {
        let (rules, use, listUse): ([Rule]?, [String: BlocklistEntryUse]?, [BlocklistUse]?) = lock.withLock {
            guard unsavedRules != nil || unsavedUse != nil || unsavedListUse != nil,
                  force || Date().timeIntervalSince(lastRulesSave) >= Self.rulesSaveInterval else { return (nil, nil, nil) }
            defer {
                unsavedRules = nil
                unsavedUse = nil
                unsavedListUse = nil
                lastRulesSave = Date()
            }
            return (unsavedRules, unsavedUse, unsavedListUse)
        }
        if let rules {
            do { try store.save(rules: rules) } catch { rulesLog.error("The rules couldn’t be saved: \(error.localizedDescription, privacy: .public)") }
        }
        if let use { try? store.save(entryUse: use) }
        if let listUse { try? store.save(listUse: listUse) }
    }
}

/// Follows redirects only to https addresses: a subscription never falls back to an unencrypted download.
private final class HTTPSOnly: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(request.url?.scheme?.lowercased() == "https" ? request : nil)
    }
}
