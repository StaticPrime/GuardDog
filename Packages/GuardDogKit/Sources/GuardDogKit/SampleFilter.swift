import Foundation

/// The sample traffic in place of GuardDog's network filter: for the self-tests, screenshots, trying GuardDog without
/// installing its filter (`-GDSampleData YES`), and tests that need a filter to answer them. The sample's connections
/// are decided as the filter would decide them (`FilterCore`), with the sample's rules, and requests are answered as the
/// filter answers them, from a history, backups and a DNS proxy made up and kept in memory. The alerts are shown by
/// whoever `presenter` names.
///
/// Time moves only when it's told to: `tick(now:)` gives what happened in a second, as the filter would send it in a
/// batch. The app's `SampleFilterLink` ticks it every second and sends on what it gives.
///
/// It isn't safe to use from two threads at once: keep it in one isolation domain (the app keeps it on the main actor).
public final class SampleFilter {
    /// The rules, settings and alerts, decided and kept as the filter keeps them.
    public let core: FilterCore
    /// Who shows the alerts: the app, as when GuardDog Helper isn't running; nil for no one (the fallback decides).
    /// Changed here, it applies to new alerts; `setPresenter(_:)` hands over those waiting too.
    public var presenter: ClientRole?
    private var sample = SampleTraffic()
    /// The connections the sample started with, decided: what a snapshot lists.
    private var records: [FlowRecord] = []
    /// Connections held or denied: their traffic isn't passed on (a held connection carries none; a denied one never
    /// opened).
    private var stopped: Set<UUID> = []
    private let startedAt: Date
    private var seen = 0
    private var denied = 0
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
    /// What the filter sends on its own once it has answered: a stopped capture's last batch.
    private var followUp: [FilterEvent] = []
    /// The DNS proxy's day of lookups, and those it blocked, as the filter tallies them for the widgets: the hours before
    /// the sample started made up.
    private var dnsLookups: RollingTally
    private var dnsBlocked: RollingTally

    /// The sample as it is at `now`: its rules (or `rules` in their place), profiles, groups, blocklists and networks,
    /// ended rules, DNS servers, a week of history, three backups and ten minutes of DNS lookups. `start(now:)` starts its
    /// traffic.
    public init(mode: FilterMode = .ask, presenter: ClientRole? = .app, hasChosenMode: Bool = true, rules: [Rule]? = nil, now: Date = Date()) {
        self.presenter = presenter
        startedAt = now
        let user = getuid()
        core = FilterCore(rules: rules ?? SampleTraffic.rules(now: now) + SampleTraffic.organizedRules(now: now),
                          settings: FilterSettings(mode: mode, hasChosenMode: hasChosenMode, unknownNetwork: .ask, dns: SampleTraffic.dnsSettings),
                          library: SampleTraffic.library(now: now), ended: SampleTraffic.endedRules(now: now),
                          environment: FixedEnvironment(bootSession: "sample", sessions: [user: LoginSession(userID: user, sessionID: "sample")]))
        dns = DNSActivity()
        let store = try? HistoryStore(file: nil)
        if let store { try? SampleTraffic.seedHistory(store, now: now, days: 8) }
        history = store
        dnsLookups = RollingTally.sample(perHour: 420, before: now)
        dnsBlocked = RollingTally.sample(perHour: 26, before: now)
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
    private func downloadDue(at now: Date) {
        for target in core.dueSubscriptions() {
            if let data = SampleTraffic.download(target.url), let content = try? SubscriptionContent.read(data, for: target) {
                core.subscriptionUpdated(target.id, content: content, at: now)
            } else {
                core.subscriptionFailed(target.id, reason: "A server with that name couldn’t be found.", at: now)
            }
        }
        if core.needsBlocklistIndex { core.rebuildBlocklistIndex() }
    }

    // MARK: Running

    /// Starts the sample at `now`: the connections it had lately, decided, become the snapshot and go into the history.
    /// Returns the filter's status, as the filter answers a client's hello.
    @discardableResult
    public func start(now: Date = Date()) -> FilterStatus {
        records = sample.start(now: now).compactMap(decide)
        _ = core.drain()
        writeHistory(now: now)
        return status
    }

    /// The filter's status: the connections seen and denied since the sample started, and the DNS proxy's light.
    public var status: FilterStatus {
        FilterStatus(version: "1.0.0", build: "1", startedAt: startedAt, connectionsSeen: seen, connectionsOpen: 0, connectionsDenied: denied,
                     identity: .working, isSandboxed: true, dns: dns.report().state)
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

    /// What happened in the second before `now`, as the filter would send it in a batch: connections opening (decided,
    /// and left out when a hide rule covers them), the traffic and closing of those let through, what the decisions did,
    /// and the captures' batches.
    public func tick(now: Date = Date()) -> [FilterEvent] {
        var events: [FilterEvent] = []
        for event in sample.tick(now: now) {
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
        events += drained(now: now)
        writeHistory(now: now)
        events += captures.batches(for: events, person: getuid(), now: now).map(FilterEvent.capture)
        return events
    }

    private func writeHistory(now: Date) {
        let batch = recorder.takeBatch(now: now)
        if !batch.isEmpty { try? history?.write(batch) }
    }

    /// What the decisions did since the last time: held connections decided, and the rules, settings and alerts. A
    /// change's effects come this way, so a client sends them at once rather than with the next batch. A stopped
    /// capture's last batch that `takeFollowUp()` didn't take comes first.
    public func drained(now: Date = Date()) -> [FilterEvent] {
        var events = followUp
        followUp = []
        let (coreEvents, resolutions) = core.drain()
        for resolution in resolutions {
            if resolution.verdict.action == .allowed { stopped.remove(resolution.flowID) } else { denied += 1 }
            recorder.decided(resolution.flowID, verdict: resolution.verdict, at: now)
            events.append(.verdict(resolution.flowID, resolution.verdict))
        }
        return events + coreEvents.map(\.withholdingDNSPasswords)
    }

    /// What the filter sends on its own once it has answered: a stopped capture's last batch, to send after the answer, as
    /// the filter does. Taken once.
    public func takeFollowUp() -> [FilterEvent] {
        defer { followUp = [] }
        return followUp
    }

    /// The Mac joining a network, by its router's address (nil: none the filter can tell), as the filter would tell it.
    /// What joining it did comes with `drained()`.
    public func joinNetwork(_ routerMAC: String?) {
        core.noteNetwork(routerMAC.map { NetworkSighting(routerMAC: $0) })
    }

    /// Who shows the alerts changed (the helper started, say): each alert waiting goes to them, or, with no one, is
    /// decided by the fallback. What that did comes with `drained()`.
    public func setPresenter(_ presenter: ClientRole?) {
        self.presenter = presenter
        core.reroute { _ in presenter }
    }

    // MARK: Answering

    /// Answers a request from a client in `role` run by `userID`, as the filter would: Settings ▸ Security's lock
    /// applied (and, for the `guarddog` command, its asking before any change), other people's alerts and DNS lookups
    /// left out when Settings ▸ Security hides them, DNS servers' passwords kept here, and what the history has up to
    /// `now`. A change answers `ok`, `locked` or why it failed; what it did comes with `drained()`, and a stopped
    /// capture's last batch with `takeFollowUp()`. Testing a DNS server answers at once.
    public func answer(_ request: FilterRequest, userID: uid_t, role: ClientRole = .app, now: Date = Date()) -> FilterResponse {
        // As the filter does: DNS servers' passwords stay here, and a server sent back without one keeps it.
        let request = request.keepingDNSPasswords(from: core.currentSettings)
        // Settings ▸ Security, as the filter applies it.
        let current = core.currentSettings
        let rules = Dictionary(core.currentRules.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let alerts = Dictionary(core.currentAlerts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ended = Dictionary(core.currentEnded.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let networks = Dictionary(core.currentLibrary.networks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let kinds = AdminLock.kinds(of: request, current: current, by: userID, rule: { rules[$0] }, network: { networks[$0] },
                                    alert: { alerts[$0] }, ended: { ended[$0] })
        if AdminLock.needsAdministrator(request, kinds: kinds, role: role, userID: userID, settings: current) {
            guard let until = unlockedUntil, until > now else {
                return .locked(AdminLock.prompt(for: request, kinds: kinds, security: current.security))
            }
            unlockedUntil = max(until, now.addingTimeInterval(AdminLock.unlockedFor))
        }
        // Who the alerts and lookups are shown to, when Settings ▸ Security hides other people's from them.
        let viewer = current.security.hidesOtherUsers ? UInt32(userID) : nil
        do {
            switch request {
            case .status: return .status(status)
            case .snapshot: return .snapshot(records)
            case .setReportRate, .subscribe: return .ok
            case .rules: return .rules(core.currentRules)
            case .settings: return .settings(core.currentSettings.withholdingDNSPasswords)
            case .alerts: return .alerts(OtherUsers.visible(core.currentAlerts, to: viewer))
            case let .addRules(rules): try core.addRules(rules)
            case let .updateRules(rules): try core.updateRules(rules)
            case let .deleteRules(ids): try core.deleteRules(ids)
            case let .setSettings(settings):
                let dnsBefore = core.currentSettings.dns
                core.setSettings(settings)
                if settings.dns.isOn != dnsBefore.isOn { dns.setRunning(settings.dns.isOn) }
                dns.setServers(settings.dns.servers)
            case .dnsStatus: return .dnsStatus(dns.report())
            case let .dnsLog(query): return .dnsLog(dns.entries(query, hidingOthersFrom: viewer))
            case let .testDNS(server): return .dnsTest(SampleTraffic.dnsTest(server))
            case let .testDNSName(server, name): return .dnsTest(SampleTraffic.dnsTest(server, name: name))
            case let .answer(answer): try core.answer(answer, userID: userID, hidingOthersFrom: viewer)
            case let .passAlert(id): core.passAlert(id, hidingOthersFrom: viewer)
            case let .history(query):
                // As the filter's history has the traffic of a moment ago (it writes every two seconds).
                writeHistory(now: now)
                return .history(try store().hosts(query))
            case let .chart(query):
                writeHistory(now: now)
                if query.step < 60 { return .chart(recorder.recentChart(query)) }
                return .chart(try store().chart(query))
            case let .log(query):
                writeHistory(now: now)
                return .log(try store().log(query))
            case .summary:
                writeHistory(now: now)
                return .summary(try summary(at: now))
            case let .forgetHistory(scope): try store().forget(scope)
            case .library: return .library(core.currentLibrary)
            case let .saveProfile(profile): try core.saveProfile(profile)
            case let .deleteProfile(id): core.deleteProfile(id)
            case let .activateProfile(id): try core.activateProfile(id)
            case let .saveGroup(group): try core.saveGroup(group)
            case let .deleteGroup(id): try core.deleteGroup(id)
            case let .saveBlocklist(list): try core.saveBlocklist(list)
            case let .saveBlocklistFile(list, file): try core.saveBlocklistFile(list, file: file)
            case let .deleteBlocklist(id): core.deleteBlocklist(id)
            case let .blocklistFile(id): return .blocklistFile(core.blocklistFile(id))
            case let .updateSubscriptions(ids): core.requestUpdate(ids)
            case let .blocklistEntries(query): return .blocklistEntries(core.blocklistEntries(query))
            case .blocklistTotals: return .blocklistTotals(core.blocklistTotals())
            case let .blocklistMatch(host, address): return .blocklistMatch(core.blocklistMatch(host: host, address: address))
            case let .listsNaming(names): return .listsNaming(core.lists(naming: names))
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
                unlockedUntil = now.addingTimeInterval(AdminLock.unlockedFor)
                return .access(unlockedUntil: unlockedUntil)
            case .lock:
                unlockedUntil = nil
                return .access(unlockedUntil: nil)
            case .access: return .access(unlockedUntil: userID == 0 ? .distantFuture : unlockedUntil)
            case .erase: core.restore(FilterBackup(created: now, appVersion: "1.0.0 (1)", rules: [], library: RuleLibrary(), settings: FilterSettings()))
            case let .restore(backup, _): core.restore(backup)
            case let .restoreBackup(name, _):
                guard let backup = sampleBackups.first(where: { $0.key.name == name })?.value else { throw BackupError.noSuchBackup }
                core.restore(backup)
            case let .startCapture(request):
                if CapturePolicy.needsAdministrator(request, requester: userID), (unlockedUntil ?? .distantPast) <= now {
                    return .locked(CapturePolicy.prompt)
                }
                captures.start(request, at: now)
            case let .stopCapture(id):
                guard let ended = captures.stop(id) else { return .failure("That capture isn’t running.") }
                // The last batch comes after the answer, as the filter's does.
                followUp.append(.capture(ended))
            }
            downloadDue(at: now)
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
}
