import Foundation

// MARK: - The time

/// How far back the Monitor's statistics look. Each range ends with the bar going on now, so its bars stay put as time
/// passes: the last hour minute by minute, the last 24 hours hour by hour, the last 7 days a quarter of a day at a time
/// (from midnight, 6 in the morning, noon and 6 in the evening), the last 30 days day by day and the last 12 months
/// month by month, days and months as the Mac's calendar has them.
public enum StatisticsRange: String, CaseIterable, Codable, Sendable {
    case hour, day, week, month, year

    public var title: String {
        switch self {
        case .hour: "Last Hour"
        case .day: "Last 24 Hours"
        case .week: "Last 7 Days"
        case .month: "Last 30 Days"
        case .year: "Last 12 Months"
        }
    }

    /// A shorter title, for a narrow window.
    public var shortTitle: String {
        switch self {
        case .hour: "1 Hour"
        case .day: "24 Hours"
        case .week: "7 Days"
        case .month: "30 Days"
        case .year: "12 Months"
        }
    }

    /// "the last 7 days", for sentences.
    public var phrase: String {
        switch self {
        case .hour: "the last hour"
        case .day: "the last 24 hours"
        case .week: "the last 7 days"
        case .month: "the last 30 days"
        case .year: "the last 12 months"
        }
    }

    /// How many days of history it reaches back to: it's offered while the history keeps at least that many.
    public var days: Int {
        switch self {
        case .hour, .day: 1
        case .week: 7
        case .month: 30
        case .year: 365
        }
    }

    /// The ranges a history kept for `days` days fills, shortest first: the last hour and the last day always.
    public static func available(keeping days: Int) -> [StatisticsRange] {
        allCases.filter { $0.days <= max(1, days) }
    }

    /// This range, or the longest one shorter than it the history keeps enough for: what's shown when Settings keeps
    /// less history than the range chosen needs.
    public func limited(keeping days: Int) -> StatisticsRange {
        let available = Self.available(keeping: days)
        return available.contains(self) ? self : available.last { $0.days <= self.days } ?? .hour
    }
}

/// The time a range covers at a moment: its bars, end to end, the last one holding that moment.
public struct StatisticsSpan: Hashable, Sendable {
    public var range: StatisticsRange
    /// When it was worked out.
    public var now: Date
    /// The bars, oldest first, each starting where the one before ends. Never empty.
    public var bars: [DateInterval]
    /// The steps the history is asked for: a bar for the last hour and the last day; an hour for the last 7 and 30
    /// days (the hours of the day are worked out from them, and the bars put together); a day for the last 12 months.
    public var step: TimeInterval

    public init(_ range: StatisticsRange, now: Date, calendar: Calendar = .current) {
        self.range = range
        self.now = now
        switch range {
        case .hour:
            bars = Self.even(60, count: 60, now: now)
            step = 60
        case .day:
            bars = Self.even(3_600, count: 24, now: now)
            step = 3_600
        case .week:
            // Days are asked about at noon, which every day has, then set to their quarters' hours.
            let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: now) ?? now
            let boundaries = (-9...2).flatMap { offset -> [Date] in
                guard let day = calendar.date(byAdding: .day, value: offset, to: noon) else { return [] }
                return [0, 6, 12, 18].compactMap { calendar.date(bySettingHour: $0, minute: 0, second: 0, of: day) }
            }
            bars = Self.bars(count: 28, now: now, boundaries: boundaries) ?? Self.even(21_600, count: 28, now: now)
            step = 3_600
        case .month:
            let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: now) ?? now
            let boundaries = (-32...2).compactMap { calendar.date(byAdding: .day, value: $0, to: noon).map(calendar.startOfDay) }
            bars = Self.bars(count: 30, now: now, boundaries: boundaries) ?? Self.even(86_400, count: 30, now: now)
            step = 3_600
        case .year:
            let month = calendar.dateInterval(of: .month, for: now)?.start ?? now
            let middle = month.addingTimeInterval(14 * 86_400)
            let boundaries = (-13...2).compactMap { offset in
                calendar.date(byAdding: .month, value: offset, to: middle).flatMap { calendar.dateInterval(of: .month, for: $0)?.start }
            }
            bars = Self.bars(count: 12, now: now, boundaries: boundaries) ?? Self.even(30 * 86_400, count: 12, now: now)
            step = 86_400
        }
    }

    /// From the first bar's start to the last one's end.
    public var interval: DateInterval {
        DateInterval(start: bars.first?.start ?? now, end: bars.last?.end ?? now)
    }

    /// Whether the hours of the day are worth showing: over the last 7 or 30 days. Within one day the bars are the
    /// hours already, and the last 12 months are asked about day by day.
    public var showsHoursOfDay: Bool { range == .week || range == .month }

    /// `count` bars of a fixed length, on its multiples since 1970 as the history keeps minutes and hours, the last
    /// holding `now`.
    private static func even(_ length: TimeInterval, count: Int, now: Date) -> [DateInterval] {
        let current = (now.timeIntervalSince1970 / length).rounded(.down) * length
        return (0..<count).map { DateInterval(start: Date(timeIntervalSince1970: current - Double(count - 1 - $0) * length), duration: length) }
    }

    /// `count` bars between boundaries, the last holding `now`; nil when the boundaries don't reach far enough.
    private static func bars(count: Int, now: Date, boundaries: [Date]) -> [DateInterval]? {
        let sorted = Set(boundaries).sorted()
        guard let current = sorted.lastIndex(where: { $0 <= now }), current + 1 < sorted.count, current + 1 >= count else { return nil }
        return (current + 1 - count...current).map { DateInterval(start: sorted[$0], end: sorted[$0 + 1]) }
    }
}

// MARK: - The figures

/// What the Monitor's statistics show for a time: the totals, the traffic and the connections over time, the hours of
/// the day the Mac is busiest, and the busiest apps, domains, countries, towns and ports. Worked out from the hosts the
/// history kept for the time (with where they are filled in) and its chart for the time, step by step.
public struct TrafficStatistics: Hashable, Sendable {
    /// The totals.
    public struct Figures: Hashable, Sendable {
        public var sent: UInt64 = 0
        public var received: UInt64 = 0
        public var connections = 0
        public var denied = 0
        public var apps = 0
        /// Hosts by name, whichever apps reached them.
        public var hosts = 0
        public var countries = 0
        /// Towns and cities (places closer than their country).
        public var places = 0

        public init() {}
    }

    /// A bar of the charts over time.
    public struct Bar: Hashable, Sendable, Identifiable {
        public var interval: DateInterval
        public var counts: HistoryCounts

        public var id: Date { interval.start }
        /// The connections allowed: those not denied.
        public var allowed: Int { max(0, counts.connections - counts.denied) }

        public init(interval: DateInterval, counts: HistoryCounts) {
            self.interval = interval
            self.counts = counts
        }
    }

    /// An hour of the day (0 to 23, on the Mac's clock), with what a day that had traffic held in it on average.
    public struct HourOfDay: Hashable, Sendable, Identifiable {
        public var hour: Int
        public var sent: UInt64
        public var received: UInt64
        public var connections: Double

        public var id: Int { hour }
        public var total: UInt64 { sent + received }
    }

    /// What one app, domain, country or town had: its traffic and connections.
    public struct Tally: Hashable, Sendable, Identifiable {
        /// The app's key, the domain, the country's code or the place's map key.
        public var id: String
        public var sent: UInt64 = 0
        public var received: UInt64 = 0
        public var connections = 0
        public var denied = 0

        public init(id: String) { self.id = id }

        public var total: UInt64 { sent + received }

        mutating func add(_ host: HostSummary) {
            sent += host.sent
            received += host.received
            connections += host.totalConnections
            denied += host.verdicts.denied
        }

        mutating func add(_ other: Tally) {
            sent += other.sent
            received += other.received
            connections += other.connections
            denied += other.denied
        }
    }

    /// The few with the most traffic, most first, and the rest together. Those with no traffic aren't counted.
    public struct Ranking: Hashable, Sendable {
        public var top: [Tally] = []
        /// The rest, added up (its id is empty).
        public var others = Tally(id: "")
        public var othersCount = 0

        public init() {}

        /// The most any of them had: what a full bar stands for.
        public var largest: UInt64 { top.first?.total ?? 0 }

        static func rank(_ tallies: [String: Tally], limit: Int) -> Ranking {
            let sorted = tallies.values.filter { $0.total > 0 }.sorted { a, b in
                if a.total != b.total { return a.total > b.total }
                if a.connections != b.connections { return a.connections > b.connections }
                return a.id < b.id
            }
            var ranking = Ranking()
            ranking.top = Array(sorted.prefix(limit))
            for tally in sorted.dropFirst(limit) {
                ranking.others.add(tally)
                ranking.othersCount += 1
            }
            return ranking
        }
    }

    /// A port and protocol outgoing connections reached, and how many connections did.
    public struct Service: Hashable, Sendable, Identifiable {
        /// Nil for a protocol without ports (ICMP).
        public var port: UInt16?
        public var transport: TransportProtocol
        public var connections: Int

        public var id: String { transport.rawValue + "/" + (port.map(String.init) ?? "-") }
        /// What the port is usually for ("https", "QUIC", "DNS"), when it's well known.
        public var name: String? { port.flatMap { ServiceNames.name(port: $0, transport: transport) } }
        /// "TCP 443", or the protocol alone.
        public var detail: String { port.map { "\(transport.title) \($0)" } ?? transport.title }
        /// The name, else "Port 8000", else the protocol.
        public var title: String { name ?? port.map { "Port \($0)" } ?? transport.title }
    }

    /// The ports and protocols with the most connections, most first, and the rest together.
    public struct Services: Hashable, Sendable {
        public var top: [Service] = []
        public var othersCount = 0
        public var othersConnections = 0

        public init() {}

        public var largest: Int { top.first?.connections ?? 0 }
    }

    public var span: StatisticsSpan
    public var figures = Figures()
    /// One for each of the span's bars.
    public var bars: [Bar] = []
    /// The 24 hours of the day, when the span shows them; else none.
    public var hoursOfDay: [HourOfDay] = []
    /// The days that had any traffic or connections, which the hours of the day are averaged over (each hour over those
    /// of them it's in the time on).
    public var activeDays = 0
    public var apps = Ranking()
    /// Registrable domains (example.co.uk for www.example.co.uk), or the address of a host known by no name.
    public var domains = Ranking()
    /// By the country's code.
    public var countries = Ranking()
    /// Towns and cities, by their map key.
    public var places = Ranking()
    /// Where the places listed are.
    public var locations: [String: MapLocation] = [:]
    /// Each country's places on the map (their keys, including the country's middle for hosts known only to be in it),
    /// for choosing all of a country's places.
    public var countryPlaces: [String: Set<String>] = [:]
    /// Outgoing connections by the port and protocol they reached.
    public var services = Services()

    /// How many apps, domains, countries, towns and ports are listed.
    public static let listLength = 6

    /// `hosts`: what the history kept about each host in the span's time, with where it is filled in; `buckets`: the
    /// history's chart for the span's time, in the span's steps.
    public init(span: StatisticsSpan, hosts: [HostSummary], buckets: [ChartBucket], calendar: Calendar = .current, limit: Int = listLength) {
        self.span = span
        var apps: [String: Tally] = [:], domains: [String: Tally] = [:], countries: [String: Tally] = [:], places: [String: Tally] = [:]
        var names = Set<String>()
        var services: [Service.Key: Int] = [:]
        for host in hosts {
            figures.sent += host.sent
            figures.received += host.received
            figures.connections += host.totalConnections
            figures.denied += host.verdicts.denied
            names.insert(host.name)
            apps[host.app, default: Tally(id: host.app)].add(host)
            domains[host.domain, default: Tally(id: host.domain)].add(host)
            if let country = host.geo?.country {
                countries[country, default: Tally(id: country)].add(host)
            }
            if let location = host.mapLocation {
                if let country = location.country { countryPlaces[country, default: []].insert(location.key) }
                if !location.isCountryOnly {
                    places[location.key, default: Tally(id: location.key)].add(host)
                    locations[location.key] = location
                }
            }
            for (key, connections) in Self.services(of: host) { services[key, default: 0] += connections }
        }
        figures.apps = apps.count
        figures.hosts = names.count
        figures.countries = countries.count
        figures.places = places.count
        self.apps = Ranking.rank(apps, limit: limit)
        self.domains = Ranking.rank(domains, limit: limit)
        self.countries = Ranking.rank(countries, limit: limit)
        self.places = Ranking.rank(places, limit: limit)
        let listed = Set(self.places.top.map(\.id))
        locations = locations.filter { listed.contains($0.key) }
        self.services = Self.rank(services, limit: limit)
        bars = Self.fold(buckets, into: span.bars, step: span.step)
        if span.showsHoursOfDay {
            let (hours, days) = Self.hoursOfDay(buckets, step: span.step, before: span.now, calendar: calendar)
            hoursOfDay = hours
            activeDays = days
        }
    }

    /// Whether nothing happened in the time: no connections and no traffic.
    public var isEmpty: Bool {
        figures.connections == 0 && figures.sent == 0 && figures.received == 0 && bars.allSatisfy { $0.counts == HistoryCounts() }
    }

    /// The hour of the day with the most traffic, when any had traffic.
    public var busiestHour: HourOfDay? {
        hoursOfDay.filter { $0.total > 0 }.max { $0.total < $1.total || ($0.total == $1.total && $0.hour > $1.hour) }
    }

    /// The bar with the most traffic, when any had traffic.
    public var busiestBar: Bar? {
        bars.filter { $0.counts.sent + $0.counts.received > 0 }
            .max { $0.counts.sent + $0.counts.received < $1.counts.sent + $1.counts.received }
    }

    // MARK: Working it out

    /// The chart's steps added up into the bars: each step goes to the bar its middle is in (a day of a year's chart
    /// can start an hour off midnight, after the clocks change).
    static func fold(_ buckets: [ChartBucket], into intervals: [DateInterval], step: TimeInterval) -> [Bar] {
        var bars = intervals.map { Bar(interval: $0, counts: HistoryCounts()) }
        guard !bars.isEmpty else { return [] }
        var index = 0
        for bucket in buckets.sorted(by: { $0.start < $1.start }) {
            let middle = bucket.start.addingTimeInterval(step / 2)
            while index < bars.count - 1, middle >= bars[index].interval.end { index += 1 }
            guard middle >= bars[index].interval.start, middle < bars[index].interval.end else { continue }
            bars[index].counts += bucket.counts
        }
        return bars
    }

    /// The hours of the day, each averaged over the days that had any traffic or connections and had that hour in the
    /// time: a day the time starts or ends in has only some of its hours in it. Only steps of an hour that started before
    /// `now` count. `buckets` is the chart's every step, with nothing in it or not.
    static func hoursOfDay(_ buckets: [ChartBucket], step: TimeInterval, before now: Date, calendar: Calendar) -> ([HourOfDay], Int) {
        guard step == 3_600 else { return ([], 0) }
        let past = buckets.filter { $0.start < now }
        let active = Set(past.filter { $0.counts != HistoryCounts() }.map { calendar.startOfDay(for: $0.start) })
        var sums = [HistoryCounts](repeating: HistoryCounts(), count: 24)
        var days = [Int](repeating: 0, count: 24)
        for bucket in past {
            let hour = calendar.component(.hour, from: bucket.start)
            guard sums.indices.contains(hour), active.contains(calendar.startOfDay(for: bucket.start)) else { continue }
            sums[hour] += bucket.counts
            days[hour] += 1
        }
        let hours = (0..<24).map { hour in
            let count = max(1, days[hour])
            return HourOfDay(hour: hour, sent: sums[hour].sent / UInt64(count), received: sums[hour].received / UInt64(count),
                             connections: Double(sums[hour].connections) / Double(count))
        }
        return (hours, active.count)
    }

    /// A host's connections by the port and protocol they reached: shared evenly between them when it reached several,
    /// as the history counts connections by host, not by port. Incoming connections aren't counted: the port the
    /// history keeps for them is the other computer's own.
    static func services(of host: HostSummary) -> [(Service.Key, Int)] {
        guard host.direction == .outgoing, host.totalConnections > 0 else { return [] }
        let ports: [UInt16?] = host.ports.isEmpty ? [nil] : host.ports.map { $0 }
        let transports = host.transports.isEmpty ? [TransportProtocol.other] : host.transports
        let keys = ports.flatMap { port in transports.map { Service.Key(port: $0 == .icmp ? nil : port, transport: $0) } }
        let unique = keys.reduce(into: [Service.Key]()) { if !$0.contains($1) { $0.append($1) } }
        let share = host.totalConnections / unique.count, extra = host.totalConnections % unique.count
        return unique.enumerated().map { index, key in (key, share + (index < extra ? 1 : 0)) }.filter { $0.1 > 0 }
    }

    static func rank(_ services: [Service.Key: Int], limit: Int) -> Services {
        let sorted = services.filter { $0.value > 0 }.map { Service(port: $0.key.port, transport: $0.key.transport, connections: $0.value) }
            .sorted { a, b in
                if a.connections != b.connections { return a.connections > b.connections }
                if a.port != b.port { return (a.port ?? .max) < (b.port ?? .max) }
                return a.transport.rawValue < b.transport.rawValue
            }
        var ranked = Services()
        ranked.top = Array(sorted.prefix(limit))
        for service in sorted.dropFirst(limit) {
            ranked.othersCount += 1
            ranked.othersConnections += service.connections
        }
        return ranked
    }
}

extension TrafficStatistics.Service {
    /// A port and protocol, as connections are counted by them.
    struct Key: Hashable, Sendable {
        var port: UInt16?
        var transport: TransportProtocol
    }
}
