import Foundation
import Testing
@testable import GuardDogKit

/// A clock the tests move by hand.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date = RuleFixtures.t0) { current = start }

    var now: Date { lock.withLock { current } }
    func advance(_ seconds: TimeInterval) { lock.withLock { current += seconds } }
}

/// The filter's decisions: rules, modes, alerts and their answers, and time passing.
struct FilterCoreTests {
    typealias F = RuleFixtures
    let clock = TestClock()
    let environment = FixedEnvironment(bootSession: "boot-1", sessions: [501: LoginSession(userID: 501, sessionID: "257")])

    func core(_ rules: [Rule] = [], mode: FilterMode = .ask, fallback: FallbackAction = .allow) -> FilterCore {
        let clock = clock
        return FilterCore(rules: rules, settings: FilterSettings(mode: mode, fallback: fallback, hasChosenMode: true),
                          environment: environment, clock: { clock.now })
    }

    func alertID(_ decision: CoreDecision) -> UUID? {
        if case let .pause(id, _) = decision { id } else { nil }
    }

    @Test("a rule decides, and counts its use")
    func rulesDecide() throws {
        let deny = F.rule(.any, .hosts(["www.example.com"]), action: .deny)
        let core = core([deny])
        #expect(core.decide(F.flow(), presenter: .helper) == .deny(FlowVerdict(.denied, .rule, rule: deny.id)))
        let used = try #require(core.currentRules.first)
        #expect(used.useCount == 1 && used.lastUsed == clock.now)
        #expect(core.takeChanges().rules != nil, "use is kept")
    }

    @Test("in Ask mode an unknown connection waits; ones like it join its alert")
    func askAndCoalesce() throws {
        let core = core()
        let first = core.decide(F.flow(), presenter: .helper)
        guard case let .pause(id, isNew) = first else { Issue.record("not held"); return }
        #expect(isNew)
        clock.advance(2)
        #expect(core.decide(F.flow(address: "192.0.2.11"), presenter: .helper) == .pause(alertID: id, isNew: false))
        #expect(alertID(core.decide(F.flow(port: 80), presenter: .helper)) != id, "another port is another alert")
        #expect(alertID(core.decide(F.flow(via: F.webKit), presenter: .helper)) != id, "another process is another alert")
        let alert = try #require(core.currentAlerts.first { $0.id == id })
        #expect(alert.connectionCount == 2 && alert.waitingCount == 2)
        #expect(alert.addresses == ["192.0.2.10", "192.0.2.11"])
        #expect(alert.presenter == .helper)
        #expect(alert.lastSeen == alert.firstSeen + 2)
        #expect(core.currentAlerts.count == 3)
    }

    @Test("an answer makes a rule, decides every connection waiting on the alert, and the ones the rule covers in other alerts")
    func answer() throws {
        let core = core()
        let a = F.flow(host: "www.example.com"), b = F.flow(host: "www.example.com", address: "192.0.2.11")
        let c = F.flow(host: "static.example.com", address: "192.0.2.12")
        let id = try #require(alertID(core.decide(a, presenter: .helper)))
        _ = core.decide(b, presenter: .helper)
        let other = try #require(alertID(core.decide(c, presenter: .helper)))
        _ = core.drain()
        try core.answer(AlertAnswer(alertID: id, action: .allow, remote: .domain("example.com"), lifetime: .forever, notes: "web"))
        let rule = try #require(core.currentRules.first)
        #expect(rule.process == .program(ProgramMatch(identity: F.safari)) && rule.remote == .domains(["example.com"]))
        #expect(rule.action == .allow && rule.notes == "web" && rule.origin == .alert && rule.ports == .any && !rule.needsReview)
        let drained = core.drain()
        #expect(Set(drained.resolutions.map(\.flowID)) == [a.id, b.id, c.id])
        #expect(drained.resolutions.allSatisfy { $0.resume && $0.verdict.action == .allowed })
        #expect(drained.resolutions.first { $0.flowID == c.id }?.verdict == FlowVerdict(.allowed, .rule, rule: rule.id))
        #expect(core.currentAlerts.isEmpty && !core.currentAlerts.contains { $0.id == other })
        #expect(drained.events.contains(.alerts([])))
        #expect(drained.events.count { if case .rules = $0 { true } else { false } } == 1, "one rules event per batch")
        #expect(core.decide(F.flow(host: "img.example.com"), presenter: .helper) == .allow(FlowVerdict(.allowed, .rule, rule: rule.id)))
        #expect(throws: FilterCoreError.noSuchAlert) { try core.answer(AlertAnswer(alertID: id, action: .deny, remote: .any)) }
    }

    @Test("only this port narrows the rule to the connection's protocol and port; once makes no rule")
    func onlyPortAndOnce() throws {
        let core = core()
        let id = try #require(alertID(core.decide(F.flow(port: 8443), presenter: .app)))
        try core.answer(AlertAnswer(alertID: id, action: .deny, remote: .host("www.example.com"), onlyPort: true))
        let rule = try #require(core.currentRules.first)
        #expect(rule.ports == .single(8443) && rule.transport == .tcp && rule.remote == .hosts(["www.example.com"]))
        let again = try #require(alertID(core.decide(F.flow(port: 443), presenter: .app)))
        try core.answer(AlertAnswer(alertID: again, action: .allow, remote: .any, lifetime: .once))
        #expect(core.currentRules.count == 1)
        #expect(core.drain().resolutions.last?.verdict == FlowVerdict(.allowed, .answered))
        #expect(alertID(core.decide(F.flow(port: 443), presenter: .app)) != nil, "asked again next time")
    }

    @Test("macOS drops a held UDP connection after 10 seconds: it's let go, the alert stays, and the answer decides the rest")
    func udpDeadline() throws {
        let core = core()
        let udp = F.flow(port: 443, transport: .udp)
        let id = try #require(alertID(core.decide(udp, presenter: .helper)))
        clock.advance(9)
        core.tick()
        #expect(core.drain().resolutions.isEmpty)
        clock.advance(1)
        core.tick()
        let expired = core.drain()
        #expect(expired.resolutions == [FlowResolution(flowID: udp.id, verdict: FlowVerdict(.denied, .expired), resume: false)])
        #expect(core.currentAlerts.first?.waitingCount == 0 && core.currentAlerts.first?.connectionCount == 1)
        let retry = F.flow(port: 443, transport: .udp)
        #expect(core.decide(retry, presenter: .helper) == .pause(alertID: id, isNew: false))
        clock.advance(60)
        try core.answer(AlertAnswer(alertID: id, action: .allow, remote: .host("www.example.com")))
        #expect(core.drain().resolutions.map(\.flowID) == [retry.id])
    }

    @Test("a held TCP connection waits as long as it takes")
    func tcpWaits() throws {
        let core = core()
        _ = try #require(alertID(core.decide(F.flow(), presenter: .helper)))
        clock.advance(3_600)
        core.tick()
        #expect(core.drain().resolutions.isEmpty && core.currentAlerts.count == 1)
    }

    @Test("with no one to ask, the fallback decides and lists a rule for review")
    func fallback() throws {
        for action in FallbackAction.allCases {
            let core = core(fallback: action)
            let decision = core.decide(F.flow(), presenter: nil)
            let rule = try #require(core.currentRules.first)
            #expect(rule.needsReview && rule.origin == .fallback && rule.action == action.action)
            #expect(rule.remote == .domains(["example.com"]) && rule.ports == .single(443) && rule.transport == .tcp)
            let verdict = FlowVerdict(action == .allow ? .allowed : .denied, .fallback, rule: rule.id)
            #expect(decision == (action == .allow ? .allow(verdict) : .deny(verdict)))
        }
    }

    @Test("an Ask rule with no one to ask falls back without making a rule")
    func askRuleFallback() {
        let ask = F.rule(.program(ProgramMatch(identity: F.safari)), action: .ask)
        let core = core([ask], fallback: .deny)
        #expect(core.decide(F.flow(), presenter: nil) == .deny(FlowVerdict(.denied, .fallback)))
        #expect(core.currentRules.count == 1)
        #expect(core.currentAlerts.isEmpty)
        #expect(alertID(core.decide(F.flow(), presenter: .helper)) != nil)
        #expect(core.currentAlerts.first?.askRuleID == ask.id)
    }

    @Test("the silent modes decide without asking and list a rule for review, which then decides alike connections")
    func silentModes() throws {
        for mode in [FilterMode.allowSilently, .denySilently] {
            let core = core(mode: mode)
            let decision = core.decide(F.flow(), presenter: .helper)
            let rule = try #require(core.currentRules.first)
            #expect(rule.needsReview && rule.origin == .silentMode && rule.useCount == 1)
            #expect(decision == (mode == .allowSilently ? .allow(FlowVerdict(.allowed, .silentMode, rule: rule.id))
                                    : .deny(FlowVerdict(.denied, .silentMode, rule: rule.id))))
            #expect(core.decide(F.flow(host: "cdn.example.com"), presenter: .helper) != decision, "the rule decides the next one")
            #expect(core.currentRules.count == 1)
        }
    }

    @Test("an incoming connection's review rule is about its address and this Mac's port")
    func incomingReviewRule() throws {
        let core = core(mode: .allowSilently)
        _ = core.decide(F.flow(app: SampleTraffic.sshd, host: nil, address: "192.168.1.20", port: 22, direction: .incoming), presenter: nil)
        let rule = try #require(core.currentRules.first)
        #expect(rule.direction == .incoming && rule.remote == .addresses(["192.168.1.20"]) && rule.ports == .single(22))
    }

    @Test("DNS lookups by macOS's resolver are never held or denied, whatever the rules")
    func resolverExempt() {
        let denyAll = F.rule(.any, action: .deny, direction: .both, priority: .override)
        let core = core([denyAll])
        let lookup = F.flow(app: SampleTraffic.mDNSResponder, host: nil, address: "9.9.9.9", port: 53, transport: .udp)
        #expect(core.decide(lookup, presenter: .helper) == .allow(.exempt))
        let tcpLookup = F.flow(app: SampleTraffic.mDNSResponder, host: nil, address: "9.9.9.9", port: 53, transport: .tcp)
        #expect(core.decide(tcpLookup, presenter: .helper) == .allow(.exempt))
        let other = F.flow(app: SampleTraffic.mDNSResponder, host: nil, address: "9.9.9.9", port: 443)
        #expect(core.decide(other, presenter: .helper) != .allow(.exempt))
        var impostor = SampleTraffic.syncTool
        impostor.path = "/usr/sbin/mDNSResponder"
        #expect(core.decide(F.flow(app: impostor, host: nil, address: "9.9.9.9", port: 53, transport: .udp), presenter: .helper) != .allow(.exempt))
    }

    @Test("with the filter off every connection is allowed; off for a while turns back on by itself")
    func filterSwitch() {
        let core = core([F.rule(.any, action: .deny)])
        var settings = core.currentSettings
        settings.filterSwitch = .offUntil(clock.now + 300)
        core.setSettings(settings)
        #expect(core.decide(F.flow(), presenter: .helper) == .allow(.filterOff))
        clock.advance(300)
        core.tick()
        #expect(core.currentSettings.filterSwitch == .on)
        #expect(core.drain().events.contains(.settings(core.currentSettings)))
        if case .deny = core.decide(F.flow(), presenter: .helper) {} else { Issue.record("the rules apply again") }
    }

    @Test("turning the filter off, or stopping asking, decides the waiting alerts")
    func settingsDecideAlerts() throws {
        let core = core()
        let a = F.flow()
        _ = core.decide(a, presenter: .helper)
        core.setSettings(FilterSettings(mode: .denySilently, hasChosenMode: true))
        let resolution = try #require(core.drain().resolutions.first)
        #expect(resolution.flowID == a.id && resolution.verdict.action == .denied && resolution.verdict.reason == .silentMode)
        #expect(core.currentRules.first?.needsReview == true)

        let other = self.core()
        _ = other.decide(F.flow(), presenter: .helper)
        other.setSettings(FilterSettings(mode: .ask, filterSwitch: .off, hasChosenMode: true))
        #expect(other.drain().resolutions.first?.verdict == .filterOff)
    }

    @Test("an alert unanswered for the time set is answered by itself, with a rule for review")
    func autoAnswer() throws {
        let core = core()
        var settings = core.currentSettings
        settings.autoAnswer = AutoAnswer(after: 30, action: .deny)
        core.setSettings(settings)
        _ = core.decide(F.flow(), presenter: .helper)
        clock.advance(29)
        core.tick()
        #expect(core.currentAlerts.count == 1)
        clock.advance(1)
        core.tick()
        #expect(core.currentAlerts.isEmpty)
        let rule = try #require(core.currentRules.first)
        #expect(rule.origin == .autoAnswer && rule.needsReview && rule.action == .deny)
        #expect(core.drain().resolutions.first?.verdict == FlowVerdict(.denied, .autoAnswered, rule: rule.id))
    }

    @Test("when whoever shows alerts goes, they move to whoever is left, or the fallback decides them")
    func reroute() {
        let core = core()
        _ = core.decide(F.flow(), presenter: .helper)
        core.reroute { _ in .app }
        #expect(core.currentAlerts.first?.presenter == .app)
        core.reroute { _ in nil }
        #expect(core.currentAlerts.isEmpty)
        #expect(core.currentRules.first?.origin == .fallback)
    }

    @Test("temporary rules: for a time, until the app quits, until logout, until restart")
    func lifetimes() throws {
        let instance = ProcessInstance(pid: 400, pidVersion: 7)
        let timed = F.rule(.any, .hosts(["timed.example"]), action: .deny, lifetime: .until(clock.now + 60))
        let quit = F.rule(.any, .hosts(["quit.example"]), action: .deny, lifetime: .untilQuit(instance, bootSession: "boot-1"))
        let logout = F.rule(.any, .hosts(["logout.example"]), action: .deny,
                            lifetime: .untilLogout(LoginSession(userID: 501, sessionID: "257"), bootSession: "boot-1"))
        let restart = F.rule(.any, .hosts(["restart.example"]), action: .deny, lifetime: .untilRestart(bootSession: "boot-1"))
        let stale = F.rule(.any, .hosts(["stale.example"]), action: .deny, lifetime: .untilRestart(bootSession: "boot-0"))
        let core = core([timed, quit, logout, restart, stale], mode: .allowSilently)
        #expect(Set(core.currentRules.map(\.id)) == [timed.id, quit.id, logout.id, restart.id], "a rule from an earlier boot goes at once")

        func denied(_ host: String, _ instance: ProcessInstance? = nil) -> Bool {
            if case .deny = core.decide(F.flow(host: host, instance: instance), presenter: .helper) { return true }
            return false
        }
        #expect(denied("quit.example", instance))
        #expect(!denied("quit.example", ProcessInstance(pid: 400, pidVersion: 8)), "another instance of the app isn't covered")
        clock.advance(60)
        #expect(!denied("timed.example"))
        environment.setRunning([])
        environment.setSessions([:])
        core.tick()
        #expect(!core.currentRules.contains { [timed.id, quit.id, logout.id].contains($0.id) })
        #expect(core.currentRules.contains { $0.id == restart.id })
        environment.bootSession = "boot-2"
        core.tick()
        #expect(!core.currentRules.contains { $0.id == restart.id })
    }

    @Test("an answer's lifetime becomes the rule's")
    func answerLifetimes() throws {
        let instance = ProcessInstance(pid: 400, pidVersion: 7)
        let expected: [(AlertLifetime, RuleLifetime)] = [
            (.fiveMinutes, .until(clock.now + 300)), (.oneHour, .until(clock.now + 3_600)), (.oneDay, .until(clock.now + 86_400)),
            (.untilQuit, .untilQuit(instance, bootSession: "boot-1")),
            (.untilLogout, .untilLogout(LoginSession(userID: 501, sessionID: "257"), bootSession: "boot-1")),
            (.untilRestart, .untilRestart(bootSession: "boot-1")), (.forever, .forever),
        ]
        for (choice, lifetime) in expected {
            let core = core()
            let id = try #require(alertID(core.decide(F.flow(instance: instance), presenter: .helper)))
            try core.answer(AlertAnswer(alertID: id, action: .allow, remote: .any, lifetime: choice), userID: 501)
            #expect(core.currentRules.first?.lifetime == lifetime, "\(choice)")
        }
    }

    @Test("when a program's code changes its rules stop applying, and the alert says so; accepting the change moves them over")
    func codeChanged() throws {
        let rule = F.rule(.program(ProgramMatch(identity: F.syncTool)), action: .allow)
        let core = core([rule], mode: .allowSilently)
        var changed = F.syncTool
        changed.cdhash = "beef00"
        let id = try #require(alertID(core.decide(F.flow(app: changed), presenter: .helper)), "asked even when silent")
        #expect(core.currentAlerts.first?.previousIdentity == F.syncTool)
        try core.answer(AlertAnswer(alertID: id, action: .deny, remote: .any, identity: .acceptChange))
        #expect(core.currentAlerts.isEmpty)
        #expect(core.currentRules.first?.process.program?.identity == changed)
        #expect(core.drain().resolutions.first?.verdict == FlowVerdict(.allowed, .rule, rule: rule.id))
    }

    @Test("denying a changed program adds a rule above every other; not checking matches it by path")
    func codeChangedChoices() throws {
        var changed = F.syncTool
        changed.cdhash = "beef00"
        let allow = F.rule(.program(ProgramMatch(identity: F.syncTool)), .hosts(["www.example.com"]), action: .allow)

        let core = core([allow])
        let id = try #require(alertID(core.decide(F.flow(app: changed), presenter: .helper)))
        try core.answer(AlertAnswer(alertID: id, action: .allow, remote: .any, identity: .denyAny))
        let deny = try #require(core.currentRules.first { $0.priority == .override })
        #expect(deny.action == .deny && deny.direction == .both && deny.origin == .identityChange)
        #expect(core.decide(F.flow(app: changed), presenter: .helper) == .deny(FlowVerdict(.denied, .rule, rule: deny.id)))

        let other = self.core([allow])
        let next = try #require(alertID(other.decide(F.flow(app: changed), presenter: .helper)))
        try other.answer(AlertAnswer(alertID: next, action: .allow, remote: .any, identity: .turnOffCheck))
        #expect(other.currentRules.first?.process.program?.checksIdentity == false)
        var again = F.syncTool
        again.cdhash = "cafe11"
        #expect(other.decide(F.flow(app: again), presenter: .helper) == .allow(FlowVerdict(.allowed, .rule, rule: allow.id)))
    }

    @Test("an alert's warnings: signature, translocation, international names, no host name")
    func warnings() {
        var translocated = F.syncTool
        translocated.path = "/private/var/folders/x/AppTranslocation/1234/d/Tool.app/Contents/MacOS/Tool"
        let warnings = FilterCore.warnings(for: F.flow(app: translocated, host: "xn--bcher-kva.example"), changed: nil)
        #expect(warnings == [.signature(.adHoc), .translocated, .internationalName("bücher.example")])
        #expect(FilterCore.warnings(for: F.flow(host: nil), changed: nil) == [.noHostname])
        #expect(FilterCore.warnings(for: F.flow(), changed: nil).isEmpty)
    }

    @Test("adding a rule decides the alerts it covers; rules that aren't valid are refused")
    func addRules() throws {
        let core = core()
        let a = F.flow()
        _ = core.decide(a, presenter: .helper)
        _ = core.drain()
        let deny = F.rule(.program(ProgramMatch(identity: F.safari)), action: .deny)
        try core.addRules([deny])
        #expect(core.drain().resolutions == [FlowResolution(flowID: a.id, verdict: FlowVerdict(.denied, .rule, rule: deny.id), resume: true)])
        #expect(throws: FilterCoreError.self) { try core.addRules([F.rule(.any, .addresses(["not an address"]))]) }
        #expect(throws: FilterCoreError.self) { try core.addRules([F.rule(.any, .hosts([]))]) }
        try core.addRules([deny])
        #expect(core.currentRules.count == 2 && Set(core.currentRules.map(\.id)).count == 2, "an added copy gets its own identifier")
    }

    @Test("open connections a rule now denies are cut off, whatever let them through; nothing else ends one")
    func reconsiderOpen() throws {
        // Safari may reach www.example.com for 5 minutes.
        let allowFor5 = F.rule(.program(ProgramMatch(identity: F.safari)), .hosts(["www.example.com"]), lifetime: .until(clock.now + 300))
        let core = core([allowFor5])
        let safari = F.flow(), curl = F.flow(app: F.curl, host: "downloads.example.org")
        let lookup = F.flow(app: SampleTraffic.mDNSResponder, host: nil, address: "9.9.9.9", port: 53, transport: .udp)
        #expect(core.reconsider([safari, curl, lookup]).isEmpty, "no rule denies them, and the mode ends none")

        // A rule denying curl: its connection is cut, and neither Safari's nor the resolver's lookup.
        let before = core.rulingGeneration
        let denyCurl = F.rule(.program(ProgramMatch(identity: F.curl)), action: .deny)
        try core.addRules([denyCurl, F.rule(.any, .addresses(["9.9.9.9"]), action: .deny, ports: .single(53))])
        #expect(core.rulingGeneration != before)
        #expect(core.reconsider([safari, curl, lookup]) == [curl.id: FlowVerdict(.denied, .rule, rule: denyCurl.id)])
        #expect(core.currentRules.first { $0.id == denyCurl.id }?.useCount == 1, "a cut counts as the rule's use")

        // Safari's Allow for 5 minutes ends, over a rule denying it: then its connection is cut too.
        let denySafari = F.rule(action: .deny)
        try core.addRules([denySafari])
        #expect(core.reconsider([safari]).isEmpty, "the Allow for this host decides first while it lasts")
        let beforeEnd = core.rulingGeneration
        clock.advance(300)
        core.tick()
        #expect(core.rulingGeneration != beforeEnd)
        #expect(core.reconsider([safari])[safari.id]?.ruleID == denySafari.id)

        // With the filter off, nothing is cut.
        var settings = core.currentSettings
        settings.filterSwitch = .off
        core.setSettings(settings)
        #expect(core.reconsider([safari, curl]).isEmpty)

        // The Allow rules a silent mode adds can't deny anything, so they don't ask for a look at what's open.
        settings.filterSwitch = .on
        settings.mode = .allowSilently
        core.setSettings(settings)
        let quiet = core.rulingGeneration
        if case .allow = core.decide(F.flow(app: F.webKit, host: "other.example.net"), presenter: .helper) {} else { Issue.record("allowed silently") }
        #expect(core.currentRules.contains { $0.needsReview && $0.action == .allow })
        #expect(core.rulingGeneration == quiet)
    }

    @Test("updating a rule keeps its use; deleting takes it away")
    func updateAndDelete() throws {
        let rule = F.rule(.any, action: .allow)
        let core = core([rule])
        _ = core.decide(F.flow(), presenter: .helper)
        var edited = rule
        edited.action = .deny
        edited.needsReview = false
        edited.useCount = 0
        clock.advance(10)
        try core.updateRules([edited])
        let stored = try #require(core.currentRules.first)
        #expect(stored.action == .deny && stored.useCount == 1 && stored.modified == clock.now)
        try core.deleteRules([rule.id])
        #expect(core.currentRules.isEmpty)
    }

    @Test("rules made silently stop at a limit, so a flood of connections can't grow them forever")
    func reviewLimit() {
        let reviewRules = (0..<FilterCore.reviewRuleLimit).map { index -> Rule in
            var rule = F.rule(.any, .hosts(["h\(index).example"]))
            rule.needsReview = true
            return rule
        }
        let core = core(reviewRules, mode: .allowSilently)
        #expect(core.decide(F.flow(), presenter: .helper) == .allow(FlowVerdict(.allowed, .silentMode)))
        #expect(core.currentRules.count == FilterCore.reviewRuleLimit)

        // Alerts decided without an answer (here by the auto-answer) stop at it too.
        let asking = self.core(reviewRules, mode: .ask)
        var settings = asking.currentSettings
        settings.autoAnswer = AutoAnswer(after: 30, action: .deny)
        asking.setSettings(settings)
        _ = asking.decide(F.flow(host: "flood.example"), presenter: .helper)
        clock.advance(30)
        asking.tick()
        #expect(asking.currentAlerts.isEmpty)
        #expect(asking.currentRules.count == FilterCore.reviewRuleLimit)
        #expect(asking.drain().resolutions.first?.verdict == FlowVerdict(.denied, .autoAnswered))
    }

    @Test("alerts waiting stop at a limit, so a flood of connections can't grow them forever; beyond it, the fallback decides")
    func alertLimit() {
        let core = core(fallback: .deny)
        for port in 1...UInt16(FilterCore.alertLimit) {
            guard case .pause = core.decide(F.flow(port: port), presenter: .helper) else {
                Issue.record("connection \(port) wasn't held")
                return
            }
        }
        #expect(core.currentAlerts.count == FilterCore.alertLimit)
        guard case let .deny(verdict) = core.decide(F.flow(port: 9_999), presenter: .helper) else {
            Issue.record("a connection past the limit was held")
            return
        }
        #expect(verdict.reason == .fallback)
        guard case .pause(_, isNew: false) = core.decide(F.flow(address: "192.0.2.11", port: 1), presenter: .helper) else {
            Issue.record("a connection like one waiting didn't join its alert")
            return
        }
        #expect(core.currentAlerts.count == FilterCore.alertLimit)
    }

    @Test("the filter stopping lets every held connection go by the fallback")
    func releaseAll() {
        let core = core(fallback: .deny)
        _ = core.decide(F.flow(), presenter: .helper)
        _ = core.decide(F.flow(host: "other.example"), presenter: .helper)
        core.releaseAll()
        let resolutions = core.drain().resolutions
        #expect(resolutions.count == 2 && resolutions.allSatisfy { $0.verdict == FlowVerdict(.denied, .fallback) })
        #expect(core.currentAlerts.isEmpty)
    }

    @Test("the messages for rules, settings and alerts round-trip")
    func messages() throws {
        let alert = PendingAlert(facts: F.flow(), firstSeen: F.t0, warnings: [.codeChanged(previous: F.syncTool), .internationalName("ü")],
                                 presenter: .helper)
        let rules = SampleTraffic.rules(now: F.t0)
        let settings = FilterSettings(mode: .ask, filterSwitch: .offUntil(F.t0), autoAnswer: AutoAnswer(after: 30, action: .allow))
        let requests: [FilterRequest] = [.rules, .addRules(rules), .updateRules(rules), .deleteRules([UUID()]), .settings,
                                         .setSettings(settings), .alerts,
                                         .answer(AlertAnswer(alertID: alert.id, action: .deny, remote: .domain("example.com"), onlyPort: true,
                                                             lifetime: .untilQuit, notes: "n", identity: .turnOffCheck))]
        for request in requests { #expect(try XPCCodec.decode(FilterRequest.self, from: XPCCodec.encode(request)) == request) }
        let responses: [FilterResponse] = [.rules(rules), .settings(settings), .alerts([alert])]
        for response in responses { #expect(try XPCCodec.decode(FilterResponse.self, from: XPCCodec.encode(response)) == response) }
        let events: [FilterEvent] = [.opened(F.flow(), .waiting), .verdict(UUID(), FlowVerdict(.denied, .rule, rule: UUID())),
                                     .rules(rules), .settings(settings), .alerts([alert])]
        #expect(try XPCCodec.decode([FilterEvent].self, from: XPCCodec.encode(events)) == events)
    }

    @Test("an alert offers any connection, the domain and the host; or the address when there's no name")
    func remoteChoices() {
        let named = PendingAlert(facts: F.flow(host: "www.example.com"), firstSeen: F.t0)
        #expect(named.remoteChoices == [.any, .domain("example.com"), .host("www.example.com")])
        #expect(named.defaultRemote(.domain) == .domain("example.com"))
        #expect(named.defaultRemote(.host) == .host("www.example.com"))
        let bare = PendingAlert(facts: F.flow(host: "example.com"), firstSeen: F.t0)
        #expect(bare.remoteChoices == [.any, .host("example.com")])
        #expect(bare.defaultRemote(.domain) == .host("example.com"))
        let unnamed = PendingAlert(facts: F.flow(host: nil, address: "192.0.2.9"), firstSeen: F.t0)
        #expect(unnamed.remoteChoices == [.any, .address("192.0.2.9")])
    }
}

/// How the Monitor keeps verdicts.
struct LedgerVerdictTests {
    typealias F = RuleFixtures

    @Test("a denied connection is closed as it's denied; a waiting one closes if it's denied later")
    func verdicts() throws {
        var ledger = TrafficLedger()
        let denied = F.flow(host: "a.example")
        let waiting = F.flow(host: "b.example")
        let rule = UUID()
        ledger.apply([.opened(denied, FlowVerdict(.denied, .rule, rule: rule)), .opened(waiting, .waiting)])
        #expect(ledger.flows[denied.id]?.isOpen == false)
        #expect(ledger.flows[waiting.id]?.isOpen == true)
        ledger.apply(.verdict(waiting.id, FlowVerdict(.denied, .expired)))
        #expect(ledger.flows[waiting.id]?.isOpen == false && ledger.flows[waiting.id]?.verdict.reason == .expired)
        let app = try #require(ledger.summaries().first)
        #expect(app.verdicts.denied == 2 && app.verdicts.allowed == 0 && app.verdicts.ruleIDs == [rule])
    }
}

/// How quickly a connection is decided with many rules.
struct DecisionBenchmarkTests {
    typealias F = RuleFixtures

    @Test("a connection is decided in well under 50 µs with 10,000 rules (the median of 2,000, the best of three rounds)")
    func tenThousandRules() {
        var random = SplitMix64(seed: 7)
        var rules: [Rule] = []
        // 200 apps with 40 rules each, and 2,000 rules for any process (a blocklist's worth of domains and addresses).
        for app in 0..<200 {
            let identity = ProcessIdentity(signingID: "com.example.app\(app)", teamID: "ABCDE12345", signer: .developerID,
                                           path: "/Applications/App\(app).app/Contents/MacOS/App\(app)", cdhash: "\(app)")
            for index in 0..<40 {
                let remote: RemoteMatch = switch index % 4 {
                case 0: .domains(["site\(index).example"])
                case 1: .hosts(["api\(index).example.net"])
                case 2: .addresses(["198.51.\(index).0/24"])
                default: .any
                }
                rules.append(F.rule(.program(ProgramMatch(identity: identity)), remote, action: index % 3 == 0 ? .deny : .allow,
                                    ports: index % 2 == 0 ? .single(443) : .any))
            }
        }
        for index in 0..<2_000 {
            rules.append(F.rule(.any, index % 5 == 0 ? .addresses(["203.0.\(index % 256).\(index / 256)"]) : .domains(["tracker\(index).example"]),
                                action: .deny))
        }
        #expect(rules.count == 10_000)
        let core = FilterCore(rules: rules, settings: FilterSettings(mode: .allowSilently, hasChosenMode: true),
                              environment: FixedEnvironment(), clock: { RuleFixtures.t0 })
        let flows = (0..<2_000).map { _ -> FlowFacts in
            let app = Int(random.next(in: 0...199))
            let identity = ProcessIdentity(signingID: "com.example.app\(app)", teamID: "ABCDE12345", signer: .developerID,
                                           path: "/Applications/App\(app).app/Contents/MacOS/App\(app)", cdhash: "\(app)")
            let site = Int(random.next(in: 0...39))
            return F.flow(app: identity, host: "www.site\(site).example", address: "198.51.\(site).7")
        }
        // The best of three rounds: the tests running alongside (the suites run in parallel) can slow one down.
        var best: [Double] = []
        for _ in 0..<3 {
            var times: [Double] = []
            for facts in flows {
                let start = DispatchTime.now().uptimeNanoseconds
                _ = core.decide(facts, presenter: .helper)
                times.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000)
            }
            times.sort()
            if best.isEmpty || times[times.count / 2] < best[best.count / 2] { best = times }
        }
        let median = best[best.count / 2]
        print("Deciding with 10,000 rules: median \(String(format: "%.1f", median)) µs, 99th percentile \(String(format: "%.1f", best[best.count * 99 / 100])) µs")
        #expect(median < 50)
    }
}

/// Rules made by GuardDog's app to last until a logout or a restart.
struct ClientLifetimeTests {
    typealias F = RuleFixtures

    @Test("the filter fills in the session and the boot a client couldn't tell: catches such a rule ending at once")
    func completesLifetimes() throws {
        let environment = FixedEnvironment(bootSession: "boot-7", sessions: [501: LoginSession(userID: 501, sessionID: "501-257")])
        let core = FilterCore(rules: [], settings: FilterSettings(mode: .ask, hasChosenMode: true), environment: environment, clock: { F.t0 })
        var logout = F.rule(.program(ProgramMatch(identity: F.safari)), .any, action: .deny)
        logout.lifetime = .untilLogout(LoginSession(userID: 501, sessionID: ""), bootSession: "")
        var restart = F.rule(.program(ProgramMatch(identity: F.terminal)), .any, action: .deny)
        restart.lifetime = .untilRestart(bootSession: "")
        try core.addRules([logout, restart])
        let rules = core.currentRules
        #expect(rules.first { $0.id == logout.id }?.lifetime == .untilLogout(LoginSession(userID: 501, sessionID: "501-257"), bootSession: "boot-7"))
        #expect(rules.first { $0.id == restart.id }?.lifetime == .untilRestart(bootSession: "boot-7"))
        if case .deny = core.decide(F.flow(), presenter: .app) {} else { Issue.record("the logout rule still decides") }
    }
}
