import Foundation
import Testing
@testable import GuardDogKit

/// The widgets' figures: what the history gives for the last day and hour, the DNS proxy's day, and what a widget may
/// ask of the filter.
struct ActivitySummaryTests {
    final class Clock: @unchecked Sendable {
        var now: Date
        init(_ now: Date) { self.now = now }
    }

    /// A Monday at noon, on a minute and an hour.
    static let t0 = Date(timeIntervalSince1970: 1_767_614_400)

    /// Writes one connection: its start, its verdict, and its traffic in the minute it started.
    static func record(_ store: HistoryStore, _ facts: FlowFacts, _ verdict: FlowVerdict, sent: UInt64 = 0, received: UInt64 = 0,
                       now: Date) throws {
        var recorder = HistoryRecorder()
        recorder.started(facts, verdict: verdict)
        if verdict.action != .denied {
            recorder.traffic(facts.id, received: received, sent: sent, at: facts.started.addingTimeInterval(1), closed: true)
        }
        try store.write(recorder.takeBatch(now: now))
    }

    static let denied = FlowVerdict(.denied, .rule, rule: UUID())
    static let blocklisted = FlowVerdict(.denied, .blocklist, rule: nil)
    static let allowed = FlowVerdict(.allowed, .rule, rule: UUID())

    @Test("the day adds up the last 24 hours to the minute: catches a day that counts what's older, or reads the hours")
    func dayTotals() throws {
        let now = Self.t0 + 30
        let clock = Clock(now)
        let store = try HistoryStore(file: nil) { clock.now }
        // Inside the day: its first minute, and now.
        try Self.record(store, Fixtures.flow(host: "a.example.com", address: "192.0.2.1", started: now - 86_400 + 31), Self.allowed,
                        sent: 100, received: 1_000, now: now)
        try Self.record(store, Fixtures.flow(host: "b.example.com", address: "192.0.2.2", started: now - 5), Self.allowed,
                        sent: 20, received: 200, now: now)
        // Just outside: the minute before the day's first.
        try Self.record(store, Fixtures.flow(host: "c.example.com", address: "192.0.2.3", started: now - 86_400 - 60), Self.allowed,
                        sent: 7_000, received: 70_000, now: now)
        try Self.record(store, Fixtures.flow(host: "d.example.net", address: "192.0.2.4", started: now - 600), Self.denied, now: now)

        let glance = try store.glance(at: now)
        #expect(glance.day.sent == 120 && glance.day.received == 1_200)
        #expect(glance.day.connections == 3 && glance.day.denied == 1)
    }

    @Test("the last hour is 60 minutes, oldest first, ending with the minute going on: catches a chart that's off by a step")
    func lastHour() throws {
        let now = Self.t0 + 45
        let clock = Clock(now)
        let store = try HistoryStore(file: nil) { clock.now }
        try Self.record(store, Fixtures.flow(host: "now.example.com", address: "192.0.2.1", started: Self.t0 + 10), Self.allowed,
                        sent: 1, received: 10, now: now)
        try Self.record(store, Fixtures.flow(host: "early.example.com", address: "192.0.2.2", started: Self.t0 - 59 * 60 + 5), Self.allowed,
                        sent: 2, received: 20, now: now)
        try Self.record(store, Fixtures.flow(host: "old.example.com", address: "192.0.2.3", started: Self.t0 - 60 * 60 + 5), Self.allowed,
                        sent: 4, received: 40, now: now)

        let hour = try store.glance(at: now).lastHour
        #expect(hour.count == ActivitySummary.hourSteps)
        #expect(hour.first?.start == Self.t0 - 59 * 60 && hour.last?.start == Self.t0)
        #expect(hour.last?.counts.received == 10)
        #expect(hour.first?.counts.received == 20)
        #expect(hour.reduce(0) { $0 + $1.counts.received } == 30)
    }

    @Test("blocklist denials are counted apart, and the latest denials come newest first: catches allowed ones listed, or a blocklist count that takes rules too")
    func denials() throws {
        let now = Self.t0
        let clock = Clock(now)
        let store = try HistoryStore(file: nil) { clock.now }
        for minute in 1...10 {
            let verdict = minute.isMultiple(of: 2) ? Self.blocklisted : Self.denied
            try Self.record(store, Fixtures.flow(host: "host\(minute).example.net", address: "192.0.2.\(minute)", started: now - Double(minute) * 60),
                            verdict, now: now)
        }
        try Self.record(store, Fixtures.flow(host: "fine.example.com", address: "192.0.2.50", started: now - 30), Self.allowed, now: now)
        // A blocklist denial from two days ago isn't in the day.
        try Self.record(store, Fixtures.flow(host: "old.example.net", address: "192.0.2.60", started: now - 2 * 86_400), Self.blocklisted, now: now)

        let glance = try store.glance(at: now)
        #expect(glance.blockedByBlocklists == 5)
        #expect(glance.day.denied == 10)
        #expect(glance.recentDenials.count == ActivitySummary.recentLimit)
        #expect(glance.recentDenials.map(\.remote) == (1...8).map { "host\($0).example.net" })
        #expect(glance.recentDenials.map(\.byBlocklist) == (1...8).map { $0.isMultiple(of: 2) })
        let first = try #require(glance.recentDenials.first)
        #expect(first.app == "Safari" && first.appPath == "/Applications/Safari.app" && first.hostID.hasSuffix("|host1.example.net"))
        #expect(!first.isIncoming && first.at == now - 60)
    }

    @Test("with other people's connections hidden, the figures leave them out: catches a widget showing what the Monitor hides")
    func hidesOthers() throws {
        let now = Self.t0
        let clock = Clock(now)
        let store = try HistoryStore(file: nil) { clock.now }
        var mine = Fixtures.flow(host: "mine.example.com", address: "192.0.2.1", started: now - 120)
        mine.userID = 501
        var theirs = Fixtures.flow(app: Fixtures.terminal, host: "theirs.example.net", address: "192.0.2.2", started: now - 60)
        theirs.userID = 502
        try Self.record(store, mine, Self.allowed, sent: 10, received: 100, now: now)
        try Self.record(store, theirs, Self.blocklisted, now: now)

        let everyone = try store.glance(at: now)
        #expect(everyone.day.connections == 2 && everyone.blockedByBlocklists == 1 && everyone.recentDenials.count == 1)
        let own = try store.glance(at: now, hidingOthersFrom: 501)
        #expect(own.day.connections == 1 && own.day.received == 100)
        #expect(own.blockedByBlocklists == 0 && own.recentDenials.isEmpty)
    }

    @Test("the state comes from the settings: the profile's mode wins, and the lock is said: catches a widget offering a mode a profile sets")
    func describesState() throws {
        let profile = Profile(name: "Work", mode: .denySilently)
        let library = RuleLibrary(profiles: [profile])
        var settings = FilterSettings(mode: .ask)
        var summary = ActivitySummary(madeAt: Self.t0)
        summary.describe(settings, library: library)
        #expect(summary.mode == .ask && summary.profileName == nil && !summary.profileSetsMode && !summary.switchingLocked)

        settings.activeProfileID = profile.id
        settings.filterSwitch = .offUntil(Self.t0 + 300)
        settings.security.locksSwitching = true
        summary.describe(settings, library: library)
        #expect(summary.mode == .denySilently && summary.profileName == "Work" && summary.profileSetsMode && summary.switchingLocked)
        #expect(!summary.isOn(at: Self.t0) && summary.isOn(at: Self.t0 + 300))
    }

    @Test("a summary from a glance keeps blocklist denials within the denied, and says the split and peak: catches a ring over 100%")
    func summaryMaths() throws {
        let hour = [ChartBucket(start: Self.t0, counts: HistoryCounts(sent: 50, received: 400)),
                    ChartBucket(start: Self.t0 + 60, counts: HistoryCounts(sent: 900, received: 10))]
        let glance = HistoryGlance(madeAt: Self.t0, day: HistoryCounts(sent: 250, received: 750, connections: 9, denied: 3),
                                   blockedByBlocklists: 5, recentDenials: [], lastHour: hour)
        let summary = ActivitySummary(glance: glance, sendRate: -3, receiveRate: 12.5, dns: (lookups: 40, blocked: 2),
                                      settings: FilterSettings(mode: .allowSilently), library: RuleLibrary())
        #expect(summary.blockedByBlocklists == 3)
        #expect(summary.total == 1_000 && summary.sentShare == 0.25)
        #expect(summary.lastHourPeak == 900)
        #expect(summary.sendRate == 0 && summary.receiveRate == 12.5)
        #expect(summary.dnsLookups == 40 && summary.dnsBlocked == 2 && summary.mode == .allowSilently)
        #expect(ActivitySummary(madeAt: Self.t0).sentShare == nil)

        let off = ActivitySummary(glance: glance, sendRate: 0, receiveRate: 0, dns: nil, settings: FilterSettings(), library: RuleLibrary())
        #expect(off.dnsLookups == nil && off.dnsBlocked == nil)
        // It goes over XPC.
        #expect(try XPCCodec.decode(FilterResponse.self, from: XPCCodec.encode(FilterResponse.summary(summary))) == .summary(summary))
    }

    @Test("the DNS day adds up what the total rose by, over 24 hours: catches a restart counted as a fall, or old lookups kept")
    func rollingTally() {
        var tally = RollingTally()
        tally.note(total: 0, at: Self.t0)
        tally.note(total: 40, at: Self.t0 + 30)
        tally.note(total: 100, at: Self.t0 + 3_600)
        #expect(tally.count(at: Self.t0 + 3_600) == 100)
        // The filter restarted: its count began again.
        tally.note(total: 15, at: Self.t0 + 7_200)
        #expect(tally.count(at: Self.t0 + 7_200) == 115)
        // A day after the first rises, they've gone; the later ones stay.
        #expect(tally.count(at: Self.t0 + 86_400 + 120) == 75)
        tally.note(total: 15, at: Self.t0 + 86_400 + 3_660)
        #expect(tally.count(at: Self.t0 + 86_400 + 3_660) == 15)
        // The first note counts what the total holds then: what came since the filter started.
        var fresh = RollingTally()
        fresh.note(total: 12, at: Self.t0)
        #expect(fresh.count(at: Self.t0) == 12)
        #expect(RollingTally.sample(perHour: 100, before: Self.t0).count(at: Self.t0) > 500)
    }

    @Test("a widget may read, and switch the filter and its mode, nothing more: catches a widget that changes rules or settings")
    func widgetAccess() {
        let current = FilterSettings(mode: .ask)
        for request: FilterRequest in [.summary, .status, .settings, .access] {
            #expect(WidgetAccess.allows(request, current: current), "\(request)")
        }
        var mode = current
        mode.mode = .denySilently
        mode.hasChosenMode = true
        var off = current
        off.filterSwitch = .off
        #expect(WidgetAccess.allows(.setSettings(mode), current: current))
        #expect(WidgetAccess.allows(.setSettings(off), current: current))

        var dns = current
        dns.dns.isOn.toggle()
        var security = current
        security.security.locksSwitching = true
        var profile = current
        profile.activeProfileID = UUID()
        for request: FilterRequest in [.setSettings(dns), .setSettings(security), .setSettings(profile), .rules, .snapshot, .subscribe(true),
                                       .addRules([]), .deleteRules([UUID()]), .activateProfile(nil), .unlock(Data()), .erase, .backup,
                                       .log(LogQuery(interval: DateInterval(start: Self.t0, duration: 60))), .forgetHistory(.everything)] {
            #expect(!WidgetAccess.allows(request, current: current), "\(request)")
        }
        // What a widget changes is the switching the administrator lock covers.
        #expect(AdminLock.kinds(of: .setSettings(mode), current: current) == [.switching])
        #expect(AdminLock.kinds(of: .summary, current: current).isEmpty)
    }
}
