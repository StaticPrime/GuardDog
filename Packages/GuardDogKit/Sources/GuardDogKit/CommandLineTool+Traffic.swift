import Foundation

// What `guarddog traffic --follow`, `syslog` and `capture` say.

extension CommandLineTool {
    /// How far back `syslog` looks unless told.
    public static let systemLogSpan = "10m"
    /// What `syslog` asks macOS's log for: the messages of GuardDog's app, its helper and its network filter.
    public static let systemLogPredicate = "subsystem BEGINSWITH \"com.pugglesoft.GuardDog\""
    /// The longest `capture --for` takes: a day.
    public static let longestCapture: TimeInterval = 86_400

    // MARK: syslog

    /// "30s", "10m", "1h", "1d": a whole number and a unit, as `log show --last` takes them.
    static func isLogSpan(_ text: String) -> Bool {
        guard let unit = text.last, "smhd".contains(unit) else { return false }
        let digits = text.dropLast()
        return !digits.isEmpty && digits.allSatisfy { $0.isASCII && $0.isNumber } && (Int(digits) ?? 0) > 0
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
