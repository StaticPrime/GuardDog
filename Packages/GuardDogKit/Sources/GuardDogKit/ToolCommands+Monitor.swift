import Foundation

// The Monitor from the command line: status, figures, apps, hosts, connections, the log, traffic, history and DNS.
//
// This file: the overview (`status`, `stats`), the apps and hosts in the history (`apps`, `hosts`) and the history
// itself (`history`). ToolCommands+MonitorLive.swift has what follows the filter as it happens (`connections`, `log`,
// `traffic`); ToolCommands+MonitorDNS.swift has `dns`; ToolCommands+MonitorSupport.swift what they share.

extension ToolCatalog {
    static var monitorCommands: [any ToolCommand.Type] {
        [ToolCommands.MonitorStatus.self, ToolCommands.MonitorStats.self,
         ToolCommands.MonitorConnections.self, ToolCommands.MonitorApps.self, ToolCommands.MonitorHosts.self, ToolCommands.MonitorLog.self,
         ToolCommands.MonitorTraffic.self, ToolCommands.MonitorHistoryShow.self, ToolCommands.MonitorHistoryForget.self]
            + monitorDNSCommands
    }

    static var monitorGroups: [CommandGroup] {
        [CommandGroup("history", topic: .monitor, summary: "GuardDog’s history of connections: how much it keeps, and deleting it.",
                      discussion: "GuardDog keeps every connection for the last 7 days (the log), traffic minute by minute for a month, and hour "
                        + "by hour for as long as Settings ▸ Monitor ▸ Keep history for says.",
                      defaultCommand: "show"),
         monitorDNSGroup]
    }
}

extension ToolCommands {
    // MARK: - status

    /// `status`: what GuardDog is doing, as the menu bar panel and Settings ▸ General say it.
    public struct MonitorStatus: ToolCommand {
        public static let spec = CommandSpec(
            ["status"], topic: .overview, summary: "Show what GuardDog is doing: the filter, mode, alerts and figures",
            discussion: "Says whether the rules apply, the mode and the profile that’s on, the alerts waiting and the rules to review; the "
                + "connections since the filter started; the last 24 hours as the menu bar panel and the widgets count them (connections, those "
                + "denied and those a blocklist denied, data sent and received, and the rate now); how GuardDog’s DNS proxy is doing; whether "
                + "the filter can tell which apps make connections; whether Settings ▸ Security locks changes; and the versions.",
            examples: [CommandExample("guarddog status", "See what GuardDog is doing"),
                       CommandExample("guarddog status --json", "The same as JSON, for a script or a status bar")],
            json: "{\"filter\": {\"state\": \"on\", \"rulesApply\": true}, \"mode\": {\"mode\": \"ask\", \"title\": \"Ask\", \"setByProfile\": "
                + "false}, \"profile\", \"alertsWaiting\", \"rulesToReview\", \"runningSince\", \"connections\": {\"seen\", \"open\", \"denied\"}, "
                + "\"lastDay\": {\"connections\", \"denied\", \"blockedByBlocklists\", \"sent\", \"received\", \"sendRate\", \"receiveRate\", "
                + "\"dnsLookups\", \"dnsBlocked\"}, \"dns\": {\"state\", \"title\", \"isOn\"}, \"identity\": {\"state\", \"problem\"}, \"changes\": "
                + "{\"locked\", \"locks\", \"unlockedUntil\", \"asRoot\"}, \"versions\": {\"filter\", \"guarddog\"}}.")

        public init(_ input: CommandInput) throws {}

        struct State: Encodable {
            struct Switch: Encodable {
                /// "on", "off" or "offUntil".
                var state: String
                var until: Date?
                var rulesApply: Bool
            }

            struct Mode: Encodable {
                var mode: String
                var title: String
                var setByProfile: Bool
            }

            struct ProfileReference: Encodable {
                var id: UUID
                var name: String
            }

            struct Counts: Encodable {
                var seen: Int
                var open: Int
                var denied: Int
            }

            struct Day: Encodable {
                var connections: Int
                var denied: Int
                var blockedByBlocklists: Int
                var sent: UInt64
                var received: UInt64
                /// Bytes a second, over the last few seconds.
                var sendRate: Double
                var receiveRate: Double
                /// Nil while the DNS proxy is off.
                var dnsLookups: Int?
                var dnsBlocked: Int?
            }

            struct DNS: Encodable {
                var state: String
                var title: String
                /// Settings ▸ DNS has the proxy on.
                var isOn: Bool
            }

            struct Identity: Encodable {
                /// "working", "untested" or "failing".
                var state: String
                var problem: String?
            }

            struct Changes: Encodable {
                /// Settings ▸ Security locks something, and guarddog hasn't been let make locked changes.
                var locked: Bool
                /// What Settings ▸ Security locks: "rules", "switching", "settings", "globalRules".
                var locks: [String]
                var unlockedUntil: Date?
                /// guarddog runs as root: locked changes go through.
                var asRoot: Bool
            }

            struct Versions: Encodable {
                var filter: String
                var guarddog: String
            }

            var filter: Switch
            var mode: Mode
            var profile: ProfileReference?
            var alertsWaiting: Int?
            var rulesToReview: Int?
            var runningSince: Date
            var connections: Counts
            var lastDay: Day?
            var dns: DNS
            var identity: Identity
            var changes: Changes?
            var versions: Versions
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let status = try await filter.status()
            let settings = try await filter.settings()
            let library = try await filter.library()
            // What can't be read leaves its line out, rather than the whole status.
            let alerts = try? await filter.alerts()
            let rules = try? await filter.rules()
            let summary = try? await filter.ask(.summary) { if case let .summary(summary) = $0 { summary } else { nil } }
            // Answered: unlocked until a time, or not (nil). Not answered: nil.
            let access: Date?? = try? await filter.ask(.access) { (response: FilterResponse) -> Date?? in
                if case let .access(until) = response { return .some(until) }
                return nil
            }
            let now = context.now
            let zone = context.timeZone
            let style = context.output.style

            let profile = library.profile(settings.activeProfileID)
            let mode = profile?.mode ?? settings.mode
            var switchState = State.Switch(state: "on", until: nil, rulesApply: settings.filterSwitch.isOn(at: now))
            switch settings.filterSwitch {
            case .on: break
            case .off: switchState.state = "off"
            case let .offUntil(end) where end > now:
                switchState.state = "offUntil"
                switchState.until = end
            case .offUntil: break
            }
            let security = settings.security
            var locks: [String] = []
            if security.locksRules { locks.append("rules") }
            if security.locksSwitching { locks.append("switching") }
            if security.locksSettings { locks.append("settings") }
            if security.locksGlobalRules { locks.append("globalRules") }
            let unlockedUntil = (access ?? nil).flatMap { $0 > now ? $0 : nil }
            let changes = access.map { _ in
                State.Changes(locked: security.isLocking && unlockedUntil == nil, locks: locks,
                              unlockedUntil: unlockedUntil == .distantFuture ? nil : unlockedUntil, asRoot: unlockedUntil == .distantFuture)
            }
            let dnsState = settings.dns.isOn ? (status.dns ?? .off) : .off
            let identity: State.Identity = switch status.identity {
            case .working: State.Identity(state: "working")
            case .untested: State.Identity(state: "untested")
            case let .failing(reason): State.Identity(state: "failing", problem: reason)
            }
            let state = State(
                filter: switchState, mode: State.Mode(mode: CommandLineTool.modeWord(mode), title: mode.title, setByProfile: profile?.mode != nil),
                profile: profile.map { State.ProfileReference(id: $0.id, name: $0.name) }, alertsWaiting: alerts?.count,
                rulesToReview: rules?.count { $0.needsReview }, runningSince: status.startedAt,
                connections: State.Counts(seen: status.connectionsSeen, open: status.connectionsOpen, denied: status.connectionsDenied),
                lastDay: summary.map { summary in
                    State.Day(connections: summary.connections, denied: summary.denied, blockedByBlocklists: summary.blockedByBlocklists,
                              sent: summary.sent, received: summary.received, sendRate: summary.sendRate, receiveRate: summary.receiveRate,
                              dnsLookups: summary.dnsLookups, dnsBlocked: summary.dnsBlocked)
                },
                dns: State.DNS(state: dnsState.rawValue, title: dnsState.title, isOn: settings.dns.isOn), identity: identity, changes: changes,
                versions: State.Versions(filter: status.build.isEmpty ? status.version : "\(status.version) (\(status.build))",
                                         guarddog: context.environment.version.isEmpty ? "unknown" : context.environment.version))
            context.output.show(state, Self.text(state, settings: settings, summary: summary, now: now, timeZone: zone, style: style))
        }

        static func text(_ state: State, settings: FilterSettings, summary: ActivitySummary?, now: Date, timeZone: TimeZone, style: TextStyle) -> String {
            var rows: [(String, String)] = []
            let filterWords = CommandLineTool.switchSummary(settings.filterSwitch, now: now, timeZone: timeZone)
            rows.append(("Filter", state.filter.rulesApply ? style.green(filterWords + ": the rules apply") : style.red(filterWords)
                         + ": every connection is allowed"))
            rows.append(("Mode", state.mode.title + (state.mode.setByProfile ? ", set by the profile “\(state.profile?.name ?? "")”" : "")))
            rows.append(("Profile", state.profile?.name ?? "None"))
            if let waiting = state.alertsWaiting {
                rows.append(("Alerts waiting", waiting == 0 ? "None" : style.orange(MonitorText.number(waiting))))
            }
            if let review = state.rulesToReview {
                rows.append(("To review", review == 0 ? "None" : style.blue(CommandLineTool.count(review, "rule"))))
            }
            rows.append(("Running since", "\(MonitorText.time(state.runningSince, timeZone: timeZone)) "
                         + "(\(CommandLineTool.duration(now.timeIntervalSince(state.runningSince))))"))
            let counts = state.connections
            rows.append(("Connections", "\(MonitorText.number(counts.seen)) seen, \(MonitorText.number(counts.open)) open, "
                         + "\(MonitorText.number(counts.denied)) denied since it started"))
            if let day = state.lastDay {
                var denied = "\(MonitorText.number(day.denied)) denied"
                if day.blockedByBlocklists > 0 { denied += " (\(MonitorText.number(day.blockedByBlocklists)) by blocklists)" }
                rows.append(("Last 24 hours", "\(CommandLineTool.count(day.connections, "connection")), " + (day.denied > 0 ? style.red(denied) : denied)))
                rows.append(("Sent", "\(MonitorText.amount(day.sent)) in the last 24 hours; \(MonitorText.rate(day.sendRate)) now"))
                rows.append(("Received", "\(MonitorText.amount(day.received)) in the last 24 hours; \(MonitorText.rate(day.receiveRate)) now"))
            }
            var dns = MonitorDNSWords.state(DNSState(rawValue: state.dns.state) ?? .off, style: style)
            if let lookups = summary?.dnsLookups, state.dns.isOn {
                dns += ": \(CommandLineTool.count(lookups, "lookup")), \(MonitorText.number(summary?.dnsBlocked ?? 0)) blocked in the last 24 hours"
            } else if state.dns.isOn, state.dns.state == DNSState.off.rawValue {
                dns += ", though Settings ▸ DNS has it on"
            }
            rows.append(("DNS proxy", dns))
            switch state.identity.state {
            case "working": rows.append(("Identifying apps", "Working"))
            case "untested": rows.append(("Identifying apps", "Not tried yet"))
            default: rows.append(("Identifying apps", style.red("Failing: the filter can’t tell which apps make connections: \(state.identity.problem ?? "")")))
            }
            if let changes = state.changes {
                let words: String
                if changes.asRoot {
                    words = "Unlocked: guarddog runs as root"
                } else if let until = changes.unlockedUntil {
                    words = "Unlocked until \(MonitorText.time(until, timeZone: timeZone))"
                } else if changes.locked {
                    words = "Locked: Settings ▸ Security asks an administrator"
                } else {
                    words = "Not locked: Settings ▸ Security locks nothing"
                }
                rows.append(("Changes", words))
            }
            rows.append(("Versions", "filter \(state.versions.filter), guarddog \(state.versions.guarddog)"))
            return MonitorText.rows(rows)
        }
    }

    // MARK: - stats

    /// `stats`: the Monitor's Statistics, in text.
    public struct MonitorStats: ToolCommand {
        static let rangeChoices: [OptionSpec.Choice] = [
            .init("hour", "The last hour, minute by minute"),
            .init("day", "The last 24 hours, hour by hour"),
            .init("week", "The last 7 days, a quarter of a day at a time"),
            .init("month", "The last 30 days, day by day"),
            .init("year", "The last 12 months, month by month"),
        ]

        public static let spec = CommandSpec(
            ["stats"], topic: .overview, summary: "Show the Monitor’s statistics: totals and the busiest apps and places",
            discussion: "As the Monitor’s Statistics show them: data sent and received, connections made and denied, and how many apps, hosts, "
                + "countries and towns; then the apps, domains, countries and towns with the most traffic, the ports and protocols most "
                + "connections went to, and the busiest times. --range picks one of the Statistics’ ranges, each ending with the bar going on now; "
                + "--since and --until give any other time. Where hosts are comes from the location database inside GuardDog: nothing is looked "
                + "up online.",
            options: [.value("range", "<range>", "One of the Statistics’ ranges", choices: rangeChoices, default: "day"),
                      .value("since", "<time>", "From this time on, in place of a range: 2h, 3d, today or a date"),
                      .value("until", "<time>", "Up to this time (unless given: now)"),
                      .value("app", "<app>", "Only this app’s connections: its name, bundle identifier or path"),
                      .value("top", "<n>", "How many apps, domains, places, ports and times to list, from 1 to 50", default: "6")],
            examples: [CommandExample("guarddog stats", "The last 24 hours"),
                       CommandExample("guarddog stats --range week", "The last 7 days, with the busiest hours of an average day"),
                       CommandExample("guarddog stats --since 2h --top 10", "The last two hours, the ten busiest of each"),
                       CommandExample("guarddog stats --app Safari --json", "Safari’s figures, as JSON")],
            json: "{\"range\", \"title\", \"start\", \"end\", \"onlyApps\", \"totals\": {\"sent\", \"received\", \"connections\", \"denied\", "
                + "\"apps\", \"hosts\", \"countries\", \"places\"}, \"busiest\", \"bars\": [{\"start\", \"end\", \"sent\", \"received\", "
                + "\"connections\", \"denied\"}], \"hoursOfDay\", \"activeDays\", \"apps\"/\"domains\"/\"countries\"/\"places\": {\"top\": "
                + "[{\"id\", \"name\", \"sent\", \"received\", \"connections\", \"denied\"}], \"others\"}, \"services\": {\"top\": [{\"port\", "
                + "\"protocol\", \"title\", \"connections\"}], …}, \"locationDatabase\"}.")

        var range: StatisticsRange
        var window: MonitorWindow?
        var app: String?
        var top: Int

        public init(_ input: CommandInput) throws {
            if input.has("range"), input.has("since") || input.has("until") {
                throw CommandLineError(.misuse, "Give --range, or --since and --until, not both.")
            }
            range = input.string("range").flatMap(StatisticsRange.init) ?? .day
            window = try (input.has("since") || input.has("until")) ? MonitorWindow.read(input) : nil
            app = input.string("app")
            top = try input.int("top", in: 1...50) ?? TrafficStatistics.listLength
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let settings = try await filter.settings()
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = context.timeZone
            let span: StatisticsSpan
            let title: String, phrase: String
            var shown: StatisticsRange?
            var note: String?
            if let window {
                span = Self.span(window, calendar: calendar)
                title = MonitorText.capitalized(window.phrase)
                phrase = window.phrase
            } else {
                let kept = settings.historyRetention
                let limited = range.limited(keeping: kept.days)
                if limited != range {
                    note = "GuardDog keeps \(kept.title.lowercased()) of history (Settings ▸ Monitor ▸ Keep history for), so these are \(limited.phrase)."
                }
                span = StatisticsSpan(limited, now: context.now, calendar: calendar)
                title = limited.title
                phrase = limited.phrase
                shown = limited
            }
            let found = try await filter.monitorHistory(span.interval)
            var hosts = found
            var appScope = HistoryScope.everything
            var apps: [String: ProcessIdentity] = [:]
            if let app {
                apps = try MonitorMatch.requireApps(app, in: MonitorMatch.identities(found), window: phrase)
                appScope = HistoryScope(apps: apps.keys.sorted())
                hosts = found.filter { apps[$0.key.app] != nil }
            }
            let places = MonitorPlaces(resources: context.environment.resources)
            let summaries = places.annotate(hosts.map(HostSummary.init))
            // As the Statistics do: while other people's connections are hidden, the chart covers the hosts listed.
            var buckets: [ChartBucket] = []
            let narrowed = settings.security.hidesOtherUsers
            if !narrowed || !summaries.isEmpty {
                let scope = narrowed ? HistoryScope(hosts: summaries.map(\.key)) : appScope
                buckets = try await filter.monitorChart(ChartQuery(interval: span.interval, step: span.step, scope: scope))
            }
            let statistics = TrafficStatistics(span: span, hosts: summaries, buckets: buckets, calendar: calendar, limit: top)
            let identities = MonitorMatch.identities(found)
            let report = Report(statistics, range: shown, title: title, apps: apps, identities: identities, places: places)
            if let note { context.output.note(note) }
            context.output.show(report, Self.text(statistics, title: title, phrase: phrase, apps: apps, identities: identities, places: places,
                                                  top: top, timeZone: context.timeZone, style: context.output.style))
        }

        /// The bars for a time given by --since and --until: minutes for up to two hours, hours for up to two days, days
        /// (asked for hour by hour, for the hours of the day) for up to 60, and days asked for by the day beyond.
        static func span(_ window: MonitorWindow, calendar: Calendar) -> StatisticsSpan {
            var span = StatisticsSpan(.day, now: window.end, calendar: calendar)
            let length = window.end.timeIntervalSince(window.start)
            let (range, bar, step): (StatisticsRange, TimeInterval, TimeInterval) = switch length {
            case ...7_200: (.hour, 60, 60)
            case ...172_800: (.day, 3_600, 3_600)
            case ...(60 * 86_400): (.month, 86_400, 3_600)
            default: (.year, 86_400, 86_400)
            }
            // The range says only whether the hours of the day are worked out: for days asked for hour by hour.
            span.range = range
            span.step = step
            var bars: [DateInterval] = []
            var start = bar < 86_400 ? Date(timeIntervalSince1970: (window.start.timeIntervalSince1970 / bar).rounded(.down) * bar)
                : calendar.startOfDay(for: window.start)
            while start < window.end {
                let next = bar < 86_400 ? start.addingTimeInterval(bar)
                    : calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(bar)
                bars.append(DateInterval(start: start, end: min(next, window.end)))
                start = next
            }
            span.bars = bars.isEmpty ? [window.interval] : bars
            return span
        }

        /// What --json writes.
        struct Report: Encodable {
            struct Totals: Encodable {
                var sent: UInt64
                var received: UInt64
                var connections: Int
                var denied: Int
                var apps: Int
                var hosts: Int
                /// Nil without the location database.
                var countries: Int?
                var places: Int?
            }

            struct Bar: Encodable {
                var start: Date
                var end: Date
                var sent: UInt64
                var received: UInt64
                var connections: Int
                var denied: Int

                init(_ bar: TrafficStatistics.Bar) {
                    start = bar.interval.start
                    end = bar.interval.end
                    sent = bar.counts.sent
                    received = bar.counts.received
                    connections = bar.counts.connections
                    denied = bar.counts.denied
                }
            }

            struct Hour: Encodable {
                var hour: Int
                var sent: UInt64
                var received: UInt64
                var connections: Double
            }

            struct Ranked: Encodable {
                /// The app's key, the domain, the country's code, or the place's map key.
                var id: String
                var name: String
                var country: String?
                var latitude: Double?
                var longitude: Double?
                var sent: UInt64
                var received: UInt64
                var connections: Int
                var denied: Int
            }

            struct Others: Encodable {
                var count: Int
                var sent: UInt64
                var received: UInt64
                var connections: Int
                var denied: Int
            }

            struct Ranking: Encodable {
                var top: [Ranked]
                var others: Others

                init(_ ranking: TrafficStatistics.Ranking, ranked: (TrafficStatistics.Tally) -> Ranked) {
                    top = ranking.top.map(ranked)
                    others = Others(count: ranking.othersCount, sent: ranking.others.sent, received: ranking.others.received,
                                    connections: ranking.others.connections, denied: ranking.others.denied)
                }
            }

            struct Service: Encodable {
                var port: UInt16?
                var `protocol`: String
                /// "https", "Port 8000", or the protocol.
                var title: String
                /// "TCP 443".
                var detail: String
                var connections: Int
            }

            struct Services: Encodable {
                var top: [Service]
                var othersCount: Int
                var othersConnections: Int
            }

            /// "hour", "day", "week", "month" or "year"; nil for --since and --until.
            var range: String?
            var title: String
            var start: Date
            var end: Date
            var onlyApps: [MonitorAppJSON]?
            var totals: Totals
            var busiest: Bar?
            var bars: [Bar]
            var hoursOfDay: [Hour]
            var activeDays: Int
            var apps: Ranking
            var domains: Ranking
            var countries: Ranking
            var places: Ranking
            var services: Services
            var locationDatabase: Bool

            init(_ statistics: TrafficStatistics, range: StatisticsRange?, title: String, apps chosen: [String: ProcessIdentity],
                 identities: [String: ProcessIdentity], places database: MonitorPlaces) {
                let figures = statistics.figures
                let located = database.isAvailable
                self.range = range?.rawValue
                self.title = title
                start = statistics.span.interval.start
                end = statistics.span.interval.end
                onlyApps = chosen.isEmpty ? nil : chosen.sorted { $0.key < $1.key }.map { MonitorAppJSON($0.value, key: $0.key) }
                totals = Totals(sent: figures.sent, received: figures.received, connections: figures.connections, denied: figures.denied,
                                apps: figures.apps, hosts: figures.hosts, countries: located ? figures.countries : nil,
                                places: located ? figures.places : nil)
                busiest = statistics.busiestBar.map(Bar.init)
                bars = statistics.bars.map(Bar.init)
                hoursOfDay = statistics.hoursOfDay.map { Hour(hour: $0.hour, sent: $0.sent, received: $0.received, connections: $0.connections) }
                activeDays = statistics.activeDays
                func plain(_ name: @escaping (String) -> String) -> (TrafficStatistics.Tally) -> Ranked {
                    { tally in
                        Ranked(id: tally.id, name: name(tally.id), sent: tally.sent, received: tally.received, connections: tally.connections,
                               denied: tally.denied)
                    }
                }
                apps = Ranking(statistics.apps, ranked: plain { identities[$0].map(MonitorText.app) ?? $0 })
                domains = Ranking(statistics.domains, ranked: plain { DomainName.unicode($0) })
                countries = Ranking(statistics.countries, ranked: plain { MonitorText.country($0) })
                let locations = statistics.locations
                places = Ranking(statistics.places) { tally in
                    let location = locations[tally.id]
                    return Ranked(id: tally.id, name: location?.title ?? tally.id, country: location?.country, latitude: location?.latitude,
                                  longitude: location?.longitude, sent: tally.sent, received: tally.received, connections: tally.connections,
                                  denied: tally.denied)
                }
                services = Services(top: statistics.services.top.map {
                    Service(port: $0.port, protocol: $0.transport.title, title: $0.title, detail: $0.detail, connections: $0.connections)
                }, othersCount: statistics.services.othersCount, othersConnections: statistics.services.othersConnections)
                locationDatabase = located
            }
        }

        static func text(_ statistics: TrafficStatistics, title: String, phrase: String, apps: [String: ProcessIdentity],
                         identities: [String: ProcessIdentity], places: MonitorPlaces, top limit: Int, timeZone: TimeZone, style: TextStyle) -> String {
            let interval = statistics.span.interval
            let appNames = apps.isEmpty ? nil : MonitorMatch.names(apps.values.map(MonitorText.app))
            let heading = (appNames.map { "\($0): " } ?? "") + "\(title), \(MonitorText.time(interval.start, timeZone: timeZone)) to "
                + MonitorText.time(min(interval.end, statistics.span.now), timeZone: timeZone)
            guard !statistics.isEmpty else {
                let why = appNames.map { "\($0) made no connections \(MonitorText.during(phrase))." } ?? "No app made or took a connection \(MonitorText.during(phrase))."
                return "\(style.bold(heading))\n\nNo Connections: \(why)"
            }
            let figures = statistics.figures
            var rows: [(String, String)] = [
                ("Sent", MonitorText.bytes(figures.sent)),
                ("Received", MonitorText.bytes(figures.received)),
                ("Connections", MonitorText.number(figures.connections)),
                ("Denied", figures.denied == 0 ? "None"
                    : style.red(MonitorText.number(figures.denied)) + " (\(MonitorText.percent(Double(figures.denied) / Double(max(1, figures.connections)))))"),
                ("Apps", MonitorText.number(figures.apps)),
                ("Hosts", MonitorText.number(figures.hosts)),
            ]
            if places.isAvailable {
                rows.append(("Countries", MonitorText.number(figures.countries)))
                rows.append(("Towns and cities", MonitorText.number(figures.places)))
            }
            if let busiest = statistics.busiestBar {
                rows.append(("Busiest", "\(MonitorText.period(busiest.interval, timeZone: timeZone)), "
                             + MonitorText.bytes(busiest.counts.sent + busiest.counts.received)))
            } else {
                rows.append(("Busiest", "Nothing was sent or received."))
            }
            var sections = [style.bold(heading), MonitorText.rows(rows)]

            func ranking(_ heading: String, _ column: String, _ ranking: TrafficStatistics.Ranking, empty: String, name: (String) -> String) {
                guard !ranking.top.isEmpty else {
                    sections.append("\(style.bold(heading))\n\(empty)")
                    return
                }
                var table = TextTable([.init(column, limit: 40), .init("Sent", .right), .init("Received", .right), .init("Connections", .right),
                                       .init("Denied", .right)])
                for tally in ranking.top {
                    table.rows.append([name(tally.id), MonitorText.bytes(tally.sent), MonitorText.bytes(tally.received),
                                       MonitorText.number(tally.connections), tally.denied == 0 ? "–" : MonitorText.number(tally.denied)])
                }
                if ranking.othersCount > 0 {
                    let others = ranking.others
                    table.rows.append(["\(ranking.othersCount) more", MonitorText.bytes(others.sent), MonitorText.bytes(others.received),
                                       MonitorText.number(others.connections), others.denied == 0 ? "–" : MonitorText.number(others.denied)])
                }
                sections.append(style.bold(heading) + "\n" + table.render(style: style) { _, column, cell in
                    column == 4 && cell.trimmingCharacters(in: .whitespaces) != "–" ? style.red(cell) : cell
                })
            }
            ranking("Apps by traffic", "App", statistics.apps, empty: "No app sent or received anything.") {
                identities[$0].map(MonitorText.app) ?? $0
            }
            ranking("Domains by traffic", "Domain", statistics.domains, empty: "No domain sent or received anything.") { DomainName.unicode($0) }
            if places.isAvailable {
                ranking("Countries by traffic", "Country", statistics.countries,
                        empty: "No address on the internet was found in the location database.") { MonitorText.country($0) }
                let locations = statistics.locations
                ranking("Towns and cities by traffic", "Town or city", statistics.places,
                        empty: "No town or city is known for these addresses, only their countries.") { key in
                    guard let location = locations[key] else { return key }
                    return location.country.map { "\(location.title), \(MonitorText.country($0))" } ?? location.title
                }
            }
            let services = statistics.services
            if services.top.isEmpty {
                sections.append("\(style.bold("Ports and protocols of outgoing connections"))\nNo outgoing connections.")
            } else {
                var table = TextTable([.init("Service"), .init("Port"), .init("Connections", .right)])
                table.rows = services.top.map { [$0.title, $0.detail, MonitorText.number($0.connections)] }
                if services.othersCount > 0 { table.rows.append(["\(services.othersCount) more", "", MonitorText.number(services.othersConnections)]) }
                sections.append(style.bold("Ports and protocols of outgoing connections") + "\n" + table.render(style: style))
            }
            if !statistics.hoursOfDay.isEmpty {
                let busiest = statistics.hoursOfDay.filter { $0.total > 0 }.sorted { $0.total > $1.total || ($0.total == $1.total && $0.hour < $1.hour) }
                var table = TextTable([.init("Hour"), .init("Sent", .right), .init("Received", .right), .init("Connections", .right)])
                table.rows = busiest.prefix(limit).map {
                    [String(format: "%02d:00", $0.hour), MonitorText.bytes($0.sent), MonitorText.bytes($0.received), String(format: "%.0f", $0.connections)]
                }
                let days = statistics.activeDays == 1 ? "the 1 day" : "the \(statistics.activeDays) days"
                sections.append(style.bold("Busiest hours of an average day, over \(days) with traffic") + "\n"
                                + (table.rows.isEmpty ? "No traffic." : table.render(style: style)))
            } else {
                let busiest = statistics.bars.filter { $0.counts.sent + $0.counts.received > 0 }
                    .sorted { ($0.counts.sent + $0.counts.received, $1.interval.start) > ($1.counts.sent + $1.counts.received, $0.interval.start) }
                var table = TextTable([.init("Time"), .init("Sent", .right), .init("Received", .right), .init("Connections", .right),
                                       .init("Denied", .right)])
                table.rows = busiest.prefix(limit).map {
                    [MonitorText.period($0.interval, timeZone: timeZone), MonitorText.bytes($0.counts.sent), MonitorText.bytes($0.counts.received),
                     MonitorText.number($0.counts.connections), $0.counts.denied == 0 ? "–" : MonitorText.number($0.counts.denied)]
                }
                sections.append(style.bold("Busiest times") + "\n" + (table.rows.isEmpty ? "No traffic." : table.render(style: style)))
            }
            if !places.isAvailable {
                sections.append("Countries and towns aren’t shown: GuardDog’s location database isn’t beside this guarddog.")
            }
            return sections.joined(separator: "\n\n")
        }
    }

    // MARK: - apps

    /// `apps`: each app in the history, with its traffic.
    public struct MonitorApps: ToolCommand {
        static let sortChoices: [OptionSpec.Choice] = [
            .init("traffic", "The most data sent and received first"),
            .init("connections", "The most connections first"),
            .init("denied", "The most connections denied first"),
            .init("recent", "The latest active first"),
            .init("name", "By name"),
        ]

        public static let spec = CommandSpec(
            ["apps"], topic: .monitor, summary: "List the apps that made or took connections, with their traffic",
            discussion: "From GuardDog’s history, as the Monitor lists them: each app’s data sent and received, its connections and those "
                + "denied, how many hosts it reached and when it was last active. The last 24 hours unless --since or --until say otherwise.",
            options: [.value("since", "<time>", "From this time on: 2h, 3d, today or a date", default: "24h"),
                      .value("until", "<time>", "Up to this time (unless given: now)"),
                      .value("sort", "<order>", "How to order them", choices: sortChoices, default: "traffic"),
                      .value("limit", "<n>", "List at most this many")],
            examples: [CommandExample("guarddog apps", "The apps of the last 24 hours, the busiest first"),
                       CommandExample("guarddog apps --since 7d --sort denied", "The apps denied most this week"),
                       CommandExample("guarddog apps --limit 5 --json", "The five busiest, as JSON")],
            json: "a list of {\"key\", \"name\", \"path\", \"bundleID\", \"signer\", \"sent\", \"received\", \"connections\", \"denied\", "
                + "\"hosts\", \"firstSeen\", \"lastActivity\"}.")

        var window: MonitorWindow
        var order: TrafficOrder
        var limit: Int?

        public init(_ input: CommandInput) throws {
            window = try MonitorWindow.read(input)
            order = MonitorHosts.order(input.string("sort"))
            limit = try input.int("limit", in: 1...100_000)
        }

        struct Row: Encodable {
            var key: String
            var name: String
            var path: String?
            var bundleID: String?
            var signer: String
            var sent: UInt64
            var received: UInt64
            var connections: Int
            var denied: Int
            var hosts: Int
            var firstSeen: Date
            var lastActivity: Date
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let found = try await filter.monitorHistory(window.interval)
            var apps = AppSummary.build(found.map(HostSummary.init), identities: MonitorMatch.identities(found), order: order)
            if let limit { apps = Array(apps.prefix(limit)) }
            let rows = apps.map { app in
                Row(key: app.id, name: MonitorText.app(app.identity), path: app.identity.path.isEmpty ? nil : app.identity.path,
                    bundleID: app.identity.bundleID, signer: app.identity.signer.rawValue, sent: app.sent, received: app.received,
                    connections: app.totalConnections, denied: app.verdicts.denied, hosts: app.hosts.count, firstSeen: app.firstSeen,
                    lastActivity: app.lastActivity)
            }
            let style = context.output.style
            let zone = context.timeZone
            context.output.show(rows, rows.isEmpty ? "No app made or took a connection \(MonitorText.during(window.phrase))." : {
                var table = TextTable([.init("App", limit: 32), .init("Sent", .right), .init("Received", .right), .init("Connections", .right),
                                       .init("Denied", .right), .init("Hosts", .right), .init("Last Active")])
                table.rows = rows.map {
                    [$0.name, MonitorText.bytes($0.sent), MonitorText.bytes($0.received), MonitorText.number($0.connections),
                     $0.denied == 0 ? "–" : MonitorText.number($0.denied), MonitorText.number($0.hosts), MonitorText.time($0.lastActivity, timeZone: zone)]
                }
                return table.render(style: style) { _, column, cell in
                    column == 4 && cell.trimmingCharacters(in: .whitespaces) != "–" ? style.red(cell) : cell
                }
            }())
        }
    }

    // MARK: - hosts

    /// `hosts`: the hosts in the history, by host, domain or country.
    public struct MonitorHosts: ToolCommand {
        public static let spec = CommandSpec(
            ["hosts"], topic: .monitor, summary: "List the hosts apps reached, by host, domain or country",
            discussion: "From GuardDog’s history: each host (or domain, or country) with the apps that reached it, its connections and those "
                + "denied, the data sent and received, where it is and when it was last active. An incoming connection’s host is marked ←. "
                + "The last 24 hours unless --since or --until say otherwise. --host example.com covers the names under it too. Where hosts "
                + "are comes from the location database inside GuardDog: nothing is looked up online.",
            options: [.value("app", "<app>", "Only this app’s hosts: its name, bundle identifier or path"),
                      .value("host", "<name>", "Only this host, and the names under it"),
                      .value("since", "<time>", "From this time on: 2h, 3d, today or a date", default: "24h"),
                      .value("until", "<time>", "Up to this time (unless given: now)"),
                      .value("by", "<what>", "What to list", choices: [.init("host", "Each host, whichever apps reached it"),
                                                                       .init("domain", "Each domain, with the hosts under it"),
                                                                       .init("country", "Each country the hosts are in")], default: "host"),
                      .value("sort", "<order>", "How to order them", choices: MonitorApps.sortChoices, default: "traffic"),
                      .value("limit", "<n>", "List at most this many")],
            examples: [CommandExample("guarddog hosts", "The hosts of the last 24 hours, the busiest first"),
                       CommandExample("guarddog hosts --app Safari --since 7d", "Where Safari went this week"),
                       CommandExample("guarddog hosts --by country", "The countries the Mac talked to"),
                       CommandExample("guarddog hosts --by domain --sort denied --json", "The domains denied most, as JSON")],
            json: "a list of {\"host\" (with --by host), \"domain\", \"country\", \"countryName\", \"place\", \"organization\", \"direction\", "
                + "\"addresses\", \"ports\", \"protocols\", \"hosts\" (by domain or country), \"apps\": [{\"key\", \"name\", …}], \"connections\", "
                + "\"denied\", \"sent\", \"received\", \"firstSeen\", \"lastActivity\"}.")

        public enum Grouping: String, Sendable { case host, domain, country }

        var app: String?
        var host: String?
        var window: MonitorWindow
        var grouping: Grouping
        var order: TrafficOrder
        var limit: Int?

        public init(_ input: CommandInput) throws {
            app = input.string("app")
            host = input.string("host")
            window = try MonitorWindow.read(input)
            grouping = input.string("by").flatMap(Grouping.init) ?? .host
            order = Self.order(input.string("sort"))
            limit = try input.int("limit", in: 1...100_000)
        }

        static func order(_ word: String?) -> TrafficOrder {
            switch word {
            case "connections": .connections
            case "denied": .denials
            case "recent": .lastActivity
            case "name": .name
            default: .traffic
            }
        }

        struct Row: Encodable {
            var host: String?
            var domain: String?
            var country: String?
            var countryName: String?
            var place: String?
            var organization: String?
            var direction: String?
            var addresses: [String]?
            var ports: [UInt16]?
            var protocols: [String]?
            var hosts: Int?
            var apps: [MonitorAppJSON]
            var connections: Int
            var denied: Int
            var sent: UInt64
            var received: UInt64
            var firstSeen: Date
            var lastActivity: Date

            /// What the row is listed by, for ordering by name.
            var title: String { host ?? domain ?? countryName ?? country ?? "" }
        }

        public func run(_ context: CommandContext) async throws {
            let places = MonitorPlaces(resources: context.environment.resources)
            if grouping == .country, !places.isAvailable { throw CommandLineError(.failure, MonitorPlaces.missing) }
            let filter = try await context.filter()
            let found = try await filter.monitorHistory(window.interval)
            let identities = MonitorMatch.identities(found)
            var hosts = found
            var appNames: String?
            if let app {
                let apps = try MonitorMatch.requireApps(app, in: identities, window: window.phrase)
                hosts = hosts.filter { apps[$0.key.app] != nil }
                appNames = MonitorMatch.names(apps.values.map(MonitorText.app))
            }
            if let host { hosts = hosts.filter { MonitorMatch.host($0.key.name, host) } }
            let summaries = places.annotate(hosts.map(HostSummary.init))
            var rows = Self.rows(summaries, by: grouping, identities: identities)
            rows.sort { a, b in
                switch order {
                case .traffic where a.sent + a.received != b.sent + b.received: return a.sent + a.received > b.sent + b.received
                case .connections where a.connections != b.connections: return a.connections > b.connections
                case .denials where a.denied != b.denied: return a.denied > b.denied
                case .lastActivity where a.lastActivity != b.lastActivity: return a.lastActivity > b.lastActivity
                default:
                    let names = a.title.localizedStandardCompare(b.title)
                    return names == .orderedSame ? (a.direction ?? "") < (b.direction ?? "") : names == .orderedAscending
                }
            }
            if let limit { rows = Array(rows.prefix(limit)) }
            let empty: String
            if let host {
                empty = "No host “\(host)” was reached \(MonitorText.during(window.phrase))\(appNames.map { " by \($0)" } ?? "")."
            } else {
                empty = appNames.map { "\($0) made no connections \(MonitorText.during(window.phrase))." } ?? "No app made or took a connection \(MonitorText.during(window.phrase))."
            }
            let style = context.output.style
            let zone = context.timeZone
            context.output.show(rows, rows.isEmpty ? empty : Self.table(rows, by: grouping, located: places.isAvailable, timeZone: zone, style: style))
        }

        static func rows(_ hosts: [HostSummary], by grouping: Grouping, identities: [String: ProcessIdentity]) -> [Row] {
            var order: [String] = []
            var groups: [String: [HostSummary]] = [:]
            for host in hosts {
                let key = switch grouping {
                case .host: host.direction.rawValue + "|" + host.name
                case .domain: host.domain
                case .country: host.geo?.country ?? ""
                }
                if groups[key] == nil { order.append(key) }
                groups[key, default: []].append(host)
            }
            return order.compactMap { key -> Row? in
                guard let members = groups[key], let first = members.first else { return nil }
                let appKeys = members.map(\.app).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
                let apps = appKeys.map { key in identities[key].map { MonitorAppJSON($0, key: key) } ?? MonitorAppJSON(.unknown, key: key) }
                var row = Row(apps: apps, connections: members.reduce(0) { $0 + $1.totalConnections }, denied: members.reduce(0) { $0 + $1.verdicts.denied },
                              sent: members.reduce(0) { $0 + $1.sent }, received: members.reduce(0) { $0 + $1.received },
                              firstSeen: members.map(\.firstSeen).min() ?? first.firstSeen,
                              lastActivity: members.map(\.lastActivity).max() ?? first.lastActivity)
                switch grouping {
                case .host:
                    row.host = first.name
                    row.domain = first.domain
                    row.direction = first.direction.rawValue
                    row.addresses = Array(Set(members.flatMap(\.addresses))).sorted()
                    row.ports = Array(Set(members.flatMap(\.ports))).sorted()
                    row.protocols = Array(Set(members.flatMap(\.transports))).sorted { $0.rawValue < $1.rawValue }.map(\.title)
                    let geo = members.lazy.compactMap(\.geo).first
                    row.country = geo?.country
                    row.countryName = geo?.country.map(MonitorText.country)
                    row.place = geo?.place?.title
                    row.organization = geo?.organization
                case .domain:
                    row.domain = key
                    row.hosts = Set(members.map(\.name)).count
                case .country:
                    row.country = key.isEmpty ? nil : key
                    row.countryName = key.isEmpty ? nil : MonitorText.country(key)
                    row.hosts = Set(members.map(\.name)).count
                }
                return row
            }
        }

        static func table(_ rows: [Row], by grouping: Grouping, located: Bool, timeZone: TimeZone, style: TextStyle) -> String {
            let first: TextTable.Column = switch grouping {
            case .host: .init("Host", limit: 40)
            case .domain: .init("Domain", limit: 40)
            case .country: .init("Country", limit: 32)
            }
            var columns = [first]
            if grouping != .host { columns.append(.init("Hosts", .right)) }
            columns += [.init("Apps", limit: 30), .init("Connections", .right), .init("Denied", .right), .init("Sent", .right), .init("Received", .right)]
            if grouping == .host, located { columns.append(.init("Where", limit: 32)) }
            if grouping != .country { columns.append(.init("Last Active")) }
            var table = TextTable(columns)
            for row in rows {
                var cells: [String]
                switch grouping {
                case .host: cells = [(row.direction == FlowDirection.incoming.rawValue ? "← " : "") + DomainName.unicode(row.host ?? "")]
                case .domain: cells = [DomainName.unicode(row.domain ?? ""), MonitorText.number(row.hosts ?? 0)]
                case .country: cells = [row.countryName.map { "\($0) (\(row.country ?? ""))" } ?? "No known place", MonitorText.number(row.hosts ?? 0)]
                }
                cells += [MonitorMatch.names(row.apps.map(\.name)), MonitorText.number(row.connections), row.denied == 0 ? "–" : MonitorText.number(row.denied),
                          MonitorText.bytes(row.sent), MonitorText.bytes(row.received)]
                if grouping == .host, located {
                    cells.append([row.place, row.countryName].compactMap { $0 }.joined(separator: ", "))
                }
                if grouping != .country { cells.append(MonitorText.time(row.lastActivity, timeZone: timeZone)) }
                table.rows.append(cells)
            }
            let denied = grouping == .host ? 3 : 4
            return table.render(style: style) { _, column, cell in
                column == denied && cell.trimmingCharacters(in: .whitespaces) != "–" ? style.red(cell) : cell
            }
        }
    }

    // MARK: - history

    /// `history` (`history show`): how much history GuardDog keeps, and what's in it.
    public struct MonitorHistoryShow: ToolCommand {
        public static let spec = CommandSpec(
            ["history", "show"], topic: .monitor, summary: "Show how much history GuardDog keeps, and how far back it goes",
            discussion: "GuardDog keeps every connection for the last 7 days (guarddog log), traffic minute by minute for a month, and hour by "
                + "hour for as long as Settings ▸ Monitor ▸ Keep history for says. This says how long that is, how far back the history goes, "
                + "and how many apps, hosts and connections it holds.",
            examples: [CommandExample("guarddog history", "How far back GuardDog’s history goes"),
                       CommandExample("guarddog history show --json", "The same, as JSON")],
            json: "{\"keptFor\": \"month\", \"keptForTitle\": \"1 Month\", \"keptDays\": 31, \"since\", \"apps\", \"hosts\", \"connections\", "
                + "\"denied\", \"sent\", \"received\"}.")

        public init(_ input: CommandInput) throws {}

        struct Report: Encodable {
            var keptFor: String
            var keptForTitle: String
            var keptDays: Int
            /// When the oldest traffic kept happened; nil while the history is empty.
            var since: Date?
            var apps: Int
            var hosts: Int
            var connections: Int
            var denied: Int
            var sent: UInt64
            var received: UInt64
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let kept = try await filter.settings().historyRetention
            let now = context.now
            let hosts = try await filter.monitorHistory(DateInterval(start: now.addingTimeInterval(-Double(kept.days) * 86_400), end: now))
            let counts = hosts.reduce(HistoryCounts()) { $0 + $1.counts }
            let report = Report(keptFor: kept.rawValue, keptForTitle: kept.title, keptDays: kept.days, since: hosts.map(\.firstSeen).min(),
                                apps: Set(hosts.map(\.key.app)).count, hosts: Set(hosts.map(\.key.name)).count, connections: counts.connections,
                                denied: counts.denied, sent: counts.sent, received: counts.received)
            let zone = context.timeZone
            context.output.show(report, {
                var rows = [("Kept for", "\(kept.title) (Settings ▸ Monitor ▸ Keep history for)")]
                guard let since = report.since else {
                    return MonitorText.rows(rows) + "\n\nThe history is empty: it fills in as apps make and take connections."
                }
                rows += [("Goes back to", "\(MonitorText.time(since, timeZone: zone)) (\(CommandLineTool.duration(now.timeIntervalSince(since))) ago)"),
                         ("Apps", MonitorText.number(report.apps)),
                         ("Hosts", MonitorText.number(report.hosts)),
                         ("Connections", "\(MonitorText.number(report.connections)), \(MonitorText.number(report.denied)) denied"),
                         ("Sent", MonitorText.bytes(report.sent)),
                         ("Received", MonitorText.bytes(report.received))]
                return MonitorText.rows(rows)
            }())
        }
    }

    /// `history forget`: Remove from List and Delete History, from the command line.
    public struct MonitorHistoryForget: ToolCommand {
        public static let spec = CommandSpec(
            ["history", "forget"], topic: .monitor, summary: "Delete the history of some apps or hosts, or all of it",
            discussion: "As the Monitor’s Remove from List and Delete History do: the traffic, the connections and where they went are deleted, "
                + "for an app (--app), a host and the names under it (--host; with --app, only that app’s), or everything (--all). The rules "
                + "stay, and connections still open stay listed until they close. It asks first; --yes goes ahead without asking.",
            options: [.value("app", "<app>", "Delete this app’s history: its name, bundle identifier or path"),
                      .value("host", "<name>", "Delete the history of this host, and the names under it"),
                      .flag("all", "Delete all of GuardDog’s history")],
            examples: [CommandExample("guarddog history forget --host ads.example.net", "Forget every app’s connections to it"),
                       CommandExample("guarddog history forget --app Safari --yes", "Forget Safari’s history, without asking"),
                       CommandExample("guarddog history forget --all --dry-run", "See what deleting all of it would do")],
            asksFirst: true,
            json: "{\"all\": false, \"apps\": [{\"key\", \"name\", …}], \"hosts\": [{\"app\", \"direction\", \"name\"}], \"changed\": true}.")

        var app: String?
        var host: String?
        var all: Bool

        public init(_ input: CommandInput) throws {
            app = input.string("app")
            host = input.string("host")
            all = input.has("all")
            if all, app != nil || host != nil {
                throw CommandLineError(.misuse, "--all deletes all of the history: give it alone, or name an app or a host without it.")
            }
            if !all, app == nil, host == nil {
                throw CommandLineError(.misuse, "Say what to forget: --app <app>, --host <name>, or --all for all of it.")
            }
        }

        struct Forgotten: Encodable {
            struct Host: Encodable {
                var app: String
                var direction: String
                var name: String
            }

            var all: Bool
            var apps: [MonitorAppJSON]
            var hosts: [Host]
            var changed: Bool?
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            guard !all else {
                if context.isDryRun {
                    context.output.wouldChange("delete GuardDog’s history: the traffic, the connections and the hosts it recorded",
                                               Forgotten(all: true, apps: [], hosts: []))
                    return
                }
                try context.confirm("Delete GuardDog’s history?")
                try await filter.perform(.forgetHistory(.everything))
                context.output.show(Forgotten(all: true, apps: [], hosts: [], changed: true),
                                    "Deleted GuardDog’s history: the traffic, the connections and the hosts it recorded. The rules stay.")
                return
            }
            let kept = try await filter.settings().historyRetention
            let now = context.now
            let found = try await filter.monitorHistory(DateInterval(start: now.addingTimeInterval(-Double(kept.days + 1) * 86_400), end: now))
            let identities = MonitorMatch.identities(found)
            var keys = found.map(\.key)
            var apps: [String: ProcessIdentity] = [:]
            if let app {
                apps = MonitorMatch.apps(app, in: identities)
                guard !apps.isEmpty else {
                    throw CommandLineError(.failure, "GuardDog has no history of an app “\(app)”. Run “guarddog apps --since \(kept.days)d” to see the apps it has.")
                }
                keys = keys.filter { apps[$0.app] != nil }
            }
            if let host {
                keys = keys.filter { MonitorMatch.host($0.name, host) }
                guard !keys.isEmpty else {
                    let whose = apps.isEmpty ? "" : " for \(MonitorMatch.names(apps.values.map(MonitorText.app)))"
                    throw CommandLineError(.failure, "GuardDog has no history of “\(host)”\(whose). Run “guarddog hosts --since \(kept.days)d” to see the "
                                           + "hosts it has.")
                }
            }
            let names = MonitorMatch.names(apps.values.map(MonitorText.app))
            let scope = host == nil ? HistoryScope(apps: apps.keys.sorted()) : HistoryScope(hosts: keys)
            let shownHosts = host == nil ? [] : keys.map { Forgotten.Host(app: $0.app, direction: $0.direction.rawValue, name: $0.name) }
            let shownApps = apps.sorted { $0.key < $1.key }.map { MonitorAppJSON($0.value, key: $0.key) }
            let hostNames = Set(keys.map(\.name))
            let what: String
            if host == nil {
                what = "\(CommandLineTool.possessive(names)) history"
            } else if hostNames.count == 1, let name = hostNames.first {
                what = "the history of \(apps.isEmpty ? "" : "\(CommandLineTool.possessive(names)) connections to ")\(DomainName.unicode(name))"
            } else {
                what = "the history of \(apps.isEmpty ? "" : "\(CommandLineTool.possessive(names)) connections to ")\(CommandLineTool.count(hostNames.count, "host"))"
            }
            if context.isDryRun {
                context.output.wouldChange("delete \(what)", Forgotten(all: false, apps: shownApps, hosts: shownHosts))
                return
            }
            try context.confirm("Delete \(what)?")
            try await filter.perform(.forgetHistory(scope))
            context.output.show(Forgotten(all: false, apps: shownApps, hosts: shownHosts, changed: true),
                                "Deleted \(what): the traffic, the connections and where they were reached. Connections still open stay listed "
                                    + "until they close.")
        }
    }
}
