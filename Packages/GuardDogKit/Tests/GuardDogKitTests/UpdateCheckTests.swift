import Foundation
import Testing
@testable import GuardDogKit

/// When GuardDog Helper checks GitHub for a new version of GuardDog, and what it does about one.
struct UpdateScheduleTests {
    static let t0 = Date(timeIntervalSince1970: 1_765_280_000)
    static let hour: TimeInterval = 60 * 60

    @Test("the first check is due at once, as GuardDog Helper starts, and is the startup one")
    func startup() {
        let schedule = UpdateSchedule()
        #expect(schedule.nextCheck == nil)
        #expect(schedule.isDue(at: Self.t0))
        #expect(schedule.kind == .startup)
    }

    @Test("after GitHub answers, the next check is a day later and is a day's: catches a day counted from GuardDog Helper starting")
    func daily() {
        var schedule = UpdateSchedule()
        schedule.answered(at: Self.t0)
        #expect(schedule.nextCheck == Self.t0.addingTimeInterval(UpdateSchedule.day))
        #expect(!schedule.isDue(at: Self.t0.addingTimeInterval(23 * Self.hour)))
        #expect(schedule.isDue(at: Self.t0.addingTimeInterval(24 * Self.hour)))
        #expect(schedule.kind == .daily)
        // Each answer starts the day again.
        let later = Self.t0.addingTimeInterval(25 * Self.hour)
        schedule.answered(at: later)
        #expect(schedule.nextCheck == later.addingTimeInterval(UpdateSchedule.day))
        #expect(!schedule.isDue(at: later.addingTimeInterval(Self.hour)))
    }

    @Test("a Mac that slept through the day is due on waking; one that slept less isn't")
    func waking() {
        var schedule = UpdateSchedule()
        schedule.answered(at: Self.t0)
        #expect(schedule.isDue(at: Self.t0.addingTimeInterval(3 * UpdateSchedule.day)))
        #expect(!schedule.isDue(at: Self.t0.addingTimeInterval(8 * Self.hour)))
    }

    @Test("a check GitHub doesn't answer is tried again an hour later, as the same kind: catches an offline login losing the startup check's kind")
    func unanswered() {
        var schedule = UpdateSchedule()
        schedule.failed(at: Self.t0)
        #expect(schedule.nextCheck == Self.t0.addingTimeInterval(Self.hour))
        #expect(!schedule.isDue(at: Self.t0.addingTimeInterval(30 * 60)))
        #expect(schedule.isDue(at: Self.t0.addingTimeInterval(Self.hour)))
        #expect(schedule.kind == .startup, "the retry of the startup check still only shows")
        let answered = Self.t0.addingTimeInterval(Self.hour)
        schedule.answered(at: answered)
        #expect(schedule.lastFailure == nil && schedule.nextCheck == answered.addingTimeInterval(UpdateSchedule.day))
        schedule.failed(at: answered.addingTimeInterval(UpdateSchedule.day))
        #expect(schedule.kind == .daily, "the retry of a day's check still asks")
        #expect(schedule.nextCheck == answered.addingTimeInterval(UpdateSchedule.day + Self.hour))
    }

    @Test("a clock set back past the last check makes one due at once, rather than a day and more later")
    func clockSetBack() {
        var schedule = UpdateSchedule()
        schedule.answered(at: Self.t0)
        #expect(schedule.isDue(at: Self.t0.addingTimeInterval(-2 * Self.hour)))
    }

    @Test("a shorter day, for debug runs: the retry is never longer than the day")
    func shorterDay() {
        var schedule = UpdateSchedule(interval: 30)
        #expect(schedule.retryDelay == 30)
        schedule.answered(at: Self.t0)
        #expect(schedule.isDue(at: Self.t0.addingTimeInterval(30)))
    }

    @Test("a day's check that finds a new version asks, one question at a time; the startup check only shows it; no new version, nothing")
    func responses() {
        #expect(UpdateSchedule.response(to: .daily, found: true, isAsking: false) == .ask)
        #expect(UpdateSchedule.response(to: .daily, found: true, isAsking: true) == .show)
        #expect(UpdateSchedule.response(to: .startup, found: true, isAsking: false) == .show)
        #expect(UpdateSchedule.response(to: .startup, found: false, isAsking: false) == .nothing)
        #expect(UpdateSchedule.response(to: .daily, found: false, isAsking: true) == .nothing)
    }

    @Test("Check for Updates… always asks about a new version, even while the question is open: catches a click that seems to do nothing")
    func manualResponses() {
        #expect(UpdateSchedule.response(to: .manual, found: true, isAsking: false) == .ask)
        #expect(UpdateSchedule.response(to: .manual, found: true, isAsking: true) == .ask)
        #expect(UpdateSchedule.response(to: .manual, found: false, isAsking: false) == .nothing)
    }

    static func manifest(_ version: String, url: String = "https://github.com/StaticPrime/GuardDog/releases/download/v9/GuardDog.pkg",
                         minimumSystemVersion: String? = nil) -> Data {
        var object: [String: Any] = ["version": version, "url": url, "size": 3_795_190, "sha256": String(repeating: "ab", count: 32)]
        if let minimumSystemVersion { object["minimumSystemVersion"] = minimumSystemVersion }
        return try! JSONSerialization.data(withJSONObject: object)
    }

    @Test("update.json read as GuardDog's app reads it: a newer version, none for the same or an older one or one needing a newer macOS")
    func reading() throws {
        let sonoma = OperatingSystemVersion(majorVersion: 14, minorVersion: 6, patchVersion: 0)
        #expect(try UpdateCheck.newerVersion(in: Self.manifest("1.0.2"), over: "1.0.1", system: sonoma) == "1.0.2")
        #expect(try UpdateCheck.newerVersion(in: Self.manifest("1.10.0"), over: "1.9", system: sonoma) == "1.10.0")
        #expect(try UpdateCheck.newerVersion(in: Self.manifest("1.0.1"), over: "1.0.1", system: sonoma) == nil)
        #expect(try UpdateCheck.newerVersion(in: Self.manifest("1.0.0"), over: "1.0.1", system: sonoma) == nil)
        #expect(try UpdateCheck.newerVersion(in: Self.manifest("2.0", minimumSystemVersion: "15.0"), over: "1.0.1", system: sonoma) == nil)
    }

    @Test("unusable update information is a check that went unanswered: catches an installer from elsewhere counting as an update")
    func unusable() throws {
        #expect(throws: (any Error).self) { try UpdateCheck.newerVersion(in: Data("<html>".utf8), over: "1.0.1") }
        #expect(throws: (any Error).self) {
            try UpdateCheck.newerVersion(in: Self.manifest("9.0", url: "https://downloads.example.net/GuardDog.pkg"), over: "1.0.1")
        }
        #expect(throws: (any Error).self) { try UpdateCheck.newerVersion(in: Self.manifest("9.0"), over: "") }
        // A test server on this Mac, as debug runs give with -UpdateFeedURL.
        #expect(try UpdateCheck.newerVersion(in: Self.manifest("9.0", url: "http://127.0.0.1:8765/GuardDog.pkg"), over: "1.0.1",
                                             trustedHosts: ["127.0.0.1", "github.com"]) == "9.0")
    }
}

/// The rules that let GuardDog and GuardDog Helper reach GitHub for the update check, whatever the mode.
struct UpdateCheckRuleTests {
    typealias F = RuleFixtures
    let clock = TestClock()

    static let app = FactoryRules.guardDog(teamID: "TEAM")
    static let helper = FactoryRules.guardDogHelper(teamID: "TEAM")

    func core(_ rules: [Rule], mode: FilterMode = .ask) -> FilterCore {
        let clock = clock
        return FilterCore(rules: rules, settings: FilterSettings(mode: mode, hasChosenMode: true),
                          environment: FixedEnvironment(sessions: [501: LoginSession(userID: 501, sessionID: "257")]), clock: { clock.now })
    }

    static func allowed(_ decision: CoreDecision) -> Bool {
        if case .allow = decision { return true }
        return false
    }

    static func update(_ identity: ProcessIdentity, host: String = "github.com", port: UInt16 = 443) -> FlowFacts {
        F.flow(app: identity, host: host, address: "140.82.121.4", port: port)
    }

    @Test("GuardDog Helper's update check reaches GitHub without an alert, and while denying silently: catches the app's rule taken to cover it")
    func helperCovered() {
        let rules = FactoryRules.all(teamID: "TEAM", now: F.t0)
        #expect(rules.contains { $0.id == FactoryRules.helperUpdateCheckID && $0.origin == .factory })
        for mode in [FilterMode.ask, .denySilently] {
            let core = core(rules, mode: mode)
            for identity in [Self.app, Self.helper] {
                #expect(Self.allowed(core.decide(Self.update(identity), presenter: .helper)), "\(identity.displayName) in \(mode)")
                #expect(Self.allowed(core.decide(Self.update(identity, host: "release-assets.githubusercontent.com"), presenter: .helper)))
            }
            // Only GitHub, only HTTPS.
            #expect(!Self.allowed(core.decide(Self.update(Self.helper, host: "www.example.com"), presenter: .helper)))
            #expect(!Self.allowed(core.decide(Self.update(Self.helper, port: 80), presenter: .helper)))
        }
        // GuardDog's own rule covers the helper inside it too, as one of the app's programs; the helper keeps its own.
        let appRule = rules.first { $0.id == FactoryRules.updateCheckID }
        #expect(appRule?.matchScore(Self.update(Self.app)) != nil)
        #expect(appRule?.matchScore(Self.update(Self.helper)) != nil)
        #expect(rules.first { $0.id == FactoryRules.helperUpdateCheckID }?.matchScore(Self.update(Self.helper)) != nil)
    }

    @Test("a different developer's program named like GuardDog Helper isn't let through")
    func otherTeam() {
        let core = core(FactoryRules.all(teamID: "TEAM", now: F.t0), mode: .denySilently)
        let impostor = FactoryRules.guardDogHelper(teamID: "OTHER")
        #expect(!Self.allowed(core.decide(Self.update(impostor), presenter: .helper)))
    }

    @Test("a set of rules from before GuardDog Helper checked gains its rule, signed by the same team and on or off as GuardDog's, kept on disk")
    func joinsOlderSet() throws {
        let older = FactoryRules.all(teamID: "TEAM", now: F.t0).filter { $0.id != FactoryRules.helperUpdateCheckID }
        let core = core(older, mode: .denySilently)
        let joined = try #require(core.currentRules.first { $0.id == FactoryRules.helperUpdateCheckID })
        #expect(joined.process.program?.identity.key == Self.helper.key && joined.isEnabled && joined.origin == .factory)
        #expect(Self.allowed(core.decide(Self.update(Self.helper), presenter: .helper)))
        #expect(core.takeChanges().rules?.contains { $0.id == FactoryRules.helperUpdateCheckID } == true, "kept on disk")

        // GuardDog's own turned off: the helper's joins turned off too.
        let off = older.map { rule -> Rule in
            var rule = rule
            if rule.id == FactoryRules.updateCheckID { rule.isEnabled = false }
            return rule
        }
        #expect(self.core(off).currentRules.first { $0.id == FactoryRules.helperUpdateCheckID }?.isEnabled == false)
    }

    @Test("nothing joins a new set, one that has the rule, or one whose update check was deleted; a backup from before gains it on restore")
    func joinsOnlyOlderSets() {
        #expect(core([]).currentRules.isEmpty)
        let all = FactoryRules.all(teamID: "TEAM", now: F.t0)
        let current = core(all)
        #expect(current.currentRules.count == all.count)
        #expect(current.takeChanges().rules == nil, "nothing written for a set that has every rule")
        let deleted = all.filter { $0.id != FactoryRules.helperUpdateCheckID && $0.id != FactoryRules.updateCheckID }
        #expect(!core(deleted).currentRules.contains { $0.id == FactoryRules.helperUpdateCheckID })

        var backup = current.backup(appVersion: "1.0.1")
        backup.rules.removeAll { $0.id == FactoryRules.helperUpdateCheckID }
        let restored = core(deleted)
        restored.restore(backup)
        #expect(restored.currentRules.filter { $0.id == FactoryRules.helperUpdateCheckID }.count == 1)
    }
}
