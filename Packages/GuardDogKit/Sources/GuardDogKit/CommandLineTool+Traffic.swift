import Foundation

// `guarddog traffic --follow`, `syslog` and `capture`: what they're asked, and what they say.

extension CommandLineTool {
    /// How far back `syslog` looks unless told.
    public static let systemLogSpan = "10m"
    /// What `syslog` asks macOS's log for: the messages of GuardDog's app, its helper and its network filter.
    public static let systemLogPredicate = "subsystem BEGINSWITH \"com.pugglesoft.GuardDog\""
    /// The longest `capture --for` takes: a day.
    public static let longestCapture: TimeInterval = 86_400

    // MARK: Reading the arguments

    static func systemLogRequest(_ rest: [String]) throws -> GuardDogCommand.SystemLogRequest {
        var request = GuardDogCommand.SystemLogRequest()
        var last: String?
        var index = 0
        while index < rest.count {
            switch rest[index] {
            case "--stream", "--follow", "-f":
                request.stream = true
            case "--last":
                guard index + 1 < rest.count else { throw misuse("Say how far back: --last 10m, 1h or 1d.") }
                let text = rest[index + 1].lowercased()
                guard isLogSpan(text) else { throw misuse("--last takes a time such as 30s, 10m, 1h or 1d, not “\(rest[index + 1])”.") }
                last = text
                index += 1
            case let other:
                throw misuse("“syslog” doesn’t take “\(other)”. It takes --last <time> or --stream.")
            }
            index += 1
        }
        if request.stream, last != nil { throw misuse("“syslog --stream” shows new messages as they come: it doesn’t take --last.") }
        if let last { request.last = last }
        return request
    }

    /// "30s", "10m", "1h", "1d": a whole number and a unit, as `log show --last` takes them.
    static func isLogSpan(_ text: String) -> Bool {
        guard let unit = text.last, "smhd".contains(unit) else { return false }
        let digits = text.dropLast()
        return !digits.isEmpty && digits.allSatisfy { $0.isASCII && $0.isNumber } && (Int(digits) ?? 0) > 0
    }

    static func captureCommand(_ rest: [String]) throws -> GuardDogCommand.CaptureCommand {
        var positional: [String] = []
        var command = GuardDogCommand.CaptureCommand(program: "", file: "")
        var index = 0
        while index < rest.count {
            let argument = rest[index]
            switch argument {
            case "--via":
                guard index + 1 < rest.count else { throw misuse("Name the process: --via <name or path>.") }
                command.via = rest[index + 1]
                index += 1
            case "--for":
                guard index + 1 < rest.count else { throw misuse("Say for how long: --for 30s, 10m or 1h.") }
                guard let seconds = parseDuration(rest[index + 1]), seconds <= longestCapture else {
                    throw misuse("A capture lasts --for a time such as 30s, 10m or 1h, a day at most, not “\(rest[index + 1])”.")
                }
                command.duration = seconds
                index += 1
            case "--all-users":
                command.allUsers = true
            default:
                if argument.hasPrefix("-"), argument != "-" { throw misuse("“capture” doesn’t take “\(argument)”.") }
                positional.append(argument)
            }
            index += 1
        }
        guard let program = positional.first, !program.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw misuse("Name the app and the file: guarddog capture <app> <file.pcap>.")
        }
        guard positional.count >= 2 else { throw misuse("Name the file to write: guarddog capture \(program) <file.pcap> (or - for the output).") }
        guard positional.count == 2 else {
            let name = positional.dropLast().joined(separator: " ")
            throw misuse("“capture” takes an app and a file. Put a name with spaces in quotes: guarddog capture \"\(name)\" \(positional[positional.count - 1]).")
        }
        command.program = program
        command.file = positional[1]
        return command
    }

    // MARK: syslog

    /// What `syslog` runs /usr/bin/log with.
    public static func systemLogArguments(_ request: GuardDogCommand.SystemLogRequest) -> [String] {
        if request.stream { return ["stream", "--level", "debug", "--style", "compact", "--predicate", systemLogPredicate] }
        return ["show", "--last", request.last, "--info", "--debug", "--style", "compact", "--predicate", systemLogPredicate]
    }

    // MARK: traffic --follow

    /// The columns `traffic --follow` writes.
    public static let followColumns = ["started", "closed", "app", "host", "address", "port", "protocol", "direction", "verdict", "sent",
                                       "received"]

    /// A connection that closed (or was denied), as a line of `traffic --follow`'s CSV. Bytes are whole numbers.
    public static func followLine(_ facts: FlowFacts, verdict: FlowVerdict, closed: Date, sent: UInt64, received: UInt64,
                                  timeZone: TimeZone = .current) -> String {
        [timestamp(facts.started, timeZone: timeZone), timestamp(closed, timeZone: timeZone), appName(facts.app), facts.remoteHostname ?? "",
         facts.remote?.address ?? "", facts.remote.map { $0.port == 0 ? "" : String($0.port) } ?? "", facts.transport.title,
         facts.direction.rawValue, verdict.action.rawValue, String(sent), String(received)]
            .map(csvField).joined(separator: ",")
    }

    /// Follows the filter's events for `traffic --follow`: a connection is kept from when it opens until it closes, then
    /// written out with its traffic. A denied one is written as it's denied.
    public struct TrafficFollower: Sendable {
        private struct Open: Sendable {
            var facts: FlowFacts
            var verdict: FlowVerdict
        }

        private var open: [UUID: Open] = [:]
        /// The most connections kept open: one that never says it closed can't grow this forever.
        static let mostKept = 50_000

        public init() {}

        /// The connections open as it starts, so their closing is written too.
        public mutating func seed(_ records: [FlowRecord]) {
            for record in records where record.closed == nil { open[record.facts.id] = Open(facts: record.facts, verdict: record.verdict) }
        }

        /// The lines a batch of events makes.
        public mutating func lines(for events: [FilterEvent], now: Date = Date(), timeZone: TimeZone = .current) -> [String] {
            var lines: [String] = []
            for event in events {
                switch event {
                case let .opened(facts, verdict):
                    if verdict.action == .denied {
                        lines.append(followLine(facts, verdict: verdict, closed: facts.started, sent: 0, received: 0, timeZone: timeZone))
                    } else {
                        if open.count >= Self.mostKept, let oldest = open.values.min(by: { $0.facts.started < $1.facts.started }) {
                            open.removeValue(forKey: oldest.facts.id)
                        }
                        open[facts.id] = Open(facts: facts, verdict: verdict)
                    }
                case let .verdict(id, verdict):
                    guard var connection = open[id] else { continue }
                    if verdict.action == .denied {
                        open.removeValue(forKey: id)
                        lines.append(followLine(connection.facts, verdict: verdict, closed: now, sent: 0, received: 0, timeZone: timeZone))
                    } else {
                        connection.verdict = verdict
                        open[id] = connection
                    }
                case let .closed(traffic):
                    guard let connection = open.removeValue(forKey: traffic.id) else { continue }
                    lines.append(followLine(connection.facts, verdict: connection.verdict, closed: traffic.at, sent: traffic.sent,
                                            received: traffic.received, timeZone: timeZone))
                default:
                    continue
                }
            }
            return lines
        }
    }

    // MARK: capture

    /// The program `capture` names, among those GuardDog has seen connecting: by name (as GuardDog shows it, or its
    /// executable's), apart from capitals and accents. Nil when none is; more than one is an error that lists them.
    public static func captureProgram(named name: String, among identities: [ProcessIdentity]) throws -> ProcessIdentity? {
        let found = CaptureProgram.named(name, among: identities)
        guard found.count <= 1 else {
            let paths = found.map { $0.appPath ?? $0.path }.sorted()
            throw CommandLineError(.failure, "More than one program is named “\(name)”: \(list(paths)). Give the path of the one to capture.")
        }
        return found.first
    }

    /// "Safari’s", "Messages’".
    static func possessive(_ name: String) -> String { name + (name.hasSuffix("s") ? "’" : "’s") }

    /// What `capture` says as it starts.
    public static func captureStartText(_ target: CaptureTarget, file: String, duration: TimeInterval?, includesOthers: Bool) -> String {
        let whose = possessive(target.name) + " new connections" + (includesOthers ? " (whoever runs it)" : "")
        let into = file == "-" ? "to the output" : "into \(file)"
        let until = duration.map { "for \(CommandLineTool.duration($0)), or until Ctrl-C" } ?? "until Ctrl-C"
        return "Capturing the traffic of \(whose) \(into), \(until)."
    }

    /// What it says as it ends: "Captured 12 connections, 1.2 MB of Safari’s traffic into safari.pcap."
    public static func captureEndText(_ target: CaptureTarget, connections: Int, bytes: UInt64, file: String) -> String {
        guard connections > 0 else {
            return "\(target.name) made no new connections the rules let through, so \(file == "-" ? "the capture" : file) has none."
        }
        let into = file == "-" ? "" : " into \(file)"
        return "Captured \(CaptureText.summary(connections: connections, bytes: bytes)) of \(possessive(target.name)) traffic\(into)."
    }
}
