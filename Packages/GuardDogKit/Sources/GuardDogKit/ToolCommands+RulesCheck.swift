import Foundation

// `rules check`: what GuardDog would do with a connection, worked out as the network filter decides one, from its rules,
// settings, profiles, groups and blocklists, with the same matching. Nothing is looked up: the name is taken as given.

/// What `rules check --json` writes.
struct RulesCheckJSON: Encodable, Sendable {
    struct Connection: Encodable, Sendable {
        var app: RulesProgramJSON
        var via: RulesProgramJSON?
        var host: String?
        var address: String?
        /// The server's port, or for an incoming connection the one reached on this Mac; none for ICMP.
        var port: UInt16?
        var `protocol`: String
        var direction: String
        var userID: UInt32
    }

    struct Listed: Encodable, Sendable {
        struct List: Encodable, Sendable {
            var id: UUID
            var name: String
        }

        var entry: String
        /// host, domain or address.
        var kind: String
        var lists: [List]
    }

    var connection: Connection
    /// allow, deny or ask.
    var decision: String
    /// rule, blocklist, askRule, codeChanged, silentMode, ask, filterOff or exempt.
    var reason: String
    var message: String
    /// The rule that decides, or asks.
    var rule: RulesRuleJSON?
    var blocklist: Listed?
    /// The mode in force: ask, allowSilently or denySilently.
    var mode: String
    /// For a connection that waits for an answer: what's done when no one can answer (allow or deny).
    var fallback: String?
    /// Every rule that matches, the one that decides first.
    var matching: [RulesRuleJSON]
}

/// A connection to check, as a person describes it.
struct RulesCheckTarget: Sendable, Equatable {
    var host: String?
    var address: String?
    var port: UInt16?

    /// "www.example.com", "www.example.com:8443", "203.0.113.7", "203.0.113.7:8443", "2001:db8::1" or "[2001:db8::1]:443".
    init(_ text: String) throws {
        let typed = text.trimmingCharacters(in: .whitespaces)
        var name = typed
        var portText: String?
        if typed.hasPrefix("["), let close = typed.firstIndex(of: "]") {
            name = String(typed[typed.index(after: typed.startIndex)..<close])
            let rest = typed[typed.index(after: close)...]
            if rest.hasPrefix(":") { portText = String(rest.dropFirst()) } else if !rest.isEmpty { name = typed }
        } else if typed.filter({ $0 == ":" }).count == 1, let colon = typed.firstIndex(of: ":") {
            name = String(typed[..<colon])
            portText = String(typed[typed.index(after: colon)...])
        }
        if let portText {
            guard let port = UInt16(portText), port > 0 else {
                throw CommandLineError(.misuse, "“\(portText)” isn’t a port: ports go from 1 to 65535.")
            }
            self.port = port
        }
        if let address = IPAddress(name) {
            self.address = address.description
        } else {
            let normalized = HostName.normalized(name)
            guard RulesRuleOptions.isHostName(normalized) else {
                throw CommandLineError(.misuse, "“\(typed)” isn’t a server: give a host name or an address, with its port if you like "
                                       + "(www.example.com:443, 192.0.2.10:8080).")
            }
            host = normalized
        }
    }
}

extension ToolCommands {
    /// `rules check`: which rule decides a connection, and what GuardDog would do.
    public struct RulesCheck: ToolCommand {
        public static let spec = CommandSpec(
            ["rules", "check"], topic: .rules, summary: "Say what GuardDog would do with a connection, and which rule decides",
            discussion: "Works out what GuardDog’s network filter would do if the app connected to the server now, as the filter "
                + "decides: from the rules that apply in the profile that’s on, the blocklists and subscribed groups that are on, "
                + "the mode, and whether the app’s code changed. It lists every rule that matches, the one that decides first.\n\n"
                + "The server is a host name or an address, with its port if you like (443 unless given; ICMP has none). For "
                + "--direction incoming, it’s the computer connecting, and the port is the one it reaches on this Mac. Nothing is "
                + "looked up: a rule for an address applies only when the address is given, and a name is taken as a DNS lookup "
                + "gave it. The program is taken to run as you unless --run-by says macOS.",
            usage: "<app> <server> [<options>]",
            arguments: [.required("app", "The app that connects: its name, bundle ID or path"),
                        .required("server", "The server: www.example.com, www.example.com:8443, 192.0.2.10 or [2001:db8::1]:443")],
            options: [
                .value("protocol", "<protocol>", "The protocol", choices: [OptionSpec.Choice("tcp"), OptionSpec.Choice("udp"),
                                                                            OptionSpec.Choice("icmp")], default: "tcp"),
                .value("direction", "<direction>", "Which way the connection goes", choices: [
                    OptionSpec.Choice("outgoing", "Made by the app"),
                    OptionSpec.Choice("incoming", "Made to the app, by the computer given as the server"),
                ], default: "outgoing"),
                .value("via", "<process>", "The process that makes the connection for the app"),
                .value("run-by", "<who>", "Who the program runs as", choices: [
                    OptionSpec.Choice("me", "You"), OptionSpec.Choice("macos", "macOS: root"),
                ], default: "me"),
            ],
            examples: [CommandExample("guarddog rules check Safari www.example.com", "What happens when Safari connects to www.example.com"),
                       CommandExample("guarddog rules check Terminal example.com:80 --via curl", "When curl, run from Terminal, fetches from it"),
                       CommandExample("guarddog rules check Mail 203.0.113.7:993", "Mail connecting to an address")],
            json: "{\"connection\": {\"app\", \"via\", \"host\", \"address\", \"port\", \"protocol\", \"direction\", \"userID\"}, "
                + "\"decision\": \"allow\", \"reason\": \"rule\", \"message\", \"rule\": {the rule that decides, as “guarddog rules list” "
                + "writes each}, \"blocklist\": {\"entry\", \"kind\", \"lists\"}, \"mode\", \"fallback\", \"matching\": [rules]}. The "
                + "reason is rule, blocklist, askRule, codeChanged, silentMode, ask, filterOff or exempt.")

        public var app: String
        var target: RulesCheckTarget
        public var transport: TransportProtocol
        public var direction: FlowDirection
        public var via: String?
        public var asMacOS: Bool

        public init(_ input: CommandInput) throws {
            app = input.arguments[0]
            target = try RulesCheckTarget(input.arguments[1])
            transport = input.string("protocol").flatMap(TransportProtocol.init(rawValue:)) ?? .tcp
            direction = input.string("direction") == "incoming" ? .incoming : .outgoing
            via = input.string("via")
            asMacOS = input.string("run-by") == "macos"
            if RulesSupport.broadProcess(app) != nil {
                throw CommandLineError(.misuse, "Name the app that would connect: “\(app)” is for rules about many programs.")
            }
            if transport == .icmp, target.port != nil { throw CommandLineError(.misuse, "ICMP has no ports: give the server without one.") }
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let rules = try await filter.rules()
            let library = try await filter.library()
            let settings = try await filter.settings()
            let now = context.now
            let finder = RulesProgramFinder(context: context, filter: filter, rules: rules)
            let identity = try await finder.app(app)
            let through = try await via.asyncMap { try await finder.via($0, for: identity) }
            let port: UInt16? = transport == .icmp ? nil : (target.port ?? 443)
            let userID = asMacOS ? 0 : context.environment.userID
            let remote = NetworkEndpoint(address: target.address ?? "", port: direction == .outgoing ? port ?? 0 : 0)
            let local = direction == .incoming ? NetworkEndpoint(address: "", port: port ?? 0) : nil
            let facts = FlowFacts(id: UUID(), started: now, direction: direction, transport: transport, remote: remote, local: local,
                                  remoteHostname: target.host, app: identity, via: through, pid: 0, userID: userID)
            let compiled = CompiledRules(rules.filter { library.applies($0, activeProfile: settings.activeProfileID) })
            let lasts: (Rule) -> Bool = { rule in rule.lifetime.endDate.map { now < $0 } ?? true }
            let match = compiled.decide(facts, isActive: lasts)
            let matching = compiled.matching(facts, isActive: lasts)
            let mode = library.profile(settings.activeProfileID)?.mode ?? settings.mode
            // The lists aren't consulted for macOS's name resolver, or with the filter off.
            let consultsLists = !FilterCore.isResolverLookup(facts) && settings.filterSwitch.isOn(at: now)
            let listed = consultsLists ? try await Self.listed(facts, filter: filter, library: library, unless: match, context: context) : nil
            var outcome = Self.decide(facts, rules: rules, match: match, listed: listed, mode: mode, settings: settings, now: now)
            outcome.message = Self.message(outcome, facts: facts, library: library, settings: settings, mode: mode)
            let order = RulesSupport.precedence(rules)
            let json = RulesCheckJSON(
                connection: .init(app: RulesProgramJSON(identity), via: through.map(RulesProgramJSON.init), host: target.host,
                                  address: target.address, port: port, protocol: transport.rawValue, direction: direction.rawValue, userID: userID),
                decision: outcome.decision.rawValue, reason: outcome.reason, message: outcome.message,
                rule: outcome.rule.map { RulesRuleJSON($0, library: library, now: now, inEffect: true, precedence: order[$0.id]) },
                blocklist: outcome.listed.map { found in
                    .init(entry: found.entry, kind: found.kind.rawValue, lists: found.sources.map { .init(id: $0, name: Self.listName($0, library)) })
                },
                mode: mode.rawValue, fallback: outcome.decision == .ask ? settings.fallback.rawValue : nil,
                matching: matching.map { RulesRuleJSON($0.rule, library: library, now: now, inEffect: true, precedence: order[$0.rule.id]) })
            context.output.show(json, Self.text(outcome, matching: matching.map(\.rule), listed: listed, now: now, style: context.output.style))
        }

        /// What the filter would decide, and why.
        struct Outcome {
            enum Decision: String { case allow, deny, ask }

            var decision: Decision
            var reason: String
            var rule: Rule?
            var listed: BlocklistMatch?
            var changedFrom: ProcessIdentity?
            var message = ""
        }

        /// As the filter decides a new connection (`FilterCore.decide`), but for its own connections.
        static func decide(_ facts: FlowFacts, rules: [Rule], match: RuleMatch?, listed: BlocklistMatch?, mode: FilterMode,
                           settings: FilterSettings, now: Date) -> Outcome {
            if FilterCore.isResolverLookup(facts) { return Outcome(decision: .allow, reason: "exempt") }
            if !settings.filterSwitch.isOn(at: now) { return Outcome(decision: .allow, reason: "filterOff") }
            if let listed, match.map({ $0.rank < listed.rank }) ?? true { return Outcome(decision: .deny, reason: "blocklist", listed: listed) }
            var askRule: Rule?
            if let match {
                switch match.rule.action {
                case .allow: return Outcome(decision: .allow, reason: "rule", rule: match.rule)
                case .deny: return Outcome(decision: .deny, reason: "rule", rule: match.rule)
                case .ask: askRule = match.rule
                case .hide, .notify, .playSound: break
                }
            }
            if let askRule { return Outcome(decision: .ask, reason: "askRule", rule: askRule) }
            if let previous = changedIdentity(of: facts.app, rules: rules) {
                return Outcome(decision: .ask, reason: "codeChanged", changedFrom: previous)
            }
            switch mode {
            case .ask: return Outcome(decision: .ask, reason: "ask")
            case .allowSilently: return Outcome(decision: .allow, reason: "silentMode")
            case .denySilently: return Outcome(decision: .deny, reason: "silentMode")
            }
        }

        /// The program as rules knew it, when a rule that's on was made for a program at the same path signed another way.
        static func changedIdentity(of app: ProcessIdentity, rules: [Rule]) -> ProcessIdentity? {
            guard !app.path.isEmpty else { return nil }
            var known: [ProcessIdentity] = []
            for rule in rules where rule.isEnabled {
                guard case let .program(program) = rule.process, program.checksIdentity, !program.identity.path.isEmpty,
                      program.identity.location == app.location, !known.contains(where: { $0.key == program.identity.key }) else { continue }
                known.append(program.identity)
            }
            guard !known.isEmpty, !known.contains(where: { $0.key == app.key }) else { return nil }
            return known.first
        }

        static func listName(_ id: UUID, _ library: RuleLibrary) -> String {
            library.blocklists.first { $0.id == id }?.name ?? library.group(id)?.name ?? "a list"
        }

        /// What GuardDog would do, in a sentence or two: "Allowed: the rule “…” (5a3b1e00) decides."
        static func message(_ outcome: Outcome, facts: FlowFacts, library: RuleLibrary, settings: FilterSettings, mode: FilterMode) -> String {
            let app = facts.app.displayName
            let fallback = "If no one can answer, it’s \(settings.fallback == .allow ? "allowed" : "denied") and listed for review."
            let profile = library.profile(settings.activeProfileID).flatMap { $0.mode == nil ? nil : $0 }
            let modeName = profile.map { "set to \(mode.title) in the profile “\($0.name)”" } ?? "set to \(mode.title)"
            switch outcome.reason {
            case "exempt":
                return "Allowed: lookups by macOS’s name resolver are never held up, or every app’s names would fail."
            case "filterOff":
                return "Allowed: GuardDog’s network filter is off, so it decides nothing."
            case "blocklist":
                let lists = outcome.listed.map { CommandLineTool.list($0.sources.map { "“\(listName($0, library))”" }) } ?? ""
                return "Denied: the blocklist entry “\(outcome.listed?.entry ?? "")”, in \(lists), decides."
            case "rule":
                return (outcome.decision == .allow ? "Allowed" : "Denied") + ": the rule \(outcome.rule.map(RulesSupport.named) ?? "") decides."
            case "askRule":
                return "Asks: the rule \(outcome.rule.map(RulesSupport.named) ?? "") says to ask, so an alert would ask whether to allow it. "
                    + fallback
            case "codeChanged":
                let previous = outcome.changedFrom.map { " (it was \($0.signer.title.lowercased()))" } ?? ""
                return "Asks: \(app)’s code is no longer signed the way it was when its rules were made\(previous), so they don’t apply and "
                    + "an alert would ask what to do. " + fallback
            case "silentMode":
                let verdict = outcome.decision == .allow ? "Allowed" : "Denied"
                return "\(verdict): no rule decides it, and GuardDog is \(modeName), so it’s \(verdict.lowercased()) without asking and the "
                    + "rule made for it listed under To Review."
            default:
                return "Asks: no rule decides it, so an alert would ask whether to allow it. " + fallback
            }
        }

        /// The verdict, then every rule that matches.
        static func text(_ outcome: Outcome, matching: [Rule], listed: BlocklistMatch?, now: Date, style: TextStyle) -> String {
            let message = outcome.message
            let cut = message.firstIndex(of: ":") ?? message.startIndex
            let word = String(message[..<cut])
            let colored = switch outcome.decision {
            case .allow: style.verdict(.allowed, word)
            case .deny: style.verdict(.denied, word)
            case .ask: style.verdict(.waiting, word)
            }
            var lines = [style.bold(colored) + message[cut...]]
            if matching.isEmpty {
                lines += ["", style.dim("No rule matches it.")]
            } else {
                let deciding = outcome.rule?.id
                let table = TextTable([.init(""), .init("ID"), .init("Action"), .init("Rule", limit: 70), .init("Lasts")],
                                      rows: matching.map { rule in
                                          [rule.id == deciding ? "▸" : "", ToolLookup.shortID(rule.id), RulesSupport.shortTitle(rule.action),
                                           rule.sentence, RulesSupport.lasts(rule.lifetime, now: now)]
                                      })
                let body = table.render(style: style) { row, column, cell in
                    column == 2 ? RulesSupport.colored(matching[row].action, cell, style: style) : cell
                }
                lines += ["", style.bold(matching.count == 1 ? "The rule that matches:" : "The rules that match, the one consulted first at the top:"),
                          body]
            }
            if let listed, outcome.reason == "rule" || outcome.reason == "askRule" {
                lines += ["", style.dim("The blocklist entry “\(listed.entry)” matches too, but a rule decides before it.")]
            } else if outcome.reason == "blocklist", !matching.isEmpty {
                lines += ["", style.dim("The blocklist entry decides first: it’s more specific than "
                                        + (matching.count == 1 ? "the rule that matches." : "the rules that match."))]
            }
            return lines.joined(separator: "\n")
        }

        /// The entry of the lists that are on that would deny the connection, as the filter finds it; none when nothing's
        /// on, or when the rule that matches would decide before any entry could.
        static func listed(_ facts: FlowFacts, filter: FilterConnection, library: RuleLibrary, unless match: RuleMatch?,
                           context: CommandContext) async throws -> BlocklistMatch? {
            let sources = library.blocklists.contains(where: \.isEnabled) || library.groups.contains { $0.isRemote && $0.isEnabled }
            guard sources, !Self.ruleOutranksLists(match) else { return nil }
            let host = facts.remoteHostname, address = facts.remote.flatMap { $0.address.isEmpty ? nil : $0.address }
            if case let .blocklistMatch(found)? = try? await filter.send(.blocklistMatch(host: host, address: address)) { return found }
            // A filter from before it was asked this: its entries, read and filed here.
            let index = try await blocklistIndex(filter, library: library, unless: match, context: context)
            return index.match(facts, disabled: library.disabledEntries)
        }

        /// Whether the rule that matches would decide before any blocklist entry could: one ranked above an exact name.
        static func ruleOutranksLists(_ match: RuleMatch?) -> Bool {
            let best = RuleRank(priority: RulePriority.normal.rank, remote: RemoteScore.exact, portCount: PortSet.any.count, namesProtocol: false,
                                process: ProcessMatch.any.specificity, oneDirection: false, action: 2, created: .distantPast,
                                id: BlocklistMatch.rankID)
            return match.map { best < $0.rank } ?? false
        }

        /// The blocklists and subscribed groups that are on, filed as the filter files them, read a page at a time; none
        /// when nothing's on, or when the rule that matches would decide before any entry could.
        static func blocklistIndex(_ filter: FilterConnection, library: RuleLibrary, unless match: RuleMatch?,
                                   context: CommandContext) async throws -> BlocklistIndex {
            let sources = Set(library.blocklists.filter(\.isEnabled).map(\.id) + library.groups.filter { $0.isRemote && $0.isEnabled }.map(\.id))
            guard !sources.isEmpty else { return BlocklistIndex() }
            let best = RuleRank(priority: RulePriority.normal.rank, remote: RemoteScore.exact, portCount: PortSet.any.count, namesProtocol: false,
                                process: ProcessMatch.any.specificity, oneDirection: false, action: 2, created: .distantPast,
                                id: BlocklistMatch.rankID)
            if let match, best < match.rank { return BlocklistIndex() }
            var contents: [UUID: BlocklistContent] = [:]
            var offset = 0
            var total = Int.max
            let pageSize = 5_000
            while offset < total {
                let page = try await filter.ask(.blocklistEntries(BlocklistEntryQuery(offset: offset, limit: pageSize))) { response -> BlocklistEntryPage? in
                    if case let .blocklistEntries(page) = response { return page }
                    return nil
                }
                if total == Int.max, page.total > 50_000 {
                    context.output.note("Reading the \(CommandLineTool.number(page.total)) entries of the blocklists that are on…")
                }
                total = page.total
                for entry in page.entries {
                    for source in entry.sources {
                        switch entry.kind {
                        case .host: contents[source, default: BlocklistContent()].hosts.append(entry.text)
                        case .domain: contents[source, default: BlocklistContent()].domains.append(entry.text)
                        case .address: contents[source, default: BlocklistContent()].addresses.append(entry.text)
                        }
                    }
                }
                guard !page.entries.isEmpty else { break }
                offset += page.entries.count
            }
            return BlocklistIndex(contents.sorted { $0.key.uuidString < $1.key.uuidString }.map { BlocklistIndex.Source(id: $0.key, content: $0.value) })
        }
    }
}

extension Optional {
    /// The value changed by a function that waits, or nil.
    fileprivate func asyncMap<Result>(_ transform: (Wrapped) async throws -> Result) async rethrows -> Result? {
        guard let value = self else { return nil }
        return try await transform(value)
    }
}
