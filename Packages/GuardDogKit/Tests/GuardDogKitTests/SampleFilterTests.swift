import Foundation
import Testing
@testable import GuardDogKit

/// The sample filter: the sample traffic answering as GuardDog's network filter would, for the app's sample mode and for
/// tests that need a filter to ask.
struct SampleFilterTests {
    /// Who asks: the person running the tests, as the app's sample is asked by the person running it.
    static let person = getuid()

    /// A sample filter whose traffic has started at `now`.
    static func started(at now: Date = Date()) -> SampleFilter {
        let filter = SampleFilter(now: now)
        filter.start(now: now)
        return filter
    }

    static func rules(_ filter: SampleFilter) -> [Rule] {
        guard case let .rules(rules) = filter.answer(.rules, userID: person) else { return [] }
        return rules
    }

    static func library(_ filter: SampleFilter) -> RuleLibrary? {
        guard case let .library(library) = filter.answer(.library, userID: person) else { return nil }
        return library
    }

    /// curl denied www.example.org: a rule for everyone's programs.
    static func rule() -> Rule {
        Rule(process: .program(ProgramMatch(identity: SampleTraffic.curl)), remote: .hosts(["www.example.org"]), action: .deny)
    }

    @Test("starting gives the filter's status, with the sample's first connections seen and listed: catches a sample that starts empty")
    func start() {
        let now = Date()
        let filter = SampleFilter(now: now)
        let status = filter.start(now: now)
        #expect(status.connectionsSeen > 0 && status.startedAt == now && status.identity == .working)
        guard case let .status(asked) = filter.answer(.status, userID: Self.person, now: now),
              case let .snapshot(records) = filter.answer(.snapshot, userID: Self.person, now: now) else {
            Issue.record("no status or snapshot")
            return
        }
        #expect(asked.connectionsSeen == status.connectionsSeen)
        #expect(!records.isEmpty)
        #expect(filter.tick(now: now.addingTimeInterval(1)).contains { if case .traffic = $0 { true } else { false } })
    }

    @Test("rules added are listed with the sample's own, and sent on as a change: catches a change answered ok but not kept")
    func addRules() {
        let filter = Self.started()
        let before = Self.rules(filter)
        let rule = Self.rule()
        #expect(filter.answer(.addRules([rule]), userID: Self.person) == .ok)
        let after = Self.rules(filter)
        #expect(after.count == before.count + 1)
        #expect(after.contains { $0.id == rule.id && $0.action == .deny && $0.remote == .hosts(["www.example.org"]) })
        #expect(filter.drained().contains { if case let .rules(rules) = $0 { rules.contains { $0.id == rule.id } } else { false } })
    }

    @Test("settings set are answered back as they were set: catches a change lost on the way")
    func settingsRoundTrip() {
        let filter = Self.started()
        guard case var .settings(settings) = filter.answer(.settings, userID: Self.person) else {
            Issue.record("no settings")
            return
        }
        settings.mode = .denySilently
        settings.historyRetention = .year
        settings.alertPreselectsPort.toggle()
        #expect(filter.answer(.setSettings(settings), userID: Self.person) == .ok)
        #expect(filter.answer(.settings, userID: Self.person) == .settings(settings))
    }

    @Test("a profile saved is in the library, and gone once deleted: catches a library answered from before the change")
    func profiles() {
        let filter = Self.started()
        let profile = Profile(name: "Travelling", mode: .denySilently)
        #expect(filter.answer(.saveProfile(profile), userID: Self.person) == .ok)
        #expect(Self.library(filter)?.profiles.contains { $0.id == profile.id && $0.name == "Travelling" } == true)
        #expect(filter.answer(.deleteProfile(profile.id), userID: Self.person) == .ok)
        #expect(Self.library(filter)?.profiles.contains { $0.id == profile.id } == false)
    }

    @Test("once started, the history, log, chart and widgets' figures have the sample's traffic: catches a Monitor with nothing to show")
    func history() {
        let now = Date()
        let filter = Self.started(at: now)
        for second in 1...3 { _ = filter.tick(now: now.addingTimeInterval(Double(second))) }
        let later = now.addingTimeInterval(3)
        let hour = DateInterval(start: later.addingTimeInterval(-3_600), end: later)
        guard case let .history(hosts) = filter.answer(.history(HistoryQuery(interval: hour)), userID: Self.person, now: later),
              case let .log(log) = filter.answer(.log(LogQuery(interval: hour)), userID: Self.person, now: later),
              case let .chart(chart) = filter.answer(.chart(ChartQuery(interval: hour, step: 60)), userID: Self.person, now: later),
              case let .summary(summary) = filter.answer(.summary, userID: Self.person, now: later) else {
            Issue.record("the history isn't answered")
            return
        }
        #expect(!hosts.isEmpty)
        #expect(!log.isEmpty)
        #expect(chart.contains { $0.counts.received > 0 })
        #expect(summary.connections > 0 && summary.received > 0 && summary.dnsLookups != nil)
    }

    @Test("a change Settings ▸ Security locks waits for an administrator, and goes through once one unlocks: catches a lock that never opens, or never closes")
    func locked() {
        let now = Date()
        let filter = Self.started(at: now)
        guard case var .settings(settings) = filter.answer(.settings, userID: Self.person, now: now) else {
            Issue.record("no settings")
            return
        }
        // Changing the lock itself always takes an administrator.
        settings.security.locksRules = true
        guard case .locked = filter.answer(.setSettings(settings), userID: Self.person, now: now) else {
            Issue.record("the lock changed without an administrator")
            return
        }
        #expect(filter.answer(.unlock(Data()), userID: Self.person, now: now) == .failure("macOS didn’t confirm an administrator’s authorization."))
        #expect(filter.answer(.unlock(Data([1, 2, 3])), userID: Self.person, now: now) == .access(unlockedUntil: now.addingTimeInterval(AdminLock.unlockedFor)))
        #expect(filter.answer(.setSettings(settings), userID: Self.person, now: now) == .ok)
        #expect(filter.answer(.lock, userID: Self.person, now: now) == .access(unlockedUntil: nil))

        let rule = Self.rule()
        guard case .locked = filter.answer(.addRules([rule]), userID: Self.person, now: now) else {
            Issue.record("a locked change went through")
            return
        }
        #expect(!Self.rules(filter).contains { $0.id == rule.id })
        #expect(filter.answer(.unlock(Data([1])), userID: Self.person, now: now) == .access(unlockedUntil: now.addingTimeInterval(AdminLock.unlockedFor)))
        #expect(filter.answer(.addRules([rule]), userID: Self.person, now: now) == .ok)
        #expect(Self.rules(filter).contains { $0.id == rule.id })
        // An administrator's say-so lasts a while from the last locked change, then runs out.
        guard case .locked = filter.answer(.deleteRules([rule.id]), userID: Self.person, now: now.addingTimeInterval(AdminLock.unlockedFor + 1)) else {
            Issue.record("the unlocking never ran out")
            return
        }
    }

    @Test("the guarddog command reads freely; its changes wait for an administrator unless Settings ▸ Security lets it make them without asking, and root's never wait: catches the sample answering the command line unlike the filter")
    func commandLine() {
        let now = Date()
        let filter = Self.started(at: now)
        let rule = Self.rule()
        guard case .status = filter.answer(.status, userID: Self.person, role: .commandLine, now: now),
              case .rules = filter.answer(.rules, userID: Self.person, role: .commandLine, now: now) else {
            Issue.record("the command line couldn't read the rules")
            return
        }
        #expect(filter.answer(.addRules([rule]), userID: Self.person, role: .commandLine, now: now) == .locked(ChangeKind.rules.prompt))
        #expect(filter.answer(.addRules([rule]), userID: Self.person, role: .app, now: now) == .ok, "the app isn't asked")
        #expect(filter.answer(.deleteRules([rule.id]), userID: 0, role: .commandLine, now: now) == .ok, "root isn't asked")
        #expect(filter.answer(.access, userID: 0, role: .commandLine, now: now) == .access(unlockedUntil: .distantFuture))

        _ = filter.answer(.unlock(Data([1])), userID: Self.person, role: .commandLine, now: now)
        #expect(filter.answer(.addRules([rule]), userID: Self.person, role: .commandLine, now: now) == .ok)
        _ = filter.answer(.lock, userID: Self.person, role: .commandLine, now: now)

        guard case var .settings(settings) = filter.answer(.settings, userID: Self.person, now: now) else {
            Issue.record("no settings")
            return
        }
        settings.security.allowsCommandLine = true
        _ = filter.answer(.setSettings(settings), userID: 0, now: now)
        #expect(filter.answer(.deleteRules([rule.id]), userID: Self.person, role: .commandLine, now: now) == .ok)
        #expect(!Self.rules(filter).contains { $0.id == rule.id })
    }

    @Test("the sample has three backups of its own, newest first, and puts one back by its name: catches a Backups list with nothing to restore")
    func backups() {
        let filter = Self.started()
        guard case let .backups(list) = filter.answer(.backups, userID: Self.person) else {
            Issue.record("no backups")
            return
        }
        #expect(list.count == 3)
        #expect(list.map(\.created) == list.map(\.created).sorted(by: >))
        #expect(list.allSatisfy { $0.name.hasPrefix("GuardDog ") && $0.name.hasSuffix(".guarddogbackup") })
        if let newest = list.first {
            #expect(filter.answer(.restoreBackup(newest.name, authorization: Data([1])), userID: Self.person) == .ok)
        }
        #expect(filter.answer(.restoreBackup("GuardDog 2000-01-01.guarddogbackup", authorization: Data([1])), userID: Self.person)
                    == .failure(BackupError.noSuchBackup.localizedDescription))
    }

    @Test("the DNS proxy answers with its status and its servers' tests: catches a DNS page with nothing to show")
    func dnsStatus() {
        let filter = Self.started()
        guard case let .dnsStatus(report) = filter.answer(.dnsStatus, userID: Self.person) else {
            Issue.record("no DNS status")
            return
        }
        #expect(report.isRunning && report.state != .off)
        #expect(report.servers.count == SampleTraffic.dnsSettings.servers.count)
        #expect(report.lookups > 0)
        let server = SampleTraffic.dnsSettings.servers[0]
        #expect(filter.answer(.testDNS(server), userID: Self.person) == .dnsTest(SampleTraffic.dnsTest(server)))
    }

    @Test("a stopped capture's last batch comes after the answer, once: catches a capture that never ends, or ends twice")
    func captureEnds() {
        let filter = Self.started()
        let capture = CaptureRequest(target: CaptureTarget(SampleTraffic.safari))
        let ended = FilterEvent.capture(CaptureBatch(captureID: capture.id, chunks: [], ended: true))
        #expect(filter.answer(.startCapture(capture), userID: Self.person) == .ok)
        #expect(filter.takeFollowUp().isEmpty)
        #expect(filter.answer(.stopCapture(capture.id), userID: Self.person) == .ok)
        #expect(filter.takeFollowUp() == [ended])
        #expect(filter.takeFollowUp().isEmpty)
        #expect(filter.answer(.stopCapture(capture.id), userID: Self.person) == .failure("That capture isn’t running."))

        // Left untaken, it comes first with what the next change did.
        let again = CaptureRequest(target: CaptureTarget(SampleTraffic.safari))
        _ = filter.answer(.startCapture(again), userID: Self.person)
        _ = filter.answer(.stopCapture(again.id), userID: Self.person)
        #expect(filter.drained().first == .capture(CaptureBatch(captureID: again.id, chunks: [], ended: true)))
        #expect(filter.takeFollowUp().isEmpty)
    }
}
