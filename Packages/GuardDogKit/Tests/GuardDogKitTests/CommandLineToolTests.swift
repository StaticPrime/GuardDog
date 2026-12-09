import Foundation
import Testing
@testable import GuardDogKit

/// What `guarddog` makes of its arguments.
struct CommandLineToolParsingTests {
    static let utc = TimeZone(identifier: "UTC")!
    static let berlin = TimeZone(identifier: "Europe/Berlin")!
    static let now = Date(timeIntervalSince1970: 1_765_000_000)

    static func parse(_ line: String) throws -> GuardDogCommand {
        try CommandLineTool.parse(line.split(separator: " ").map(String.init), now: now, timeZone: utc)
    }

    /// The error parsing `arguments` throws, or nil when it doesn't.
    static func error(_ arguments: [String]) -> CommandLineError? {
        do {
            _ = try CommandLineTool.parse(arguments, now: now, timeZone: utc)
            return nil
        } catch {
            return error as? CommandLineError
        }
    }

    static func error(_ line: String) -> CommandLineError? { error(line.split(separator: " ").map(String.init)) }

    @Test("help, in every way it's asked for, and the version")
    func helpAndVersion() throws {
        for line in ["help", "--help", "-h", "mode --help", "rules import -h", "help status"] {
            #expect(try Self.parse(line) == .help, "\(line)")
        }
        #expect(try Self.parse("--version") == .version)
        #expect(try Self.parse("version") == .version)
        #expect(Self.error("--version now")?.kind == .misuse)
    }

    @Test("no command, or one that isn't, is misuse: exit status 2")
    func misuse() throws {
        let none = try #require(Self.error([]))
        #expect(none.kind == .misuse)
        #expect(none.showsUsage)
        #expect(none.exitCode == 2)
        let unknown = try #require(Self.error("frobnicate"))
        #expect(unknown.kind == .misuse)
        #expect(unknown.message.contains("“frobnicate” isn’t a guarddog command"))
        #expect(unknown.exitCode == 2)
        #expect(Self.error("status now")?.message == "“status” doesn’t take “now”.")
    }

    @Test("status and mode")
    func statusAndMode() throws {
        #expect(try Self.parse("status") == .status)
        #expect(try Self.parse("mode") == .mode(nil))
        #expect(try Self.parse("mode ask") == .mode(.ask))
        #expect(try Self.parse("mode allow") == .mode(.allowSilently))
        #expect(try Self.parse("mode DENY") == .mode(.denySilently))
        #expect(Self.error("mode silent")?.message == "The mode is ask, allow or deny, not “silent”.")
        #expect(Self.error("mode ask deny")?.kind == .misuse)
    }

    @Test("filter on, off and off for a while")
    func filterSwitch() throws {
        #expect(try Self.parse("filter") == .filter(nil))
        #expect(try Self.parse("filter on") == .filter(.on))
        #expect(try Self.parse("filter off") == .filter(.off))
        #expect(try Self.parse("filter off-for 30") == .filter(.offFor(minutes: 30)))
        #expect(try Self.parse("filter off-for 10080") == .filter(.offFor(minutes: 10_080)))
        for bad in ["filter off-for", "filter off-for 0", "filter off-for -5", "filter off-for soon", "filter off-for 10081",
                    "filter off-for 5 extra", "filter maybe", "filter on now"] {
            #expect(Self.error(bad)?.kind == .misuse, "\(bad)")
        }
        let change = CommandLineTool.filterSwitch(.offFor(minutes: 15), now: Self.now)
        #expect(change == .offUntil(Self.now.addingTimeInterval(900)))
        #expect(CommandLineTool.filterSwitch(.on) == .on)
        #expect(CommandLineTool.filterSwitch(.off) == .off)
    }

    @Test("profiles: shown, listed, turned on by name, all turned off")
    func profile() throws {
        #expect(try Self.parse("profile") == .profile(.show))
        #expect(try Self.parse("profile list") == .profile(.list))
        #expect(try Self.parse("profile none") == .profile(.allOff))
        #expect(try Self.parse("profile Home") == .profile(.activate("Home")))
        #expect(try Self.parse("profile At the Office") == .profile(.activate("At the Office")))
        #expect(try CommandLineTool.parse(["profile", "At the Office"]) == .profile(.activate("At the Office")))
        #expect(Self.error(["profile", "  "])?.kind == .misuse)
    }

    @Test("rules: listed, exported to a file or the output, imported from a file")
    func rules() throws {
        #expect(try Self.parse("rules") == .rules(.list))
        #expect(try Self.parse("rules list") == .rules(.list))
        #expect(try Self.parse("rules export") == .rules(.export(nil)))
        #expect(try Self.parse("rules export -") == .rules(.export(nil)))
        #expect(try Self.parse("rules export mine.guarddogrules") == .rules(.export("mine.guarddogrules")))
        #expect(try Self.parse("rules import shared.lsrules") == .rules(.import("shared.lsrules")))
        #expect(Self.error("rules import")?.message == "Name the rule file: guarddog rules import <file>.")
        #expect(Self.error("rules export a b")?.kind == .misuse)
        #expect(Self.error("rules list all")?.kind == .misuse)
        #expect(Self.error("rules delete")?.kind == .misuse)
    }

    @Test("rules update-app-groups: both groups there are, or the kinds named, in either spelling")
    func updateAppGroups() throws {
        #expect(try Self.parse("rules update-app-groups") == .rules(.updateAppGroups([])))
        #expect(try Self.parse("rules update-app-groups --apple-apps") == .rules(.updateAppGroups([.apple])))
        #expect(try Self.parse("rules update-app-groups -t") == .rules(.updateAppGroups([.thirdParty])))
        #expect(try Self.parse("rules update-app-groups -t --apple-apps") == .rules(.updateAppGroups([.thirdParty, .apple])))
        #expect(try Self.parse("rules update-app-groups -a --apple-apps") == .rules(.updateAppGroups([.apple])))
        let unknown = try #require(Self.error("rules update-app-groups --all"))
        #expect(unknown.kind == .misuse)
        #expect(unknown.message == "“rules update-app-groups” takes --apple-apps (-a) and --third-party-apps (-t), not “--all”.")
        #expect(Self.error("rules update")?.message.contains("rules update-app-groups") == true)
    }

    @Test("log, and log --follow")
    func log() throws {
        #expect(try Self.parse("log") == .log(follow: false))
        #expect(try Self.parse("log --follow") == .log(follow: true))
        #expect(try Self.parse("log -f") == .log(follow: true))
        #expect(Self.error("log --tail")?.kind == .misuse)
    }

    @Test("traffic needs --csv, and covers the last day unless dates are given")
    func traffic() throws {
        #expect(Self.error("traffic")?.message == "guarddog traffic writes CSV: add --csv.")
        #expect(try Self.parse("traffic --csv") == .traffic(DateInterval(start: Self.now.addingTimeInterval(-86_400), end: Self.now)))
        let from = try #require(CommandLineTool.parseDate("2025-12-01T00:00:00Z"))
        let to = try #require(CommandLineTool.parseDate("2025-12-02T12:00:00Z"))
        #expect(try Self.parse("traffic --csv --from 2025-12-01 --to 2025-12-02T12:00:00Z") == .traffic(DateInterval(start: from, end: to)))
        #expect(try Self.parse("traffic --from 2025-12-01 --csv") == .traffic(DateInterval(start: from, end: Self.now)))
        // Only an end: the day before it.
        #expect(try Self.parse("traffic --csv --to 2025-12-02T12:00:00Z") == .traffic(DateInterval(start: to.addingTimeInterval(-86_400), end: to)))
        #expect(Self.error("traffic --csv --from")?.kind == .misuse)
        #expect(Self.error("traffic --csv --from yesterday")?.message.contains("“yesterday” isn’t a date") == true)
        #expect(Self.error("traffic --csv --from 2025-12-02 --to 2025-12-01")?.message == "The start (--from) has to be before the end (--to).")
        #expect(Self.error("traffic --csv --json")?.kind == .misuse)
    }

    @Test("dates in ISO 8601, with a time zone or in the Mac's")
    func dates() throws {
        let midnightUTC = Date(timeIntervalSince1970: 1_764_547_200) // 2025-12-01T00:00:00Z
        #expect(CommandLineTool.parseDate("2025-12-01T00:00:00Z") == midnightUTC)
        #expect(CommandLineTool.parseDate("2025-12-01T01:00:00+01:00") == midnightUTC)
        #expect(CommandLineTool.parseDate("2025-12-01T00:00:00.500Z") == midnightUTC.addingTimeInterval(0.5))
        #expect(CommandLineTool.parseDate("2025-12-01", timeZone: Self.utc) == midnightUTC)
        // Without a zone, the date is the Mac's: midnight in Berlin is 23:00 the day before in UTC.
        #expect(CommandLineTool.parseDate("2025-12-01", timeZone: Self.berlin) == midnightUTC.addingTimeInterval(-3_600))
        #expect(CommandLineTool.parseDate("2025-12-01T09:30", timeZone: Self.utc) == midnightUTC.addingTimeInterval(9.5 * 3_600))
        #expect(CommandLineTool.parseDate("2025-12-01 09:30:15", timeZone: Self.utc) == midnightUTC.addingTimeInterval(9.5 * 3_600 + 15))
        for bad in ["", "2025-13-01", "2025-12-32", "12/01/2025", "tomorrow", "2025-12-01T25:00"] {
            #expect(CommandLineTool.parseDate(bad, timeZone: Self.utc) == nil, "\(bad)")
        }
    }

    @Test("backup, restore and dns")
    func backupRestoreDNS() throws {
        #expect(try Self.parse("backup rules.guarddogbackup") == .backup("rules.guarddogbackup"))
        #expect(try Self.parse("restore rules.guarddogbackup") == .restore("rules.guarddogbackup"))
        #expect(Self.error("backup")?.message == "Name the file: guarddog backup <file>.")
        #expect(Self.error("restore")?.kind == .misuse)
        #expect(Self.error("restore a b")?.kind == .misuse)
        #expect(try Self.parse("dns") == .dns(log: false))
        #expect(try Self.parse("dns status") == .dns(log: false))
        #expect(try Self.parse("dns log") == .dns(log: true))
        #expect(Self.error("dns flush")?.kind == .misuse)
        #expect(Self.error("dns log all")?.kind == .misuse)
    }

    @Test("the usage names every command")
    func usage() {
        for command in ["status", "mode [ask|allow|deny]", "filter [on|off|off-for <minutes>]", "profile [list|<name>|none]", "rules list",
                        "rules export [<file>|-]", "rules import <file>", "log [--follow]", "traffic --csv", "backup <file>", "restore <file>",
                        "dns [log]", "help", "--version",
                        "rules update-app-groups [--apple-apps|-a] [--third-party-apps|-t]", "groups [list]",
                        "groups enable|disable <name>", "blocklists [list]", "blocklists enable|disable <name>",
                        "blocklists update [<name>…]", "settings get <key>…", "settings set <key> <value>",
                        "settings reset <key>…", "alerts", "answer <number> allow|deny", "--for 1m|5m|1h|24h",
                        "traffic --follow", "capture <app> [--via <process>] [--for <time>] [--all-users] <file.pcap>",
                        "syslog [--last <time>] [--stream]"] {
            #expect(CommandLineTool.usage.contains(command), "\(command)")
        }
        #expect(!CommandLineTool.usage.split(separator: "\n").contains { $0.count > 120 })
    }

    @Test("exit statuses: 1 for a failure, 2 for something not allowed or given wrongly")
    func exitCodes() {
        #expect(CommandLineError(.failure, "").exitCode == 1)
        #expect(CommandLineError(.notAllowed, "").exitCode == 2)
        #expect(CommandLineError(.misuse, "").exitCode == 2)
        #expect(CommandLineError.commandLineOff.message == "The guarddog command is turned off. Turn it on in GuardDog ▸ Settings ▸ Security.")
        #expect(CommandLineError.commandLineOff.exitCode == 2)
    }
}

/// What `guarddog` does with what it's asked, before anything is sent.
struct CommandLineToolChangeTests {
    static let now = Date(timeIntervalSince1970: 1_765_000_000)

    @Test("setting the mode marks it chosen and changes nothing else")
    func mode() {
        let before = FilterSettings(mode: .ask, hasChosenMode: false, historyRetention: .week)
        let after = CommandLineTool.settings(before, withMode: .denySilently)
        #expect(after.mode == .denySilently)
        #expect(after.hasChosenMode)
        #expect(after.historyRetention == .week)
        #expect(AdminLock.changes(from: before, to: after) == [.switching])
    }

    @Test("a profile is found by its name, exactly or apart from capitals")
    func profileByName() throws {
        let home = Profile(name: "Home")
        let office = Profile(name: "Office")
        let library = RuleLibrary(profiles: [home, office])
        #expect(try CommandLineTool.profile(named: "Home", in: library) == home)
        #expect(try CommandLineTool.profile(named: "office", in: library) == office)
        #expect(throws: CommandLineError(.failure, "There’s no profile named “Café”. The profiles are “Home” and “Office”.")) {
            try CommandLineTool.profile(named: "Café", in: library)
        }
        #expect(throws: CommandLineError(.failure, "There’s no profile named “Home”: there are no profiles.")) {
            try CommandLineTool.profile(named: "Home", in: RuleLibrary())
        }
        let twins = RuleLibrary(profiles: [Profile(name: "Lab"), Profile(name: "LAB")])
        #expect(try CommandLineTool.profile(named: "LAB", in: twins).name == "LAB")
        #expect(throws: CommandLineError.self) { try CommandLineTool.profile(named: "lab", in: twins) }
    }

    @Test("export leaves out the rules that come with GuardDog and those of subscribed groups")
    func exportable() {
        let remote = RuleGroup(name: "Shared", kind: .remote)
        let local = RuleGroup(name: "Mine")
        let own = Rule(process: .any, remote: .hosts(["example.com"]), action: .deny)
        let filed = Rule(process: .any, remote: .hosts(["example.net"]), action: .deny, groupID: local.id)
        let factory = Rule(process: .macOS, action: .allow, origin: .factory)
        let subscribed = Rule(process: .any, remote: .hosts(["ads.example"]), action: .deny, origin: .subscription, groupID: remote.id)
        let library = RuleLibrary(groups: [remote, local])
        #expect(CommandLineTool.exportableRules([own, filed, factory, subscribed], library: library) == [own, filed])
    }

    @Test("import puts a file's rules in a new group named after the file, with deny rules for what it lists")
    func importChanges() throws {
        let json = """
            {"name": "Blocked Trackers", "description": "Trackers to keep out",
             "rules": [{"process": "/Applications/Safari.app/Contents/MacOS/Safari", "remote-hosts": ["example.com"], "action": "allow"},
                       {"process": "/Applications/Safari.app/Contents/MacOS/Safari", "remote-hosts": "example.com", "action": "allow"},
                       {"process": "any", "action": "maybe"}],
             "denied-remote-domains": ["tracker.example"]}
            """
        let file = try RuleFile.read(Data(json.utf8), now: Self.now)
        #expect(CommandLineTool.importGroupName(file, path: "/tmp/list.lsrules") == "Blocked Trackers")
        #expect(CommandLineTool.importGroupName(RuleFile(), path: "/tmp/Work Rules.guarddogrules") == "Work Rules")

        let changes = CommandLineTool.importChanges(file, groupName: "Blocked Trackers", now: Self.now)
        let group = try #require(changes.groups.first)
        #expect(changes.groups.count == 1)
        #expect(group.name == "Blocked Trackers")
        #expect(group.kind == .local)
        #expect(group.notes == "Trackers to keep out")
        // The same rule twice is added once; the listed domain becomes a deny rule for any process.
        #expect(changes.add.count == 2)
        #expect(changes.add.allSatisfy { $0.groupID == group.id && $0.profileID == nil && $0.origin == .imported })
        #expect(changes.add.contains { $0.process == .any && $0.remote == .domains(["tracker.example"]) && $0.action == .deny })
        #expect(changes.update.isEmpty)
        #expect(changes.delete.isEmpty)

        let summary = CommandLineTool.importSummary(changes, file: file)
        #expect(summary == """
            Added 2 rules to the new group “Blocked Trackers”:
              Allow Safari to connect to example.com
              Deny any process to connect to tracker.example
            Left out 1 that couldn’t be read:
              Rule 3: its action isn’t allow, deny or ask.
            """)
    }
}

/// How `guarddog` writes out what the filter says.
struct CommandLineToolFormattingTests {
    static let utc = TimeZone(identifier: "UTC")!
    /// 2025-12-06 05:46:40 UTC.
    static let now = Date(timeIntervalSince1970: 1_765_000_000)

    @Test("status: the filter, what it has seen, and how it's set")
    func status() {
        let home = Profile(name: "Home")
        let status = FilterStatus(version: "1.2.0", build: "7", startedAt: Self.now.addingTimeInterval(-(2 * 3_600 + 5 * 60)), connectionsSeen: 1_234_567,
                                  connectionsOpen: 12, connectionsDenied: 56, identity: .working, isSandboxed: false, dns: .active)
        let settings = FilterSettings(mode: .ask, filterSwitch: .offUntil(Self.now.addingTimeInterval(25 * 60)), hasChosenMode: true,
                                      activeProfileID: home.id)
        let text = CommandLineTool.statusText(status, settings: settings, library: RuleLibrary(profiles: [home]), now: Self.now, timeZone: Self.utc)
        #expect(text == """
            Version        1.2.0 (7)
            Running since  2025-12-06 03:41 (2 hours 5 minutes)
            Connections    1,234,567 seen, 56 denied
            Mode           Ask
            Filter         Off until 2025-12-06 06:11 (25 minutes from now)
            Profile        Home
            DNS proxy      Active
            """)

        // A filter that doesn't say how its DNS proxy is doing: the settings do. A pause that has ended is on.
        var older = status
        older.dns = nil
        let plain = FilterSettings(mode: .denySilently, filterSwitch: .offUntil(Self.now.addingTimeInterval(-1)))
        let lines = CommandLineTool.statusText(older, settings: plain, library: RuleLibrary(), now: Self.now, timeZone: Self.utc)
            .split(separator: "\n")
        #expect(lines.contains("Mode           Deny Silently"))
        #expect(lines.contains("Filter         On"))
        #expect(lines.contains("Profile        None"))
        #expect(lines.contains("DNS proxy      Off"))
    }

    @Test("the mode and the filter switch, in words")
    func modeAndSwitch() {
        #expect(CommandLineTool.modeText(.ask) == "Ask: When an app makes a connection no rule covers, GuardDog asks you whether to allow it.")
        #expect(CommandLineTool.switchText(.on, now: Self.now) == "The filter is on: the rules apply.")
        #expect(CommandLineTool.switchText(.off, now: Self.now) == "The filter is off: every connection is allowed, and still shown.")
        #expect(CommandLineTool.switchText(.offUntil(Self.now.addingTimeInterval(90 * 60)), now: Self.now, timeZone: Self.utc)
            == "The filter is off until 2025-12-06 07:16 (1 hour 30 minutes from now): every connection is allowed, and still shown.")
        #expect(CommandLineTool.switchText(.offUntil(Self.now.addingTimeInterval(-60)), now: Self.now) == "The filter is on: the rules apply.")
    }

    @Test("profiles, the one that's on starred")
    func profiles() {
        let home = Profile(name: "Home")
        let office = Profile(name: "Office", mode: .denySilently)
        let library = RuleLibrary(profiles: [home, office])
        #expect(CommandLineTool.profileList(library, active: home.id) == "* Home\n  Office  (mode: Deny Silently)")
        #expect(CommandLineTool.profileList(RuleLibrary(), active: nil) == "There are no profiles.")
        #expect(CommandLineTool.activeProfileText(library, active: office.id) == "Office is on.")
        #expect(CommandLineTool.activeProfileText(library, active: nil) == "No profile is on.")
        #expect(CommandLineTool.activeProfileText(library, active: UUID()) == "No profile is on.")
    }

    @Test("rules, with their group, profile, lifetime and state")
    func rules() {
        let group = RuleGroup(name: "Work")
        let home = Profile(name: "Home")
        let library = RuleLibrary(profiles: [home], groups: [group])
        let plain = Rule(process: .program(ProgramMatch(identity: SampleTraffic.safari)), remote: .hosts(["example.com"]), ports: .single(443),
                         transport: .tcp, action: .allow)
        #expect(CommandLineTool.ruleLine(plain, library: library) == "Allow Safari to connect to example.com on TCP port 443")
        let busy = Rule(process: .any, remote: .domains(["ads.example"]), action: .deny, lifetime: .until(Self.now), isEnabled: false, needsReview: true,
                        profileID: home.id, groupID: group.id)
        #expect(CommandLineTool.ruleLine(busy, library: library, timeZone: Self.utc)
            == "Deny any process to connect to ads.example  [group Work, in Home, until 2025-12-06 05:46, off, to review]")
        let restart = Rule(process: .any, action: .allow, lifetime: .untilRestart(bootSession: "b"))
        #expect(CommandLineTool.ruleLine(restart, library: library).hasSuffix("[until restart]"))
        #expect(CommandLineTool.rulesText([], library: library) == "There are no rules.")
        #expect(CommandLineTool.rulesText([plain, restart], library: library).split(separator: "\n").count == 2)
    }

    @Test("log lines: time, app, direction, host or address and port, protocol, verdict")
    func logLines() {
        let started = Date(timeIntervalSince1970: 1_765_000_005)
        let named = FlowFacts(id: UUID(), started: started, direction: .outgoing, transport: .tcp, remote: NetworkEndpoint(address: "203.0.113.7", port: 443),
                              local: nil, remoteHostname: "example.com", app: SampleTraffic.safari, via: nil, pid: 1)
        #expect(CommandLineTool.eventLine(named, verdict: FlowVerdict(.allowed, .rule), timeZone: Self.utc)
            == "2025-12-06 05:46:45  Safari  →  example.com:443  TCP  allowed")

        let incoming = FlowFacts(id: UUID(), started: started, direction: .incoming, transport: .udp, remote: NetworkEndpoint(address: "2001:db8::1", port: 5353),
                                 local: nil, remoteHostname: nil, app: SampleTraffic.curl, via: nil, pid: 1)
        #expect(CommandLineTool.eventLine(incoming, verdict: FlowVerdict(.denied, .blocklist, entry: "2001:db8::/32"), timeZone: Self.utc)
            == "2025-12-06 05:46:45  curl  ←  [2001:db8::1]:5353  UDP  denied (blocklist: 2001:db8::/32)")

        let ping = FlowFacts(id: UUID(), started: started, direction: .outgoing, transport: .icmp, remote: NetworkEndpoint(address: "192.0.2.1", port: 0),
                             local: nil, remoteHostname: nil, app: .unknown, via: nil, pid: 0)
        #expect(CommandLineTool.eventLine(ping, verdict: .filterOff, timeZone: Self.utc)
            == "2025-12-06 05:46:45  Unknown  →  192.0.2.1  ICMP  allowed (filter off)")

        let logged = LoggedConnection(id: UUID(), started: started, ended: nil, app: SampleTraffic.safari, viaName: nil, key: HostKey(named),
                                      remote: named.remote, transport: .tcp, sent: 10, received: 20, verdict: .waiting)
        #expect(CommandLineTool.logLine(logged, timeZone: Self.utc) == "2025-12-06 05:46:45  Safari  →  example.com:443  TCP  waiting")
        // A connection known only by its address is listed under it.
        let bare = LoggedConnection(id: UUID(), started: started.addingTimeInterval(-60), ended: nil, app: SampleTraffic.curl, viaName: nil,
                                    key: HostKey(incoming), remote: incoming.remote, transport: .udp, sent: 0, received: 0,
                                    verdict: FlowVerdict(.allowed, .silentMode))
        #expect(CommandLineTool.logLine(bare, timeZone: Self.utc) == "2025-12-06 05:45:45  curl  ←  [2001:db8::1]:5353  UDP  allowed (silently)")
        // Oldest first.
        #expect(CommandLineTool.logText([logged, bare], timeZone: Self.utc).split(separator: "\n").first?.contains("curl") == true)
    }

    @Test("traffic as CSV: a header, rows sorted, and fields quoted when they need it")
    func trafficCSV() {
        func host(_ app: ProcessIdentity, _ name: String, _ direction: FlowDirection, connections: Int, sent: UInt64, received: UInt64) -> HistoryHost {
            HistoryHost(key: HostKey(app: app.key, direction: direction, name: name), app: app, addresses: [], ports: [], transports: [], viaNames: [],
                        counts: HistoryCounts(sent: sent, received: received, connections: connections), ruleIDs: [], firstSeen: Self.now,
                        lastActivity: Self.now)
        }
        let odd = ProcessIdentity(signingID: nil, teamID: nil, signer: .unsigned, path: "/Users/me/bin/say \"hi\", twice", cdhash: nil)
        let csv = CommandLineTool.trafficCSV([
            host(SampleTraffic.safari, "example.com", .outgoing, connections: 3, sent: 1_200, received: 98_000),
            host(SampleTraffic.curl, "203.0.113.7", .incoming, connections: 1, sent: 0, received: 64),
            host(odd, "example.net", .outgoing, connections: 2, sent: 5_000_000_000, received: 1),
        ])
        #expect(csv == """
            app,host,direction,connections,sent,received
            curl,203.0.113.7,incoming,1,0,64
            Safari,example.com,outgoing,3,1200,98000
            "say ""hi"", twice",example.net,outgoing,2,5000000000,1

            """)
        #expect(CommandLineTool.trafficCSV([]) == "app,host,direction,connections,sent,received\n")
        #expect(CommandLineTool.csvField("plain") == "plain")
        #expect(CommandLineTool.csvField("a,b") == "\"a,b\"")
        #expect(CommandLineTool.csvField("say \"hi\"") == "\"say \"\"hi\"\"\"")
        #expect(CommandLineTool.csvField("two\nlines") == "\"two\nlines\"")
        #expect(CommandLineTool.csvField("windows\r\nline") == "\"windows\r\nline\"")
        #expect(CommandLineTool.csvField(" padded") == "\" padded\"")
        #expect(CommandLineTool.csvField("") == "")
    }

    @Test("the DNS proxy's status and its lookups")
    func dns() {
        #expect(CommandLineTool.dnsStatusText(.off, now: Self.now) == "DNS proxy  Off")
        var health = DNSServerHealth()
        health.successes = 1_200
        health.failures = 3
        health.averageMilliseconds = 23.4
        let server = DNSServer(name: "Example DNS", transport: .https, url: URL(string: "https://dns.example/dns-query"))
        let report = DNSStatusReport(state: .active, isRunning: true, startedAt: Self.now.addingTimeInterval(-3 * 86_400 - 4 * 3_600),
                                     servers: [.init(server: server, health: health)], lookups: 1_234, blocked: 56, failed: 7, fellBack: 3,
                                     recentLookups: 200, recentFailures: 4, averageMilliseconds: 8.31, networkServers: ["192.168.1.1"])
        #expect(CommandLineTool.dnsStatusText(report, now: Self.now, timeZone: Self.utc) == """
            DNS proxy          Active
            Running since      2025-12-03 01:46 (3 days 4 hours)
            Servers            \(server.title): 1,200 answers, 3 failures, 23 ms on average
            Lookups            1,234 since it started: 56 blocked, 7 failed, 3 sent to the network’s servers
            Last 5 minutes     200 lookups, 98% answered, 8.3 ms on average
            Network’s servers  192.168.1.1
            """)

        let answered = DNSLogEntry(date: Self.now, app: SampleTraffic.safari, name: "example.com", type: "A", outcome: .answered(["203.0.113.7", "203.0.113.8"]),
                                   answeredBy: server.title, encrypted: true, milliseconds: 12)
        #expect(CommandLineTool.dnsLogLine(answered, timeZone: Self.utc)
            == "2025-12-06 05:46:40  Safari  example.com  A  203.0.113.7, 203.0.113.8  \(server.title)  12 ms")
        let blocked = DNSLogEntry(date: Self.now, app: nil, name: "ads.example", type: "AAAA", outcome: .blocked("ads.example"), answeredBy: "",
                                  encrypted: false, milliseconds: nil)
        #expect(CommandLineTool.dnsLogLine(blocked, timeZone: Self.utc) == "2025-12-06 05:46:40  -  ads.example  AAAA  blocked (ads.example)")
        let plain = DNSLogEntry(date: Self.now.addingTimeInterval(-5), app: SampleTraffic.curl, name: "example.org", type: "A", outcome: .noSuchName,
                                answeredBy: "The network’s servers", encrypted: false, milliseconds: 3.5)
        #expect(CommandLineTool.dnsLogLine(plain, timeZone: Self.utc)
            == "2025-12-06 05:46:35  curl  example.org  A  no such name  The network’s servers (unencrypted)  3.5 ms")
        #expect(CommandLineTool.dnsLogText([answered, plain], timeZone: Self.utc).hasPrefix("2025-12-06 05:46:35"))
    }

    @Test("verdicts say why when no rule decided")
    func verdicts() {
        #expect(CommandLineTool.verdictText(FlowVerdict(.denied, .rule, rule: UUID())) == "denied")
        #expect(CommandLineTool.verdictText(FlowVerdict(.denied, .blocklist)) == "denied (blocklist)")
        #expect(CommandLineTool.verdictText(FlowVerdict(.allowed, .fallback)) == "allowed (no one could answer)")
        #expect(CommandLineTool.verdictText(.exempt) == "allowed (exempt)")
        #expect(CommandLineTool.verdictText(.waiting) == "waiting")
    }

    @Test("a backup's contents, counted")
    func backupSummary() {
        let backup = FilterBackup(created: Self.now, appVersion: "1.0.0 (1)", rules: [Rule(process: .any, action: .deny)],
                                  library: RuleLibrary(profiles: [Profile(name: "A"), Profile(name: "B")], groups: [RuleGroup(name: "G")]),
                                  settings: FilterSettings())
        #expect(CommandLineTool.backupSummary(backup) == "1 rule, 1 group, 0 blocklists and 2 profiles")
    }

    @Test("numbers, durations and the version")
    func pieces() {
        #expect(CommandLineTool.number(0) == "0")
        #expect(CommandLineTool.number(999) == "999")
        #expect(CommandLineTool.number(1_000) == "1,000")
        #expect(CommandLineTool.number(-1_234_567) == "-1,234,567")
        #expect(CommandLineTool.duration(30) == "less than a minute")
        #expect(CommandLineTool.duration(60) == "1 minute")
        #expect(CommandLineTool.duration(3_600) == "1 hour")
        #expect(CommandLineTool.duration(2 * 86_400 + 59) == "2 days")
        #expect(CommandLineTool.duration(-5) == "less than a minute")
        #expect(CommandLineTool.versionText(["CFBundleShortVersionString": "1.0.0", "CFBundleVersion": "3"]) == "guarddog 1.0.0 (3)")
        #expect(CommandLineTool.versionText(nil) == "guarddog (unknown version)")
    }

    @Test("the tool finds the app it's inside of")
    func enclosingApp() {
        #expect(CommandLineTool.enclosingApp(ofExecutable: "/Applications/GuardDog.app/Contents/Helpers/guarddog") == "/Applications/GuardDog.app")
        #expect(CommandLineTool.enclosingApp(ofExecutable: "/Users/me/Build/Products/Debug/GuardDog.app/Contents/Helpers/guarddog")
            == "/Users/me/Build/Products/Debug/GuardDog.app")
        #expect(CommandLineTool.enclosingApp(ofExecutable: "/usr/local/bin/guarddog") == nil)
        #expect(CommandLineTool.enclosingApp(ofExecutable: "/Users/me/.app/guarddog") == nil)
        #expect(CommandLineTool.enclosingApp(ofExecutable: "/Applications/Other.app/Contents/Resources/Tools.app/Contents/MacOS/guarddog")
            == "/Applications/Other.app/Contents/Resources/Tools.app")
    }
}
