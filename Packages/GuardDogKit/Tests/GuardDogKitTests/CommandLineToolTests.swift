import Foundation
import Testing
@testable import GuardDogKit

/// What `guarddog` reads and how it ends.
struct CommandLineToolBasicsTests {
    static let utc = TimeZone(identifier: "UTC")!
    static let berlin = TimeZone(identifier: "Europe/Berlin")!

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

    @Test("an import's new group is named after the file, and it says what it added and what it couldn't read")
    func importNaming() throws {
        let json = """
            {"name": "Blocked Trackers", "description": "Trackers to keep out",
             "rules": [{"process": "/Applications/Safari.app/Contents/MacOS/Safari", "remote-hosts": ["example.com"], "action": "allow"},
                       {"process": "any", "action": "maybe"}],
             "denied-remote-domains": ["tracker.example"]}
            """
        let file = try RuleFile.read(Data(json.utf8), now: Self.now)
        #expect(CommandLineTool.importGroupName(file, path: "/tmp/list.lsrules") == "Blocked Trackers")
        #expect(CommandLineTool.importGroupName(RuleFile(), path: "/tmp/Work Rules.guarddogrules") == "Work Rules")

        let denied = Rule(process: .any, direction: .outgoing, remote: .domains(["tracker.example"]), action: .deny, origin: .imported, created: Self.now)
        let changes = RuleChanges(groups: [RuleGroup(name: "Blocked Trackers")], add: [try #require(file.rules.first), denied])
        let summary = CommandLineTool.importSummary(changes, file: file)
        #expect(summary == """
            Added 2 rules to the new group “Blocked Trackers”:
              Allow Safari to connect to example.com
              Deny any process to connect to tracker.example
            Left out 1 that couldn’t be read:
              Rule 2: its action isn’t allow, deny or ask.
            """)
    }
}

/// How `guarddog` writes out what the filter says.
struct CommandLineToolFormattingTests {
    static let utc = TimeZone(identifier: "UTC")!
    /// 2025-12-06 05:46:40 UTC.
    static let now = Date(timeIntervalSince1970: 1_765_000_000)

    @Test("the mode and the filter switch, in words")
    func modeAndSwitch() {
        #expect(CommandLineTool.modeText(.ask) == "Ask: When an app makes a connection no rule covers, GuardDog asks you whether to allow it.")
        #expect(CommandLineTool.switchText(.on, now: Self.now) == "The filter is on: the rules apply.")
        #expect(CommandLineTool.switchText(.off, now: Self.now) == "The filter is off: every connection is allowed, and still shown.")
        #expect(CommandLineTool.switchText(.offUntil(Self.now.addingTimeInterval(90 * 60)), now: Self.now, timeZone: Self.utc)
            == "The filter is off until 2025-12-06 07:16 (1 hour 30 minutes from now): every connection is allowed, and still shown.")
        #expect(CommandLineTool.switchText(.offUntil(Self.now.addingTimeInterval(-60)), now: Self.now) == "The filter is on: the rules apply.")
    }

    @Test("the profile that's on, in words")
    func profiles() {
        let home = Profile(name: "Home")
        let office = Profile(name: "Office", mode: .denySilently)
        let library = RuleLibrary(profiles: [home, office])
        #expect(CommandLineTool.activeProfileText(library, active: office.id) == "Office is on.")
        #expect(CommandLineTool.activeProfileText(library, active: nil) == "No profile is on.")
        #expect(CommandLineTool.activeProfileText(library, active: UUID()) == "No profile is on.")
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

    @Test("DNS lookups, as the log writes them")
    func dns() {
        let server = DNSServer(name: "Example DNS", transport: .https, url: URL(string: "https://dns.example/dns-query"))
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

    @Test("numbers and durations")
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
