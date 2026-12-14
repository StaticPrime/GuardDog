import Foundation
import Testing
@testable import GuardDogKit

/// Settings ▸ Security: which changes need an administrator, names that can deny but not allow, and what each person
/// sees of the others' connections.
struct SecurityTests {
    typealias F = RuleFixtures
    let clock = TestClock()
    let environment = FixedEnvironment(bootSession: "boot-1", sessions: [501: LoginSession(userID: 501, sessionID: "257")])

    func core(_ rules: [Rule] = [], mode: FilterMode = .ask, security: SecuritySettings = SecuritySettings()) -> FilterCore {
        let clock = clock
        return FilterCore(rules: rules, settings: FilterSettings(mode: mode, hasChosenMode: true, security: security),
                          environment: environment, clock: { clock.now })
    }

    /// A connection named only by its own first bytes (or, with `source`, otherwise).
    func named(_ host: String = "www.example.com", source: HostnameSource = .tls, user: UInt32? = 501) -> FlowFacts {
        var facts = F.flow(host: host, user: user)
        facts.hostnameSource = source
        return facts
    }

    // MARK: Settings

    @Test("settings saved before Security existed read as everything off; a partial security setting keeps what it has")
    func tolerantDecoding() throws {
        let old = try JSONEncoder().encode(FilterSettings(mode: .ask, hasChosenMode: true))
        var object = try #require(JSONSerialization.jsonObject(with: old) as? [String: Any])
        object.removeValue(forKey: "security")
        let read = try JSONDecoder().decode(FilterSettings.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(read.security == SecuritySettings())
        #expect(read.mode == .ask)

        let partial = try JSONDecoder().decode(SecuritySettings.self, from: Data(#"{"locksRules": true, "somethingNew": 3}"#.utf8))
        #expect(partial.locksRules && !partial.locksSettings && !partial.allowsCommandLine)
        #expect(partial.isLocking)

        let all = SecuritySettings(locksRules: true, locksSwitching: true, locksSettings: true, allowsCommandLine: true,
                                   verifiesServerNames: true, hidesOtherUsers: true)
        #expect(try JSONDecoder().decode(SecuritySettings.self, from: JSONEncoder().encode(all)) == all)
    }

    // MARK: The administrator lock

    @Test("each request changes what it should: reading and Once change nothing; settings by what differs")
    func kindsOfChange() {
        let current = FilterSettings(mode: .ask, hasChosenMode: true)
        let rule = F.rule()
        #expect(AdminLock.kinds(of: .status, current: current).isEmpty)
        #expect(AdminLock.kinds(of: .snapshot, current: current).isEmpty)
        #expect(AdminLock.kinds(of: .access, current: current).isEmpty)
        // A rule for everyone's programs is a global rule too; so are profiles, groups and blocklists.
        #expect(AdminLock.kinds(of: .addRules([rule]), current: current) == [.rules, .globalRules])
        #expect(AdminLock.kinds(of: .deleteRules([rule.id]), current: current) == [.rules, .globalRules])
        #expect(AdminLock.kinds(of: .saveProfile(Profile(name: "Work")), current: current) == [.rules, .globalRules])
        #expect(AdminLock.kinds(of: .answer(AlertAnswer(alertID: UUID(), action: .allow, remote: .any, lifetime: .once)), current: current).isEmpty)
        #expect(AdminLock.kinds(of: .answer(AlertAnswer(alertID: UUID(), action: .allow, remote: .any)), current: current) == [.rules, .globalRules],
                "an alert the lock can't find makes a rule for everyone, as far as it knows")
        #expect(AdminLock.kinds(of: .activateProfile(nil), current: current) == [.switching])
        #expect(AdminLock.kinds(of: .forgetHistory(.everything), current: current) == [.settings])
        #expect(AdminLock.kinds(of: .erase, current: current) == [.erasing])

        var new = current
        new.mode = .denySilently
        #expect(AdminLock.kinds(of: .setSettings(new), current: current) == [.switching])
        new = current
        new.fallback = .deny
        #expect(AdminLock.kinds(of: .setSettings(new), current: current) == [.settings])
        new.security.hidesOtherUsers = true
        #expect(AdminLock.kinds(of: .setSettings(new), current: current) == [.settings, .security])
        new = current
        new.hasChosenMode = false
        #expect(AdminLock.kinds(of: .setSettings(new), current: current).isEmpty, "saying the mode was chosen goes with choosing it")
    }

    @Test("rules for everyone: a person's own rules stay theirs to change; everyone's, macOS's and other people's need an administrator: catches a lock that stops people changing their own rules, or lets them change everyone's")
    func globalRules() {
        let security = SecuritySettings(locksGlobalRules: true)
        let current = FilterSettings(mode: .ask, hasChosenMode: true, security: security)
        var mine = F.rule()
        mine.owner = .user(501)
        var theirs = F.rule()
        theirs.owner = .user(502)
        var system = F.rule()
        system.owner = .system
        let everyone = F.rule()
        let known = [mine.id: mine, theirs.id: theirs, system.id: system, everyone.id: everyone]
        let kinds = { (request: FilterRequest) in AdminLock.kinds(of: request, current: current, by: 501) { known[$0] } }

        #expect(kinds(.addRules([mine])) == [.rules])
        #expect(!AdminLock.needsAdministrator(kinds(.addRules([mine])), security: security))
        #expect(kinds(.deleteRules([mine.id])) == [.rules])
        #expect(kinds(.addRules([theirs])) == [.rules, .globalRules])
        #expect(kinds(.addRules([system])) == [.rules, .globalRules])
        #expect(kinds(.deleteRules([everyone.id])) == [.rules, .globalRules])
        #expect(kinds(.deleteRules([UUID()])) == [.rules, .globalRules], "a rule the lock can't find counts as everyone's")
        #expect(AdminLock.needsAdministrator(kinds(.addRules([system])), security: security))

        // Making one of everyone's rules one's own is a change to everyone's rules.
        var taken = everyone
        taken.owner = .user(501)
        #expect(kinds(.updateRules([taken])) == [.rules, .globalRules])
        #expect(kinds(.changeRules(RuleChanges(update: [mine]))) == [.rules])
        #expect(kinds(.changeRules(RuleChanges(groups: [RuleGroup(name: "Mine")], add: [mine]))) == [.rules, .globalRules])
        #expect(AdminLock.prompt(for: kinds(.addRules([system])), security: security) == ChangeKind.globalRules.prompt)
        #expect(AdminLock.prompt(for: [.rules, .globalRules]) == ChangeKind.rules.prompt)
    }

    @Test("rules for everyone: answering an alert, or bringing an ended rule back, changes whoever's rule it makes; a changed program's answer, everyone's: catches a person making rules for macOS's programs while they're locked")
    func globalAnswersAndRestores() {
        let security = SecuritySettings(locksGlobalRules: true)
        let current = FilterSettings(mode: .ask, hasChosenMode: true, security: security)
        let mine = PendingAlert(facts: F.flow(user: 501), firstSeen: F.t0)
        let macOS = PendingAlert(facts: F.flow(app: F.softwareUpdate, user: 0), firstSeen: F.t0)
        let theirs = PendingAlert(facts: F.flow(user: 502), firstSeen: F.t0)
        let alerts = [mine.id: mine, macOS.id: macOS, theirs.id: theirs]
        var ownRule = F.rule()
        ownRule.owner = .user(501)
        var systemRule = F.rule()
        systemRule.owner = .system
        let ownEnded = EndedRule(rule: ownRule, ended: F.t0), systemEnded = EndedRule(rule: systemRule, ended: F.t0)
        let ended = [ownEnded.id: ownEnded, systemEnded.id: systemEnded]
        let kinds = { (request: FilterRequest) in
            AdminLock.kinds(of: request, current: current, by: 501, alert: { alerts[$0] }, ended: { ended[$0] })
        }
        let answer = { (alert: PendingAlert, lifetime: AlertLifetime) in
            FilterRequest.answer(AlertAnswer(alertID: alert.id, action: .allow, remote: .any, lifetime: lifetime))
        }

        #expect(kinds(answer(mine, .forever)) == [.rules])
        #expect(kinds(answer(macOS, .forever)) == [.rules, .globalRules])
        #expect(kinds(answer(theirs, .oneHour)) == [.rules, .globalRules])
        #expect(kinds(answer(macOS, .once)).isEmpty, "Once makes no rule")
        #expect(AdminLock.needsAdministrator(kinds(answer(macOS, .forever)), security: security))
        #expect(!AdminLock.needsAdministrator(kinds(answer(mine, .forever)), security: security))
        for choice in [IdentityChoice.acceptChange, .turnOffCheck, .denyAny] {
            var changed = AlertAnswer(alertID: mine.id, action: .allow, remote: .any, lifetime: .once)
            changed.identity = choice
            #expect(kinds(.answer(changed)) == [.rules, .globalRules], "\(choice)")
        }
        #expect(kinds(.restoreEnded([ownEnded.id])) == [.rules])
        #expect(kinds(.restoreEnded([ownEnded.id, systemEnded.id])) == [.rules, .globalRules])
        #expect(kinds(.restoreEnded([UUID()])) == [.rules, .globalRules], "an ended rule the lock can't find counts as everyone's")
    }

    @Test("what joining a network turns on is switching the profile: catches a person switching it through Networks while switching is locked")
    func networkActionsSwitch() throws {
        let security = SecuritySettings(locksSwitching: true)
        let current = FilterSettings(mode: .ask, hasChosenMode: true, security: security)
        let home = KnownNetwork(id: "a4:2b:b0:12:34:56", name: "Home")
        let kinds = { (request: FilterRequest) in AdminLock.kinds(of: request, current: current, network: { $0 == home.id ? home : nil }) }
        var renamed = home
        renamed.name = "House"
        #expect(kinds(.saveNetwork(renamed)) == [.settings])
        #expect(!AdminLock.needsAdministrator(kinds(.saveNetwork(renamed)), security: security))
        var switching = home
        switching.action = .activate(nil)
        #expect(kinds(.saveNetwork(switching)) == [.settings, .switching])
        #expect(AdminLock.needsAdministrator(kinds(.saveNetwork(switching)), security: security))
        var unknown = current
        unknown.unknownNetwork = .activate(nil)
        #expect(AdminLock.kinds(of: .setSettings(unknown), current: current) == [.settings, .switching])

        // The sample filter, as the filter does: the Mac on Home, a person not an administrator.
        let filter = SampleFilter(now: F.t0)
        filter.core.noteNetwork(NetworkSighting(routerMAC: home.id))
        var settings = filter.core.currentSettings
        settings.security = security
        filter.core.setSettings(settings)
        let known = try #require(filter.core.currentLibrary.networks.first { $0.id == home.id })
        var switched = known
        switched.action = known.action == .nothing ? .activate(nil) : .nothing
        #expect(filter.answer(.saveNetwork(switched), userID: 501, now: F.t0) == .locked(ChangeKind.switching.prompt))
        var named = known
        named.name = "Home again"
        #expect(filter.answer(.saveNetwork(named), userID: 501, now: F.t0) == .ok)
    }

    @Test("only what's locked needs an administrator, except Security itself and deleting everything, which always do")
    func whatNeedsAnAdministrator() {
        let open = SecuritySettings()
        #expect(!AdminLock.needsAdministrator([.rules, .switching, .settings], security: open))
        #expect(AdminLock.needsAdministrator([.security], security: open))
        #expect(AdminLock.needsAdministrator([.erasing], security: open))
        let rulesOnly = SecuritySettings(locksRules: true)
        #expect(AdminLock.needsAdministrator([.rules], security: rulesOnly))
        #expect(!AdminLock.needsAdministrator([.switching, .settings], security: rulesOnly))
        #expect(AdminLock.needsAdministrator([.settings, .rules], security: rulesOnly))
        #expect(AdminLock.prompt(for: [.settings, .security]) == ChangeKind.security.prompt)
        #expect(AdminLock.prompt(for: [.settings, .rules]) == ChangeKind.rules.prompt)
        #expect(AdminLock.prompt(for: []) == ChangeKind.settings.prompt)
    }

    @Test("from guarddog, reading never needs an administrator and every change does, unless Settings ▸ Security lets it make changes without asking; root never does: catches a command locked out, or one that changes GuardDog quietly")
    func commandLineAsks() {
        let current = FilterSettings(mode: .ask, hasChosenMode: true)
        let asking = current.security
        #expect(!asking.allowsCommandLine, "asking is how GuardDog starts")
        var letting = asking
        letting.allowsCommandLine = true
        let needs = { (request: FilterRequest, role: ClientRole, user: UInt32, security: SecuritySettings) in
            var settings = current
            settings.security = security
            return AdminLock.needsAdministrator(request, kinds: AdminLock.kinds(of: request, current: current, by: user), role: role,
                                                userID: user, settings: settings)
        }
        let hour = DateInterval(start: F.t0, duration: 3_600)
        let reads: [FilterRequest] = [
            .status, .snapshot, .rules, .settings, .alerts, .library, .summary, .endedRules, .backup, .backups, .dnsStatus, .access, .lock,
            .unlock(Data()), .subscribe(true), .setReportRate(.medium), .history(HistoryQuery(interval: hour)), .log(LogQuery(interval: hour)),
            .startCapture(CaptureRequest(target: CaptureTarget(F.safari))), .stopCapture(UUID()),
        ]
        for request in reads {
            #expect(!needs(request, .commandLine, 501, asking), "\(request)")
        }
        var mode = current
        mode.mode = .denySilently
        let once = AlertAnswer(alertID: UUID(), action: .allow, remote: .any, lifetime: .once)
        let changes: [FilterRequest] = [
            .setSettings(mode), .addRules([F.rule()]), .deleteRules([UUID()]), .answer(once), .passAlert(UUID()), .updateSubscriptions([]),
            .forgetHistory(.everything), .activateProfile(nil), .saveGroup(RuleGroup(name: "Mine")), .setEntriesEnabled(["ads.example"], false),
            .forgetNetworks(["router"]), .noteWiFiName("Café"), .restoreEnded([UUID()]), .forgetEnded([UUID()]),
        ]
        for request in changes {
            #expect(needs(request, .commandLine, 501, asking), "\(request)")
            #expect(!needs(request, .commandLine, 501, letting), "let make changes: \(request)")
            #expect(!needs(request, .app, 501, asking), "the app: \(request)")
            #expect(!needs(request, .commandLine, 0, asking), "root: \(request)")
        }

        // Let make changes without asking, guarddog meets the lock as GuardDog does; Settings ▸ Security itself always asks.
        var locking = letting
        locking.locksSwitching = true
        #expect(needs(.setSettings(mode), .commandLine, 501, locking) && needs(.setSettings(mode), .app, 501, locking))
        var turnedOn = current
        turnedOn.security.allowsCommandLine = true
        #expect(needs(.setSettings(turnedOn), .commandLine, 501, letting) && needs(.setSettings(turnedOn), .app, 501, letting))
        #expect(!needs(.setSettings(turnedOn), .commandLine, 0, asking), "root")
        // A restore brings an administrator's authorization of its own, and a capture of others' programs has its own rules.
        let backup = FilterBackup(created: F.t0, appVersion: "1.0.0 (1)", rules: [], library: RuleLibrary(), settings: current)
        #expect(!needs(.restore(backup, authorization: Data()), .commandLine, 501, asking))
        #expect(!needs(.startCapture(CaptureRequest(target: CaptureTarget(F.softwareUpdate), includesOthers: true)), .commandLine, 501, asking))

        #expect(AdminLock.prompt(for: .answer(once), kinds: [], security: asking) == "GuardDog wants to answer a connection alert.")
        #expect(AdminLock.prompt(for: .updateSubscriptions([]), kinds: [], security: asking).contains("blocklists"))
        #expect(AdminLock.prompt(for: .setSettings(mode), kinds: [.switching], security: asking) == ChangeKind.switching.prompt)
        #expect(AdminLock.prompt(for: .noteWiFiName(nil), kinds: [], security: asking) == ChangeKind.settings.prompt)
    }

    @Test("from guarddog, testing a DNS server Settings ▸ DNS doesn't use needs an administrator, unless it may make changes without asking: catches any program having the filter reach a server of its choosing")
    func commandLineDNSTests() {
        let chosen = DNSServer(name: "Quad9", transport: .tls, host: "dns.quad9.net", addresses: ["9.9.9.9"])
        var current = FilterSettings(mode: .ask, hasChosenMode: true)
        current.dns.servers = [chosen]
        current.dns.exceptions = [DNSException(domain: "fritz.box", server: "192.168.178.1")]
        let needs = { (request: FilterRequest, role: ClientRole, user: UInt32, allows: Bool) in
            var settings = current
            settings.security.allowsCommandLine = allows
            return AdminLock.needsAdministrator(request, kinds: AdminLock.kinds(of: request, current: settings), role: role, userID: user,
                                                settings: settings)
        }
        let elsewhere = DNSServer(name: "Mine", transport: .tls, host: "dns.attacker.example")
        let plain = DNSServer(name: "Mine", transport: .plain, addresses: ["198.51.100.53"])
        var renamed = chosen
        renamed.name = "The one in Settings"
        renamed.catalogID = "quad9"
        let exception = DNSServer(name: "Router", transport: .plain, addresses: ["192.168.178.1"])
        for request in [FilterRequest.testDNS(elsewhere), .testDNSName(plain, name: "data.example")] {
            #expect(needs(request, .commandLine, 501, false), "\(request)")
            #expect(!needs(request, .commandLine, 501, true), "let make changes: \(request)")
            #expect(!needs(request, .commandLine, 0, false), "root: \(request)")
            #expect(!needs(request, .app, 501, false), "the app: \(request)")
            #expect(AdminLock.prompt(for: request, kinds: [], security: current.security) == "GuardDog wants to test a DNS server it doesn’t use.")
        }
        for request in [FilterRequest.testDNS(chosen), .testDNSName(renamed, name: "data.example"), .testDNS(exception)] {
            #expect(!needs(request, .commandLine, 501, false), "a server Settings uses: \(request)")
        }
        var otherPort = chosen
        otherPort.port = 8_853
        #expect(needs(.testDNS(otherPort), .commandLine, 501, false), "the same server on another port is another")
    }

    // MARK: Verify server names

    @Test("with Verify server names, a name from the first bytes can't allow: other rules decide as if it had none")
    func unverifiedNamesDontAllow() {
        let allow = F.rule(.any, .hosts(["www.example.com"]), action: .allow)
        let plain = core([allow], mode: .denySilently)
        #expect(plain.decide(named(), presenter: .helper) == .allow(FlowVerdict(.allowed, .rule, rule: allow.id)), "off: the name allows")

        let verifying = core([allow], mode: .denySilently, security: SecuritySettings(verifiesServerNames: true))
        guard case let .deny(verdict) = verifying.decide(named(), presenter: .helper) else {
            Issue.record("an unverified name allowed the connection")
            return
        }
        #expect(verdict.reason == .silentMode)
        #expect(verifying.decide(named(source: .dns), presenter: .helper) == .allow(FlowVerdict(.allowed, .rule, rule: allow.id)),
                "a name DNS gave the address still allows")
        #expect(verifying.decide(named(source: .flow), presenter: .helper) == .allow(FlowVerdict(.allowed, .rule, rule: allow.id)),
                "a name the app gave macOS still allows")
        #expect(verifying.decide(named(source: .http), presenter: .helper) != .allow(FlowVerdict(.allowed, .rule, rule: allow.id)),
                "an HTTP Host is the app's word too")
    }

    @Test("with Verify server names, a name from the first bytes still denies, and an address rule still allows")
    func unverifiedNamesStillDeny() {
        let deny = F.rule(.any, .hosts(["tracker.example.net"]), action: .deny)
        let byAddress = F.rule(.any, .addresses(["192.0.2.10"]), action: .allow)
        let core = core([deny, byAddress], mode: .denySilently, security: SecuritySettings(verifiesServerNames: true))
        #expect(core.decide(named("tracker.example.net"), presenter: .helper) == .deny(FlowVerdict(.denied, .rule, rule: deny.id)))
        #expect(core.decide(named("www.example.com"), presenter: .helper) == .allow(FlowVerdict(.allowed, .rule, rule: byAddress.id)))
    }

    @Test("with Verify server names, an alert held for a name from the first bytes isn't let through by an Allow rule for that name later: catches the check skipped when alerts are looked at again")
    func unverifiedHeldAlerts() throws {
        let allow = F.rule(.any, .hosts(["www.example.com"]), action: .allow)
        let verifying = core(security: SecuritySettings(verifiesServerNames: true))
        _ = verifying.decide(named(), presenter: .helper)
        try verifying.addRules([allow])
        #expect(verifying.currentAlerts.count == 1, "still waiting for an answer")
        #expect(verifying.drain().resolutions.isEmpty)

        let plain = core()
        _ = plain.decide(named(), presenter: .helper)
        try plain.addRules([allow])
        #expect(plain.currentAlerts.isEmpty, "off: the name's rule decides it")
        #expect(plain.drain().resolutions.first?.verdict == FlowVerdict(.allowed, .rule, rule: allow.id))
    }

    @Test("an alert for an unverified name says so, only while names are verified")
    func unverifiedWarning() throws {
        let verifying = core(security: SecuritySettings(verifiesServerNames: true))
        _ = verifying.decide(named(), presenter: .helper)
        let alert = try #require(verifying.currentAlerts.first)
        #expect(alert.warnings.contains(.unverifiedName("www.example.com")))
        #expect(!AlertWarning.unverifiedName("x").title.isEmpty)

        let plain = core()
        _ = plain.decide(named(), presenter: .helper)
        #expect(try #require(plain.currentAlerts.first).warnings.allSatisfy { if case .unverifiedName = $0 { false } else { true } })
        #expect(!FilterCore.isUnverifiedName(named(source: .dns)))
        #expect(!FilterCore.isUnverifiedName(F.flow(host: nil)))
    }

    // MARK: Other users

    @Test("people don't see each other's connections; macOS's own and root's views are everyone's")
    func otherUsersHidden() {
        #expect(OtherUsers.isHidden(502, from: 501))
        #expect(!OtherUsers.isHidden(501, from: 501))
        #expect(!OtherUsers.isHidden(0, from: 501), "root's processes are macOS's")
        #expect(!OtherUsers.isHidden(200, from: 501), "system accounts are macOS's")
        #expect(!OtherUsers.isHidden(nil, from: 501))
        #expect(!OtherUsers.isHidden(502, from: 0), "root sees everyone's")

        let mine = F.flow(user: 501), theirs = F.flow(user: 502)
        let earlier = UUID()
        let events: [FilterEvent] = [
            .opened(mine, .waiting), .opened(theirs, .waiting),
            .traffic(FlowTraffic(id: theirs.id, received: 1, sent: 1, at: F.t0)),
            .verdict(mine.id, FlowVerdict(.allowed, .rule)),
            .closed(FlowTraffic(id: earlier, received: 1, sent: 1, at: F.t0)),
            .rules([]),
        ]
        let seen = OtherUsers.visible(events, to: 501) { $0 == earlier ? 502 : nil }
        #expect(seen == [.opened(mine, .waiting), .verdict(mine.id, FlowVerdict(.allowed, .rule)), .rules([])])
        #expect(OtherUsers.visible(events, to: 0) { _ in 502 } == events)
    }

    @Test("the history leaves out hosts only other people reached, and keeps those someone else reached too")
    func historyHidesOthers() throws {
        let t0 = HistoryTests.t0
        let store = try HistoryStore(file: nil) { t0 + 600 }
        var recorder = HistoryRecorder()
        func flow(_ host: String, _ user: UInt32?) -> FlowFacts {
            FlowFacts(id: UUID(), started: t0, direction: .outgoing, transport: .tcp, remote: NetworkEndpoint(address: "192.0.2.1", port: 443),
                      local: nil, remoteHostname: host, app: F.safari, via: nil, pid: 400, userID: user)
        }
        for (host, user) in [("mine.example", 501), ("theirs.example", 502), ("system.example", 0), ("shared.example", 502), ("shared.example", 501)] as [(String, UInt32)] {
            recorder.started(flow(host, user), verdict: FlowVerdict(.allowed, .rule))
        }
        recorder.started(flow("nobody.example", nil), verdict: FlowVerdict(.allowed, .rule))
        try store.write(recorder.takeBatch(now: t0 + 600))
        let query = HistoryQuery(interval: DateInterval(start: t0, duration: 3_600))
        #expect(Set(try store.hosts(query).map(\.key.name)).count == 5)
        let mine = Set(try store.hosts(query, hidingOthersFrom: 501).map(\.key.name))
        #expect(mine == ["mine.example", "system.example", "shared.example", "nobody.example"])
        #expect(try store.hosts(query, hidingOthersFrom: 0).count == 5, "root sees everyone's")
        let log = try store.log(LogQuery(interval: query.interval), hidingOthersFrom: 501)
        #expect(log.count == 5 && !log.contains { $0.key.name == "theirs.example" })
        try store.forget(.everything)
        #expect(try store.hosts(query).isEmpty)
    }

    /// An alert for a connection to `host` by `user`'s Safari, waiting in `core`.
    @discardableResult
    func alert(in core: FilterCore, _ host: String, user: UInt32?) throws -> PendingAlert {
        let facts = F.flow(host: host, user: user)
        _ = core.decide(facts, presenter: .helper)
        clock.advance(1)
        return try #require(core.currentAlerts.first { $0.facts.id == facts.id })
    }

    @Test("people see only their own alerts and macOS's, in a reply and as they change; root and everyone without hiding see them all")
    func alertsHideOthers() throws {
        let core = core()
        let mine = try alert(in: core, "mine.example", user: 501)
        let theirs = try alert(in: core, "theirs.example", user: 502)
        let root = try alert(in: core, "root.example", user: 0)
        let system = try alert(in: core, "system.example", user: 200)
        let nobody = try alert(in: core, "nobody.example", user: nil)
        let all = core.currentAlerts
        #expect(all.count == 5)
        #expect(OtherUsers.visible(all, to: 501).map(\.id) == [mine, root, system, nobody].map(\.id))
        #expect(OtherUsers.visible(all, to: 502).map(\.id) == [theirs, root, system, nobody].map(\.id))
        #expect(OtherUsers.visible(all, to: 0) == all, "root sees everyone's")
        #expect(OtherUsers.visible(all, to: nil) == all, "nothing is hidden while the setting is off")

        // The alerts as they change go out narrowed too, even to none; the rest of a batch is untouched.
        let events: [FilterEvent] = [.alerts(all), .rules([]), .alerts([theirs])]
        let seen = OtherUsers.visible(events, to: 501) { _ in nil }
        #expect(seen == [.alerts([mine, root, system, nobody]), .rules([]), .alerts([])])
        #expect(OtherUsers.visible(events, to: 0) { _ in nil } == events)
    }

    @Test("one person's connections never join another's alert, so what an alert counts and lists is one person's")
    func alertsKeepToOnePerson() throws {
        let core = core()
        for (address, user) in [("192.0.2.10", 501), ("192.0.2.20", 502), ("192.0.2.30", 501)] as [(String, UInt32)] {
            _ = core.decide(F.flow(host: "shared.example", address: address, user: user), presenter: .helper)
        }
        let alerts = core.currentAlerts
        #expect(alerts.count == 2)
        let mine = try #require(alerts.first { $0.facts.userID == 501 })
        #expect(mine.connectionCount == 2 && mine.addresses == ["192.0.2.10", "192.0.2.30"])
        let theirs = try #require(alerts.first { $0.facts.userID == 502 })
        #expect(theirs.connectionCount == 1 && theirs.addresses == ["192.0.2.20"])
        // macOS's own connections keep to themselves as well, and so do those of no one GuardDog knows.
        for (address, user) in [("192.0.2.40", 0), ("192.0.2.50", 0), ("192.0.2.60", nil)] as [(String, UInt32?)] {
            _ = core.decide(F.flow(host: "shared.example", address: address, user: user), presenter: .helper)
        }
        #expect(core.currentAlerts.count == 4)
        #expect(core.currentAlerts.first { $0.facts.userID == 0 }?.addresses == ["192.0.2.40", "192.0.2.50"])
    }

    @Test("an alert someone can't see is one they can't answer or pass on: it's as if there were none")
    func hiddenAlertsCantBeAnswered() throws {
        let core = core()
        let theirs = try alert(in: core, "theirs.example", user: 502)
        let answer = AlertAnswer(alertID: theirs.id, action: .deny, remote: .host("theirs.example"))
        #expect(throws: FilterCoreError.noSuchAlert) { try core.answer(answer, userID: 501, hidingOthersFrom: 501) }
        core.passAlert(theirs.id, hidingOthersFrom: 501)
        #expect(core.currentAlerts.map(\.id) == [theirs.id], "still waiting for its own person")
        #expect(core.currentRules.isEmpty, "no rule made for it")

        // Their own person, macOS's (root's) alerts for anyone, and root itself can.
        let system = try alert(in: core, "system.example", user: 0)
        try core.answer(AlertAnswer(alertID: system.id, action: .allow, remote: .host("system.example")), userID: 501, hidingOthersFrom: 501)
        try core.answer(answer, userID: 502, hidingOthersFrom: 502)
        #expect(core.currentAlerts.isEmpty)
        let later = try alert(in: core, "later.example", user: 502)
        core.passAlert(later.id, hidingOthersFrom: 0)
        #expect(core.currentAlerts.isEmpty, "root passes anyone's on")
    }

    @Test("the sample filter answers as the filter does: other people's alerts left out and not answered while the setting is on")
    func sampleFilterHidesAlerts() throws {
        let sample = SampleFilter(rules: [], now: F.t0)
        let theirs = try alert(in: sample.core, "theirs.example", user: 502)
        let mine = try alert(in: sample.core, "mine.example", user: 501)
        func listed(_ user: uid_t) -> [UUID] {
            if case let .alerts(alerts) = sample.answer(.alerts, userID: user, now: F.t0) { alerts.map(\.id) } else { [] }
        }
        #expect(Set(listed(501)) == [theirs.id, mine.id], "shown to everyone while the setting is off")
        var settings = sample.core.currentSettings
        settings.security.hidesOtherUsers = true
        sample.core.setSettings(settings)
        #expect(listed(501) == [mine.id])
        #expect(Set(listed(0)) == [theirs.id, mine.id])
        let answer = AlertAnswer(alertID: theirs.id, action: .allow, remote: .host("theirs.example"), lifetime: .once)
        #expect(sample.answer(.answer(answer), userID: 501, now: F.t0) == .failure(FilterCoreError.noSuchAlert.localizedDescription))
        #expect(sample.answer(.passAlert(theirs.id), userID: 501, now: F.t0) == .ok)
        #expect(listed(502) == [theirs.id], "still there for its person")
        #expect(sample.answer(.answer(answer), userID: 502, now: F.t0) == .ok)
        #expect(listed(0) == [mine.id])
    }

    /// A lookup of `name` by `user`'s Safari, as the DNS proxy logs it.
    func lookup(_ name: String, user: UInt32?, at date: Date) -> DNSLogEntry {
        DNSLogEntry(date: date, app: F.safari, name: name, type: "A", outcome: .answered(["192.0.2.1"]), answeredBy: "Quad9 · HTTPS",
                    encrypted: true, milliseconds: 12, userID: user)
    }

    @Test("people see only their own DNS lookups and macOS's; root sees all; lookups logged before GuardDog noted whose are everyone's")
    func dnsLogHidesOthers() throws {
        let activity = DNSActivity()
        let names: [(String, UInt32?)] = [("before.example", nil), ("system.example", 65), ("root.example", 0), ("mine.example", 501),
                                          ("theirs.example", 502), ("theirs-too.example", 502)]
        for (offset, (name, user)) in names.enumerated() {
            activity.record(lookup(name, user: user, at: F.t0.addingTimeInterval(Double(offset))))
        }
        let all = activity.entries(DNSLogQuery())
        #expect(all.map(\.name) == names.reversed().map(\.0))
        #expect(activity.entries(DNSLogQuery(), hidingOthersFrom: nil) == all, "nothing is hidden while the setting is off")
        #expect(activity.entries(DNSLogQuery(), hidingOthersFrom: 0) == all, "root sees everyone's")
        #expect(activity.entries(DNSLogQuery(), hidingOthersFrom: 501).map(\.name)
                == ["mine.example", "root.example", "system.example", "before.example"])
        #expect(activity.entries(DNSLogQuery(), hidingOthersFrom: 502).map(\.name)
                == ["theirs-too.example", "theirs.example", "root.example", "system.example", "before.example"])
        // The limit counts only what the viewer sees, and searching finds nothing of anyone else's.
        #expect(activity.entries(DNSLogQuery(limit: 2), hidingOthersFrom: 501).map(\.name) == ["mine.example", "root.example"])
        #expect(activity.entries(DNSLogQuery(search: "theirs"), hidingOthersFrom: 501).isEmpty)
        // The counts stay the Mac's.
        #expect(activity.report().lookups == names.count)

        // An entry written without whose it was reads back as no one's, and so as everyone's.
        let sent = lookup("mine.example", user: 501, at: F.t0)
        let decoded = try XPCCodec.decode(DNSLogEntry.self, from: XPCCodec.encode(sent))
        #expect(decoded == sent && decoded.userID == 501)
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(sent)) as? [String: Any])
        json.removeValue(forKey: "userID")
        let older = try JSONDecoder().decode(DNSLogEntry.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(older.userID == nil && !OtherUsers.isHidden(older.userID, from: 501))
    }
}
