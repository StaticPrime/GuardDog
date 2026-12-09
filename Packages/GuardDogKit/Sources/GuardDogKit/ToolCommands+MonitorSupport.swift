import Foundation

// What the Monitor's commands share: the time they look at, words for amounts and times as GuardDog's windows write
// them, where addresses are (the location database inside GuardDog.app), finding the apps and hosts a person names, the
// JSON a connection and an app are written as, and following the filter until Ctrl-C.

// MARK: - Words

/// Amounts, shares and times, in the words GuardDog's windows use.
enum MonitorText {
    /// "1.2 MB"; "–" for nothing, as the Monitor's lists show it.
    static func bytes(_ value: UInt64) -> String {
        value == 0 ? "–" : ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .file)
    }

    /// "1.2 MB"; "0 KB" for nothing, as the widgets and the menu bar panel show it.
    static func amount(_ value: UInt64) -> String {
        value == 0 ? "0 KB" : ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .file)
    }

    /// "48 KB/s"; "0 KB/s" for nothing.
    static func rate(_ bytesPerSecond: Double) -> String {
        bytesPerSecond < 1 ? "0 KB/s" : ByteCountFormatter.string(fromByteCount: Int64(bytesPerSecond), countStyle: .file) + "/s"
    }

    /// "24 ms", "3.5 ms"; "–" when there's none.
    static func milliseconds(_ value: Double?) -> String {
        guard let value else { return "–" }
        return value < 10 ? String(format: "%.1f ms", value) : "\(Int(value.rounded())) ms"
    }

    /// "98%", "99.6%" (a decimal only just short of all); "–" when there's none.
    static func percent(_ value: Double?) -> String {
        guard let value else { return "–" }
        if value >= 0.995, value < 1 { return String(format: "%.1f%%", value * 100) }
        return "\(Int((value * 100).rounded()))%"
    }

    /// "now", "12 s ago", "3 min ago", "2 h ago", "4 d ago"; "–" for never.
    static func ago(_ date: Date?, now: Date) -> String {
        guard let date else { return "–" }
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        switch seconds {
        case ..<2: return "now"
        case ..<60: return "\(seconds) s ago"
        case ..<3_600: return "\(seconds / 60) min ago"
        case ..<86_400: return "\(seconds / 3_600) h ago"
        default: return "\(seconds / 86_400) d ago"
        }
    }

    /// "2025-12-06 05:46".
    static func time(_ date: Date, timeZone: TimeZone) -> String {
        CommandLineTool.timestamp(date, seconds: false, timeZone: timeZone)
    }

    /// "1,234".
    static func number(_ value: Int) -> String { CommandLineTool.number(value) }

    /// A country's name, from its code: "Switzerland".
    static func country(_ code: String) -> String { Countries.name(code) }

    /// What the connection log's Verdict column says: "Seen" (allowed while only watching), "Allowed", "Denied",
    /// "Waiting".
    static func verdictWord(_ verdict: FlowVerdict) -> String {
        switch verdict.action {
        case .allowed: verdict.reason == .watching ? "Seen" : "Allowed"
        case .denied: "Denied"
        case .waiting: "Waiting"
        }
    }

    /// A verdict's word in its colour.
    static func verdict(_ verdict: FlowVerdict, style: TextStyle) -> String {
        style.verdict(verdict.action, verdictWord(verdict))
    }

    /// "Safari", or "Unknown" for a program GuardDog couldn't tell.
    static func app(_ identity: ProcessIdentity) -> String { CommandLineTool.appName(identity) }

    /// "the last 24 hours" → "The last 24 hours".
    static func capitalized(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }

    /// A time's phrase after a verb: "in the last 24 hours", "today", "since yesterday", "from … to …".
    static func during(_ phrase: String) -> String { phrase.hasPrefix("the ") ? "in " + phrase : phrase }

    /// "2025-12-06", "2025-12", or "2025-12-06 05:00": a stretch of time by its start, as finely as its length needs.
    static func period(_ interval: DateInterval, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = interval.duration >= 27 * 86_400 ? "yyyy-MM" : interval.duration >= 86_400 - 3_600 ? "yyyy-MM-dd" : "yyyy-MM-dd HH:mm"
        return formatter.string(from: interval.start)
    }

    /// A label and a value a line, the labels in a column, as `guarddog status` writes them. The values may be coloured:
    /// only the labels are lined up.
    static func rows(_ rows: [(String, String)]) -> String {
        let width = rows.map(\.0.count).max() ?? 0
        return rows.map { label, value in label + String(repeating: " ", count: width - label.count + 2) + value }.joined(separator: "\n")
    }
}

// MARK: - The time

/// The time a command looks at: from --since (or a while before now) to --until (or now), with how to say it.
struct MonitorWindow: Sendable, Equatable {
    var start: Date
    var end: Date
    /// "the last 24 hours", "the last 2 hours", "today", "since 2025-12-05 06:00", "from … to …".
    var phrase: String
    /// Neither end was given.
    var isDefault: Bool

    var interval: DateInterval { DateInterval(start: start, end: end) }

    /// Reads --since and --until (or the other names given), each a moment as `CommandInput.moment` reads it. With
    /// neither, the `span` before now. The start has to come before the end.
    static func read(_ input: CommandInput, since: String = "since", until: String = "until", span: TimeInterval = 86_400) throws -> MonitorWindow {
        let now = input.now
        let start = try input.moment(since)
        let end = try input.moment(until) ?? now
        let begin = start ?? end.addingTimeInterval(-span)
        guard begin < end else {
            throw CommandLineError(.misuse, "The start (--\(since)) has to be before the end (--\(until)).")
        }
        let phrase: String
        if input.has(until) {
            phrase = "from \(MonitorText.time(begin, timeZone: input.timeZone)) to \(MonitorText.time(end, timeZone: input.timeZone))"
        } else if let text = input.string(since) {
            phrase = Self.phrase(since: text, start: begin, timeZone: input.timeZone)
        } else {
            phrase = Self.last(span)
        }
        return MonitorWindow(start: begin, end: end, phrase: phrase, isDefault: start == nil && !input.has(until))
    }

    /// "the last 24 hours", "the last hour", "the last 3 days".
    static func last(_ seconds: TimeInterval) -> String {
        if seconds == 86_400 { return "the last 24 hours" }
        if seconds < 60 { return "the last \(Int(seconds)) seconds" }
        let words = CommandLineTool.duration(seconds)
        return "the last " + (words.hasPrefix("1 ") && !words.dropFirst(2).contains(" ") ? String(words.dropFirst(2)) : words)
    }

    private static func phrase(since text: String, start: Date, timeZone: TimeZone) -> String {
        let word = text.trimmingCharacters(in: .whitespaces).lowercased()
        if word == "today" { return "today" }
        if word == "yesterday" { return "since yesterday" }
        let spoken = word.hasSuffix("ago") ? String(word.dropLast(3)) : word
        if let seconds = CommandValues.duration(spoken) { return last(seconds) }
        return "since \(MonitorText.time(start, timeZone: timeZone))"
    }
}

// MARK: - Where addresses are

/// Where addresses are, from the location database inside GuardDog.app (`geo.dat`, and the towns and cities in
/// `places.dat`), as the Monitor fills it in. Nothing is looked up online. Without the databases (a guarddog that isn't
/// inside GuardDog.app), nothing is known.
struct MonitorPlaces {
    let geo: GeoDatabase?
    let places: PlaceDatabase?

    init(resources: URL?) {
        geo = resources.flatMap { try? GeoDatabase(contentsOf: $0.appendingPathComponent("geo.dat")) }
        places = resources.flatMap { try? PlaceDatabase(contentsOf: $0.appendingPathComponent("places.dat")) }
    }

    var isAvailable: Bool { geo != nil || places != nil }

    /// Where an address is; nil when nothing is known of it.
    func info(_ address: String) -> GeoInfo? {
        guard isAvailable else { return nil }
        var info = geo?.lookup(address) ?? GeoInfo()
        info.place = places?.lookup(address)
        return info.isEmpty ? nil : info
    }

    /// Fills in where each host is, by its first address on the internet.
    func annotate(_ hosts: [HostSummary]) -> [HostSummary] {
        guard isAvailable else { return hosts }
        var cache: [String: GeoInfo?] = [:]
        return hosts.map { host in
            var host = host
            if let address = host.internetAddress {
                if cache[address] == nil { cache[address] = .some(info(address)) }
                host.geo = cache[address] ?? nil
            }
            return host
        }
    }

    /// Says why countries and towns can't be told, for a command that needs them.
    static let missing = "GuardDog’s location database isn’t beside this guarddog, so where hosts are can’t be told: run the guarddog inside "
        + "GuardDog.app (GuardDog.app/Contents/Helpers/guarddog)."
}

// MARK: - Finding apps and hosts

enum MonitorMatch {
    /// Whether a host's name (or address) is the one typed, or under it: "example.com" covers "www.example.com".
    static func host(_ name: String, _ typed: String) -> Bool {
        let name = name.lowercased(), wanted = typed.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "."))).lowercased()
        guard !wanted.isEmpty else { return false }
        return name == wanted || name.hasSuffix("." + wanted)
    }

    /// The apps among `identities` (by key) that the typed name, bundle identifier or path names.
    static func apps(_ typed: String, in identities: [String: ProcessIdentity]) -> [String: ProcessIdentity] {
        identities.filter { ToolLookup.app($0.value, matches: typed) }
    }

    /// The apps the history has for a time, or why the one typed isn't among them.
    static func requireApps(_ typed: String, in identities: [String: ProcessIdentity], window phrase: String) throws -> [String: ProcessIdentity] {
        let found = apps(typed, in: identities)
        guard found.isEmpty else { return found }
        throw CommandLineError(.failure, "No app “\(typed)” made or took a connection \(MonitorText.during(phrase)). Run “guarddog apps” to see the apps that did.")
    }

    /// Each app's program in some hosts the history kept, by its key.
    static func identities(_ hosts: [HistoryHost]) -> [String: ProcessIdentity] {
        var found: [String: ProcessIdentity] = [:]
        for host in hosts { found[host.key.app] = host.app }
        return found
    }

    /// "Safari", "Safari and Mail", "Safari, Mail and 3 more".
    static func names(_ names: [String], most: Int = 2) -> String {
        let unique = names.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        guard unique.count > most + 1 else { return CommandLineTool.list(unique) }
        return unique.prefix(most).joined(separator: ", ") + " and \(unique.count - most) more"
    }
}

// MARK: - JSON

/// An app, as --json writes it.
struct MonitorAppJSON: Encodable, Equatable {
    var key: String
    var name: String
    var path: String?
    var bundleID: String?

    init(_ identity: ProcessIdentity, key: String? = nil) {
        self.key = key ?? identity.key
        name = MonitorText.app(identity)
        path = identity.path.isEmpty ? nil : identity.path
        bundleID = identity.bundleID
    }
}

/// What the filter did with a connection, as --json writes it.
struct MonitorVerdictJSON: Encodable, Equatable {
    /// "allowed", "denied" or "waiting".
    var action: String
    /// Why: "rule", "blocklist", "silentMode", "watching"…
    var reason: String
    /// What the connection log says: "Allowed", "Seen", "Denied", "Waiting".
    var word: String
    /// "denied (blocklist: ads.example.net)", as `guarddog log` writes it.
    var text: String
    var rule: UUID?
    /// The blocklist entry that denied it.
    var entry: String?

    init(_ verdict: FlowVerdict) {
        action = verdict.action.rawValue
        reason = verdict.reason.rawValue
        word = MonitorText.verdictWord(verdict)
        text = CommandLineTool.verdictText(verdict)
        rule = verdict.ruleID
        entry = verdict.entry
    }
}

/// A connection, as --json writes it: from the filter's snapshot, its log, or as it happens.
struct MonitorConnectionJSON: Encodable, Equatable {
    var id: UUID
    var started: Date
    /// When it closed; none while it's open.
    var closed: Date?
    var isOpen: Bool
    var app: MonitorAppJSON
    /// The process that connected for the app ("WebKit Networking").
    var via: String?
    /// "outgoing" or "incoming".
    var direction: String
    /// The name the Monitor lists it under (or its address).
    var host: String
    var address: String?
    var port: UInt16?
    var `protocol`: String
    var sent: UInt64
    var received: UInt64
    var verdict: MonitorVerdictJSON

    init(_ facts: FlowFacts, verdict: FlowVerdict, closed: Date?, sent: UInt64, received: UInt64) {
        id = facts.id
        started = facts.started
        self.closed = closed
        isOpen = closed == nil
        app = MonitorAppJSON(facts.app)
        via = facts.via.map(\.displayName)
        direction = facts.direction.rawValue
        host = facts.remoteName
        address = facts.remote?.address
        port = facts.remote.flatMap { facts.transport == .icmp || $0.port == 0 ? nil : $0.port }
        `protocol` = facts.transport.title
        self.sent = sent
        self.received = received
        self.verdict = MonitorVerdictJSON(verdict)
    }

    init(_ connection: LoggedConnection) {
        id = connection.id
        started = connection.started
        closed = connection.ended
        isOpen = connection.ended == nil
        app = MonitorAppJSON(connection.app, key: connection.key.app)
        via = connection.viaName
        direction = connection.key.direction.rawValue
        host = connection.key.name
        address = connection.remote?.address
        port = connection.remote.flatMap { connection.transport == .icmp || $0.port == 0 ? nil : $0.port }
        `protocol` = connection.transport.title
        sent = connection.sent
        received = connection.received
        verdict = MonitorVerdictJSON(connection.verdict)
    }
}

/// Bytes and connections, as --json writes them.
struct MonitorCountsJSON: Encodable, Equatable {
    var sent: UInt64
    var received: UInt64
    var connections: Int
    var denied: Int

    init(_ counts: HistoryCounts) {
        sent = counts.sent
        received = counts.received
        connections = counts.connections
        denied = counts.denied
    }

    init(sent: UInt64, received: UInt64, connections: Int, denied: Int) {
        self.sent = sent
        self.received = received
        self.connections = connections
        self.denied = denied
    }
}

// MARK: - Following

/// Following the filter's events until Ctrl-C, for the commands that follow along.
enum MonitorFollow {
    private enum Outcome: Sendable { case interrupted, ended, quiet }

    /// Hands each batch of the filter's events to `handle`, with `state` kept between batches, until Ctrl-C (it returns)
    /// or the connection to the filter ends (it throws, as guarddog always has). Send `.subscribe(true)` first.
    static func run<State: Sendable>(_ context: CommandContext, events: AsyncStream<[FilterEvent]>, state: State,
                                     _ handle: @escaping @Sendable (inout State, [FilterEvent]) -> Void) async throws {
        let interrupts = context.environment.interrupts()
        let ended = try await withThrowingTaskGroup(of: Outcome.self) { group -> Bool in
            group.addTask {
                var state = state
                for await batch in events { handle(&state, batch) }
                return Task.isCancelled ? .quiet : .ended
            }
            group.addTask {
                for await _ in interrupts { return .interrupted }
                return .quiet
            }
            while let outcome = try await group.next() {
                guard outcome != .quiet else { continue }
                group.cancelAll()
                return outcome == .ended
            }
            return false
        }
        if ended { throw CommandLineError(.failure, "The connection to GuardDog’s network filter ended.") }
    }
}

extension FilterConnection {
    /// The hosts the history kept for a time.
    func monitorHistory(_ interval: DateInterval, scope: HistoryScope = .everything) async throws -> [HistoryHost] {
        try await ask(.history(HistoryQuery(interval: interval, scope: scope))) { if case let .history(hosts) = $0 { hosts } else { nil } }
    }

    /// The history's chart for a time, step by step.
    func monitorChart(_ query: ChartQuery) async throws -> [ChartBucket] {
        try await ask(.chart(query)) { if case let .chart(buckets) = $0 { buckets } else { nil } }
    }

    /// How the DNS proxy is doing.
    func monitorDNSStatus() async throws -> DNSStatusReport {
        try await ask(.dnsStatus) { if case let .dnsStatus(report) = $0 { report } else { nil } }
    }
}
