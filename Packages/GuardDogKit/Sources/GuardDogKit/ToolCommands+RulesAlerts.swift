import Foundation

// The connections waiting for an answer, from the command line: `alerts` lists them numbered, `alerts answer` answers one
// as its alert window would, and `alerts follow` shows each one as it comes.

/// The alerts `guarddog alerts` listed last, kept in the state folder, so a number names the alert the person saw even
/// when others came or went since. Kept for an hour.
enum AlertsListingFile {
    static let name = "alerts.json"

    static func save(_ alerts: [PendingAlert], context: CommandContext) {
        guard let folder = context.environment.stateDirectory else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let listing = CommandLineTool.AlertListing(listed: context.now, ids: alerts.map(\.id))
        try? JSONEncoder().encode(listing).write(to: folder.appendingPathComponent(name), options: .atomic)
    }

    /// The listing, while it's fresh.
    static func load(_ context: CommandContext) -> CommandLineTool.AlertListing? {
        guard let url = context.environment.stateDirectory?.appendingPathComponent(name), let data = try? Data(contentsOf: url),
              let listing = try? JSONDecoder().decode(CommandLineTool.AlertListing.self, from: data), listing.isFresh(at: context.now) else {
            return nil
        }
        return listing
    }
}

/// A connection waiting for an answer, as guarddog writes it with --json.
struct AlertsAlertJSON: Encodable, Sendable {
    struct Warning: Encodable, Sendable {
        /// signature, translocated, internationalName, noHostname, codeChanged or unverifiedName.
        var kind: String
        var title: String
        var message: String
        var serious: Bool
    }

    /// Its number, as `alerts list` numbers them.
    var number: Int?
    var id: UUID
    var app: RulesProgramJSON
    var via: RulesProgramJSON?
    var host: String?
    var address: String?
    /// The server's port, or for an incoming connection the one reached on this Mac.
    var port: UInt16?
    var `protocol`: String
    var direction: String
    var firstSeen: Date
    var lastSeen: Date
    /// Connections that asked so far, and those still held up waiting.
    var connections: Int
    var waiting: Int
    var addresses: [String]
    var warnings: [Warning]
    /// Who shows its alert: helper or app.
    var presenter: String?
    /// The Ask rule that sent it here, when one did.
    var askRule: UUID?

    init(_ alert: PendingAlert, number: Int?) {
        let facts = alert.facts
        self.number = number
        id = alert.id
        app = RulesProgramJSON(facts.app)
        via = facts.via.map(RulesProgramJSON.init)
        host = facts.remoteHostname
        address = facts.remote.flatMap { $0.address.isEmpty ? nil : $0.address }
        port = facts.transport == .icmp ? nil : facts.servicePort.flatMap { $0 == 0 ? nil : $0 }
        self.protocol = facts.transport.rawValue
        direction = facts.direction.rawValue
        firstSeen = alert.firstSeen
        lastSeen = alert.lastSeen
        connections = alert.connectionCount
        waiting = alert.waitingCount
        addresses = alert.addresses
        warnings = alert.warnings.map { warning in
            let kind = switch warning {
            case .signature: "signature"
            case .translocated: "translocated"
            case .internationalName: "internationalName"
            case .noHostname: "noHostname"
            case .codeChanged: "codeChanged"
            case .unverifiedName: "unverifiedName"
            }
            return Warning(kind: kind, title: warning.title, message: warning.message, serious: warning.isSerious)
        }
        presenter = alert.presenter?.rawValue
        askRule = alert.askRuleID
    }
}

/// What alerts are shown with.
enum AlertsText {
    /// "Safari", "Safari via WebKit Networking".
    static func app(_ facts: FlowFacts) -> String {
        CommandLineTool.appName(facts.app) + (facts.via.map { " via " + CommandLineTool.appName($0) } ?? "")
    }

    /// The server's name, else its address.
    static func server(_ facts: FlowFacts) -> String {
        facts.remoteHostname.map(DomainName.unicode) ?? facts.remote.flatMap { $0.address.isEmpty ? nil : $0.address } ?? "Unknown address"
    }

    /// The warnings' titles, the serious ones in red, the others in orange.
    static func warnings(_ alert: PendingAlert, style: TextStyle) -> String {
        alert.warnings.map { $0.isSerious ? style.red($0.title) : style.orange($0.title) }.joined(separator: ", ")
    }

    /// One alert in a line, as `alerts follow` writes it: "2025-12-06 05:46:40  1a2b3c4d  sync-tool → 203.0.113.7  TCP port 8443
    /// (Code changed, Ad hoc)".
    static func line(_ alert: PendingAlert, timeZone: TimeZone, style: TextStyle) -> String {
        let facts = alert.facts
        let arrow = facts.direction == .outgoing ? "→" : "←"
        var line = [CommandLineTool.timestamp(alert.firstSeen, timeZone: timeZone), ToolLookup.shortID(alert.id),
                    "\(app(facts)) \(arrow) \(server(facts))", ServiceNames.describe(port: facts.servicePort, transport: facts.transport)]
            .joined(separator: "  ")
        if !alert.warnings.isEmpty { line += "  (" + warnings(alert, style: style) + ")" }
        return line
    }
}

/// The alert a person named: by its number, as `alerts list` numbered them, or by its ID.
enum AlertsFinding {
    static func alert(_ text: String, among alerts: [PendingAlert], context: CommandContext) throws -> PendingAlert {
        let typed = text.trimmingCharacters(in: .whitespaces)
        if typed.count < 4, let number = Int(typed) {
            guard number >= 1 else { throw CommandLineError(.misuse, "Alerts are numbered from 1, as “guarddog alerts” lists them.") }
            guard context.environment.stateDirectory != nil else {
                throw CommandLineError(.misuse, "Answer the alert by its ID: this guarddog has no folder to remember how “guarddog alerts” "
                                       + "numbered them. Run “guarddog alerts” to see their IDs.")
            }
            return try CommandLineTool.alert(number: number, listing: AlertsListingFile.load(context), current: alerts)
        }
        guard !alerts.isEmpty else { throw CommandLineError(.failure, "No connections are waiting for an answer.") }
        do {
            return try ToolLookup.find(typed, in: alerts, kind: "alert", id: \.id, name: { _ in nil })
        } catch let error as CommandLineError where error.message.hasPrefix("There’s no alert") {
            throw CommandLineError(.failure, "There’s no alert “\(typed)”: it may have been answered. Run “guarddog alerts” to see the "
                                   + "connections waiting.")
        }
    }
}

extension ToolCommands {
    /// `alerts list`: the connections waiting for an answer, numbered.
    public struct AlertsList: ToolCommand {
        public static let spec = CommandSpec(
            ["alerts", "list"], topic: .alerts, summary: "List the connections waiting for an answer, numbered",
            discussion: "Lists each connection that waits while GuardDog asks about it, oldest first: its number and ID, the app (and "
                + "the process connecting for it), which way it goes, the server and port, how long it has waited, and what its "
                + "alert warns about. “guarddog alerts answer” answers one by its number, which names the alert listed here even "
                + "when others come or go meanwhile, for an hour; or by its ID. Where guarddog has no folder to keep the list in, "
                + "the alerts aren’t numbered, and are answered by ID.",
            examples: [CommandExample("guarddog alerts", "The connections waiting")],
            json: "{\"alerts\": [{\"number\": 1, \"id\", \"app\": {\"name\", \"path\", \"bundleID\", \"signingID\", \"teamID\", \"signer\", "
                + "\"signedBy\"}, \"via\", \"host\", \"address\", \"port\", \"protocol\", \"direction\", \"firstSeen\", \"lastSeen\", "
                + "\"connections\", \"waiting\", \"addresses\", \"warnings\": [{\"kind\", \"title\", \"message\", \"serious\"}], "
                + "\"presenter\", \"askRule\"}]}.")

        public init(_ input: CommandInput) throws {}

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let alerts = CommandLineTool.numbered(try await filter.alerts())
            AlertsListingFile.save(alerts, context: context)
            // Numbers name alerts only where the listing can be kept: elsewhere they're answered by ID.
            let numbered = context.environment.stateDirectory != nil
            let json = AlertsListJSON(alerts: alerts.enumerated().map { AlertsAlertJSON($1, number: numbered ? $0 + 1 : nil) })
            context.output.show(json, Self.text(alerts, numbered: numbered, context: context))
        }

        static func text(_ alerts: [PendingAlert], numbered: Bool, context: CommandContext) -> String {
            guard !alerts.isEmpty else { return "No connections are waiting for an answer." }
            let style = context.output.style
            let now = context.now
            let columns: [TextTable.Column] = [.init("ID"), .init("App", limit: 34), .init("Direction"), .init("Server", limit: 40),
                                               .init("Port", limit: 26), .init("Connections", .right), .init("Waiting"), .init("Warnings")]
            let rows = alerts.map { alert in
                let facts = alert.facts
                return [ToolLookup.shortID(alert.id), AlertsText.app(facts), facts.direction == .outgoing ? "Outgoing" : "Incoming",
                        AlertsText.server(facts), ServiceNames.describe(port: facts.servicePort, transport: facts.transport),
                        CommandLineTool.number(alert.connectionCount), CommandLineTool.duration(now.timeIntervalSince(alert.firstSeen)),
                        alert.warnings.map(\.title).joined(separator: ", ")]
            }
            let table = numbered
                ? TextTable([.init("#", .right)] + columns, rows: rows.enumerated().map { [String($0 + 1)] + $1 })
                : TextTable(columns, rows: rows)
            let warnings = numbered ? 8 : 7
            let body = table.render(style: style) { row, column, cell in
                guard column == warnings else { return cell }
                return alerts[row].warnings.contains(where: \.isSerious) ? style.red(cell) : style.orange(cell)
            }
            var hints = numbered
                ? ["Answer one: guarddog alerts answer <number> allow|deny."]
                : ["Answer one by its ID: guarddog alerts answer <id> allow|deny (numbers aren’t kept here)."]
            if alerts.contains(where: { $0.previousIdentity != nil }) {
                hints.append("For an app whose code changed, the answer can be accept-change, turn-off-check or deny-any.")
            }
            return body + "\n" + hints.map { style.dim($0) }.joined(separator: "\n")
        }
    }

    /// `alerts answer`: an alert answered as its window would answer it.
    public struct AlertsAnswer: ToolCommand {
        public static let spec = CommandSpec(
            ["alerts", "answer"], topic: .alerts, summary: "Answer a connection waiting, as its alert would",
            discussion: "Allows or denies the connection, and makes the rule the alert window would make, starting from the choices "
                + "Settings ▸ Alerts gives it: what it covers (--scope), how long it lasts (--for), and whether it’s only for the "
                + "profile that’s on. Once decides only the connections waiting, without a rule.\n\n"
                + "When the app’s code changed since its rules were made, the answer can instead be accept-change (its rules apply "
                + "to it as it’s signed now), turn-off-check (they apply to whatever is at its path), or deny-any (deny everything "
                + "it does, above every other rule).",
            usage: "<alert> <answer> [<options>]",
            arguments: [.required("alert", "The alert: its number as “guarddog alerts” lists it, or its ID"),
                        .required("answer", "The answer", choices: [
                            OptionSpec.Choice("allow", "Allow the connection, and make the rule"),
                            OptionSpec.Choice("deny", "Deny it, and make the rule"),
                            OptionSpec.Choice("accept-change", "For changed code: its rules apply to the app as it’s signed now"),
                            OptionSpec.Choice("turn-off-check", "For changed code: its rules apply to whatever is at its path"),
                            OptionSpec.Choice("deny-any", "For changed code: deny every connection it makes, above every other rule"),
                        ])],
            options: [
                .value("for", "<time>", "How long the answer lasts", choices: AlertsAnswerChoice.lifetimes.map { OptionSpec.Choice($0.word, $0.summary) },
                       default: "as Settings ▸ Alerts has it"),
                .list("scope", "<scope>", "What the rule covers", choices: [
                    OptionSpec.Choice("any", "Any connection the app makes this way"),
                    OptionSpec.Choice("domain", "The server’s domain (example.com for www.example.com)"),
                    OptionSpec.Choice("host", "The server itself, by name, or by address when its name isn’t known"),
                    OptionSpec.Choice("port", "Only the connection’s protocol and port, with any, domain or host"),
                ], hidden: false),
                .value("profile", "<profile>", "The rule applies only in this profile"),
                .flag("every-profile", "The rule applies in every profile"),
                .value("note", "<text>", "Notes, kept with the rule"),
                .flag("once", "Same as --for once", hidden: true),
                .flag("forever", "Same as --for forever", hidden: true),
                .flag("until-quit", "Same as --for until-quit", hidden: true),
                .flag("until-logout", "Same as --for until-logout", hidden: true),
                .flag("until-restart", "Same as --for until-restart", hidden: true),
                .flag("any", "Same as --scope any", hidden: true),
                .flag("domain", "Same as --scope domain", hidden: true),
                .flag("host", "Same as --scope host", hidden: true),
                .flag("port", "Same as --scope with port", hidden: true),
            ],
            examples: [CommandExample("guarddog alerts answer 1 allow", "Allow the first connection listed, as its alert starts"),
                       CommandExample("guarddog alerts answer 2 deny --for forever --scope domain", "Deny the second one’s domain for good"),
                       CommandExample("guarddog alerts answer 1 allow --for 1h --scope host,port", "Allow that host and port for an hour"),
                       CommandExample("guarddog alerts answer 1 accept-change", "Take an app’s changed code"),
                       CommandExample("guarddog answer 1 allow --forever", "The older spelling")],
            changes: true,
            json: "{\"alert\": {the alert, as “guarddog alerts” writes each}, \"answer\": {\"action\", \"remote\": {\"kind\", \"value\", "
                + "\"title\"}, \"onlyPort\", \"lifetime\", \"notes\", \"identity\", \"profile\"}, \"message\"}.",
            aliases: [["answer"]])

        var choice: AlertsAnswerChoice
        public var alert: String

        public init(_ input: CommandInput) throws {
            alert = input.arguments[0]
            choice = try AlertsAnswerChoice(input)
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let alerts = try await filter.alerts()
            let alert = try AlertsFinding.alert(self.alert, among: alerts, context: context)
            let settings = try await filter.settings()
            let library = try await filter.library()
            let answer = try choice.answer(to: alert, settings: settings, library: library)
            let message = Self.message(answer, alert: alert, library: library)
            let json = AlertsAnswerJSON(alert: AlertsAlertJSON(alert, number: nil), answer: AlertsAnswerJSON.Answer(answer, library: library),
                                        message: message)
            if context.isDryRun {
                context.output.wouldChange(Self.sentence(message), json)
                return
            }
            try await filter.perform(.answer(answer))
            context.output.show(json, message)
        }

        /// What was done: "Allowed Safari to connect to example.com (the domain), forever."
        static func message(_ answer: AlertAnswer, alert: PendingAlert, library: RuleLibrary) -> String {
            let app = CommandLineTool.appName(alert.facts.app)
            switch answer.identity {
            case .denyAny?:
                return "Denied every connection \(app) makes: a rule above every other denies them, as its code changed."
            case .acceptChange?:
                return "Accepted \(app)’s changed code: its rules apply to it as it’s signed now."
            case .turnOffCheck?:
                return "Turned off the signature check for \(app): its rules apply to whatever program is at \(alert.facts.app.path)."
            case nil:
                var text = CommandLineTool.answerText(answer, alert: alert, library: library)
                if !answer.notes.isEmpty { text = String(text.dropLast()) + ", noting “\(answer.notes)”." }
                return text
            }
        }

        /// The message as a dry run says it: "allow Safari to connect to example.com (the domain), forever".
        static func sentence(_ message: String) -> String {
            var words = message.split(separator: " ", maxSplits: 1).map(String.init)
            let verbs = ["Allowed": "allow", "Denied": "deny", "Accepted": "accept", "Turned": "turn"]
            if let first = words.first, let verb = verbs[first] { words[0] = verb }
            let text = words.joined(separator: " ")
            guard let colon = text.range(of: ": ") else { return text }
            return String(text[..<colon.lowerBound])
        }
    }

    /// `alerts follow`: each new connection waiting for an answer, as it comes.
    public struct AlertsFollow: ToolCommand {
        public static let spec = CommandSpec(
            ["alerts", "follow"], topic: .alerts, summary: "Show each connection that waits for an answer, as it comes",
            discussion: "Shows the connections waiting now, then each new one, a line each, until Ctrl-C: when it came, its ID (to "
                + "answer it with “guarddog alerts answer”), the app, the server and port, and what its alert warns about.",
            examples: [CommandExample("guarddog alerts follow", "Each new alert, until Ctrl-C"),
                       CommandExample("guarddog alerts follow --json", "The same, a JSON object a line, for a script")],
            follows: true,
            json: "one object a line, as “guarddog alerts” writes each alert (without its number).")

        public init(_ input: CommandInput) throws {}

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let events = filter.events
            let interrupts = context.environment.interrupts()
            try await filter.perform(.subscribe(true))
            let waiting = CommandLineTool.numbered(try await filter.alerts())
            context.output.note("Showing each connection that waits for an answer as it comes. Press Ctrl-C to stop.")
            var seen = Set<UUID>()
            for alert in waiting {
                seen.insert(alert.id)
                Self.show(alert, context: context)
            }
            let known = seen
            let ended = await withTaskGroup(of: Bool.self) { group -> Bool in
                group.addTask {
                    var seen = known
                    for await batch in events {
                        for case let .alerts(alerts) in batch {
                            for alert in CommandLineTool.numbered(alerts) where seen.insert(alert.id).inserted {
                                Self.show(alert, context: context)
                            }
                        }
                    }
                    return !Task.isCancelled
                }
                group.addTask {
                    for await _ in interrupts { return false }
                    // No Ctrl-C will come: wait until the events end.
                    while !Task.isCancelled { try? await Task.sleep(for: .seconds(3_600)) }
                    return false
                }
                let first = await group.next() ?? false
                group.cancelAll()
                return first
            }
            if ended { throw CommandLineError(.failure, "The connection to GuardDog’s network filter ended.") }
        }

        static func show(_ alert: PendingAlert, context: CommandContext) {
            context.output.line(AlertsAlertJSON(alert, number: nil), AlertsText.line(alert, timeZone: context.timeZone, style: context.output.style))
        }
    }
}

/// What `alerts list --json` writes.
struct AlertsListJSON: Encodable, Sendable {
    var alerts: [AlertsAlertJSON]
}

/// What `alerts answer --json` writes.
struct AlertsAnswerJSON: Encodable, Sendable {
    struct Answer: Encodable, Sendable {
        struct Remote: Encodable, Sendable {
            /// any, domain, host or address.
            var kind: String
            var value: String?
            var title: String
        }

        struct Place: Encodable, Sendable {
            var id: UUID
            var name: String
        }

        /// allow or deny.
        var action: String
        var remote: Remote
        var onlyPort: Bool
        /// once, oneMinute, fiveMinutes, oneHour, oneDay, untilQuit, untilLogout, untilRestart or forever.
        var lifetime: String
        var notes: String
        /// For changed code: denyAny, acceptChange or turnOffCheck.
        var identity: String?
        var profile: Place?

        init(_ answer: AlertAnswer, library: RuleLibrary) {
            action = answer.action.rawValue
            remote = switch answer.remote {
            case .any: Remote(kind: "any", title: answer.remote.title)
            case let .domain(domain): Remote(kind: "domain", value: domain, title: answer.remote.title)
            case let .host(host): Remote(kind: "host", value: host, title: answer.remote.title)
            case let .address(address): Remote(kind: "address", value: address, title: answer.remote.title)
            }
            onlyPort = answer.onlyPort
            lifetime = answer.lifetime.rawValue
            notes = answer.notes
            identity = answer.identity?.rawValue
            profile = library.profile(answer.profileID).map { Place(id: $0.id, name: $0.name) }
        }
    }

    var alert: AlertsAlertJSON
    var answer: Answer
    var message: String
}

/// An answer as it's given on the command line: what isn't given is chosen as the alert window starts.
struct AlertsAnswerChoice: Sendable {
    /// The times --for takes, as the alert window offers them.
    static let lifetimes: [(word: String, lifetime: AlertLifetime, summary: String)] = [
        ("once", .once, "Only the connections waiting, without a rule"),
        ("1m", .oneMinute, "For a minute"),
        ("5m", .fiveMinutes, "For five minutes"),
        ("1h", .oneHour, "For an hour"),
        ("24h", .oneDay, "For a day"),
        ("until-quit", .untilQuit, "Until the app quits"),
        ("until-logout", .untilLogout, "Until you log out"),
        ("until-restart", .untilRestart, "Until the Mac restarts"),
        ("forever", .forever, "For good"),
    ]

    enum Scope: String, Sendable { case any, domain, host }

    var action: RuleAction?
    var identity: IdentityChoice?
    var lifetime: AlertLifetime?
    var scope: Scope?
    /// Nil: as the window starts.
    var onlyPort: Bool?
    var profile: String?
    var everyProfile: Bool
    var note: String?

    init(_ input: CommandInput) throws {
        switch input.arguments[1] {
        case "allow": action = .allow
        case "deny": action = .deny
        case "accept-change": identity = .acceptChange
        case "turn-off-check": identity = .turnOffCheck
        case "deny-any": identity = .denyAny
        default: throw CommandLineError(.misuse, "An alert is answered allow or deny, not “\(input.arguments[1])”.")
        }
        let lifetimeWords = ["for", "once", "forever", "until-quit", "until-logout", "until-restart"]
        switch try input.oneOf(lifetimeWords) {
        case "for": lifetime = input.string("for").flatMap { word in Self.lifetimes.first { $0.word == word }?.lifetime }
        case "once": lifetime = .once
        case "forever": lifetime = .forever
        case "until-quit": lifetime = .untilQuit
        case "until-logout": lifetime = .untilLogout
        case "until-restart": lifetime = .untilRestart
        default: lifetime = nil
        }
        let old = try input.oneOf(["any", "domain", "host"])
        if input.has("scope") {
            if old != nil || input.has("port") {
                throw CommandLineError(.misuse, "Say what the answer covers with --scope alone: --scope domain,port, say.")
            }
            let words = input.strings("scope")
            let remote = words.filter { $0 != "port" }
            guard Set(remote).count <= 1 else {
                throw CommandLineError(.misuse, "--scope takes one of any, domain and host (with port if you like), not "
                                       + CommandLineTool.list(remote.map { "“\($0)”" }) + ".")
            }
            scope = remote.first.flatMap(Scope.init(rawValue:))
            onlyPort = words.contains("port")
        } else {
            scope = old.flatMap(Scope.init(rawValue:))
            onlyPort = input.has("port") ? true : nil
        }
        _ = try input.oneOf(["profile", "every-profile"])
        profile = input.string("profile")
        everyProfile = input.has("every-profile")
        note = input.string("note").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        if identity != nil {
            let given = (lifetimeWords + ["scope", "any", "domain", "host", "port", "profile", "every-profile", "note"]).filter(input.has)
            if let first = given.first {
                throw CommandLineError(.misuse, "“\(input.arguments[1])” takes no options: it makes no rule of its own (not --\(first)).")
            }
        }
    }

    /// The answer the alert window would send with these choices.
    func answer(to alert: PendingAlert, settings: FilterSettings, library: RuleLibrary) throws -> AlertAnswer {
        let app = CommandLineTool.appName(alert.facts.app)
        if let identity {
            guard alert.previousIdentity != nil else {
                throw CommandLineError(.misuse, "\(app)’s code hasn’t changed, so there’s no change to answer: answer allow or deny.")
            }
            return AlertAnswer(alertID: alert.id, action: .deny, remote: .any, identity: identity)
        }
        let facts = alert.facts
        let remote: AlertRemoteScope
        switch scope {
        case nil: remote = alert.defaultRemote(settings.defaultRemote)
        case .any: remote = .any
        case .domain:
            guard let domain = alert.remoteChoices.first(where: { if case .domain = $0 { true } else { false } }) else {
                throw CommandLineError(.failure, "There’s no domain to choose for \(facts.remoteName): use --scope host or --scope any.")
            }
            remote = domain
        case .host: remote = alert.remoteChoices.last ?? .any
        }
        let hasPort = facts.servicePort != nil && facts.transport != .other
        if onlyPort == true, !hasPort {
            throw CommandLineError(.misuse, "The connection has no port to choose: leave out port.")
        }
        let profileID: UUID?
        if let profile {
            profileID = try ToolLookup.find(profile, in: library.profiles, kind: "profile", id: \.id, name: \.name).id
        } else if everyProfile {
            profileID = nil
        } else {
            profileID = settings.alertPreselectsActiveProfile ? library.profile(settings.activeProfileID)?.id : nil
        }
        return AlertAnswer(alertID: alert.id, action: action ?? .allow, remote: remote,
                           onlyPort: onlyPort ?? (settings.alertPreselectsPort && hasPort), lifetime: lifetime ?? settings.defaultLifetime,
                           notes: note ?? "", profileID: profileID)
    }
}
