import Foundation
import Testing
@testable import GuardDogKit

/// The Monitor's statistics: the time each range covers and its bars, and the figures worked out from the history.
struct TrafficStatisticsTests {
    static func calendar(_ zone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    static let zurich = calendar("Europe/Zurich")
    static let utc = calendar("UTC")

    /// 2026-03-12 15:47:23 in Zurich, a Thursday.
    static let now = zurich.date(from: DateComponents(year: 2026, month: 3, day: 12, hour: 15, minute: 47, second: 23))!

    static func host(_ name: String, app: ProcessIdentity = SampleTraffic.safari, direction: FlowDirection = .outgoing,
                     address: String = "192.0.2.1", ports: [UInt16] = [443], transports: [TransportProtocol] = [.tcp],
                     sent: UInt64 = 0, received: UInt64 = 0, connections: Int = 1, denied: Int = 0, geo: GeoInfo? = nil) -> HostSummary {
        var verdicts = VerdictTally()
        verdicts.allowed = connections - denied
        verdicts.denied = denied
        var host = HostSummary(id: HostKey(app: app.key, direction: direction, name: name).id, app: app.key, name: name, direction: direction,
                               addresses: [address], ports: ports, transports: transports, scope: IPAddress(address)?.scope, viaNames: [],
                               verdicts: verdicts, openConnections: 0, totalConnections: connections, sent: sent, received: received,
                               firstSeen: now, lastActivity: now)
        host.geo = geo
        return host
    }

    static func place(_ country: String, _ city: String, _ latitude: Double, _ longitude: Double) -> GeoInfo {
        GeoInfo(country: country, place: GeoPlace(city: city, latitude: latitude, longitude: longitude))
    }

    // MARK: The time

    @Test("each range has its bars end to end, the last holding now: catches a range that ends before now or leaves a gap")
    func barsCoverTheRange() {
        let expected: [StatisticsRange: Int] = [.hour: 60, .day: 24, .week: 28, .month: 30, .year: 12]
        for range in StatisticsRange.allCases {
            let span = StatisticsSpan(range, now: Self.now, calendar: Self.zurich)
            #expect(span.bars.count == expected[range], "\(range)")
            #expect(zip(span.bars, span.bars.dropFirst()).allSatisfy { $0.end == $1.start }, "\(range)")
            let last = span.bars[span.bars.count - 1]
            #expect(last.start <= Self.now && Self.now < last.end, "\(range)")
            #expect(span.interval == DateInterval(start: span.bars[0].start, end: last.end), "\(range)")
        }
    }

    @Test("minutes and hours fall on the history's own; quarters, days and months on the Mac's calendar: catches bars that split the history's rows")
    func barsAreAligned() {
        let hour = StatisticsSpan(.hour, now: Self.now, calendar: Self.zurich)
        #expect(hour.bars.allSatisfy { $0.start.timeIntervalSince1970.truncatingRemainder(dividingBy: 60) == 0 && $0.duration == 60 })
        #expect(hour.step == 60)
        let day = StatisticsSpan(.day, now: Self.now, calendar: Self.zurich)
        #expect(day.bars.allSatisfy { $0.start.timeIntervalSince1970.truncatingRemainder(dividingBy: 3_600) == 0 && $0.duration == 3_600 })
        let week = StatisticsSpan(.week, now: Self.now, calendar: Self.zurich)
        #expect(week.bars.allSatisfy {
            let parts = Self.zurich.dateComponents([.hour, .minute, .second], from: $0.start)
            return [0, 6, 12, 18].contains(parts.hour) && parts.minute == 0 && parts.second == 0
        })
        #expect(week.bars.last?.start == Self.zurich.date(bySettingHour: 12, minute: 0, second: 0, of: Self.now))
        #expect(week.step == 3_600 && week.showsHoursOfDay)
        let month = StatisticsSpan(.month, now: Self.now, calendar: Self.zurich)
        #expect(month.bars.allSatisfy { $0.start == Self.zurich.startOfDay(for: $0.start) })
        #expect(month.bars.last?.start == Self.zurich.startOfDay(for: Self.now))
        #expect(month.step == 3_600 && month.showsHoursOfDay)
        let year = StatisticsSpan(.year, now: Self.now, calendar: Self.zurich)
        #expect(year.bars.allSatisfy { Self.zurich.dateComponents([.day, .hour, .minute], from: $0.start) == DateComponents(day: 1, hour: 0, minute: 0) })
        #expect(year.bars.first.map { Self.zurich.component(.month, from: $0.start) } == 4)
        #expect(year.step == 86_400 && !year.showsHoursOfDay && !day.showsHoursOfDay)
    }

    @Test("days stay on midnight across the change of the clocks: catches bars that drift by an hour after it")
    func clocksChange() throws {
        // Summer time ended in Zurich on Sunday 25 October 2026.
        let after = try #require(Self.zurich.date(from: DateComponents(year: 2026, month: 10, day: 27, hour: 9)))
        let month = StatisticsSpan(.month, now: after, calendar: Self.zurich)
        #expect(month.bars.allSatisfy { $0.start == Self.zurich.startOfDay(for: $0.start) })
        let sunday = try #require(month.bars.first { Self.zurich.component(.day, from: $0.start) == 25 && Self.zurich.component(.month, from: $0.start) == 10 })
        #expect(sunday.duration == 25 * 3_600)
        let week = StatisticsSpan(.week, now: after, calendar: Self.zurich)
        #expect(week.bars.contains { $0.duration == 7 * 3_600 })
        #expect(week.bars.allSatisfy { [0, 6, 12, 18].contains(Self.zurich.component(.hour, from: $0.start)) })
    }

    @Test("a range is offered while the history keeps long enough for it, and one offered stays itself: catches a year offered with a month kept, or the last hour shown as the last day")
    func rangesFollowTheHistoryKept() {
        for retention in HistoryRetention.allCases {
            let offered = StatisticsRange.available(keeping: retention.days)
            #expect(offered.allSatisfy { $0.limited(keeping: retention.days) == $0 }, "\(retention)")
        }
        #expect(StatisticsRange.hour.limited(keeping: 31) == .hour)
        #expect(StatisticsRange.available(keeping: HistoryRetention.week.days) == [.hour, .day, .week])
        #expect(StatisticsRange.available(keeping: HistoryRetention.month.days) == [.hour, .day, .week, .month])
        #expect(StatisticsRange.available(keeping: HistoryRetention.threeMonths.days) == [.hour, .day, .week, .month])
        #expect(StatisticsRange.available(keeping: HistoryRetention.year.days) == StatisticsRange.allCases)
        #expect(StatisticsRange.available(keeping: 0) == [.hour, .day])
        #expect(StatisticsRange.year.limited(keeping: 31) == .month)
        #expect(StatisticsRange.month.limited(keeping: 7) == .week)
        #expect(StatisticsRange.day.limited(keeping: 7) == .day)
        #expect(Set(StatisticsRange.allCases.map(\.title)).count == StatisticsRange.allCases.count)
    }

    // MARK: The figures

    static let ashburn = place("US", "Ashburn", 39.0438, -77.4874)
    static let amsterdam = place("NL", "Amsterdam", 52.374, 4.8897)
    static let zurichPlace = place("CH", "Zurich", 47.3769, 8.5417)
    static let london = place("GB", "London", 51.5074, -0.1278)
    static let sanFrancisco = place("US", "San Francisco", 37.7749, -122.4194)

    static var sampleHosts: [HostSummary] {
        [
            host("www.example.com", app: SampleTraffic.safari, sent: 1_000, received: 50_000, connections: 4, geo: ashburn),
            host("static.example.com", app: SampleTraffic.safari, sent: 500, received: 20_000, connections: 2, geo: ashburn),
            host("video.example.org", app: SampleTraffic.safari, address: "2001:db8::20", transports: [.udp], sent: 2_000, received: 900_000,
                 connections: 3, geo: amsterdam),
            host("imap.mail.example.net", app: SampleTraffic.mail, ports: [993], sent: 3_000, received: 40_000, connections: 5, geo: zurichPlace),
            // Denied: no traffic.
            host("example.com", app: SampleTraffic.terminal, connections: 2, denied: 2, geo: london),
            host("github.com", app: SampleTraffic.guardDog, sent: 100, received: 1_000, connections: 1, geo: sanFrancisco),
            host("github.com", app: SampleTraffic.puggleDocs, sent: 200, received: 2_000, connections: 1, geo: sanFrancisco),
            host("192.168.1.1", app: SampleTraffic.mDNSResponder, address: "192.168.1.1", ports: [53], transports: [.udp], sent: 50, received: 80,
                 connections: 6),
            host("192.168.1.20", app: SampleTraffic.sshd, direction: .incoming, address: "192.168.1.20", ports: [50_000], sent: 900, received: 300,
                 connections: 1),
            // Only its country is known.
            host("203.0.113.7", app: SampleTraffic.syncTool, address: "203.0.113.7", ports: [8443], sent: 70_000, received: 10_000, connections: 2,
                 geo: GeoInfo(country: "SG")),
        ]
    }

    @Test("the totals add up every host, and count apps, host names, countries and towns once each: catches a host reached by two apps counted twice")
    func figures() {
        let span = StatisticsSpan(.day, now: Self.now, calendar: Self.zurich)
        let statistics = TrafficStatistics(span: span, hosts: Self.sampleHosts, buckets: [], calendar: Self.zurich)
        let figures = statistics.figures
        #expect(figures.sent == 1_000 + 500 + 2_000 + 3_000 + 100 + 200 + 50 + 900 + 70_000)
        #expect(figures.received == 50_000 + 20_000 + 900_000 + 40_000 + 1_000 + 2_000 + 80 + 300 + 10_000)
        #expect(figures.connections == 27 && figures.denied == 2)
        #expect(figures.apps == 8)
        #expect(figures.hosts == 9, "github.com once")
        #expect(figures.countries == 5)
        #expect(figures.places == 5, "Ashburn, Amsterdam, Zurich, London and San Francisco; Singapore is known only as a country")
        #expect(!statistics.isEmpty)
    }

    @Test("apps, domains, countries and towns are ranked by traffic, the rest added up: catches a ranking by connections, or one listing what had no traffic")
    func rankings() throws {
        let span = StatisticsSpan(.day, now: Self.now, calendar: Self.zurich)
        let statistics = TrafficStatistics(span: span, hosts: Self.sampleHosts, buckets: [], calendar: Self.zurich, limit: 3)
        #expect(statistics.apps.top.map(\.id) == [SampleTraffic.safari.key, SampleTraffic.syncTool.key, SampleTraffic.mail.key])
        #expect(statistics.apps.top[0].total == 973_500 && statistics.apps.top[0].connections == 9)
        #expect(statistics.apps.largest == 973_500)
        // Terminal had only denied connections, so no traffic: it isn't ranked, nor counted among the rest.
        #expect(statistics.apps.othersCount == 4)
        #expect(statistics.apps.others.total == 1_100 + 2_200 + 130 + 1_200)
        #expect(statistics.domains.top.map(\.id) == ["example.org", "203.0.113.7", "example.com"])
        let example = try #require(statistics.domains.top.first { $0.id == "example.com" })
        #expect(example.total == 71_500 && example.connections == 8 && example.denied == 2, "the www. and static. hosts and the denied one share example.com")
        #expect(statistics.countries.top.map(\.id) == ["NL", "SG", "US"])
        #expect(statistics.places.top.count == 3 && statistics.places.top[0].id == "52.3740,4.8897")
        #expect(Set(statistics.locations.keys) == Set(statistics.places.top.map(\.id)))
        #expect(statistics.locations["52.3740,4.8897"]?.place?.city == "Amsterdam")
        #expect(statistics.countryPlaces["SG"] == ["country:SG"])
        #expect(statistics.countryPlaces["US"] == ["39.0438,-77.4874", "37.7749,-122.4194"])
    }

    @Test("outgoing connections are counted by port and protocol, a host's shared between its ports: catches incoming ports counted, or connections counted twice")
    func services() throws {
        let hosts = [
            Self.host("www.example.com", ports: [443], transports: [.tcp, .udp], connections: 5),
            Self.host("dns.example.net", address: "192.168.1.1", ports: [53], transports: [.udp], connections: 4),
            Self.host("printer.local", address: "192.168.1.30", ports: [631, 9100], transports: [.tcp], connections: 2),
            Self.host("router", address: "192.168.1.1", ports: [], transports: [.icmp], connections: 1),
            Self.host("192.168.1.20", app: SampleTraffic.sshd, direction: .incoming, address: "192.168.1.20", ports: [50_000], connections: 7),
        ]
        let statistics = TrafficStatistics(span: StatisticsSpan(.hour, now: Self.now), hosts: hosts, buckets: [])
        let services = statistics.services.top
        #expect(services.reduce(0) { $0 + $1.connections } == 12, "every outgoing connection once, the incoming ones not at all")
        #expect(services.map(\.id) == ["udp/53", "tcp/443", "udp/443", "tcp/631", "tcp/9100", "icmp/-"])
        #expect(services.map(\.connections) == [4, 3, 2, 1, 1, 1])
        #expect(services.map(\.title) == ["DNS", "https", "QUIC", "ipp", "Port 9100", "ICMP"])
        #expect(services[1].detail == "TCP 443" && services[5].detail == "ICMP")
        let few = TrafficStatistics(span: StatisticsSpan(.hour, now: Self.now), hosts: hosts, buckets: [], limit: 2).services
        #expect(few.top.count == 2 && few.othersCount == 4 && few.othersConnections == 5 && few.largest == 4)
    }

    @Test("the chart's steps are added up into the bars, nothing lost: catches hours folded into the wrong quarter or a year's days into the wrong month")
    func bars() {
        let week = StatisticsSpan(.week, now: Self.now, calendar: Self.zurich)
        let hourly = ChartQuery(interval: week.interval, step: week.step).starts.enumerated().map { index, start in
            ChartBucket(start: start, counts: HistoryCounts(sent: 10, received: UInt64(index), connections: 1, denied: index % 2))
        }
        let statistics = TrafficStatistics(span: week, hosts: [], buckets: hourly, calendar: Self.zurich)
        #expect(statistics.bars.count == 28)
        #expect(statistics.bars.allSatisfy { $0.counts.connections == 6 }, "six hours a quarter")
        #expect(statistics.bars.reduce(0) { $0 + $1.counts.received } == hourly.reduce(0) { $0 + $1.counts.received })
        #expect(statistics.bars[1].counts.received == (6..<12).reduce(0) { $0 + UInt64($1) })
        #expect(statistics.bars.allSatisfy { $0.allowed == 3 })

        let year = StatisticsSpan(.year, now: Self.now, calendar: Self.zurich)
        let daily = ChartQuery(interval: year.interval, step: year.step).starts.map { ChartBucket(start: $0, counts: HistoryCounts(connections: 1)) }
        let months = TrafficStatistics(span: year, hosts: [], buckets: daily, calendar: Self.zurich).bars
        let days = months.map { Self.zurich.range(of: .day, in: .month, for: $0.interval.start)?.count ?? 0 }
        #expect(months.map(\.counts.connections) == days, "a month gets its own days, though the days after the clocks change start at 1 o'clock")
    }

    @Test("the hours of the day are averaged over the days that had traffic, before now: catches averages over empty days or the hours to come")
    func hoursOfDay() throws {
        let week = StatisticsSpan(.week, now: Self.now, calendar: Self.zurich)
        let starts = ChartQuery(interval: week.interval, step: week.step).starts
        // Traffic at 9 and 14 o'clock on two days only, and at 17 o'clock today (still to come).
        let buckets = starts.map { start -> ChartBucket in
            let day = Self.zurich.component(.day, from: start), hour = Self.zurich.component(.hour, from: start)
            var counts = HistoryCounts()
            if [9, 10].contains(day), hour == 9 { counts = HistoryCounts(sent: 100, received: 1_000, connections: 2) }
            if [9, 10].contains(day), hour == 14 { counts = HistoryCounts(sent: 300, received: 3_000, connections: 1) }
            if day == 12, hour == 17 { counts = HistoryCounts(sent: 1_000_000, received: 1_000_000, connections: 9) }
            return ChartBucket(start: start, counts: counts)
        }
        let statistics = TrafficStatistics(span: week, hosts: [], buckets: buckets, calendar: Self.zurich)
        #expect(statistics.hoursOfDay.count == 24 && statistics.activeDays == 2)
        #expect(statistics.hoursOfDay[9].sent == 100 && statistics.hoursOfDay[9].received == 1_000 && statistics.hoursOfDay[9].connections == 2)
        #expect(statistics.hoursOfDay[14].total == 3_300 && statistics.hoursOfDay[14].connections == 1)
        #expect(statistics.hoursOfDay[17].total == 0, "the hour to come isn't counted")
        #expect(try #require(statistics.busiestHour).hour == 14)
        let day = TrafficStatistics(span: StatisticsSpan(.day, now: Self.now, calendar: Self.zurich), hosts: [], buckets: buckets)
        #expect(day.hoursOfDay.isEmpty && day.busiestHour == nil)
    }

    @Test("an hour of the day is averaged over the days it's in the time on: catches the first and last days, which have only some of their hours, counted for all")
    func hoursOfPartDays() {
        // The week from 18:00 on the 5th to now, 15:47 on the 12th: 700 bytes at 20:00 every evening from the 5th to the
        // 11th, and 1,000 bytes at 9:00 today only.
        let week = StatisticsSpan(.week, now: Self.now, calendar: Self.zurich)
        let buckets = ChartQuery(interval: week.interval, step: week.step).starts.map { start -> ChartBucket in
            let day = Self.zurich.component(.day, from: start), hour = Self.zurich.component(.hour, from: start)
            if hour == 20, (5...11).contains(day) { return ChartBucket(start: start, counts: HistoryCounts(received: 700, connections: 1)) }
            if hour == 9, day == 12 { return ChartBucket(start: start, counts: HistoryCounts(received: 1_000, connections: 1)) }
            return ChartBucket(start: start, counts: HistoryCounts())
        }
        let statistics = TrafficStatistics(span: week, hosts: [], buckets: buckets, calendar: Self.zurich)
        #expect(statistics.activeDays == 8)
        #expect(statistics.hoursOfDay[20].received == 700, "every evening of the 7 the time has: the 12th's is still to come")
        #expect(statistics.hoursOfDay[9].received == 1_000 / 7, "the 7 mornings the time has: the 5th's was before it")
        #expect(statistics.busiestHour?.hour == 20)
    }

    @Test("a time with nothing in it is empty: catches an empty time shown as figures of nothing")
    func empty() {
        let span = StatisticsSpan(.week, now: Self.now, calendar: Self.zurich)
        let starts = ChartQuery(interval: span.interval, step: span.step).starts
        let statistics = TrafficStatistics(span: span, hosts: [], buckets: starts.map { ChartBucket(start: $0, counts: HistoryCounts()) },
                                           calendar: Self.zurich)
        #expect(statistics.isEmpty)
        #expect(statistics.bars.count == 28 && statistics.apps.top.isEmpty && statistics.services.top.isEmpty)
        #expect(statistics.busiestHour == nil && statistics.busiestBar == nil && statistics.activeDays == 0)
    }

    @Test("over the sample's week, the bars add up to the figures, as the history's chart and hosts agree: catches a span the history reads differently from its bars")
    func sampleHistory() throws {
        // In UTC, so the quarters are whole hours of the history.
        let now = Date(timeIntervalSince1970: 1_767_614_400 + 7 * 3_600 + 1_234)
        let store = try HistoryStore(file: nil) { now }
        try SampleTraffic.seedHistory(store, now: now, days: 8)
        for range in [StatisticsRange.day, .week] {
            let span = StatisticsSpan(range, now: now, calendar: Self.utc)
            let hosts = try store.hosts(HistoryQuery(interval: span.interval)).map(HostSummary.init)
            let buckets = try store.chart(ChartQuery(interval: span.interval, step: span.step))
            let statistics = TrafficStatistics(span: span, hosts: hosts, buckets: buckets, calendar: Self.utc)
            let bars = statistics.bars.reduce(HistoryCounts()) { $0 + $1.counts }
            let figures = statistics.figures
            #expect(figures.connections > 0 && figures.received > 0, "\(range)")
            #expect(bars == HistoryCounts(sent: figures.sent, received: figures.received, connections: figures.connections, denied: figures.denied),
                    "\(range)")
            var byApp: [String: UInt64] = [:]
            for host in hosts { byApp[host.app, default: 0] += host.sent + host.received }
            #expect(statistics.apps.top.first?.total == byApp.values.max(), "\(range)")
            #expect(statistics.apps.top.map(\.total) == statistics.apps.top.map(\.total).sorted(by: >), "\(range)")
            #expect(statistics.services.top.contains { $0.port == 443 && $0.transport == .udp && $0.name == "QUIC" }, "\(range)")
        }
    }
}
