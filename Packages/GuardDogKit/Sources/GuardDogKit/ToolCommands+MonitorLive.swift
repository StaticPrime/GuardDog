import Foundation

// The Monitor as it happens: the connections GuardDog's network filter has now (`connections`), the connection log
// (`log`) and traffic step by step (`traffic`). With --follow, each writes what the filter does from then on, until
// Ctrl-C (a JSON object a line with --json).

extension ToolCommands {
    // MARK: - connections

    /// `connections`: the connections open now and those that closed lately, as the filter has them.
    public struct MonitorConnections: ToolCommand {
        public static let spec = CommandSpec(
            ["connections"], topic: .monitor, summary: "List the connections open now and those that closed lately",
            discussion: "As GuardDog’s network filter has them: each connection open now and the latest to close, with its app, where it "
                + "goes, what the filter did and its traffic. The newest are listed, at the bottom.\n\n"
                + "--follow writes each connection as it opens, is decided (an alert answered) and closes, until Ctrl-C; with --json, a "
                + "JSON object a line.",
            options: MonitorSelection.options(verdicts: ["denied", "allowed", "waiting"]) + [
                .flag("open", "Only those open now"),
                .value("limit", "<n>", "List at most this many, the newest", default: "100"),
                .flag("follow", short: "f", "Write each connection as it opens, is decided and closes, until Ctrl-C"),
            ],
            examples: [CommandExample("guarddog connections", "The connections open now and those that closed lately"),
                       CommandExample("guarddog connections --open --app Safari", "Safari’s connections open now"),
                       CommandExample("guarddog connections --denied --json", "Those denied lately, as JSON"),
                       CommandExample("guarddog connections --follow --outgoing", "Each outgoing connection as it opens and closes")],
            follows: true,
            json: "a list of connections, oldest first: {\"id\", \"started\", \"closed\", \"isOpen\", \"app\": {\"key\", \"name\", \"path\", "
                + "\"bundleID\"}, \"via\", \"direction\", \"host\", \"address\", \"port\", \"protocol\", \"sent\", \"received\", \"verdict\": "
                + "{\"action\", \"reason\", \"word\", \"text\", \"rule\", \"entry\"}}. With --follow, a line for each change: {\"event\": "
                + "\"opened\", \"decided\" or \"closed\", \"at\", \"connection\": {…}}.")

        var selection: MonitorSelection
        var onlyOpen: Bool
        var limit: Int
        var follow: Bool

        public init(_ input: CommandInput) throws {
            selection = try MonitorSelection(input, verdicts: ["denied", "allowed", "waiting"])
            onlyOpen = input.has("open")
            follow = input.has("follow")
            if follow, let given = ["open", "limit"].first(where: input.has) {
                throw CommandLineError(.misuse, "--follow writes each connection as it opens and closes, from now on: leave out --\(given).")
            }
            limit = try input.int("limit", in: 1...100_000) ?? CommandLineTool.recentLimit
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            if follow { return try await follow(filter, context) }
            let records = try await filter.ask(.snapshot) { if case let .snapshot(records) = $0 { records } else { nil } }
            let matching = records.filter { selection.matches($0.facts, $0.verdict) && (!onlyOpen || $0.closed == nil) }
                .sorted { $0.facts.started > $1.facts.started }
            let shown = Array(matching.prefix(limit).reversed())
            let rows = shown.map { MonitorConnectionJSON($0.facts, verdict: $0.verdict, closed: $0.closed, sent: $0.traffic.sent, received: $0.traffic.received) }
            let empty = !selection.isEverything ? "No connections match. Run “guarddog connections” to see them all."
                : onlyOpen ? "No connections are open now." : "No connections are open, and none closed lately."
            context.output.show(rows, shown.isEmpty ? empty : Self.table(shown, now: context.now, timeZone: context.timeZone, style: context.output.style))
            if matching.count > limit {
                context.output.note("Showing the newest \(MonitorText.number(limit)) of \(MonitorText.number(matching.count)): "
                                    + "--limit \(matching.count) shows them all.")
            }
        }

        static func table(_ records: [FlowRecord], now: Date, timeZone: TimeZone, style: TextStyle) -> String {
            var table = TextTable([.init("Started"), .init("App", limit: 24), .init("Remote", limit: 44), .init("Protocol"), .init("Verdict"),
                                   .init("Sent", .right), .init("Received", .right), .init("State")])
            table.rows = records.map { record in
                [MonitorText.clock(record.facts.started, now: now, timeZone: timeZone), MonitorText.app(record.facts.app),
                 MonitorText.remote(record.facts), record.facts.transport.title, MonitorText.verdictWord(record.verdict),
                 MonitorText.bytes(record.traffic.sent), MonitorText.bytes(record.traffic.received), record.closed == nil ? "Open" : "Closed"]
            }
            return table.render(style: style) { row, column, cell in
                switch column {
                case 4: style.verdict(records[row].verdict.action, cell)
                case 7: records[row].closed == nil ? style.green(cell) : style.dim(cell)
                default: cell
                }
            }
        }

        /// Something that happened to a connection, as --follow --json writes it.
        struct Event: Encodable {
            /// "opened", "decided" or "closed".
            var event: String
            var at: Date
            var connection: MonitorConnectionJSON
        }

        private func follow(_ filter: FilterConnection, _ context: CommandContext) async throws {
            try await filter.perform(.subscribe(true))
            var tracker = MonitorTracker()
            tracker.seed((try? await filter.ask(.snapshot) { if case let .snapshot(records) = $0 { records } else { nil } }) ?? [])
            context.output.note("Showing each connection as it opens, is decided and closes. Press Ctrl-C to stop.")
            let output = context.output, zone = context.timeZone, selection = selection
            try await MonitorFollow.run(context, events: filter.events, state: tracker) { tracker, batch in
                for change in tracker.changes(batch) {
                    switch change {
                    case let .opened(facts, verdict):
                        guard selection.matches(facts, verdict) else { continue }
                        output.line(Event(event: "opened", at: facts.started,
                                          connection: MonitorConnectionJSON(facts, verdict: verdict, closed: verdict.action == .denied ? facts.started : nil,
                                                                            sent: 0, received: 0)),
                                    Self.line("opened", at: facts.started, facts, verdict, traffic: nil, timeZone: zone, style: output.style))
                    case let .decided(facts, verdict):
                        guard selection.matches(facts, verdict) else { continue }
                        let at = context.now
                        output.line(Event(event: "decided", at: at,
                                          connection: MonitorConnectionJSON(facts, verdict: verdict, closed: verdict.action == .denied ? at : nil,
                                                                            sent: 0, received: 0)),
                                    Self.line("decided", at: at, facts, verdict, traffic: nil, timeZone: zone, style: output.style))
                    case let .closed(facts, verdict, at, sent, received):
                        guard selection.matches(facts, verdict) else { continue }
                        output.line(Event(event: "closed", at: at,
                                          connection: MonitorConnectionJSON(facts, verdict: verdict, closed: at, sent: sent, received: received)),
                                    Self.line("closed", at: at, facts, verdict, traffic: (sent, received), timeZone: zone, style: output.style))
                    }
                }
            }
        }

        /// "2025-12-06 05:46:41  closed   Safari  →  www.example.com:443  TCP  allowed  1.2 KB sent, 34 KB received".
        static func line(_ word: String, at: Date, _ facts: FlowFacts, _ verdict: FlowVerdict, traffic: (sent: UInt64, received: UInt64)?,
                         timeZone: TimeZone, style: TextStyle) -> String {
            var fields = [CommandLineTool.timestamp(at, timeZone: timeZone), word.padding(toLength: 7, withPad: " ", startingAt: 0),
                          MonitorText.app(facts.app), facts.direction == .outgoing ? "→" : "←",
                          CommandLineTool.remoteText(name: facts.remoteHostname, endpoint: facts.remote, transport: facts.transport),
                          facts.transport.title, style.verdict(verdict.action, CommandLineTool.verdictText(verdict))]
            if let traffic { fields.append("\(MonitorText.amount(traffic.sent)) sent, \(MonitorText.amount(traffic.received)) received") }
            return fields.joined(separator: "  ")
        }
    }

    // MARK: - log

    /// `log`: the connection log, as `guarddog log` has always written it.
    public struct MonitorLog: ToolCommand {
        public static let spec = CommandSpec(
            ["log"], topic: .monitor, summary: "Show the connection log: the connections that started in a time",
            discussion: "Each connection GuardDog’s history keeps (the last 7 days): when it started, the app, → for outgoing or ← for "
                + "incoming, the host and port, the protocol and what the filter did, oldest first so the newest ends up at the bottom. "
                + "The latest 100 of the last 24 hours unless --since, --until or --limit say otherwise.\n\n"
                + "--follow writes each new connection as it starts, until Ctrl-C; with --json, a JSON object a line.",
            options: [.value("since", "<time>", "From this time on: 2h, 3d, today or a date", default: "24h"),
                      .value("until", "<time>", "Up to this time (unless given: now)")]
                + MonitorSelection.options(verdicts: ["denied", "allowed"])
                + [.value("limit", "<n>", "List at most this many, the latest", default: "100"),
                   .flag("follow", short: "f", "Write each new connection as it starts, until Ctrl-C")],
            examples: [CommandExample("guarddog log", "The latest connections of the last 24 hours"),
                       CommandExample("guarddog log --since 2h --app Safari", "Safari’s connections of the last two hours"),
                       CommandExample("guarddog log --denied --limit 20", "The last 20 connections denied"),
                       CommandExample("guarddog log --follow", "Each new connection as it starts, until Ctrl-C"),
                       CommandExample("guarddog log -f --json", "The same, a JSON object a line")],
            follows: true,
            json: "a list of connections, oldest first, as “guarddog connections --json” writes them; with --follow, a connection a line "
                + "as each starts.")

        var window: MonitorWindow
        var selection: MonitorSelection
        var limit: Int
        var follow: Bool

        public init(_ input: CommandInput) throws {
            follow = input.has("follow")
            if follow, let given = ["since", "until", "limit"].first(where: input.has) {
                throw CommandLineError(.misuse, "--follow writes each connection as it starts, from now on: leave out --\(given).")
            }
            window = try MonitorWindow.read(input)
            selection = try MonitorSelection(input, verdicts: ["denied", "allowed"])
            limit = try input.int("limit", in: 1...100_000) ?? CommandLineTool.recentLimit
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            if follow { return try await follow(filter, context) }
            var scope = HistoryScope.everything
            if !selection.isEverything {
                // The history says which hosts can have such connections, so the log is asked about those alone.
                let hosts = try await filter.monitorHistory(window.interval)
                var apps: [String: ProcessIdentity] = [:]
                if let app = selection.app { apps = try MonitorMatch.requireApps(app, in: MonitorMatch.identities(hosts), window: window.phrase) }
                let keys = hosts.filter { host in
                    (selection.app == nil || apps[host.key.app] != nil)
                        && (selection.host.map { MonitorMatch.host(host.key.name, $0) || host.addresses.contains($0) } ?? true)
                        && (selection.direction.map { host.key.direction == $0 } ?? true)
                        && (selection.verdict.map { $0 == .denied ? host.counts.denied > 0 : host.counts.connections > host.counts.denied } ?? true)
                }.map(\.key)
                guard !keys.isEmpty else { return show([], more: false, context) }
                scope = selection.host == nil && selection.direction == nil && selection.verdict == nil ? HistoryScope(apps: Array(apps.keys).sorted())
                    : HistoryScope(hosts: keys)
            }
            let (connections, more) = try await Self.fetch(filter, interval: window.interval, scope: scope, limit: limit) { selection.matches($0) }
            show(connections, more: more, context)
        }

        private func show(_ newestFirst: [LoggedConnection], more: Bool, _ context: CommandContext) {
            let connections = Array(newestFirst.reversed())
            let style = context.output.style, zone = context.timeZone
            let empty = !selection.isEverything ? "No connections match \(MonitorText.during(window.phrase)). Run “guarddog log” to see them all."
                : window.isDefault ? "No connections in the last day." : "No connections \(MonitorText.during(window.phrase))."
            context.output.show(connections.map(MonitorConnectionJSON.init), connections.isEmpty ? empty : connections.map { connection in
                Self.colored(CommandLineTool.logLine(connection, timeZone: zone), verdict: connection.verdict, style: style)
            }.joined(separator: "\n"))
            if more {
                context.output.note("Showing the latest \(MonitorText.number(limit)): there are more, which --limit or --since can show.")
            }
        }

        /// The log's connections in a time, newest first: those `keep` keeps, at most `limit`, and whether there are more. Asked
        /// a page at a time when `keep` leaves some out.
        static func fetch(_ filter: FilterConnection, interval: DateInterval, scope: HistoryScope, limit: Int,
                          keep: (LoggedConnection) -> Bool) async throws -> (connections: [LoggedConnection], more: Bool) {
            let page = min(100_001, max(limit + 1, 1_000))
            var found: [LoggedConnection] = []
            var seen = Set<UUID>()
            var end = interval.end
            for _ in 0..<50 {
                let query = LogQuery(interval: DateInterval(start: interval.start, end: end), scope: scope, limit: page)
                let batch = try await filter.ask(.log(query)) { if case let .log(connections) = $0 { connections } else { nil } }
                for connection in batch where seen.insert(connection.id).inserted && keep(connection) {
                    found.append(connection)
                    if found.count > limit { return (Array(found.prefix(limit)), true) }
                }
                // The log answers the newest first: the next page ends where this one did (those started at that very moment
                // come again, and are skipped).
                guard batch.count >= page, let oldest = batch.last?.started, oldest > interval.start, oldest < end else { break }
                end = min(end, oldest.addingTimeInterval(0.000_001))
            }
            return (found, false)
        }

        /// A line with its verdict at the end in the verdict's colour.
        static func colored(_ line: String, verdict: FlowVerdict, style: TextStyle) -> String {
            let words = CommandLineTool.verdictText(verdict)
            guard style.isOn, line.hasSuffix(words) else { return line }
            return String(line.dropLast(words.count)) + style.verdict(verdict.action, words)
        }

        private func follow(_ filter: FilterConnection, _ context: CommandContext) async throws {
            try await filter.perform(.subscribe(true))
            context.output.note("Showing each new connection as it starts. Press Ctrl-C to stop.")
            let output = context.output, zone = context.timeZone, selection = selection
            try await MonitorFollow.run(context, events: filter.events, state: ()) { _, batch in
                for case let .opened(facts, verdict) in batch where selection.matches(facts, verdict) {
                    output.line(MonitorConnectionJSON(facts, verdict: verdict, closed: verdict.action == .denied ? facts.started : nil, sent: 0, received: 0),
                                Self.colored(CommandLineTool.eventLine(facts, verdict: verdict, timeZone: zone), verdict: verdict, style: output.style))
                }
            }
        }
    }

    // MARK: - traffic

    /// `traffic`: traffic step by step, as the Monitor's chart has it; the hosts as CSV; or each connection as it closes.
    public struct MonitorTraffic: ToolCommand {
        static let stepChoices: [OptionSpec.Choice] = [
            .init("1m", "Minute by minute"), .init("5m", "Five minutes at a time"), .init("1h", "Hour by hour"), .init("1d", "Day by day"),
        ]

        public static let spec = CommandSpec(
            ["traffic"], topic: .monitor, summary: "Show traffic step by step as the Monitor’s chart does, or as CSV",
            discussion: "Data sent and received, connections and those denied, in steps across a time: the last 24 hours hour by hour "
                + "unless --since, --until or --every say otherwise. Steps of minutes reach back a month (as long as the history keeps "
                + "minutes); longer steps reach as far as it keeps anything (Settings ▸ Monitor ▸ Keep history for).\n\n"
                + "--csv writes instead a line for each app’s connections to each host one way, as CSV: app, host, direction, "
                + "connections, sent and received (bytes). --follow writes a line of CSV for each connection as it closes (or is "
                + "denied), until Ctrl-C: started, closed, app, host, address, port, protocol, direction, verdict, sent and received; "
                + "with --json, a JSON object a line.",
            options: [.value("since", "<time>", "From this time on: 2h, 3d, today or a date", default: "24h"),
                      .value("until", "<time>", "Up to this time (unless given: now)"),
                      .value("from", "<time>", "The same as --since", hidden: true),
                      .value("to", "<time>", "The same as --until", hidden: true),
                      .value("every", "<step>", "How long each step is (unless given: one that suits the time)", choices: stepChoices),
                      .value("app", "<app>", "Only this app’s traffic: its name, bundle identifier or path"),
                      .flag("csv", "Write each app’s traffic to each host as CSV"),
                      .flag("follow", short: "f", "Write each connection as it closes, as CSV, until Ctrl-C")],
            examples: [CommandExample("guarddog traffic", "The last 24 hours, hour by hour"),
                       CommandExample("guarddog traffic --since 7d --every 1d", "The last week, day by day"),
                       CommandExample("guarddog traffic --app Safari --since 2h --every 5m", "Safari’s last two hours, five minutes at a time"),
                       CommandExample("guarddog traffic --csv --since 2025-12-01 --until 2025-12-02", "A day’s traffic, host by host, as CSV"),
                       CommandExample("guarddog traffic --follow", "Each connection as it closes, as CSV, until Ctrl-C")],
            follows: true,
            json: "{\"start\", \"end\", \"step\" (seconds), \"onlyApps\", \"steps\": [{\"start\", \"sent\", \"received\", \"connections\", "
                + "\"denied\"}], \"total\": {\"sent\", \"received\", \"connections\", \"denied\"}}; with --follow, a connection a line as "
                + "each closes, as “guarddog connections --json” writes them.")

        var window: MonitorWindow
        var step: TimeInterval
        var app: String?
        var csv: Bool
        var follow: Bool

        public init(_ input: CommandInput) throws {
            for (name, older) in [("since", "from"), ("until", "to")] where input.has(name) && input.has(older) {
                throw CommandLineError(.misuse, "Give --\(name) or --\(older) (an older spelling of it), not both.")
            }
            follow = input.has("follow")
            csv = input.has("csv")
            app = input.string("app")
            if follow, let given = ["since", "until", "from", "to", "every"].first(where: input.has) {
                throw CommandLineError(.misuse, "--follow writes each connection as it closes, from now on: leave out --\(given).")
            }
            if csv, input.has("every") {
                throw CommandLineError(.misuse, "--csv writes each app’s traffic to each host, not steps: leave out --every.")
            }
            window = try MonitorWindow.read(input, since: input.has("from") ? "from" : "since", until: input.has("to") ? "to" : "until")
            step = input.string("every").map(Self.seconds) ?? Self.automaticStep(window.interval.duration)
            let count = Int((window.end.timeIntervalSince(Self.alignedStart(window.start, step: step, timeZone: input.timeZone)) / step).rounded(.up))
            if count > Self.mostSteps {
                throw CommandLineError(.misuse, "That’s \(MonitorText.number(count)) steps, and guarddog writes at most "
                                       + "\(MonitorText.number(Self.mostSteps)): give a longer --every, or a shorter time.")
            }
        }

        static let mostSteps = 5_000

        static func seconds(_ word: String) -> TimeInterval {
            switch word {
            case "1m": 60
            case "5m": 300
            case "1d": 86_400
            default: 3_600
            }
        }

        /// A step that suits the time: five minutes for up to 2 hours, an hour for up to 3 days, else a day.
        static func automaticStep(_ duration: TimeInterval) -> TimeInterval {
            duration <= 7_200 ? 300 : duration <= 3 * 86_400 ? 3_600 : 86_400
        }

        /// "hour by hour".
        static func stepWords(_ step: TimeInterval) -> String {
            switch step {
            case 60: "minute by minute"
            case 300: "five minutes at a time"
            case 86_400: "day by day"
            default: "hour by hour"
            }
        }

        /// The start of the step `date` is in: steps start at midnight and follow on from there, so they start on the hour.
        static func alignedStart(_ date: Date, step: TimeInterval, timeZone: TimeZone) -> Date {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            let day = calendar.startOfDay(for: date)
            guard step < 86_400 else { return day }
            return day.addingTimeInterval((date.timeIntervalSince(day) / step).rounded(.down) * step)
        }

        struct Step: Encodable {
            var start: Date
            var sent: UInt64
            var received: UInt64
            var connections: Int
            var denied: Int
        }

        struct Report: Encodable {
            var start: Date
            var end: Date
            var step: TimeInterval
            var onlyApps: [MonitorAppJSON]?
            var steps: [Step]
            var total: MonitorCountsJSON
        }

        public func run(_ context: CommandContext) async throws {
            if csv, context.output.isJSON { throw CommandLineError(.misuse, "Give --csv or --json, not both.") }
            let filter = try await context.filter()
            if follow { return try await follow(filter, context) }
            var apps: [String: ProcessIdentity] = [:]
            var hosts: [HistoryHost] = []
            if app != nil || csv { hosts = try await filter.monitorHistory(window.interval) }
            if let app {
                apps = try MonitorMatch.requireApps(app, in: MonitorMatch.identities(hosts), window: window.phrase)
                hosts = hosts.filter { apps[$0.key.app] != nil }
            }
            if csv {
                context.output.data(Data(CommandLineTool.trafficCSV(hosts).utf8))
                return
            }
            let start = Self.alignedStart(window.start, step: step, timeZone: context.timeZone)
            let query = ChartQuery(interval: DateInterval(start: start, end: window.end), step: step,
                                   scope: apps.isEmpty ? .everything : HistoryScope(apps: Array(apps.keys).sorted()))
            let buckets = try await filter.monitorChart(query)
            let counts = Dictionary(buckets.map { ($0.start, $0.counts) }, uniquingKeysWith: +)
            let steps = query.starts.map { start in
                let found = counts[start] ?? HistoryCounts()
                return Step(start: start, sent: found.sent, received: found.received, connections: found.connections, denied: found.denied)
            }
            let total = buckets.reduce(HistoryCounts()) { $0 + $1.counts }
            let named = apps.sorted { $0.key < $1.key }
            let report = Report(start: start, end: window.end, step: step,
                                onlyApps: apps.isEmpty ? nil : named.map { MonitorAppJSON($0.value, key: $0.key) },
                                steps: steps, total: MonitorCountsJSON(total))
            context.output.show(report, Self.text(report, apps: named.map { MonitorText.app($0.value) }, phrase: window.phrase,
                                                  timeZone: context.timeZone, style: context.output.style))
        }

        static func text(_ report: Report, apps: [String], phrase: String, timeZone: TimeZone, style: TextStyle) -> String {
            let whose = apps.isEmpty ? "" : " of \(MonitorMatch.names(apps))"
            let total = report.total
            guard total.connections > 0 || total.sent > 0 || total.received > 0 else { return "No traffic\(whose) \(MonitorText.during(phrase))." }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            let oneDay = calendar.isDate(report.start, inSameDayAs: report.steps.last?.start ?? report.start)
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = calendar
            formatter.timeZone = timeZone
            formatter.dateFormat = report.step >= 86_400 ? "yyyy-MM-dd" : oneDay ? "HH:mm" : "yyyy-MM-dd HH:mm"
            var table = TextTable([.init(report.step >= 86_400 ? "Day" : "Time"), .init("Sent", .right), .init("Received", .right),
                                   .init("Connections", .right), .init("Denied", .right)])
            func cells(_ sent: UInt64, _ received: UInt64, _ connections: Int, _ denied: Int) -> [String] {
                [MonitorText.bytes(sent), MonitorText.bytes(received), connections == 0 ? "–" : MonitorText.number(connections),
                 denied == 0 ? "–" : MonitorText.number(denied)]
            }
            table.rows = report.steps.map { [formatter.string(from: $0.start)] + cells($0.sent, $0.received, $0.connections, $0.denied) }
            table.rows.append(["Total"] + cells(total.sent, total.received, total.connections, total.denied))
            let last = table.rows.count - 1
            let rendered = table.render(style: style) { row, column, cell in
                if row == last { return style.bold(cell) }
                return column == 4 && cell.trimmingCharacters(in: .whitespaces) != "–" ? style.red(cell) : cell
            }
            return style.bold("Traffic\(whose) \(MonitorText.during(phrase)), \(stepWords(report.step))") + "\n\n" + rendered
        }

        private func follow(_ filter: FilterConnection, _ context: CommandContext) async throws {
            try await filter.perform(.subscribe(true))
            var tracker = MonitorTracker()
            tracker.seed((try? await filter.ask(.snapshot) { if case let .snapshot(records) = $0 { records } else { nil } }) ?? [])
            let output = context.output, zone = context.timeZone, app = app
            if !output.isJSON { output.text(CommandLineTool.followColumns.joined(separator: ",")) }
            output.note("Writing each connection as it closes. Press Ctrl-C to stop.")
            try await MonitorFollow.run(context, events: filter.events, state: tracker) { tracker, batch in
                for change in tracker.changes(batch) {
                    let ended: (facts: FlowFacts, verdict: FlowVerdict, at: Date, sent: UInt64, received: UInt64)
                    switch change {
                    case let .opened(facts, verdict) where verdict.action == .denied: ended = (facts, verdict, facts.started, 0, 0)
                    case let .decided(facts, verdict) where verdict.action == .denied: ended = (facts, verdict, context.now, 0, 0)
                    case let .closed(facts, verdict, at, sent, received): ended = (facts, verdict, at, sent, received)
                    default: continue
                    }
                    if let app, !ToolLookup.app(ended.facts.app, matches: app) { continue }
                    output.line(MonitorConnectionJSON(ended.facts, verdict: ended.verdict, closed: ended.at, sent: ended.sent, received: ended.received),
                                CommandLineTool.followLine(ended.facts, verdict: ended.verdict, closed: ended.at, sent: ended.sent,
                                                           received: ended.received, timeZone: zone))
                }
            }
        }
    }
}

// MARK: - Choosing connections

/// The connections a person asked for: an app's, a host's, those with a verdict, one way.
struct MonitorSelection: Sendable, Equatable {
    var app: String?
    var host: String?
    var verdict: FlowVerdict.Action?
    var direction: FlowDirection?

    /// --app, --host, a flag for each verdict, --incoming and --outgoing.
    static func options(verdicts: [String]) -> [OptionSpec] {
        [.value("app", "<app>", "Only this app’s: its name, bundle identifier or path"),
         .value("host", "<host>", "Only those to or from this host (and the names under it), or this address")]
            + verdicts.map { .flag($0, $0 == "waiting" ? "Only those waiting for an answer" : "Only those \($0)") }
            + [.flag("incoming", "Only incoming connections"), .flag("outgoing", "Only outgoing connections")]
    }

    init(_ input: CommandInput, verdicts: [String]) throws {
        app = input.string("app")
        host = input.string("host")
        verdict = try input.oneOf(verdicts).flatMap(FlowVerdict.Action.init(rawValue:))
        direction = try input.oneOf(["incoming", "outgoing"]).flatMap(FlowDirection.init(rawValue:))
    }

    var isEverything: Bool { app == nil && host == nil && verdict == nil && direction == nil }

    func matches(_ facts: FlowFacts, _ verdict: FlowVerdict) -> Bool {
        if let app, !ToolLookup.app(facts.app, matches: app) { return false }
        if let host, !(MonitorMatch.host(facts.remoteName, host) || facts.remote?.address == host) { return false }
        if let wanted = self.verdict, verdict.action != wanted { return false }
        if let direction, facts.direction != direction { return false }
        return true
    }

    func matches(_ connection: LoggedConnection) -> Bool {
        if let app, !ToolLookup.app(connection.app, matches: app) { return false }
        if let host, !(MonitorMatch.host(connection.key.name, host) || connection.remote?.address == host) { return false }
        if let wanted = verdict, connection.verdict.action != wanted { return false }
        if let direction, connection.key.direction != direction { return false }
        return true
    }
}

// MARK: - Following connections

/// Follows the filter's events connection by connection: what opened, what was decided, and what closed, with its traffic.
/// The connections open as it starts are given to `seed`, so their closing is followed too.
struct MonitorTracker: Sendable {
    enum Change: Sendable {
        case opened(FlowFacts, FlowVerdict)
        /// A connection that waited for an answer was decided.
        case decided(FlowFacts, FlowVerdict)
        case closed(FlowFacts, FlowVerdict, at: Date, sent: UInt64, received: UInt64)
    }

    private struct Open: Sendable {
        var facts: FlowFacts
        var verdict: FlowVerdict
    }

    private var open: [UUID: Open] = [:]
    /// The most connections kept open: one that never says it closed can't grow this forever.
    static let mostKept = 50_000

    mutating func seed(_ records: [FlowRecord]) {
        for record in records where record.closed == nil { open[record.facts.id] = Open(facts: record.facts, verdict: record.verdict) }
    }

    mutating func changes(_ events: [FilterEvent]) -> [Change] {
        var changes: [Change] = []
        for event in events {
            switch event {
            case let .opened(facts, verdict):
                changes.append(.opened(facts, verdict))
                // A denied connection closes as it's denied.
                guard verdict.action != .denied else { continue }
                if open.count >= Self.mostKept, let oldest = open.values.min(by: { $0.facts.started < $1.facts.started }) {
                    open.removeValue(forKey: oldest.facts.id)
                }
                open[facts.id] = Open(facts: facts, verdict: verdict)
            case let .verdict(id, verdict):
                guard let connection = open[id] else { continue }
                changes.append(.decided(connection.facts, verdict))
                if verdict.action == .denied { open.removeValue(forKey: id) } else { open[id]?.verdict = verdict }
            case let .closed(traffic):
                guard let connection = open.removeValue(forKey: traffic.id) else { continue }
                changes.append(.closed(connection.facts, connection.verdict, at: traffic.at, sent: traffic.sent, received: traffic.received))
            default:
                continue
            }
        }
        return changes
    }
}

extension MonitorText {
    /// "05:46:40" today, "2025-12-05 23:59:59" another day.
    static func clock(_ date: Date, now: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let full = CommandLineTool.timestamp(date, timeZone: timeZone)
        return calendar.isDate(date, inSameDayAs: now) ? String(full.suffix(8)) : full
    }

    /// "→ www.example.com:443", "← 192.0.2.7:52114": which way, and the other end.
    static func remote(_ facts: FlowFacts) -> String {
        (facts.direction == .outgoing ? "→ " : "← ")
            + CommandLineTool.remoteText(name: facts.remoteHostname, endpoint: facts.remote, transport: facts.transport)
    }
}
