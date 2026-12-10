import Foundation

// What `guarddog`, GuardDog's command-line tool, has in common with the app: its errors, and how it writes out times,
// numbers, connections, traffic and DNS lookups (the app's Copy Line writes log lines the same way). The commands
// themselves are `ToolCommands`, described by the specs in ToolCatalog.

/// Why `guarddog` stopped, with the exit status it stops with.
public struct CommandLineError: Error, Equatable, LocalizedError {
    public enum Kind: Equatable, Sendable {
        /// It didn't work: the filter couldn't be reached, or turned the request down for a reason of its own.
        case failure
        /// It isn't allowed: no administrator said yes, or none could be asked.
        case notAllowed
        /// The command was given wrongly.
        case misuse
    }

    public var kind: Kind
    public var message: String
    /// The command it's about, when it was given wrongly: ["rules", "add"].
    public var command: [String]?

    public init(_ kind: Kind, _ message: String, command: [String]? = nil) {
        self.kind = kind
        self.message = message
        self.command = command
    }

    /// 1 for a failure, 2 for something not allowed or given wrongly.
    public var exitCode: Int32 { kind == .failure ? 1 : 2 }

    public var errorDescription: String? { message }

    /// A change needs an administrator, and macOS can't show its password dialog where guarddog runs: no one is at the
    /// Mac's screen in this session (over ssh, or a script started without one).
    public static let noAdministratorDialog = CommandLineError(
        .notAllowed, "This change needs an administrator’s name and password, and macOS can’t ask for them here: its dialog needs the Mac’s "
            + "screen, which this session doesn’t have (over ssh, say). Nothing changed. Run the command again with sudo to make the change "
            + "as an administrator.")
    public static let unexpectedAnswer = CommandLineError(.failure, "GuardDog’s network filter answered something unexpected.")
}

public enum CommandLineTool {
    /// The most minutes `filter off-for` takes: a week.
    public static let longestPause = 7 * 24 * 60
    /// How many connections `log` lists, and how many lookups `dns log` does.
    public static let recentLimit = 100
    /// How far back `log` looks, and `traffic` without `--from`.
    public static let recentSpan: TimeInterval = 24 * 60 * 60
    /// What `rules export` calls the rules it writes.
    public static let exportName = "GuardDog Rules"
    /// The authorization right restoring a backup needs.
    public static let restoreRight = "com.pugglesoft.GuardDog.restore"
    /// What the administrator dialog says when a backup is restored.
    public static let restorePrompt = "GuardDog wants to replace its rules and settings with a backup."

    // MARK: Words and dates

    /// The mode a word names: ask, allow or deny.
    public static func mode(named word: String) -> FilterMode? {
        switch word.lowercased() {
        case "ask": .ask
        case "allow": .allowSilently
        case "deny": .denySilently
        default: nil
        }
    }

    /// Reads a date given in ISO 8601: with a time zone ("2026-12-01T09:30:00Z", "2026-12-01T10:30:00+01:00"), or
    /// without one, in `timeZone` ("2026-12-01T09:30", "2026-12-01 09:30:00"); a date alone means its midnight.
    public static func parseDate(_ text: String, timeZone: TimeZone = .current) -> Date? {
        let text = text.trimmingCharacters(in: .whitespaces)
        let iso = ISO8601DateFormatter()
        for options: ISO8601DateFormatter.Options in [[.withInternetDateTime], [.withInternetDateTime, .withFractionalSeconds]] {
            iso.formatOptions = options
            if let date = iso.date(from: text) { return date }
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.isLenient = false
        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }

    // MARK: Changes

    /// The settings with the mode changed, and the mode marked as chosen.
    public static func settings(_ settings: FilterSettings, withMode mode: FilterMode) -> FilterSettings {
        var settings = settings
        settings.mode = mode
        settings.hasChosenMode = true
        return settings
    }

    /// The rules `rules export` writes: the person's own, not those that come with GuardDog or with a subscribed group.
    public static func exportableRules(_ rules: [Rule], library: RuleLibrary) -> [Rule] {
        rules.filter { $0.origin != .factory && library.group($0.groupID)?.isRemote != true }
    }

    /// The group `rules import` puts a file's rules in is named after the file: the name it gives itself, else the
    /// file's name without its extension.
    public static func importGroupName(_ file: RuleFile, path: String) -> String {
        let own = file.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !own.isEmpty { return own }
        return ((path as NSString).lastPathComponent as NSString).deletingPathExtension
    }

    // MARK: Writing out

    /// The mode, and what it does.
    public static func modeText(_ mode: FilterMode) -> String { "\(mode.title): \(mode.explanation)" }

    /// "On", "Off", or "Off until 2026-12-09 10:35 (25 minutes from now)".
    public static func switchSummary(_ filterSwitch: FilterSwitch, now: Date = Date(), timeZone: TimeZone = .current) -> String {
        switch filterSwitch {
        case .on: return "On"
        case .off: return "Off"
        case let .offUntil(end):
            guard end > now else { return "On" }
            return "Off until \(timestamp(end, seconds: false, timeZone: timeZone)) (\(duration(end.timeIntervalSince(now))) from now)"
        }
    }

    /// What `filter` prints: whether the rules apply.
    public static func switchText(_ filterSwitch: FilterSwitch, now: Date = Date(), timeZone: TimeZone = .current) -> String {
        guard !filterSwitch.isOn(at: now) else { return "The filter is on: the rules apply." }
        let summary = switchSummary(filterSwitch, now: now, timeZone: timeZone)
        return "The filter is \(summary.prefix(1).lowercased() + summary.dropFirst()): every connection is allowed, and still shown."
    }

    /// What `profile` prints.
    public static func activeProfileText(_ library: RuleLibrary, active: UUID?) -> String {
        library.profile(active).map { "\($0.name) is on." } ?? "No profile is on."
    }

    /// What `rules import` prints: the rules added, and what the file had that couldn't be read.
    public static func importSummary(_ changes: RuleChanges, file: RuleFile) -> String {
        var lines = ["Added \(count(changes.add.count, "rule")) to the new group “\(changes.groups.first?.name ?? "")”\(changes.add.isEmpty ? "." : ":")"]
        lines += changes.add.map { "  " + $0.sentence }
        if !file.skipped.isEmpty {
            lines.append("Left out \(file.skipped.count) that couldn’t be read:")
            lines += file.skipped.map { "  " + $0 }
        }
        return lines.joined(separator: "\n")
    }

    /// What `backup` and `restore` say a backup holds.
    public static func backupSummary(_ backup: FilterBackup) -> String {
        "\(count(backup.rules.count, "rule")), \(count(backup.library.groups.count, "group")), "
            + "\(count(backup.library.blocklists.count, "blocklist")) and \(count(backup.library.profiles.count, "profile"))"
    }

    /// A connection as `log` prints it: when it started, the app, → for outgoing or ← for incoming, the host (or the
    /// address) and port, the protocol, and what the filter did.
    public static func logLine(_ connection: LoggedConnection, timeZone: TimeZone = .current) -> String {
        connectionLine(started: connection.started, app: connection.app, direction: connection.key.direction,
                       remote: remoteText(name: connection.key.name, endpoint: connection.remote, transport: connection.transport),
                       transport: connection.transport, verdict: connection.verdict, timeZone: timeZone)
    }

    /// A connection that just started, as `log --follow` prints it: the same as `logLine`.
    public static func eventLine(_ facts: FlowFacts, verdict: FlowVerdict, timeZone: TimeZone = .current) -> String {
        connectionLine(started: facts.started, app: facts.app, direction: facts.direction,
                       remote: remoteText(name: facts.remoteHostname, endpoint: facts.remote, transport: facts.transport),
                       transport: facts.transport, verdict: verdict, timeZone: timeZone)
    }

    /// What `log` prints: the connections oldest first, so the newest ends up at the bottom.
    public static func logText(_ connections: [LoggedConnection], timeZone: TimeZone = .current) -> String {
        connections.sorted { $0.started < $1.started }.map { logLine($0, timeZone: timeZone) }.joined(separator: "\n")
    }

    /// "allowed", "denied (blocklist: ads.example.net)", "allowed (filter off)": what the filter did, and why when no
    /// rule decided.
    public static func verdictText(_ verdict: FlowVerdict) -> String {
        let why: String? = switch verdict.reason {
        case .rule, .waiting: nil
        case .blocklist: verdict.entry.map { "blocklist: \($0)" } ?? "blocklist"
        case .silentMode: "silently"
        case .fallback: "no one could answer"
        case .answered: "answered"
        case .autoAnswered: "answered by itself"
        case .filterOff: "filter off"
        case .exempt: "exempt"
        case .expired: "expired"
        case .watching: "watching"
        }
        return why.map { "\(verdict.action.rawValue) (\($0))" } ?? verdict.action.rawValue
    }

    /// The columns of `traffic --csv`.
    public static let trafficColumns = ["app", "host", "direction", "connections", "sent", "received"]

    /// What `traffic --csv` prints: a header, then a row for each app's connections to each host one way, sorted by
    /// app, host and direction. Bytes are whole numbers.
    public static func trafficCSV(_ hosts: [HistoryHost]) -> String {
        let rows = hosts.map { host in
            [appName(host.app), host.key.name, host.key.direction.rawValue, String(host.counts.connections), String(host.counts.sent),
             String(host.counts.received)]
        }.sorted { a, b in
            for (x, y) in zip(a.prefix(3), b.prefix(3)) where x != y {
                let order = x.caseInsensitiveCompare(y)
                return order == .orderedSame ? x < y : order == .orderedAscending
            }
            return false
        }
        return ([trafficColumns] + rows).map { $0.map(csvField).joined(separator: ",") + "\n" }.joined()
    }

    /// A CSV field: in quotes, with its quotes doubled, when it has a comma, a quote, a line break or space at either end.
    public static func csvField(_ text: String) -> String {
        let needsQuotes = text.unicodeScalars.contains { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }
            || text.hasPrefix(" ") || text.hasSuffix(" ")
        return needsQuotes ? "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : text
    }

    /// A lookup as `dns log` prints it: when, for which app, the name and record type, the answer, who answered (and
    /// whether in the clear), and how long it took.
    public static func dnsLogLine(_ entry: DNSLogEntry, timeZone: TimeZone = .current) -> String {
        let outcome = switch entry.outcome {
        case let .answered(addresses): addresses.isEmpty ? "no addresses" : addresses.joined(separator: ", ")
        case .noSuchName: "no such name"
        case let .blocked(listed): "blocked (\(listed))"
        case let .failed(reason): "failed: \(reason)"
        }
        var fields = [timestamp(entry.date, timeZone: timeZone), entry.app.map(appName) ?? "-", entry.name, entry.type, outcome]
        if !entry.outcome.isBlocked {
            if !entry.answeredBy.isEmpty { fields.append(entry.answeredBy + (entry.encrypted ? "" : " (unencrypted)")) }
            if let time = entry.milliseconds { fields.append(milliseconds(time)) }
        }
        return fields.joined(separator: "  ")
    }

    /// The app an executable is inside of: the nearest folder above it whose name ends in ".app". Nil when there's none.
    public static func enclosingApp(ofExecutable path: String) -> String? {
        let folders = (path as NSString).pathComponents.dropLast()
        guard let index = folders.lastIndex(where: { $0.hasSuffix(".app") && $0.count > 4 }) else { return nil }
        return NSString.path(withComponents: Array(folders[...index]))
    }

    // MARK: Pieces

    /// "2026-12-09 14:05:09", or without the seconds.
    public static func timestamp(_ date: Date, seconds: Bool = true, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = seconds ? "yyyy-MM-dd HH:mm:ss" : "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }

    /// "less than a minute", "12 minutes", "2 hours 5 minutes", "3 days 4 hours".
    public static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int(max(0, seconds) / 60)
        guard minutes > 0 else { return "less than a minute" }
        let days = minutes / 1_440
        let hours = minutes % 1_440 / 60
        let rest = minutes % 60
        if days > 0 { return hours > 0 ? "\(count(days, "day")) \(count(hours, "hour"))" : count(days, "day") }
        if hours > 0 { return rest > 0 ? "\(count(hours, "hour")) \(count(rest, "minute"))" : count(hours, "hour") }
        return count(rest, "minute")
    }

    /// "1,234,567": digits grouped in threes, the same everywhere.
    public static func number(_ value: Int) -> String {
        let digits = Array(String(value.magnitude))
        var text = ""
        for (offset, digit) in digits.enumerated() {
            if offset > 0, (digits.count - offset) % 3 == 0 { text.append(",") }
            text.append(digit)
        }
        return value < 0 ? "-" + text : text
    }

    /// "1 rule", "3 rules".
    public static func count(_ value: Int, _ noun: String) -> String { count(value, noun, noun + "s") }

    /// "1 entry", "3 entries".
    public static func count(_ value: Int, _ noun: String, _ plural: String) -> String { "\(number(value)) \(value == 1 ? noun : plural)" }

    /// "“a”", "“a” and “b”", "“a”, “b” and “c”".
    static func list(_ items: [String]) -> String {
        guard items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " and " + items[items.count - 1]
    }

    static func milliseconds(_ value: Double) -> String {
        value < 10 ? String(format: "%.1f ms", value) : "\(Int(value.rounded())) ms"
    }

    static func appName(_ app: ProcessIdentity) -> String { app.isUnknown ? "Unknown" : app.displayName }

    /// "example.com:443", "192.0.2.1:443" or "[2001:db8::1]:443": the name when it's known, else the address, and the
    /// port (none for ICMP).
    static func remoteText(name: String?, endpoint: NetworkEndpoint?, transport: TransportProtocol) -> String {
        guard let endpoint else { return name ?? "Unknown address" }
        let hasPort = transport != .icmp && endpoint.port != 0
        guard let name, name != endpoint.address else { return hasPort ? endpoint.description : endpoint.address }
        return hasPort ? "\(name):\(endpoint.port)" : name
    }

    static func connectionLine(started: Date, app: ProcessIdentity, direction: FlowDirection, remote: String, transport: TransportProtocol,
                               verdict: FlowVerdict, timeZone: TimeZone) -> String {
        [timestamp(started, timeZone: timeZone), appName(app), direction == .outgoing ? "→" : "←", remote, transport.title, verdictText(verdict)]
            .joined(separator: "  ")
    }

    /// Labels and values in two columns.
    static func table(_ rows: [(String, String)]) -> String {
        let width = rows.map(\.0.count).max() ?? 0
        return rows.map { label, value in label + String(repeating: " ", count: width - label.count + 2) + value }.joined(separator: "\n")
    }
}
