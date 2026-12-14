import Foundation

// GuardDog's DNS proxy from the command line, as Settings ▸ DNS and the DNS page have it: how it's doing, its lookups,
// the servers it sends them to (and the well-known ones GuardDog offers), turning it on and off, testing a server, the
// exceptions, answering listed names "no such domain", what happens when the servers don't answer, and encryption in
// profiles.

extension ToolCatalog {
    static var monitorDNSCommands: [any ToolCommand.Type] {
        [ToolCommands.MonitorDNSStatus.self, ToolCommands.MonitorDNSLog.self, ToolCommands.MonitorDNSServers.self, ToolCommands.MonitorDNSUse.self,
         ToolCommands.MonitorDNSOn.self, ToolCommands.MonitorDNSOff.self, ToolCommands.MonitorDNSTest.self, ToolCommands.MonitorDNSExceptions.self,
         ToolCommands.MonitorDNSExceptionsAdd.self, ToolCommands.MonitorDNSExceptionsRemove.self, ToolCommands.MonitorDNSBlocking.self,
         ToolCommands.MonitorDNSFallback.self, ToolCommands.MonitorDNSEncryption.self]
    }

    static var monitorDNSGroup: CommandGroup {
        CommandGroup("dns", topic: .dns, summary: "GuardDog’s DNS proxy: how it’s doing, its lookups, its servers and its settings.",
                     discussion: "GuardDog’s network filter can answer every app’s DNS lookups: encrypted, through the servers you choose, with "
                        + "names on a blocklist answered “no such domain”. It also tells GuardDog which app looked up which name. These "
                        + "commands do what Settings ▸ DNS and the DNS page do.",
                     defaultCommand: "status")
    }
}

extension ToolCommands {
    // MARK: - dns status

    /// `dns status` (and `dns`): how the DNS proxy is doing, as the DNS page and Settings ▸ DNS say it.
    public struct MonitorDNSStatus: ToolCommand {
        public static let spec = CommandSpec(
            ["dns", "status"], topic: .dns, summary: "Show how GuardDog’s DNS proxy is doing: its servers and figures",
            discussion: "Whether the proxy is on, and its light: Idle, Active, Degraded (a server failing, or lookups sent to the "
                + "network’s servers because the chosen ones didn’t answer) or Failing (most lookups fail). Then each server GuardDog "
                + "uses and how it answers, what happens when they don’t, blocking and exceptions, and the DNS page’s figures, counted "
                + "since the proxy started.",
            examples: [CommandExample("guarddog dns", "How the DNS proxy is doing"),
                       CommandExample("guarddog dns status --json", "The same as JSON")],
            json: "{\"isOn\", \"isRunning\", \"state\", \"title\", \"startedAt\", \"servers\": [{\"position\", \"name\", \"title\", "
                + "\"transport\", \"address\", \"catalogID\", \"encrypted\", \"status\", \"statusTitle\", \"answered\", \"failed\", "
                + "\"successRate\", \"averageMilliseconds\", \"lastLookupAt\", \"lastFailure\", \"lastFailureAt\", \"setAsideUntil\"}], "
                + "\"whenUnreachable\", \"blocksListedNames\", \"exceptions\", \"lookups\", \"blocked\", \"failed\", \"fellBack\", "
                + "\"successRate\", \"answeredMilliseconds\", \"secondaryShare\", \"lastLookupAt\", \"recent\": {\"lookups\", \"failures\", "
                + "\"successRate\", \"averageMilliseconds\"}, \"networkServers\", \"plainServers\": [{\"address\", \"role\", \"title\"}]}.")

        public init(_ input: CommandInput) throws {}

        struct Status: Encodable {
            struct Server: Encodable {
                var position: Int
                var name: String
                var title: String
                var transport: String
                var address: String
                var catalogID: String?
                var encrypted: Bool
                /// "unused", "answering", "failing" or "setAside"; nil while the proxy isn't running.
                var status: String?
                var statusTitle: String?
                var answered: Int
                var failed: Int
                var successRate: Double?
                var averageMilliseconds: Double?
                var lastLookupAt: Date?
                var lastFailure: String?
                var lastFailureAt: Date?
                var setAsideUntil: Date?
            }

            struct Recent: Encodable {
                var lookups: Int
                var failures: Int
                var successRate: Double?
                var averageMilliseconds: Double?
            }

            struct PlainServer: Encodable {
                var address: String
                var role: String
                var title: String
            }

            var isOn: Bool
            var isRunning: Bool
            var state: String
            var title: String
            var startedAt: Date?
            var servers: [Server]
            var whenUnreachable: String
            var blocksListedNames: Bool
            var exceptions: Int
            var lookups: Int
            var blocked: Int
            var failed: Int
            var fellBack: Int
            var successRate: Double?
            var answeredMilliseconds: Double?
            var secondaryShare: Double?
            var lastLookupAt: Date?
            var recent: Recent
            var networkServers: [String]
            var plainServers: [PlainServer]

            init(_ dns: DNSSettings, report: DNSStatusReport, now: Date) {
                let state: DNSState = dns.isOn ? report.state : .off
                isOn = dns.isOn
                isRunning = report.isRunning
                self.state = state.rawValue
                title = state.title
                startedAt = report.isRunning ? report.startedAt : nil
                servers = dns.servers.enumerated().map { index, server in
                    let health = report.isRunning ? MonitorDNSWords.health(of: server, at: index, in: report) : nil
                    let status = health?.status(at: now)
                    return Server(position: index + 1, name: server.name, title: server.title, transport: server.transport.rawValue,
                                  address: MonitorDNSWords.address(server), catalogID: server.catalogID, encrypted: server.transport.isEncrypted,
                                  status: status?.rawValue, statusTitle: status?.title, answered: health?.successes ?? 0, failed: health?.failures ?? 0,
                                  successRate: health?.successRate, averageMilliseconds: health?.averageMilliseconds, lastLookupAt: health?.lastLookupAt,
                                  lastFailure: health?.lastFailure, lastFailureAt: health?.lastFailureAt,
                                  setAsideUntil: health.flatMap { $0.isDemoted(at: now) ? $0.demotedUntil : nil })
                }
                whenUnreachable = dns.whenUnreachable.rawValue
                blocksListedNames = dns.blocksListedNames
                exceptions = dns.exceptions.count
                lookups = report.lookups
                blocked = report.blocked
                failed = report.failed
                fellBack = report.fellBack
                successRate = report.successRate
                answeredMilliseconds = report.answeredMilliseconds
                secondaryShare = report.secondaryShare
                lastLookupAt = report.lastLookupAt
                recent = Recent(lookups: report.recentLookups, failures: report.recentFailures, successRate: report.recentSuccessRate,
                                averageMilliseconds: report.averageMilliseconds)
                networkServers = report.networkServers
                plainServers = report.plainServers.map { PlainServer(address: $0.address, role: $0.role.rawValue, title: $0.title) }
            }
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let dns = try await filter.settings().dns
            let report = try await filter.monitorDNSStatus()
            let status = Status(dns, report: report, now: context.now)
            context.output.show(status, Self.text(dns, report: report, now: context.now, timeZone: context.timeZone, style: context.output.style))
        }

        static func text(_ dns: DNSSettings, report: DNSStatusReport, now: Date, timeZone: TimeZone, style: TextStyle) -> String {
            var rows: [(String, String)] = []
            if !dns.isOn {
                rows.append(("DNS proxy", "Off: lookups go to the network’s own DNS servers. “guarddog dns on” turns it on."))
            } else if !report.isRunning {
                rows.append(("DNS proxy", style.orange("Off") + ": GuardDog’s settings have it on, but macOS has it turned off. Open GuardDog ▸ "
                             + "Settings ▸ DNS and click Turn On Again."))
            } else {
                rows.append(("DNS proxy", MonitorDNSWords.state(report.state, style: style)))
                if let started = report.startedAt {
                    rows.append(("Running since", "\(MonitorText.time(started, timeZone: timeZone)) (\(CommandLineTool.duration(now.timeIntervalSince(started))))"))
                }
            }
            if dns.servers.isEmpty { rows.append(("Servers", "None: lookups go to the network’s own DNS servers, unencrypted.")) }
            for (index, server) in dns.servers.enumerated() {
                var text = "\(server.title) (\(index == 0 ? "first" : "second"))"
                if report.isRunning, let health = MonitorDNSWords.health(of: server, at: index, in: report) {
                    text += ": " + MonitorDNSWords.serverStatus(health.status(at: now), style: style)
                    if health.lookups > 0 { text += ", \(MonitorText.percent(health.successRate)) of \(MonitorText.number(health.lookups)) answered" }
                    if let average = health.averageMilliseconds { text += ", \(MonitorText.milliseconds(average)) on average" }
                }
                rows.append((index == 0 ? "Servers" : "", text))
            }
            if !dns.servers.isEmpty { rows.append(("If they don’t answer", dns.whenUnreachable.title)) }
            rows.append(("Blocking", MonitorDNSWords.blocking(dns.blocksListedNames)))
            rows.append(("Exceptions", dns.exceptions.isEmpty ? "None"
                         : "\(MonitorText.number(dns.exceptions.count)): \(MonitorMatch.names(dns.exceptions.map(\.normalizedDomain), most: 3))"))
            if report.isRunning {
                rows.append(("Lookups", "\(MonitorText.number(report.lookups)) since it started: \(MonitorText.number(report.blocked)) blocked, "
                             + "\(MonitorText.number(report.failed)) failed, \(MonitorText.number(report.fellBack)) sent to the network’s servers"))
                if report.lookups > 0 {
                    rows.append(("Answered", "\(MonitorText.percent(report.successRate)), \(MonitorText.milliseconds(report.answeredMilliseconds)) on average"))
                }
                if let share = report.secondaryShare { rows.append(("By second server", "\(MonitorText.percent(share)) of the chosen servers’ answers")) }
                rows.append(("Last lookup", report.lastLookupAt.map { MonitorText.ago($0, now: now) } ?? "None yet"))
                var recent = CommandLineTool.count(report.recentLookups, "lookup")
                if let rate = report.recentSuccessRate { recent += ", \(MonitorText.percent(rate)) answered" }
                if let average = report.averageMilliseconds { recent += ", \(MonitorText.milliseconds(average)) on average" }
                rows.append(("Last 5 minutes", recent))
                if !report.networkServers.isEmpty { rows.append(("Network’s servers", report.networkServers.joined(separator: ", "))) }
                if !report.plainServers.isEmpty { rows.append(("Asked unencrypted", report.plainServers.map(\.title).joined(separator: ", "))) }
            }
            return MonitorText.rows(rows)
        }
    }

    // MARK: - dns log

    /// `dns log`: the DNS proxy's latest lookups, as the DNS page lists them.
    public struct MonitorDNSLog: ToolCommand {
        public static let spec = CommandSpec(
            ["dns", "log"], topic: .dns, summary: "List the DNS proxy’s latest lookups: each name, its app and answer",
            discussion: "As the DNS page lists them, oldest first: when, the app, the name and the kind of record asked for, what came "
                + "back, who answered (and whether unencrypted) and how long it took. The latest 100 unless --limit says otherwise; the "
                + "filter keeps the last 2,000 or so.",
            options: [.value("since", "<time>", "Only lookups from this time on: 10m, 2h, today or a date"),
                      .value("app", "<app>", "Only this app’s lookups: its name, bundle identifier or path"),
                      .value("search", "<text>", "Only lookups whose name or app has this, or of this record type (AAAA)"),
                      .flag("blocked", "Only names a blocklist has, answered “no such domain”"),
                      .flag("errors", "Only lookups that failed, or that a server answered with an error"),
                      .flag("unencrypted", "Only lookups sent unencrypted"),
                      .value("limit", "<n>", "List at most this many, the latest", default: "100")],
            examples: [CommandExample("guarddog dns log", "The latest lookups"),
                       CommandExample("guarddog dns log --blocked", "The names answered “no such domain” for being on a blocklist"),
                       CommandExample("guarddog dns log --app Safari --since 10m", "Safari’s lookups of the last ten minutes"),
                       CommandExample("guarddog dns log --errors --json", "The lookups that went wrong, as JSON")],
            json: "a list of lookups, oldest first: {\"id\", \"date\", \"app\": {\"key\", \"name\", \"path\", \"bundleID\"}, \"name\", \"type\", "
                + "\"status\", \"statusTitle\", \"answer\", \"addresses\", \"blockedBy\", \"answeredBy\", \"server\", \"encrypted\", "
                + "\"milliseconds\", \"responseCode\"}.")

        var since: Date?
        var app: String?
        var search: String
        var show: DNSLogQuery.Show
        var limit: Int

        public init(_ input: CommandInput) throws {
            since = try input.moment("since")
            app = input.string("app")
            search = input.string("search") ?? ""
            show = try input.oneOf(["blocked", "errors", "unencrypted"]).flatMap(DNSLogQuery.Show.init(rawValue:)) ?? .all
            limit = try input.int("limit", in: 1...100_000) ?? CommandLineTool.recentLimit
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let query = DNSLogQuery(search: search, show: show, limit: app == nil ? limit : 100_000, after: since)
            var entries = try await filter.ask(.dnsLog(query)) { if case let .dnsLog(entries) = $0 { entries } else { nil } }
            if let app { entries = Array(entries.filter { $0.app.map { ToolLookup.app($0, matches: app) } ?? false }.prefix(limit)) }
            let oldestFirst = entries.sorted { $0.date < $1.date }
            var empty = "No lookups match."
            if app == nil, search.isEmpty, show == .all, since == nil {
                empty = (try? await filter.settings().dns.isOn) == false
                    ? "No lookups yet: GuardDog’s DNS proxy is off. “guarddog dns on” turns it on." : "No lookups yet."
            }
            let style = context.output.style, zone = context.timeZone
            context.output.show(oldestFirst.map(MonitorDNSLookupJSON.init), oldestFirst.isEmpty ? empty
                                : oldestFirst.map { Self.line($0, timeZone: zone, style: style) }.joined(separator: "\n"))
        }

        /// A lookup as `guarddog dns log` has always written it, with what went wrong in red.
        static func line(_ entry: DNSLogEntry, timeZone: TimeZone, style: TextStyle) -> String {
            let outcome = switch entry.outcome {
            case let .answered(addresses): addresses.isEmpty ? "no addresses" : addresses.joined(separator: ", ")
            case .noSuchName: "no such name"
            case let .blocked(listed): style.red("blocked (\(listed))")
            case let .failed(reason): style.red("failed: \(reason)")
            }
            var fields = [CommandLineTool.timestamp(entry.date, timeZone: timeZone), entry.app.map(CommandLineTool.appName) ?? "-", entry.name, entry.type,
                          outcome]
            if !entry.outcome.isBlocked {
                if !entry.answeredBy.isEmpty { fields.append(entry.answeredBy + (entry.encrypted ? "" : style.orange(" (unencrypted)"))) }
                if let time = entry.milliseconds { fields.append(CommandLineTool.milliseconds(time)) }
            }
            return fields.joined(separator: "  ")
        }
    }

    // MARK: - dns servers

    /// `dns servers`: the servers GuardDog uses, and the well-known ones it offers.
    public struct MonitorDNSServers: ToolCommand {
        public static let spec = CommandSpec(
            ["dns", "servers"], topic: .dns, summary: "List the DNS servers GuardDog uses and the well-known ones it offers",
            discussion: "First the servers the DNS proxy sends lookups to (at most two: GuardDog asks the first, and if it hasn’t "
                + "answered after 0.2 seconds, the second too). Then the well-known servers that come with GuardDog, each with who runs "
                + "it, the country whose laws it’s under, what it blocks and how it can be reached: “guarddog dns use <id>” chooses one.",
            examples: [CommandExample("guarddog dns servers", "The servers in use, and those GuardDog offers"),
                       CommandExample("guarddog dns servers --json", "The same as JSON")],
            json: "{\"servers\": [{\"position\", \"name\", \"title\", \"transport\", \"transportTitle\", \"encrypted\", \"address\", \"url\", "
                + "\"host\", \"addresses\", \"port\", \"catalogID\", \"pins\", \"signsInAs\"}], \"whenUnreachable\", \"catalog\": [{\"id\", "
                + "\"name\", \"operator\", \"jurisdiction\": {\"code\", \"name\"}, \"filtering\", \"filteringTitle\", \"description\", "
                + "\"transports\", \"doh\", \"dot\", \"doq\", \"addresses\", \"privacyPolicy\", \"inUse\"}]}; \"catalog\" is left out when the "
                + "catalog isn’t beside this guarddog.")

        public init(_ input: CommandInput) throws {}

        struct Entry: Encodable {
            struct Jurisdiction: Encodable {
                var code: String
                var name: String
            }

            var id: String
            var name: String
            var `operator`: String
            var jurisdiction: Jurisdiction
            var filtering: String
            var filteringTitle: String
            var description: String
            var transports: [String]
            var doh: URL?
            var dot: String?
            var doq: String?
            var addresses: [String]
            var privacyPolicy: URL?
            var inUse: Bool

            init(_ entry: DNSCatalogEntry, inUse: Bool) {
                id = entry.id
                name = entry.name
                `operator` = entry.operator
                jurisdiction = Jurisdiction(code: entry.jurisdiction.code, name: entry.jurisdiction.name)
                filtering = entry.filtering.rawValue
                filteringTitle = entry.filtering.title
                description = entry.description
                transports = entry.transports.map(\.rawValue)
                doh = entry.doh
                dot = entry.dot
                doq = entry.doq
                addresses = entry.addresses
                privacyPolicy = entry.privacyPolicy
                self.inUse = inUse
            }
        }

        struct List: Encodable {
            var servers: [MonitorDNSServerJSON]
            var whenUnreachable: String
            var catalog: [Entry]?
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let dns = try await filter.settings().dns
            let catalog = MonitorDNSCatalog.load(context.environment.resources)
            let used = Set(dns.servers.compactMap(\.catalogID))
            let list = List(servers: dns.servers.enumerated().map { MonitorDNSServerJSON($1, position: $0 + 1) }, whenUnreachable: dns.whenUnreachable.rawValue,
                            catalog: catalog?.map { Entry($0, inUse: used.contains($0.id)) })
            context.output.show(list, Self.text(dns, catalog: catalog, style: context.output.style))
        }

        static func text(_ dns: DNSSettings, catalog: [DNSCatalogEntry]?, style: TextStyle) -> String {
            var sections: [String] = []
            if dns.servers.isEmpty {
                sections.append(style.bold("Servers GuardDog uses") + "\nNone: lookups go to the network’s own DNS servers, unencrypted.")
            } else {
                var table = TextTable([.init("Choice"), .init("Server", limit: 32), .init("Run by", limit: 40), .init("Address", limit: 60)])
                table.rows = dns.servers.enumerated().map { index, server in
                    let entry = server.catalogID.flatMap { id in catalog?.first { $0.id == id } }
                    return [index == 0 ? "First" : "Second", server.title, entry.map { "\($0.operator) · \($0.jurisdiction.name)" } ?? "Your own",
                            MonitorDNSWords.address(server)]
                }
                let rendered = table.render(style: style) { row, column, cell in
                    column == 1 && !dns.servers[row].transport.isEncrypted ? style.orange(cell) : cell
                }
                sections.append(style.bold("Servers GuardDog uses") + "\n" + rendered + "\nIf they don’t answer: \(dns.whenUnreachable.title).")
            }
            guard let catalog else {
                sections.append(MonitorDNSCatalog.missing)
                return sections.joined(separator: "\n\n")
            }
            let used = Set(dns.servers.compactMap(\.catalogID))
            var table = TextTable([.init("ID"), .init("Run by", limit: 30), .init("Laws of", limit: 14), .init("Blocks"), .init("Ways")])
            table.rows = catalog.map { entry in
                [entry.id + (used.contains(entry.id) ? " (in use)" : ""), entry.operator, entry.jurisdiction.name,
                 MonitorDNSWords.filtering(entry.filtering), entry.transports.map(\.shortTitle).joined(separator: ", ")]
            }
            let rendered = table.render(style: style) { row, column, cell in
                column == 0 && used.contains(catalog[row].id) ? style.green(cell) : cell
            }
            sections.append(style.bold("Well-known servers") + " (“guarddog dns use <id>” chooses one)\n" + rendered)
            return sections.joined(separator: "\n\n")
        }
    }

    // MARK: - dns use

    /// `dns use`: the servers lookups go to.
    public struct MonitorDNSUse: ToolCommand {
        public static let spec = CommandSpec(
            ["dns", "use"], topic: .dns, summary: "Choose the DNS servers GuardDog sends lookups to, or the network’s",
            discussion: "Give one server, or two: GuardDog asks the first, and if it hasn’t answered after 0.2 seconds, the second too, "
                + "taking the first answer. A well-known server is named by its ID or name (“guarddog dns servers” lists them) and "
                + "reached the most private way it offers unless --protocol says otherwise. A server of your own is given by its address: "
                + "https://… for DNS over HTTPS, tls://name or quic://name for DNS over TLS or QUIC, or an IP address for unencrypted "
                + "DNS. system sends lookups to the network’s own DNS servers, unencrypted.\n\n"
                + "A server that signs in with a user name and password is set up in Settings ▸ DNS: a password doesn’t belong on a "
                + "command line. Replacing one asks first, as its password goes with it; --yes replaces it without asking.",
            arguments: [.variadic("server", "A well-known server’s ID or name, a server of your own by its address, or system")],
            options: [.value("protocol", "<protocol>", "How to reach a well-known server", choices: [
                .init("https", "DNS over HTTPS"), .init("tls", "DNS over TLS"), .init("quic", "DNS over QUIC"),
            ]),
                      .value("name", "<name>", "What to call a server of your own"),
                      .list("address", "<address>", "A server of your own’s IP addresses, which saves looking it up"),
                      .list("pin", "<pin>", "A key a server of your own must show: the SHA-256 of its public key, in base64")],
            examples: [CommandExample("guarddog dns use quad9", "Send lookups to Quad9, over HTTPS"),
                       CommandExample("guarddog dns use quad9 cloudflare --protocol tls", "Quad9 first and Cloudflare second, over TLS"),
                       CommandExample("guarddog dns use https://dns.example.net/dns-query --name Home", "A server of your own"),
                       CommandExample("guarddog dns use system", "Send lookups to the network’s own DNS servers")],
            changes: true,
            json: "{\"servers\": [server, as “guarddog dns servers --json” writes them], \"changed\"}.")

        var servers: [String]
        var transport: DNSTransport?
        var name: String?
        var addresses: [String]
        var pins: [String]

        public init(_ input: CommandInput) throws {
            servers = input.arguments
            transport = input.string("protocol").flatMap(DNSTransport.init(rawValue:))
            name = input.string("name")
            addresses = input.strings("address")
            pins = input.strings("pin")
            if servers.contains(where: { ["system", "network"].contains($0.lowercased()) }), servers.count > 1 {
                throw CommandLineError(.misuse, "system sends lookups to the network’s own DNS servers: give it alone.")
            }
            if servers.count > DNSSettings.maximumServers {
                throw CommandLineError(.misuse, "GuardDog uses at most two DNS servers: the first, and one it asks too when the first is slow.")
            }
        }

        struct Change: Encodable {
            var servers: [MonitorDNSServerJSON]
            var changed: Bool?
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            var settings = try await filter.settings()
            let current = settings.dns.servers
            var chosen: [DNSServer] = []
            if !(servers.count == 1 && ["system", "network"].contains(servers[0].lowercased())) {
                let catalog = MonitorDNSCatalog.load(context.environment.resources)
                let own = servers.filter { MonitorDNSChoice.isAddress($0) }
                if (name != nil || !addresses.isEmpty || !pins.isEmpty), own.count != 1 {
                    throw CommandLineError(.misuse, "--name, --address and --pin are for one server of your own, given by its address.")
                }
                for typed in servers {
                    let server = try MonitorDNSChoice.server(typed, current: current, catalog: catalog, transport: transport, name: name,
                                                             addresses: addresses, pins: pins, byPosition: false)
                    if let problem = server.problem { throw CommandLineError(.misuse, "\(typed) can’t be used: \(problem)") }
                    guard !chosen.contains(where: { MonitorDNSChoice.same($0, server) }) else {
                        throw CommandLineError(.misuse, "\(server.title) is given twice: give two different servers, or one.")
                    }
                    chosen.append(server)
                }
            }
            let words = MonitorDNSWords.servers(chosen)
            let change = Change(servers: chosen.enumerated().map { MonitorDNSServerJSON($1, position: $0 + 1) })
            guard chosen != current else {
                context.output.show(Change(servers: change.servers, changed: false), "GuardDog already sends DNS lookups to \(words).")
                return
            }
            if context.isDryRun {
                context.output.wouldChange("send DNS lookups to \(words)", change)
                return
            }
            let dropped = current.filter { server in server.hasPassword && !chosen.contains { MonitorDNSChoice.same($0, server) } }
            if !dropped.isEmpty {
                try context.confirm("Replace \(CommandLineTool.list(dropped.map(\.title)))? The password GuardDog keeps for "
                                    + (dropped.count == 1 ? "it" : "them") + " goes too.")
            }
            settings.dns.servers = chosen
            try await filter.perform(.setSettings(settings))
            let off = settings.dns.isOn ? "" : " GuardDog’s DNS proxy is off: “guarddog dns on” turns it on."
            context.output.show(Change(servers: change.servers, changed: true), "GuardDog now sends DNS lookups to \(words).\(off)")
        }
    }

    // MARK: - dns on, dns off

    /// `dns on`: the DNS proxy answers every app's lookups.
    public struct MonitorDNSOn: ToolCommand {
        public static let spec = CommandSpec(
            ["dns", "on"], topic: .dns, summary: "Turn GuardDog’s DNS proxy on, to answer every app’s lookups",
            discussion: "Settings ▸ DNS’s switch. macOS asks the first time the proxy is turned on, and only GuardDog’s app can ask it: "
                + "if macOS has the proxy turned off (in System Settings, or because another app’s DNS proxy took its place), this says "
                + "so, and GuardDog ▸ Settings ▸ DNS ▸ Turn On Again turns it back on.",
            examples: [CommandExample("guarddog dns on", "Turn the DNS proxy on")],
            changes: true,
            json: "{\"isOn\", \"isRunning\", \"state\", \"title\", \"changed\"}.")

        public init(_ input: CommandInput) throws {}

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            var settings = try await filter.settings()
            if settings.dns.isOn {
                let report = try await filter.monitorDNSStatus()
                guard report.isRunning else { throw MonitorDNSWords.turnedOffElsewhere(nowOn: false) }
                context.output.show(MonitorDNSSwitch(settings.dns, report: report, changed: false), "GuardDog’s DNS proxy is already on.")
                return
            }
            if context.isDryRun {
                context.output.wouldChange("turn GuardDog’s DNS proxy on", MonitorDNSSwitch(isOn: true))
                return
            }
            settings.dns.isOn = true
            try await filter.perform(.setSettings(settings))
            let report = try await filter.monitorDNSStatus()
            guard report.isRunning else { throw MonitorDNSWords.turnedOffElsewhere(nowOn: true) }
            context.output.show(MonitorDNSSwitch(settings.dns, report: report, changed: true),
                                "GuardDog’s DNS proxy is on: it answers every app’s DNS lookups, through \(MonitorDNSWords.servers(settings.dns.servers)).")
        }
    }

    /// `dns off`: lookups go to the network's own servers, as without GuardDog.
    public struct MonitorDNSOff: ToolCommand {
        public static let spec = CommandSpec(
            ["dns", "off"], topic: .dns, summary: "Turn GuardDog’s DNS proxy off: lookups go to the network’s servers",
            discussion: "Settings ▸ DNS’s switch. Apps’ lookups then go to the network’s own DNS servers, unencrypted, and names on a "
                + "blocklist are looked up (their connections are still denied).",
            examples: [CommandExample("guarddog dns off", "Turn the DNS proxy off")],
            changes: true,
            json: "{\"isOn\", \"isRunning\", \"state\", \"title\", \"changed\"}.")

        public init(_ input: CommandInput) throws {}

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            var settings = try await filter.settings()
            guard settings.dns.isOn else {
                context.output.show(MonitorDNSSwitch(isOn: false, changed: false), "GuardDog’s DNS proxy is already off.")
                return
            }
            if context.isDryRun {
                context.output.wouldChange("turn GuardDog’s DNS proxy off", MonitorDNSSwitch(isOn: false))
                return
            }
            settings.dns.isOn = false
            try await filter.perform(.setSettings(settings))
            context.output.show(MonitorDNSSwitch(isOn: false, changed: true),
                                "GuardDog’s DNS proxy is off: apps’ lookups go to the network’s own DNS servers, unencrypted.")
        }
    }

    // MARK: - dns test

    /// `dns test`: a lookup through a server, as Settings ▸ DNS's Test does it.
    public struct MonitorDNSTest: ToolCommand {
        public static let spec = CommandSpec(
            ["dns", "test"], topic: .dns, summary: "Test a DNS server: look a name up through it, as the proxy would",
            discussion: "GuardDog’s network filter looks the name up through the server, as it would for an app, and says what came "
                + "back and how long it took: example.com unless --name or --made-up say otherwise. A made-up name can’t be in any "
                + "cache, so the server has to look it all the way up (and should say it doesn’t exist). Without a server, each server "
                + "GuardDog uses is tested. A server GuardDog doesn’t use is tested only once an administrator says so, as a change is "
                + "(see guarddog security). It fails (exit status 1) when a server doesn’t answer as it should.",
            arguments: [.optional("server", "A server GuardDog uses (by its name, or 1 or 2), a well-known one’s ID, or one of your own by its address")],
            options: [.value("name", "<name>", "Look this name up"),
                      .flag("made-up", "Look up a name made up now, which no cache can answer"),
                      .value("protocol", "<protocol>", "How to reach a well-known server", choices: [
                          .init("https", "DNS over HTTPS"), .init("tls", "DNS over TLS"), .init("quic", "DNS over QUIC"),
                      ])],
            examples: [CommandExample("guarddog dns test", "Test each server GuardDog uses with example.com"),
                       CommandExample("guarddog dns test quad9 --made-up", "Test Quad9 with a name no cache can answer"),
                       CommandExample("guarddog dns test 2 --name www.pugglesoft.com", "Look a name up through the second server")],
            json: "a list of {\"server\": {\"name\", \"title\", \"transport\", \"address\"}, \"name\", \"succeeded\", \"milliseconds\", "
                + "\"addresses\", \"noSuchName\", \"message\", \"text\"}.")

        var server: String?
        var name: String?
        var madeUp: Bool
        var transport: DNSTransport?

        public init(_ input: CommandInput) throws {
            server = input.argument(0)
            madeUp = input.has("made-up")
            transport = input.string("protocol").flatMap(DNSTransport.init(rawValue:))
            if madeUp, input.has("name") { throw CommandLineError(.misuse, "Give --name or --made-up, not both.") }
            if let typed = input.string("name") {
                guard let ascii = DNSTestName.ascii(typed) else {
                    throw CommandLineError(.misuse, "“\(typed)” isn’t a name that can be looked up.")
                }
                name = ascii
            }
        }

        struct Result: Encodable {
            struct Server: Encodable {
                var name: String
                var title: String
                var transport: String
                var address: String
            }

            var server: Server
            var name: String
            var succeeded: Bool
            var milliseconds: Double?
            var addresses: [String]
            var noSuchName: Bool
            var message: String
            /// What Settings ▸ DNS says of it.
            var text: String
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let current = try await filter.settings().dns.servers
            let tested: [DNSServer]
            if let server {
                tested = [try MonitorDNSChoice.server(server, current: current, catalog: MonitorDNSCatalog.load(context.environment.resources),
                                                      transport: transport, byPosition: true)]
            } else {
                guard !current.isEmpty else {
                    throw CommandLineError(.failure, "No DNS servers are chosen: lookups go to the network’s own. Name one to test: "
                                           + "guarddog dns test quad9.")
                }
                tested = current
            }
            var results: [Result] = []
            for server in tested {
                let lookedUp = madeUp ? DNSTestName.random() : name ?? DNSTestName.wellKnown
                let request: FilterRequest = lookedUp == DNSTestName.wellKnown ? .testDNS(server) : .testDNSName(server, name: lookedUp)
                let result = try await filter.ask(request) { if case let .dnsTest(result) = $0 { result } else { nil } }
                results.append(Result(server: .init(name: server.name, title: server.title, transport: server.transport.rawValue,
                                                    address: MonitorDNSWords.address(server)),
                                      name: result.name, succeeded: result.succeeded, milliseconds: result.milliseconds, addresses: result.addresses,
                                      noSuchName: result.noSuchName, message: result.message, text: MonitorDNSWords.describe(result, madeUp: madeUp)))
            }
            let style = context.output.style
            context.output.show(results, results.map { result in
                "\(result.server.title): " + (result.succeeded ? style.green(result.text) : style.red(result.text))
            }.joined(separator: "\n"))
            let failed = results.filter { !$0.succeeded }
            if !failed.isEmpty {
                throw CommandLineError(.failure, failed.count == results.count && failed.count == 1
                                       ? "\(failed[0].server.title) didn’t answer as it should."
                                       : "\(CommandLineTool.count(failed.count, "server")) of \(results.count) didn’t answer as they should.")
            }
        }
    }

    // MARK: - dns exceptions

    /// `dns exceptions`: the domains whose lookups skip the chosen servers.
    public struct MonitorDNSExceptions: ToolCommand {
        public static let spec = CommandSpec(
            ["dns", "exceptions"], topic: .dns, summary: "List the domains whose lookups skip the chosen DNS servers",
            discussion: "Lookups for these domains, and the names under them, go unencrypted to the network’s own DNS servers, or to a "
                + "server of the exception’s own: a router’s or an office’s names, or a captive Wi-Fi page. An exception can apply in "
                + "one profile only.",
            examples: [CommandExample("guarddog dns exceptions", "The exceptions"),
                       CommandExample("guarddog dns exceptions --json", "The same as JSON")],
            json: "a list of {\"id\", \"domain\", \"server\", \"sendsTo\", \"profile\": {\"id\", \"name\"}}; \"server\" is left out for the "
                + "network’s servers, \"profile\" for every profile.")

        public init(_ input: CommandInput) throws {}

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let dns = try await filter.settings().dns
            let profiles = (try? await filter.library().profiles) ?? []
            let list = dns.exceptions.map { MonitorDNSExceptionJSON($0, profiles: profiles) }
            guard !list.isEmpty else {
                context.output.show(list, "No exceptions: every lookup goes to the servers GuardDog uses. “guarddog dns exceptions add <domain>” "
                                    + "adds one.")
                return
            }
            var table = TextTable([.init("ID"), .init("Domain", limit: 48), .init("Lookups go to"), .init("Applies in", limit: 32)])
            table.rows = list.map { [ToolLookup.shortID($0.id), $0.domain, $0.sendsTo, $0.profile?.name ?? "Every profile"] }
            context.output.show(list, table.render(style: context.output.style))
        }
    }

    /// `dns exceptions add`: a domain's lookups go to the network's servers, or a server of its own.
    public struct MonitorDNSExceptionsAdd: ToolCommand {
        public static let spec = CommandSpec(
            ["dns", "exceptions", "add"], topic: .dns, summary: "Send a domain’s lookups to the network’s DNS or a server of its own",
            discussion: "Lookups for the domain and every name under it go unencrypted to the network’s own DNS servers, or with "
                + "--server to that DNS server (on port 53), rather than the servers GuardDog uses. With --profile, only while that "
                + "profile is on. Adding one for a domain and profile that has one changes where its lookups go.",
            arguments: [.required("domain", "The domain: fritz.box, corp.example.com")],
            options: [.value("server", "<address>", "A DNS server of the exception’s own, by its IP address"),
                      .value("profile", "<profile>", "Only while this profile is on: its name or ID")],
            examples: [CommandExample("guarddog dns exceptions add fritz.box", "Leave the router’s names to the router"),
                       CommandExample("guarddog dns exceptions add corp.example.com --server 192.168.1.53", "An office’s names, to its server"),
                       CommandExample("guarddog dns exceptions add hotspot.example.net --profile \"Public Wi-Fi\"",
                                      "A café’s sign-in page, in one profile")],
            changes: true,
            json: "{\"exception\": {as “guarddog dns exceptions --json” writes them}, \"changed\"}.")

        var domain: String
        var server: String?
        var profile: String?

        public init(_ input: CommandInput) throws {
            domain = input.argument(0).map(MonitorDNSWords.domain) ?? ""
            server = input.string("server")?.trimmingCharacters(in: .whitespaces)
            profile = input.string("profile")
            let problem = DNSException(domain: domain, server: server).problem
            if let problem { throw CommandLineError(.misuse, problem) }
        }

        struct Change: Encodable {
            var exception: MonitorDNSExceptionJSON
            var changed: Bool?
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            var settings = try await filter.settings()
            let profiles = try await filter.library().profiles
            let profileID = try profile.map { try ToolLookup.find($0, in: profiles, kind: "profile", id: \.id, name: \.name).id }
            var exception = DNSException(domain: domain, server: server, profileID: profileID)
            let existing = settings.dns.exceptions.firstIndex { $0.normalizedDomain == exception.normalizedDomain && $0.profileID == profileID }
            if let existing { exception.id = settings.dns.exceptions[existing].id }
            let shown = MonitorDNSExceptionJSON(exception, profiles: profiles)
            let applies = profileID == nil ? "in every profile" : "while “\(shown.profile?.name ?? "")” is on"
            if let existing, settings.dns.exceptions[existing].server == exception.server {
                context.output.show(Change(exception: shown, changed: false),
                                    "There’s already an exception for \(shown.domain) \(applies): its lookups go to \(MonitorDNSWords.destination(exception)).")
                return
            }
            let sentence = existing == nil ? "add an exception for \(shown.domain) \(applies): its lookups go to \(MonitorDNSWords.destination(exception))"
                : "change the exception for \(shown.domain) \(applies): its lookups go to \(MonitorDNSWords.destination(exception))"
            if context.isDryRun {
                context.output.wouldChange(sentence, Change(exception: shown))
                return
            }
            if let existing { settings.dns.exceptions[existing] = exception } else { settings.dns.exceptions.append(exception) }
            try await filter.perform(.setSettings(settings))
            let done = existing == nil
                ? "Added an exception for \(shown.domain) \(applies): its lookups, and those of the names under it, go to "
                    + "\(MonitorDNSWords.destination(exception)), unencrypted."
                : "Changed the exception for \(shown.domain) \(applies): its lookups now go to \(MonitorDNSWords.destination(exception))."
            context.output.show(Change(exception: shown, changed: true), done)
        }
    }

    /// `dns exceptions remove`: deleting exceptions.
    public struct MonitorDNSExceptionsRemove: ToolCommand {
        public static let spec = CommandSpec(
            ["dns", "exceptions", "remove"], topic: .dns, summary: "Delete DNS exceptions: their lookups go to the chosen servers again",
            discussion: "Name each exception by its domain, or by its ID (or the start of it) when a domain has more than one.",
            arguments: [.variadic("exception", "An exception’s domain or ID")],
            examples: [CommandExample("guarddog dns exceptions remove fritz.box", "Send the router’s names to the chosen servers again")],
            asksFirst: true,
            json: "{\"deleted\": [exceptions, as “guarddog dns exceptions --json” writes them], \"changed\"}.",
            aliases: [["dns", "exceptions", "delete"]])

        var typed: [String]

        public init(_ input: CommandInput) throws {
            typed = input.arguments
        }

        struct Change: Encodable {
            var deleted: [MonitorDNSExceptionJSON]
            var changed: Bool?
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            var settings = try await filter.settings()
            let profiles = (try? await filter.library().profiles) ?? []
            var found: [DNSException] = []
            for text in typed {
                let domain = MonitorDNSWords.domain(text)
                // A domain can have an exception in every profile and others in one profile each: those are named by ID.
                let named = settings.dns.exceptions.filter { $0.normalizedDomain == domain }
                if named.count > 1 {
                    throw CommandLineError(.failure, "More than one DNS exception is for \(domain): name it by its ID "
                                           + "(\(CommandLineTool.list(named.map { ToolLookup.shortID($0.id) }))). “guarddog dns exceptions” lists them.")
                }
                let exception = try ToolLookup.find(domain.isEmpty ? text : domain, in: settings.dns.exceptions, kind: "DNS exception",
                                                    id: \.id, name: \.normalizedDomain)
                if !found.contains(exception) { found.append(exception) }
            }
            let shown = found.map { MonitorDNSExceptionJSON($0, profiles: profiles) }
            let what = found.count == 1 ? "the exception for \(shown[0].domain)" : CommandLineTool.count(found.count, "DNS exception")
            if context.isDryRun {
                context.output.wouldChange("delete \(what)", Change(deleted: shown))
                return
            }
            try context.confirm("Delete \(what)?")
            settings.dns.exceptions.removeAll { exception in found.contains { $0.id == exception.id } }
            try await filter.perform(.setSettings(settings))
            context.output.show(Change(deleted: shown, changed: true),
                                "Deleted \(what): \(found.count == 1 ? "its" : "their") lookups go to the servers GuardDog uses again.")
        }
    }

    // MARK: - dns blocking, fallback, encryption

    /// `dns blocking`: names on a blocklist answered "no such domain".
    public struct MonitorDNSBlocking: ToolCommand {
        public static let spec = CommandSpec(
            ["dns", "blocking"], topic: .dns, summary: "Show or switch answering names on a blocklist “no such domain”",
            discussion: "On, apps learn at once that a listed name doesn’t exist, rather than trying to connect and being denied. A rule "
                + "that allows an app to reach the name still decides first. Off, listed names are looked up as any other, and their "
                + "connections denied.",
            arguments: [.optional("switch", "On or off; none shows it", choices: [.init("on", "Answer listed names “no such domain”"),
                                                                                  .init("off", "Look listed names up as any other")])],
            examples: [CommandExample("guarddog dns blocking", "Whether listed names are answered “no such domain”"),
                       CommandExample("guarddog dns blocking on", "Answer them so")],
            changes: true,
            json: "{\"blocksListedNames\", \"changed\"}.")

        var wanted: Bool?

        public init(_ input: CommandInput) throws {
            wanted = input.argument(0).map { $0 == "on" }
        }

        struct State: Encodable {
            var blocksListedNames: Bool
            var changed: Bool?
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            var settings = try await filter.settings()
            let now = settings.dns.blocksListedNames
            guard let wanted else {
                context.output.show(State(blocksListedNames: now), MonitorDNSWords.blocking(now) + ".")
                return
            }
            guard wanted != now else {
                context.output.show(State(blocksListedNames: now, changed: false), "Blocking is already \(now ? "on" : "off").")
                return
            }
            if context.isDryRun {
                context.output.wouldChange(wanted ? "answer names on a blocklist “no such domain”" : "look names on a blocklist up as any other",
                                           State(blocksListedNames: wanted))
                return
            }
            settings.dns.blocksListedNames = wanted
            try await filter.perform(.setSettings(settings))
            context.output.show(State(blocksListedNames: wanted, changed: true), "Blocking is \(MonitorDNSWords.blocking(wanted).prefix(1).lowercased())"
                                + "\(MonitorDNSWords.blocking(wanted).dropFirst()).")
        }
    }

    /// `dns fallback`: what happens when the chosen servers don't answer.
    public struct MonitorDNSFallback: ToolCommand {
        public static let spec = CommandSpec(
            ["dns", "fallback"], topic: .dns, summary: "Show or choose what happens when the DNS servers don’t answer",
            discussion: "When no server GuardDog uses answers, it can ask the network’s own DNS servers, unencrypted (so a café’s "
                + "sign-in page still works), or not look the name up at all, so nothing is ever looked up unencrypted.",
            arguments: [.optional("choice", "What to do; none shows it", choices: [.init("network", DNSUnreachable.networkServers.title),
                                                                                   .init("fail", DNSUnreachable.fail.title)])],
            examples: [CommandExample("guarddog dns fallback", "What happens when the servers don’t answer"),
                       CommandExample("guarddog dns fallback fail", "Never look names up unencrypted")],
            changes: true,
            json: "{\"whenUnreachable\": \"networkServers\" or \"fail\", \"title\", \"changed\"}.")

        var wanted: DNSUnreachable?

        public init(_ input: CommandInput) throws {
            wanted = input.argument(0).map { $0 == "fail" ? .fail : .networkServers }
        }

        struct State: Encodable {
            var whenUnreachable: String
            var title: String
            var changed: Bool?

            init(_ choice: DNSUnreachable, changed: Bool? = nil) {
                whenUnreachable = choice.rawValue
                title = choice.title
                self.changed = changed
            }
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            var settings = try await filter.settings()
            let now = settings.dns.whenUnreachable
            guard let wanted else {
                context.output.show(State(now), "When the servers don’t answer: \(MonitorDNSWords.fallback(now)).")
                return
            }
            guard wanted != now else {
                context.output.show(State(now, changed: false), "That’s already so: when the servers don’t answer, \(MonitorDNSWords.fallback(now)).")
                return
            }
            if context.isDryRun {
                context.output.wouldChange("\(wanted == .fail ? "not look names up" : "ask the network’s own DNS servers") when the servers don’t "
                                           + "answer", State(wanted))
                return
            }
            settings.dns.whenUnreachable = wanted
            try await filter.perform(.setSettings(settings))
            context.output.show(State(wanted, changed: true), "When the servers don’t answer, \(MonitorDNSWords.fallback(wanted)).")
        }
    }

    /// `dns encryption`: whether lookups are encrypted while a profile is on.
    public struct MonitorDNSEncryption: ToolCommand {
        public static let spec = CommandSpec(
            ["dns", "encryption"], topic: .dns, summary: "Show or switch whether lookups are encrypted while a profile is on",
            discussion: "While a profile with encryption off is on, lookups go to the network’s own DNS servers, unencrypted, as if no "
                + "servers were chosen: for a network that wants its own asked, such as an office’s. Exceptions still apply.",
            usage: "[<profile> [on|off]]",
            arguments: [.optional("profile", "The profile: its name or ID; none lists them all"),
                        .optional("switch", "On or off; none shows it", choices: [.init("on", "Encrypt lookups while it’s on"),
                                                                                .init("off", "Send them to the network’s own DNS servers")])],
            examples: [CommandExample("guarddog dns encryption", "Whether lookups are encrypted in each profile"),
                       CommandExample("guarddog dns encryption Office off", "Send lookups to the office’s own servers while at work")],
            changes: true,
            json: "a list of {\"profile\": {\"id\", \"name\"}, \"encrypted\"}; changing one, {\"profile\", \"encrypted\", \"changed\"}.")

        var profile: String?
        var wanted: Bool?

        public init(_ input: CommandInput) throws {
            profile = input.argument(0)
            wanted = input.argument(1).map { $0 == "on" }
            if let profile, wanted == nil, ["on", "off"].contains(profile.lowercased()) {
                throw CommandLineError(.misuse, "Name the profile: guarddog dns encryption <profile> \(profile.lowercased()).")
            }
        }

        struct Row: Encodable {
            var profile: MonitorProfileJSON
            var encrypted: Bool
            var changed: Bool?
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            var settings = try await filter.settings()
            let profiles = try await filter.library().profiles
            let unencrypted = settings.dns.unencryptedProfiles
            let noServers = settings.dns.servers.isEmpty
            guard let profile else {
                let rows = profiles.map { Row(profile: MonitorProfileJSON($0), encrypted: !unencrypted.contains($0.id)) }
                guard !rows.isEmpty else {
                    context.output.show(rows, "No profiles yet: they’re made in GuardDog’s Profiles & Networks.")
                    return
                }
                var table = TextTable([.init("Profile", limit: 40), .init("Lookups")])
                table.rows = rows.map { [$0.profile.name, $0.encrypted ? "Encrypted" : "Unencrypted: to the network’s own DNS servers"] }
                let style = context.output.style
                var text = table.render(style: style) { row, column, cell in column == 1 && !rows[row].encrypted ? style.orange(cell) : cell }
                if noServers { text += "\n\nNo DNS servers are chosen, so lookups go to the network’s own, unencrypted, in every profile." }
                context.output.show(rows, text)
                return
            }
            let found = try ToolLookup.find(profile, in: profiles, kind: "profile", id: \.id, name: \.name)
            let encrypted = !unencrypted.contains(found.id)
            guard let wanted else {
                context.output.show(Row(profile: MonitorProfileJSON(found), encrypted: encrypted),
                                    encrypted ? "Lookups are encrypted while “\(found.name)” is on."
                                        : "While “\(found.name)” is on, lookups go to the network’s own DNS servers, unencrypted.")
                return
            }
            if noServers {
                throw CommandLineError(.failure, "No DNS servers are chosen, so lookups aren’t encrypted in any profile: choose one first "
                                       + "(guarddog dns use quad9).")
            }
            guard wanted != encrypted else {
                context.output.show(Row(profile: MonitorProfileJSON(found), encrypted: encrypted, changed: false),
                                    "Lookups are already \(encrypted ? "encrypted" : "unencrypted") while “\(found.name)” is on.")
                return
            }
            if context.isDryRun {
                context.output.wouldChange("\(wanted ? "encrypt lookups" : "send lookups to the network’s own DNS servers, unencrypted,") while "
                                           + "“\(found.name)” is on", Row(profile: MonitorProfileJSON(found), encrypted: wanted))
                return
            }
            settings.dns.unencryptedProfiles.removeAll { $0 == found.id }
            if !wanted { settings.dns.unencryptedProfiles.append(found.id) }
            try await filter.perform(.setSettings(settings))
            context.output.show(Row(profile: MonitorProfileJSON(found), encrypted: wanted, changed: true),
                                wanted ? "Lookups are encrypted while “\(found.name)” is on."
                                    : "While “\(found.name)” is on, lookups now go to the network’s own DNS servers, unencrypted.")
        }
    }
}

// MARK: - Words

/// How GuardDog's windows say what the DNS proxy does.
enum MonitorDNSWords {
    /// The proxy's light in its colour: "Active", "Degraded", "Failing".
    static func state(_ state: DNSState, style: TextStyle) -> String {
        switch state {
        case .active: style.green(state.title)
        case .degraded: style.orange(state.title)
        case .failing: style.red(state.title)
        case .idle, .off: state.title
        }
    }

    /// A server's light in its colour: "Answering", "Failing", "Set aside", "Not asked yet".
    static func serverStatus(_ status: DNSServerStatus, style: TextStyle) -> String {
        switch status {
        case .answering: style.green(status.title)
        case .failing: style.red(status.title)
        case .setAside: style.orange(status.title)
        case .unused: status.title
        }
    }

    /// How a server GuardDog uses has done, from the proxy's report: by its place, else by its title.
    static func health(of server: DNSServer, at index: Int, in report: DNSStatusReport) -> DNSServerHealth? {
        if report.servers.indices.contains(index), report.servers[index].server.title == server.title { return report.servers[index].health }
        return report.servers.first { $0.server.title == server.title }?.health
    }

    /// Where a server is, as Settings ▸ DNS shows it: its URL, or its name or address and port.
    static func address(_ server: DNSServer) -> String {
        if let url = server.url { return url.absoluteString }
        if let host = server.host { return "\(host), port \(server.effectivePort)" }
        return server.addresses.first.map { "\($0), port \(server.effectivePort)" } ?? ""
    }

    /// "Quad9 · HTTPS, then Cloudflare · TLS"; "the network’s own DNS servers" for none.
    static func servers(_ servers: [DNSServer]) -> String {
        servers.isEmpty ? "the network’s own DNS servers" : servers.map(\.title).joined(separator: ", then ")
    }

    /// "On: names on a blocklist are answered “no such domain”".
    static func blocking(_ on: Bool) -> String {
        on ? "On: names on a blocklist are answered “no such domain”" : "Off: names on a blocklist are looked up, and their connections denied"
    }

    /// "the network’s own DNS servers are asked, unencrypted".
    static func fallback(_ choice: DNSUnreachable) -> String {
        switch choice {
        case .networkServers: "the network’s own DNS servers are asked, unencrypted"
        case .fail: "names aren’t looked up, so nothing goes unencrypted"
        }
    }

    /// "Blocks malware", as a short word for a table: "Malware", "Nothing".
    static func filtering(_ filtering: DNSCatalogEntry.Filtering) -> String {
        switch filtering {
        case .none: "Nothing"
        case .malware: "Malware"
        case .malwareAdult: "Malware, adult"
        case .adsTrackers: "Ads, trackers"
        }
    }

    /// Where an exception's lookups go: "the network’s own DNS servers" or "192.168.1.53".
    static func destination(_ exception: DNSException) -> String {
        exception.hasServer ? exception.server?.trimmingCharacters(in: .whitespaces) ?? "" : "the network’s own DNS servers"
    }

    /// A domain as typed, as Settings ▸ DNS reads it: trimmed of spaces and dots, in lower case.
    static func domain(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "."))).lowercased()
    }

    /// What a test found, in a sentence, as Settings ▸ DNS says it.
    static func describe(_ result: DNSTestResult, madeUp: Bool) -> String {
        let took = "Answered in \(MonitorText.milliseconds(result.milliseconds))"
        guard result.succeeded else { return result.message }
        if result.noSuchName {
            return madeUp ? "\(took): \(result.name) doesn’t exist, as expected of a made-up name. No cache could have answered it, so the "
                + "server looked it up." : "\(took): the server says \(result.name) doesn’t exist."
        }
        if result.addresses.isEmpty { return "\(took): \(result.message)" }
        return "\(took): \(result.name) is \(result.addresses.joined(separator: ", "))."
    }

    /// The DNS proxy is on in GuardDog's settings but macOS hasn't started it: only GuardDog's app can turn it on with macOS.
    static func turnedOffElsewhere(nowOn: Bool) -> CommandLineError {
        CommandLineError(.failure, "GuardDog’s settings \(nowOn ? "now have" : "have") the DNS proxy on, but macOS has it turned off: open "
                         + "GuardDog ▸ Settings ▸ DNS and click Turn On Again (macOS asks the first time).")
    }
}

/// The DNS servers that come with GuardDog, from the catalog in its Resources folder.
enum MonitorDNSCatalog {
    static func load(_ resources: URL?) -> [DNSCatalogEntry]? {
        guard let resources else { return nil }
        return try? DNSCatalog.load(from: resources.appendingPathComponent("dns-catalog.json"))
    }

    static let missing = "The list of well-known DNS servers isn’t beside this guarddog: run the guarddog inside GuardDog.app "
        + "(GuardDog.app/Contents/Helpers/guarddog)."
}

/// Finding the DNS server a person typed.
enum MonitorDNSChoice {
    /// Whether the text is a server's address rather than a name: https://…, tls://…, quic://… or an IP address.
    static func isAddress(_ text: String) -> Bool {
        let lowered = text.lowercased()
        return ["https://", "tls://", "quic://"].contains { lowered.hasPrefix($0) } || plain(text) != nil
    }

    /// Whether two servers are the same server, reached the same way.
    static func same(_ a: DNSServer, _ b: DNSServer) -> Bool {
        a.transport == b.transport && a.url == b.url && a.host?.lowercased() == b.host?.lowercased()
            && (a.transport != .plain || a.addresses == b.addresses) && a.effectivePort == b.effectivePort
    }

    /// The server a person typed: one GuardDog uses (by its name, its title, or with `byPosition`, 1 or 2), a well-known one
    /// (by its ID or name), or one of their own by its address.
    static func server(_ typed: String, current: [DNSServer], catalog: [DNSCatalogEntry]?, transport: DNSTransport?, name: String? = nil,
                       addresses: [String] = [], pins: [String] = [], byPosition: Bool) throws -> DNSServer {
        let text = typed.trimmingCharacters(in: .whitespaces)
        if isAddress(text) {
            let made = try own(text, name: name, addresses: addresses, pins: pins)
            // One GuardDog already uses keeps what it has (a password the filter keeps, say), unless something new is given.
            if name == nil, addresses.isEmpty, pins.isEmpty, let used = current.first(where: { same($0, made) }) { return used }
            return made
        }
        if byPosition, let position = Int(text) {
            guard current.indices.contains(position - 1) else {
                throw CommandLineError(.failure, current.isEmpty ? "No DNS servers are chosen, so there’s no server \(position)."
                                       : "GuardDog uses \(CommandLineTool.count(current.count, "DNS server")): give 1\(current.count > 1 ? " or 2" : "").")
            }
            return current[position - 1]
        }
        func matches(_ candidate: String?) -> Bool {
            candidate?.compare(text, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
        if let used = current.first(where: { (matches($0.name) || matches($0.title) || matches($0.catalogID)) && (transport == nil || $0.transport == transport) }) {
            return used
        }
        guard let catalog else { throw CommandLineError(.failure, MonitorDNSCatalog.missing) }
        guard let entry = catalog.first(where: { matches($0.id) }) ?? catalog.first(where: { matches($0.name) }) else {
            throw CommandLineError(.failure, "There’s no well-known DNS server “\(text)”. Run “guarddog dns servers” to see them, or give a "
                                   + "server of your own by its address (https://…, tls://…, quic://… or an IP address).")
        }
        let way = transport ?? entry.transports.first ?? .https
        guard let server = entry.server(way) else {
            throw CommandLineError(.failure, "\(entry.name) can’t be reached with \(way.title): it offers "
                                   + "\(CommandLineTool.list(entry.transports.map(\.title))).")
        }
        return server
    }

    /// A server of one's own, from its address.
    static func own(_ text: String, name: String?, addresses: [String], pins: [String]) throws -> DNSServer {
        let pins = pins.map { DNSPins.normalized($0) ?? $0 }
        let lowered = text.lowercased()
        if lowered.hasPrefix("https://") {
            let url = URL(string: text)
            return DNSServer(name: name ?? url?.host ?? text, transport: .https, url: url, addresses: addresses, pins: pins)
        }
        for (prefix, transport) in [("tls://", DNSTransport.tls), ("quic://", .quic)] where lowered.hasPrefix(prefix) {
            var host = String(text.dropFirst(prefix.count))
            if host.hasSuffix("/") { host.removeLast() }
            var port: UInt16?
            if let colon = host.lastIndex(of: ":"), let number = UInt16(host[host.index(after: colon)...]) {
                port = number
                host = String(host[..<colon])
            }
            return DNSServer(name: name ?? host, transport: transport, host: host, addresses: addresses, port: port, pins: pins)
        }
        guard let (address, port) = plain(text) else { throw CommandLineError(.misuse, "“\(text)” isn’t a DNS server’s address.") }
        return DNSServer(name: name ?? address, transport: .plain, addresses: [address] + addresses.filter { $0 != address }, port: port, pins: pins)
    }

    /// An IP address, with a port perhaps ("192.0.2.53:5353", "[2001:db8::53]:53").
    static func plain(_ text: String) -> (String, UInt16?)? {
        if IPAddress(text) != nil { return (text, nil) }
        var rest = Substring(text)
        if rest.hasPrefix("[") {
            guard let close = rest.firstIndex(of: "]") else { return nil }
            let address = String(rest[rest.index(after: rest.startIndex)..<close])
            rest = rest[rest.index(after: close)...]
            guard IPAddress(address) != nil, rest.hasPrefix(":"), let port = UInt16(rest.dropFirst()) else { return nil }
            return (address, port)
        }
        guard let colon = rest.lastIndex(of: ":"), rest.firstIndex(of: ":") == colon else { return nil }
        let address = String(rest[..<colon])
        guard IPAddress(address) != nil, let port = UInt16(rest[rest.index(after: colon)...]) else { return nil }
        return (address, port)
    }
}

// MARK: - JSON

/// A DNS server, as --json writes it. Its password never is.
struct MonitorDNSServerJSON: Encodable {
    var position: Int?
    var name: String
    var title: String
    var transport: String
    var transportTitle: String
    var encrypted: Bool
    var address: String
    var url: URL?
    var host: String?
    var addresses: [String]
    var port: UInt16
    var catalogID: String?
    /// How many keys it's pinned to.
    var pins: Int
    var signsInAs: String?

    init(_ server: DNSServer, position: Int? = nil) {
        self.position = position
        name = server.name
        title = server.title
        transport = server.transport.rawValue
        transportTitle = server.transport.title
        encrypted = server.transport.isEncrypted
        address = MonitorDNSWords.address(server)
        url = server.url
        host = server.host
        addresses = server.addresses
        port = server.effectivePort
        catalogID = server.catalogID
        pins = server.pins.count
        signsInAs = server.signsIn ? server.username : nil
    }
}

/// A profile, as --json writes it.
struct MonitorProfileJSON: Encodable {
    var id: UUID
    var name: String

    init(_ profile: Profile) {
        id = profile.id
        name = profile.name
    }

    init(id: UUID, name: String) {
        self.id = id
        self.name = name
    }
}

/// A DNS exception, as --json writes it.
struct MonitorDNSExceptionJSON: Encodable {
    var id: UUID
    var domain: String
    /// The DNS server of its own; nil for the network's.
    var server: String?
    /// "Network’s DNS" or the server's address, as Settings ▸ DNS says it.
    var sendsTo: String
    /// The profile it applies in; nil for every profile.
    var profile: MonitorProfileJSON?

    init(_ exception: DNSException, profiles: [Profile]) {
        id = exception.id
        domain = exception.normalizedDomain
        server = exception.hasServer ? exception.server?.trimmingCharacters(in: .whitespaces) : nil
        sendsTo = server ?? "Network’s DNS"
        profile = exception.profileID.map { id in MonitorProfileJSON(id: id, name: profiles.first { $0.id == id }?.name ?? "A deleted profile") }
    }
}

/// A lookup the DNS proxy handled, as --json writes it.
struct MonitorDNSLookupJSON: Encodable {
    var id: UUID
    var date: Date
    var app: MonitorAppJSON?
    var name: String
    var type: String
    /// "answered", "noSuchName", "blocked", "serverError" or "failed".
    var status: String
    var statusTitle: String
    /// What came back, as the DNS page says it.
    var answer: String
    var addresses: [String]
    /// The blocklist entry that has the name.
    var blockedBy: String?
    var answeredBy: String
    var server: String?
    var encrypted: Bool
    var milliseconds: Double?
    var responseCode: UInt8?

    init(_ entry: DNSLogEntry) {
        id = entry.id
        date = entry.date
        app = entry.app.map { MonitorAppJSON($0) }
        name = entry.name
        type = entry.type
        status = entry.status.rawValue
        statusTitle = entry.status.title
        answer = entry.message
        if case let .answered(found) = entry.outcome { addresses = found } else { addresses = [] }
        if case let .blocked(listed) = entry.outcome { blockedBy = listed }
        answeredBy = entry.answeredBy
        server = entry.server
        encrypted = entry.encrypted
        milliseconds = entry.milliseconds
        responseCode = entry.responseCode
    }
}

/// The DNS proxy's switch, as `dns on` and `dns off` write it with --json.
struct MonitorDNSSwitch: Encodable {
    var isOn: Bool
    var isRunning: Bool?
    var state: String?
    var title: String?
    var changed: Bool?

    init(isOn: Bool, changed: Bool? = nil) {
        self.isOn = isOn
        self.changed = changed
    }

    init(_ dns: DNSSettings, report: DNSStatusReport, changed: Bool?) {
        isOn = dns.isOn
        isRunning = report.isRunning
        let state: DNSState = dns.isOn ? report.state : .off
        self.state = state.rawValue
        title = state.title
        self.changed = changed
    }
}
