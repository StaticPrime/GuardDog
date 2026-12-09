import Foundation
import GuardDogKit
import os

/// A way to reach GuardDog's network filter: over XPC (`FilterConnection`), or, without a filter, the sample traffic
/// (`SampleFilterLink`). Events arrive on the main thread.
@MainActor
protocol FilterLink: AnyObject {
    /// What happened, batch by batch.
    var onEvents: (([FilterEvent]) -> Void)? { get set }
    /// The connection to the filter was lost (it stopped, or was replaced by a new version), with why.
    var onLost: ((String) -> Void)? { get set }
    /// Says hello, and returns the filter's status.
    func connect(role: ClientRole) async throws -> FilterStatus
    func send(_ request: FilterRequest) async throws -> FilterResponse
    func disconnect()
}

struct FilterLinkError: LocalizedError, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }

    static let notConnected = FilterLinkError("GuardDog isn’t connected to its network filter.")
    static let unexpected = FilterLinkError("GuardDog’s network filter answered something unexpected.")
}

/// The connection to the filter's XPC service. The filter must be signed by the team that signed this app, and macOS
/// checks it before anything is sent.
@MainActor
final class FilterConnection: FilterLink {
    var onEvents: (([FilterEvent]) -> Void)?
    var onLost: ((String) -> Void)?

    let machServiceName: String
    private var connection: NSXPCConnection?
    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.pugglesoft.GuardDog", category: "XPC")

    init(machServiceName: String) {
        self.machServiceName = machServiceName
    }

    /// The filter that came with this copy of GuardDog, or nil when it has none (a copy outside its app bundle).
    static func forThisApp() -> FilterConnection? {
        GuardDogBundles.machServiceName(inApp: Self.appBundleURL).map(FilterConnection.init)
    }

    /// GuardDog.app: this app, or the app the helper is inside of.
    static var appBundleURL: URL {
        var url = Bundle.main.bundleURL
        if Bundle.main.bundleIdentifier == GuardDogBundles.helperIdentifier {
            // …/GuardDog.app/Contents/Library/LoginItems/GuardDog Helper.app
            for _ in 0..<4 { url.deleteLastPathComponent() }
        }
        return url
    }

    func connect(role: ClientRole) async throws -> FilterStatus {
        disconnect()
        let connection = NSXPCConnection(machServiceName: machServiceName, options: .privileged)
        connection.remoteObjectInterface = FilterXPC.serviceInterface
        connection.exportedInterface = FilterXPC.clientInterface
        connection.exportedObject = EventReceiver { [weak self] events in
            Task { @MainActor in self?.onEvents?(events) }
        }
        if let team = CodeIdentityResolver.ownTeamID, GuardDogBundles.isTeamID(team) {
            connection.setCodeSigningRequirement(GuardDogBundles.filterRequirement(team: team))
        } else {
            throw FilterLinkError("This copy of GuardDog isn’t signed by a developer, so it can’t check that it’s talking to its own filter.")
        }
        let name = machServiceName
        connection.interruptionHandler = { @Sendable [weak self, log] in
            log.info("The connection to the filter was interrupted (\(name, privacy: .public))")
            Task { @MainActor in self?.lost("GuardDog’s network filter stopped.") }
        }
        connection.invalidationHandler = { @Sendable [weak self, log] in
            log.info("The connection to the filter ended (\(name, privacy: .public))")
            Task { @MainActor in self?.lost("GuardDog’s network filter couldn’t be reached.") }
        }
        connection.resume()
        self.connection = connection
        let info = Bundle.main.infoDictionary ?? [:]
        let version = "\(info["CFBundleShortVersionString"] as? String ?? "") (\(info["CFBundleVersion"] as? String ?? ""))"
        let hello = ClientHello(role: role, version: version, userID: getuid())
        let reply = try await exchange(timeout: FilterXPC.helloTimeout) { proxy, done in proxy.hello(XPCCodec.encode(hello), reply: done) }
        switch try XPCCodec.decode(FilterResponse.self, from: reply) {
        case let .status(status): return status
        case let .failure(message): throw FilterLinkError(message)
        default: throw FilterLinkError("GuardDog’s network filter answered something unexpected.")
        }
    }

    func send(_ request: FilterRequest) async throws -> FilterResponse {
        let data = XPCCodec.encode(request)
        let reply = try await exchange(timeout: 30) { proxy, done in proxy.call(data, reply: done) }
        return try XPCCodec.decode(FilterResponse.self, from: reply)
    }

    func disconnect() {
        guard let connection else { return }
        self.connection = nil
        connection.invalidationHandler = nil
        connection.interruptionHandler = nil
        connection.invalidate()
    }

    private func lost(_ reason: String) {
        guard connection != nil else { return }
        disconnect()
        onLost?(reason)
    }

    /// Sends one message and waits for the answer, giving up after `timeout` seconds or when the connection fails.
    private func exchange(timeout: TimeInterval,
                          _ send: @escaping (FilterServiceXPC, @escaping @Sendable (Data) -> Void) -> Void) async throws -> Data {
        guard let connection else { throw FilterLinkError("GuardDog isn’t connected to its network filter.") }
        return try await withCheckedThrowingContinuation { continuation in
            let once = Once(continuation)
            let proxy = connection.remoteObjectProxyWithErrorHandler { @Sendable error in
                once.resume(throwing: FilterLinkError("GuardDog’s network filter couldn’t be reached. \(error.localizedDescription)"))
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
                once.resume(throwing: FilterLinkError("GuardDog’s network filter didn’t answer."))
            }
            guard let service = proxy as? FilterServiceXPC else {
                once.resume(throwing: FilterLinkError("GuardDog’s network filter couldn’t be reached."))
                return
            }
            send(service) { data in once.resume(returning: data) }
        }
    }
}

/// Resumes a continuation once: with the answer, the connection's error or the timeout, whichever comes first. XPC
/// answers on its own queues.
nonisolated private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data, Error>?

    init(_ continuation: CheckedContinuation<Data, Error>) { self.continuation = continuation }

    func resume(returning data: Data) {
        lock.withLock { () -> CheckedContinuation<Data, Error>? in defer { continuation = nil }; return continuation }?.resume(returning: data)
    }

    func resume(throwing error: Error) {
        lock.withLock { () -> CheckedContinuation<Data, Error>? in defer { continuation = nil }; return continuation }?.resume(throwing: error)
    }
}

/// Receives the filter's batches of events, on XPC's queue.
nonisolated private final class EventReceiver: NSObject, FilterClientXPC, @unchecked Sendable {
    private let handler: @Sendable ([FilterEvent]) -> Void

    init(_ handler: @escaping @Sendable ([FilterEvent]) -> Void) { self.handler = handler }

    func deliver(_ events: Data) {
        guard let events = try? XPCCodec.decode([FilterEvent].self, from: events) else { return }
        handler(events)
    }
}

/// The sample traffic in place of the filter: for the self-tests, screenshots and trying GuardDog without installing
/// its filter (`-GDSampleData YES`). A batch arrives every second, as the filter would send one, and the sample's
/// connections are decided as the filter would decide them (`FilterCore`), with the sample's rules: the alerts are
/// shown by whoever `presenter` names.
@MainActor
final class SampleFilterLink: FilterLink {
    var onEvents: (([FilterEvent]) -> Void)?
    var onLost: ((String) -> Void)?

    let core: FilterCore
    /// Who shows the alerts: the app, as when GuardDog Helper isn't running; nil for no one (the fallback decides).
    var presenter: ClientRole?
    private var sample = SampleTraffic()
    private var records: [FlowRecord] = []
    /// Connections held or denied: their traffic isn't passed on (a held connection carries none; a denied one never
    /// opened).
    private var stopped: Set<UUID> = []
    private var timer: Timer?
    private let startedAt = Date()
    private var seen = 0
    private var denied = 0
    private var flushScheduled = false
    /// The history: a week of made-up traffic, then what the sample does, kept in memory.
    private let history: HistoryStore?
    private var recorder = HistoryRecorder()
    /// Connections a hide rule covers: decided, but not shown or kept.
    private var hidden: Set<UUID> = []

    /// The sample's own backups, as the filter would keep them.
    private var sampleBackups: [BackupInfo: FilterBackup] = [:]
    /// What the DNS proxy did, made up.
    private var dns: DNSActivity
    /// Until when locked changes go through, as the filter keeps it for each client.
    private var unlockedUntil: Date?
    /// Captures of the sample's traffic (Capture Traffic…), made up as the filter would send them.
    private var captures = SampleCaptures()
    /// The DNS proxy's day of lookups, and those it blocked, as the filter tallies them for the widgets: the hours before
    /// the sample started made up.
    private var dnsLookups = RollingTally.sample(perHour: 420, before: Date())
    private var dnsBlocked = RollingTally.sample(perHour: 26, before: Date())

    init(mode: FilterMode = .ask, presenter: ClientRole? = .app, hasChosenMode: Bool = true, rules: [Rule]? = nil) {
        self.presenter = presenter
        let user = getuid()
        let now = Date()
        core = FilterCore(rules: rules ?? SampleTraffic.rules(now: now) + SampleTraffic.organizedRules(now: now),
                          settings: FilterSettings(mode: mode, hasChosenMode: hasChosenMode, unknownNetwork: .ask, dns: SampleTraffic.dnsSettings),
                          library: SampleTraffic.library(now: now), ended: SampleTraffic.endedRules(now: now),
                          environment: FixedEnvironment(bootSession: "sample", sessions: [user: LoginSession(userID: user, sessionID: "sample")]))
        dns = DNSActivity()
        let store = try? HistoryStore(file: nil)
        if let store { try? SampleTraffic.seedHistory(store, now: now, days: 8) }
        history = store
        // The subscriptions, downloaded an hour ago.
        downloadDue(at: now.addingTimeInterval(-3_600))
        dns = SampleTraffic.dnsActivity(settings: core.currentSettings.dns, now: now) { [core] name, app in core.dnsBlock(name, app: app) }
        let backup = core.backup(appVersion: "1.0.0 (1)")
        for day in 1...3 {
            let date = now.addingTimeInterval(-Double(day) * 86_400)
            sampleBackups[BackupInfo(name: "GuardDog \(Self.day(date)).guarddogbackup", created: date, size: 48_000 + day * 120)] = backup
        }
    }

    private static func day(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    /// "Downloads" the subscriptions that are due from the sample, and files their entries.
    private func downloadDue(at now: Date = Date()) {
        for target in core.dueSubscriptions() {
            if let data = SampleTraffic.download(target.url), let content = try? SubscriptionContent.read(data, for: target) {
                core.subscriptionUpdated(target.id, content: content, at: now)
            } else {
                core.subscriptionFailed(target.id, reason: "A server with that name couldn’t be found.", at: now)
            }
        }
        if core.needsBlocklistIndex { core.rebuildBlocklistIndex() }
    }

    /// The Mac joining a network, as the filter would tell it.
    func joinNetwork(_ routerMAC: String?) {
        core.noteNetwork(routerMAC.map { NetworkSighting(routerMAC: $0) })
        flushSoon()
    }

    func connect(role: ClientRole) async throws -> FilterStatus {
        records = sample.start(now: Date()).compactMap(decide)
        _ = core.drain()
        writeHistory()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        return status
    }

    /// A connection the sample made, decided; nil when a hide rule covers it.
    private func decide(_ record: FlowRecord) -> FlowRecord? {
        var record = record
        seen += 1
        let decision = core.decide(record.facts, presenter: presenter)
        defer { if !hidden.contains(record.facts.id) { recorder.started(record.facts, verdict: record.verdict) } }
        if core.hides(record.facts) { hidden.insert(record.facts.id) }
        switch decision {
        case let .allow(verdict):
            record.verdict = verdict
        case let .deny(verdict):
            record.verdict = verdict
            record.closed = record.facts.started
            record.traffic = FlowTraffic(id: record.facts.id, received: 0, sent: 0, at: record.facts.started)
            stopped.insert(record.facts.id)
            denied += 1
        case .pause:
            record.verdict = .waiting
            record.closed = nil
            record.traffic = FlowTraffic(id: record.facts.id, received: 0, sent: 0, at: record.facts.started)
            stopped.insert(record.facts.id)
        }
        return hidden.contains(record.facts.id) ? nil : record
    }

    private var status: FilterStatus {
        FilterStatus(version: "1.0.0", build: "1", startedAt: startedAt, connectionsSeen: seen, connectionsOpen: 0, connectionsDenied: denied,
                     identity: .working, isSandboxed: true, dns: dns.report().state)
    }

    private func tick() {
        var events: [FilterEvent] = []
        for event in sample.tick(now: Date()) {
            switch event {
            case let .opened(facts, _):
                if let record = decide(FlowRecord(facts: facts, traffic: FlowTraffic(id: facts.id, received: 0, sent: 0, at: facts.started), closed: nil)) {
                    events.append(.opened(facts, record.verdict))
                }
            case let .traffic(traffic), let .closed(traffic):
                var closed = false
                if case .closed = event { closed = true }
                if closed { hidden.remove(traffic.id) }
                if !stopped.contains(traffic.id) {
                    recorder.traffic(traffic.id, received: traffic.received, sent: traffic.sent, at: traffic.at, closed: closed)
                    events.append(event)
                }
            default:
                events.append(event)
            }
        }
        core.tick()
        events += drained()
        writeHistory()
        events += captures.batches(for: events, person: getuid(), now: Date()).map(FilterEvent.capture)
        onEvents?(events)
    }

    private func writeHistory() {
        let batch = recorder.takeBatch(now: Date())
        if !batch.isEmpty { try? history?.write(batch) }
    }

    /// What the decisions did since the last time: held connections decided, and the rules, settings and alerts.
    private func drained() -> [FilterEvent] {
        let (coreEvents, resolutions) = core.drain()
        var events: [FilterEvent] = []
        for resolution in resolutions {
            if resolution.verdict.action == .allowed { stopped.remove(resolution.flowID) } else { denied += 1 }
            recorder.decided(resolution.flowID, verdict: resolution.verdict, at: Date())
            events.append(.verdict(resolution.flowID, resolution.verdict))
        }
        return events + coreEvents.map(\.withholdingDNSPasswords)
    }

    /// A change was made: what it did is sent at once, not with the next batch.
    private func flushSoon() {
        guard !flushScheduled else { return }
        flushScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.flushScheduled = false
                let events = self.drained()
                if !events.isEmpty { self.onEvents?(events) }
            }
        }
    }

    func send(_ request: FilterRequest) async throws -> FilterResponse {
        defer { flushSoon() }
        // As the filter does: DNS servers' passwords stay here, and a server sent back without one keeps it.
        let request = request.keepingDNSPasswords(from: core.currentSettings)
        // Settings ▸ Security's lock, as the filter applies it.
        let current = core.currentSettings
        let rules = Dictionary(core.currentRules.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let kinds = AdminLock.kinds(of: request, current: current, by: getuid()) { rules[$0] }
        if AdminLock.needsAdministrator(kinds, security: current.security) {
            guard let until = unlockedUntil, until > Date() else { return .locked(AdminLock.prompt(for: kinds, security: current.security)) }
            unlockedUntil = max(until, Date().addingTimeInterval(AdminLock.unlockedFor))
        }
        do {
            switch request {
            case .status: return .status(status)
            case .snapshot: return .snapshot(records)
            case .setReportRate, .subscribe: return .ok
            case .rules: return .rules(core.currentRules)
            case .settings: return .settings(core.currentSettings.withholdingDNSPasswords)
            case .alerts: return .alerts(core.currentAlerts)
            case let .addRules(rules): try core.addRules(rules)
            case let .updateRules(rules): try core.updateRules(rules)
            case let .deleteRules(ids): try core.deleteRules(ids)
            case let .setSettings(settings):
                let dnsBefore = core.currentSettings.dns
                core.setSettings(settings)
                if settings.dns.isOn != dnsBefore.isOn { dns.setRunning(settings.dns.isOn) }
                dns.setServers(settings.dns.servers)
            case .dnsStatus: return .dnsStatus(dns.report())
            case let .dnsLog(query): return .dnsLog(dns.entries(query))
            case let .testDNS(server):
                try await Task.sleep(for: .milliseconds(150))
                return .dnsTest(SampleTraffic.dnsTest(server))
            case let .testDNSName(server, name):
                try await Task.sleep(for: .milliseconds(150))
                return .dnsTest(SampleTraffic.dnsTest(server, name: name))
            case let .answer(answer): try core.answer(answer, userID: getuid())
            case let .passAlert(id): core.passAlert(id)
            case let .history(query):
                // As the filter's history has the traffic of a moment ago (it writes every two seconds).
                writeHistory()
                return .history(try store().hosts(query))
            case let .chart(query):
                writeHistory()
                if query.step < 60 { return .chart(recorder.recentChart(query)) }
                return .chart(try store().chart(query))
            case let .log(query):
                writeHistory()
                return .log(try store().log(query))
            case .summary:
                writeHistory()
                return .summary(try summary(at: Date()))
            case let .forgetHistory(scope): try store().forget(scope)
            case .library: return .library(core.currentLibrary)
            case let .saveProfile(profile): try core.saveProfile(profile)
            case let .deleteProfile(id): core.deleteProfile(id)
            case let .activateProfile(id): try core.activateProfile(id)
            case let .saveGroup(group): try core.saveGroup(group)
            case let .deleteGroup(id): try core.deleteGroup(id)
            case let .saveBlocklist(list): try core.saveBlocklist(list)
            case let .deleteBlocklist(id): core.deleteBlocklist(id)
            case let .updateSubscriptions(ids): core.requestUpdate(ids)
            case let .blocklistEntries(query): return .blocklistEntries(core.blocklistEntries(query))
            case let .setEntriesEnabled(entries, enabled): core.setEntries(entries, enabled: enabled)
            case let .saveNetwork(network): try core.saveNetwork(network)
            case let .forgetNetworks(ids): core.forgetNetworks(ids)
            case let .noteWiFiName(name): core.noteWiFiName(name)
            case let .changeRules(changes): try core.change(changes)
            case .endedRules: return .endedRules(core.currentEnded)
            case let .restoreEnded(ids): try core.restoreEnded(ids)
            case let .forgetEnded(ids): core.forgetEnded(ids)
            case .backup: return .backup(core.backup(appVersion: "1.0.0 (1)").withholdingDNSPasswords)
            case .backups: return .backups(sampleBackups.keys.sorted { $0.name > $1.name })
            case let .unlock(authorization):
                guard !authorization.isEmpty else { return .failure("macOS didn’t confirm an administrator’s authorization.") }
                unlockedUntil = Date().addingTimeInterval(AdminLock.unlockedFor)
                return .access(unlockedUntil: unlockedUntil)
            case .lock:
                unlockedUntil = nil
                return .access(unlockedUntil: nil)
            case .access: return .access(unlockedUntil: unlockedUntil)
            case .erase: core.restore(FilterBackup(created: Date(), appVersion: "1.0.0 (1)", rules: [], library: RuleLibrary(), settings: FilterSettings()))
            case let .restore(backup, _): core.restore(backup)
            case let .restoreBackup(name, _):
                guard let backup = sampleBackups.first(where: { $0.key.name == name })?.value else { throw BackupError.noSuchBackup }
                core.restore(backup)
            case let .startCapture(request):
                if CapturePolicy.needsAdministrator(request, requester: getuid()), (unlockedUntil ?? .distantPast) <= Date() {
                    return .locked(CapturePolicy.prompt)
                }
                captures.start(request, at: Date())
            case let .stopCapture(id):
                guard let ended = captures.stop(id) else { return .failure("That capture isn’t running.") }
                // The last batch comes after the answer, as the filter's does.
                DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.onEvents?([.capture(ended)]) } }
            }
            downloadDue()
            return .ok
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    private func store() throws -> HistoryStore {
        guard let history else { throw CocoaError(.fileNoSuchFile) }
        return history
    }

    /// The widgets' figures, made as the filter makes them: from the history, the last ten seconds and the DNS proxy's
    /// counts.
    private func summary(at now: Date) throws -> ActivitySummary {
        let report = dns.report()
        dnsLookups.note(total: report.lookups, at: now)
        dnsBlocked.note(total: report.blocked, at: now)
        let end = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))
        let counts = recorder.recentCounts(from: end.addingTimeInterval(-10), to: end)
        return ActivitySummary(glance: try store().glance(at: now), sendRate: Double(counts.sent) / 10, receiveRate: Double(counts.received) / 10,
                               dns: report.isRunning ? (dnsLookups.count(at: now), dnsBlocked.count(at: now)) : nil,
                               settings: core.currentSettings, library: core.currentLibrary)
    }

    /// Who shows the alerts changed (the helper started, say).
    func setPresenter(_ presenter: ClientRole?) {
        self.presenter = presenter
        core.reroute { _ in presenter }
        flushSoon()
    }

    func disconnect() {
        timer?.invalidate()
        timer = nil
    }
}
