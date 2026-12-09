import Foundation
import Testing
@testable import GuardDogKit

/// The history: recording the filter's reports, writing them, and reading them back for the list, chart and log.
struct HistoryTests {
    final class Clock: @unchecked Sendable {
        var now: Date
        init(_ now: Date) { self.now = now }
    }

    /// A Monday at noon, on a minute and an hour.
    static let t0 = Date(timeIntervalSince1970: 1_767_614_400)

    static func store(_ clock: Clock) throws -> HistoryStore {
        try HistoryStore(file: nil) { clock.now }
    }

    @Test("a connection is recorded as it starts; its traffic is counted in the minute it arrives")
    func recordAndRead() throws {
        let clock = Clock(Self.t0 + 600)
        let store = try Self.store(clock)
        var recorder = HistoryRecorder()
        let flow = Fixtures.flow(via: SampleTraffic.webKitNetworking, host: "www.example.com", address: "192.0.2.1", started: Self.t0)
        recorder.started(flow, verdict: FlowVerdict(.allowed, .rule, rule: UUID()))
        recorder.traffic(flow.id, received: 1_000, sent: 100, at: Self.t0 + 30, closed: false)
        recorder.traffic(flow.id, received: 5_000, sent: 300, at: Self.t0 + 90, closed: true)
        try store.write(recorder.takeBatch(now: clock.now))

        let hosts = try store.hosts(HistoryQuery(interval: DateInterval(start: Self.t0, duration: 3_600)))
        let host = try #require(hosts.first)
        #expect(hosts.count == 1)
        #expect(host.key == HostKey(flow))
        #expect(host.app == Fixtures.safari)
        #expect(host.counts == HistoryCounts(sent: 300, received: 5_000, connections: 1, denied: 0))
        #expect(host.addresses == ["192.0.2.1"] && host.ports == [443] && host.transports == [.tcp])
        #expect(host.viaNames == ["WebKit Networking"] || host.viaNames.count == 1)
        #expect(host.ruleIDs.count == 1)

        let chart = try store.chart(ChartQuery(interval: DateInterval(start: Self.t0, duration: 180), step: 60))
        #expect(chart.map(\.counts.received) == [1_000, 4_000, 0])
        #expect(chart[0].counts.connections == 1)

        let log = try store.log(LogQuery(interval: DateInterval(start: Self.t0 - 60, duration: 3_600)))
        #expect(log.count == 1)
        #expect(log[0].id == flow.id && log[0].sent == 300 && log[0].received == 5_000 && log[0].ended == Self.t0 + 90)
        #expect(log[0].remote?.address == "192.0.2.1" && log[0].verdict.action == .allowed)
    }

    @Test("a held connection later denied counts as denied, and its traffic stops counting")
    func deniedLater() throws {
        let clock = Clock(Self.t0 + 60)
        let store = try Self.store(clock)
        var recorder = HistoryRecorder()
        let flow = Fixtures.flow(host: "tracker.example.net", address: "192.0.2.9", started: Self.t0)
        recorder.started(flow, verdict: FlowVerdict(.waiting, .waiting, rule: nil))
        recorder.decided(flow.id, verdict: FlowVerdict(.denied, .rule, rule: nil), at: Self.t0 + 5)
        recorder.traffic(flow.id, received: 10, sent: 10, at: Self.t0 + 6, closed: true)
        try store.write(recorder.takeBatch(now: clock.now))
        let host = try #require(try store.hosts(HistoryQuery(interval: DateInterval(start: Self.t0, duration: 60))).first)
        #expect(host.counts.denied == 1 && host.counts.connections == 1 && host.counts.received == 0)
        #expect(try store.log(LogQuery(interval: DateInterval(start: Self.t0, duration: 60))).first?.verdict.action == .denied)
    }

    @Test("a scope narrows the list, chart and log to some apps and hosts")
    func scopes() throws {
        let clock = Clock(Self.t0 + 120)
        let store = try Self.store(clock)
        var recorder = HistoryRecorder()
        let a = Fixtures.flow(host: "www.example.com", address: "192.0.2.1", started: Self.t0)
        let b = Fixtures.flow(app: Fixtures.terminal, via: Fixtures.curl, host: "example.org", address: "198.51.100.1", started: Self.t0 + 1)
        for flow in [a, b] {
            recorder.started(flow, verdict: FlowVerdict(.allowed, .rule, rule: nil))
            recorder.traffic(flow.id, received: 100, sent: 10, at: flow.started + 1, closed: true)
        }
        try store.write(recorder.takeBatch(now: clock.now))
        let hour = DateInterval(start: Self.t0, duration: 3_600)
        #expect(try store.hosts(HistoryQuery(interval: hour, scope: HistoryScope(apps: [Fixtures.terminal.key]))).map(\.key.name) == ["example.org"])
        #expect(try store.hosts(HistoryQuery(interval: hour, scope: HistoryScope(hosts: [HostKey(a)]))).map(\.key.name) == ["www.example.com"])
        #expect(try store.chart(ChartQuery(interval: hour, step: 3_600, scope: HistoryScope(hosts: [HostKey(b)]))).first?.counts.received == 100)
        #expect(try store.log(LogQuery(interval: hour, scope: HistoryScope(apps: ["nobody"]))).isEmpty)
    }

    @Test("forgetting hosts deletes them everywhere; other hosts stay")
    func forget() throws {
        let clock = Clock(Self.t0 + 120)
        let store = try Self.store(clock)
        var recorder = HistoryRecorder()
        let a = Fixtures.flow(host: "www.example.com", address: "192.0.2.1", started: Self.t0)
        let b = Fixtures.flow(host: "example.org", address: "198.51.100.1", started: Self.t0)
        for flow in [a, b] { recorder.started(flow, verdict: .watching) }
        try store.write(recorder.takeBatch(now: clock.now))
        try store.forget(HistoryScope(hosts: [HostKey(a)]))
        let hour = DateInterval(start: Self.t0, duration: 3_600)
        #expect(try store.hosts(HistoryQuery(interval: hour)).map(\.key.name) == ["example.org"])
        #expect(try store.connectionCount() == 1)
        // A forgotten host that connects again comes back.
        let c = Fixtures.flow(host: "www.example.com", address: "192.0.2.1", started: Self.t0 + 5)
        recorder.started(c, verdict: .watching)
        try store.write(recorder.takeBatch(now: clock.now))
        #expect(try store.hosts(HistoryQuery(interval: hour)).count == 2)
        try store.forget(.everything)
        #expect(try store.hosts(HistoryQuery(interval: hour)).isEmpty && store.connectionCount() == 0)
    }

    @Test("pruning keeps connections a week, minutes a month, and hours as long as the setting says")
    func prune() throws {
        let clock = Clock(Self.t0)
        let store = try Self.store(clock)
        var recorder = HistoryRecorder()
        let day = 86_400.0
        for daysAgo in [1.0, 10, 40, 100] {
            let flow = Fixtures.flow(host: "d\(Int(daysAgo)).example.com", address: "192.0.2.1", started: Self.t0 - daysAgo * day)
            recorder.started(flow, verdict: .watching)
            recorder.traffic(flow.id, received: 1, sent: 1, at: flow.started, closed: true)
        }
        try store.write(recorder.takeBatch(now: clock.now))
        try store.prune(retention: .threeMonths)
        #expect(try store.connectionCount() == 1)
        let everything = DateInterval(start: Self.t0 - 200 * day, end: Self.t0)
        // Old times are read from the hours, which keep 3 months.
        #expect(Set(try store.hosts(HistoryQuery(interval: everything)).map(\.key.name)) == ["d1.example.com", "d10.example.com", "d40.example.com"])
        // Recent times come from the minutes, which keep a month.
        let month = DateInterval(start: Self.t0 - 30 * day, end: Self.t0)
        #expect(Set(try store.hosts(HistoryQuery(interval: month)).map(\.key.name)) == ["d1.example.com", "d10.example.com"])
    }

    @Test("the history survives closing and opening its file")
    func reopen() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("history-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: file) }
        let clock = Clock(Self.t0 + 60)
        do {
            let store = try HistoryStore(file: file) { clock.now }
            var recorder = HistoryRecorder()
            recorder.started(Fixtures.flow(host: "www.example.com", address: "192.0.2.1", started: Self.t0), verdict: .watching)
            try store.write(recorder.takeBatch(now: clock.now))
        }
        let store = try HistoryStore(file: file) { clock.now }
        let host = try #require(try store.hosts(HistoryQuery(interval: DateInterval(start: Self.t0, duration: 60))).first)
        #expect(host.key.name == "www.example.com" && host.app == Fixtures.safari)
    }

    @Test("the recorder keeps the last 15 minutes by second, for the chart's shortest pages")
    func recentChart() {
        var recorder = HistoryRecorder()
        let flow = Fixtures.flow(host: "www.example.com", address: "192.0.2.1", started: Self.t0)
        recorder.started(flow, verdict: .watching)
        recorder.traffic(flow.id, received: 100, sent: 1, at: Self.t0 + 1, closed: false)
        recorder.traffic(flow.id, received: 300, sent: 2, at: Self.t0 + 7, closed: false)
        let query = ChartQuery(interval: DateInterval(start: Self.t0, duration: 10), step: 5)
        #expect(recorder.recentChart(query).map(\.counts.received) == [100, 200])
        _ = recorder.takeBatch(now: Self.t0 + 16 * 60)
        #expect(recorder.recentChart(query).map(\.counts.received) == [0, 0])
    }

    @Test("a day of busy history reads back quickly")
    func dayOfHistory() throws {
        let clock = Clock(Self.t0 + 86_400)
        let store = try Self.store(clock)
        var recorder = HistoryRecorder()
        // 200 hosts, a connection each every 5 minutes for a day: 57,600 connections.
        for step in 0..<288 {
            let at = Self.t0 + Double(step) * 300
            for host in 0..<200 {
                let flow = Fixtures.flow(host: "h\(host).example.com", address: "192.0.2.\(host % 250 + 1)", started: at)
                recorder.started(flow, verdict: .watching)
                recorder.traffic(flow.id, received: 1_000, sent: 100, at: at + 2, closed: true)
            }
            try store.write(recorder.takeBatch(now: at))
        }
        let day = DateInterval(start: Self.t0, duration: 86_400)
        let started = Date()
        let hosts = try store.hosts(HistoryQuery(interval: day))
        let chart = try store.chart(ChartQuery(interval: day, step: 1_200))
        let log = try store.log(LogQuery(interval: day))
        let elapsed = Date().timeIntervalSince(started)
        #expect(hosts.count == 200 && chart.count == 72 && log.count == 1_000)
        #expect(chart.reduce(0) { $0 + $1.counts.connections } == 57_600)
        #expect(elapsed < 1.5, "reading a day took \(elapsed) s")
    }
}

/// The sample's history, for running GuardDog without its filter.
struct SampleHistoryTests {
    @Test("the sample fills a week of history, the same every time, with what its rules deny denied")
    func seeded() throws {
        let now = Date(timeIntervalSince1970: 1_767_614_400)
        let store = try HistoryStore(file: nil) { now }
        try SampleTraffic.seedHistory(store, now: now, days: 8)
        let week = DateInterval(start: now.addingTimeInterval(-7 * 86_400), end: now)
        let hosts = try store.hosts(HistoryQuery(interval: week))
        #expect(hosts.count >= 12)
        let curl = try #require(hosts.first { $0.key.app == SampleTraffic.terminal.key })
        #expect(curl.counts.denied == curl.counts.connections && curl.counts.connections > 0)
        let again = try HistoryStore(file: nil) { now }
        try SampleTraffic.seedHistory(again, now: now, days: 8)
        #expect(try again.connectionCount() == store.connectionCount())
        #expect(try store.chart(ChartQuery(interval: DateInterval(start: now.addingTimeInterval(-86_400), end: now), step: 3_600))
            .contains { $0.counts.received > 0 })
    }
}
