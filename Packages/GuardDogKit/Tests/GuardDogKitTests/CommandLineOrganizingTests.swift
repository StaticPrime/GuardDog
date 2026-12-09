import Foundation
import Testing
@testable import GuardDogKit

/// `guarddog settings`, `groups`, `blocklists`, `alerts` and `answer`: their arguments, and what they print.
struct CommandLineOrganizingTests {
    typealias F = RuleFixtures
    typealias P = CommandLineToolParsingTests
    static let utc = TimeZone(identifier: "UTC")!

    // MARK: Arguments

    @Test("settings: listed, read, set and reset: catches a value with spaces cut short")
    func settingsArguments() throws {
        #expect(try P.parse("settings") == .settings(.list))
        #expect(try P.parse("settings list") == .settings(.list))
        #expect(try P.parse("settings get mode dns.isOn") == .settings(.get(["mode", "dns.isOn"])))
        #expect(try P.parse("settings set mode deny") == .settings(.set("mode", "deny")))
        #expect(try P.parse("settings set notes two words") == .settings(.set("notes", "two words")))
        #expect(try P.parse("settings reset mode dns") == .settings(.reset(["mode", "dns"])))
        #expect(P.error("settings get")?.kind == .misuse)
        #expect(P.error("settings set mode")?.message == "Give the setting and its value: guarddog settings set <key> <value>.")
        #expect(P.error("settings reset")?.kind == .misuse)
        #expect(P.error("settings list all")?.kind == .misuse)
        #expect(P.error("settings change")?.kind == .misuse)
    }

    @Test("groups and blocklists: listed, turned on and off by name, blocklists updated: catches update offered for groups")
    func libraryArguments() throws {
        #expect(try P.parse("groups") == .groups(.list))
        #expect(try P.parse("groups list") == .groups(.list))
        #expect(try P.parse("groups enable Work Rules") == .groups(.setEnabled("Work Rules", true)))
        #expect(try P.parse("groups disable Work") == .groups(.setEnabled("Work", false)))
        #expect(P.error("groups disable")?.message == "Name the rule group: guarddog groups disable <name>.")
        #expect(P.error("groups update")?.message == "Rule groups are listed, enabled or disabled, not “update”.")
        #expect(try P.parse("blocklists") == .blocklists(.list))
        #expect(try P.parse("blocklists enable Ads") == .blocklists(.setEnabled("Ads", true)))
        #expect(try P.parse("blocklists update") == .blocklists(.update([])))
        #expect(try P.parse("blocklists update Ads Trackers") == .blocklists(.update(["Ads", "Trackers"])))
        #expect(P.error("blocklists remove Ads")?.message == "Blocklists are listed, enabled, disabled or updated, not “remove”.")
    }

    @Test("alerts and answer: the number, allow or deny, then how long, what it covers and the port: catches flags read twice")
    func answerArguments() throws {
        #expect(try P.parse("alerts") == .alerts)
        #expect(P.error("alerts all")?.kind == .misuse)
        #expect(try P.parse("answer 1 allow") == .answer(.init(number: 1, action: .allow)))
        #expect(try P.parse("answer 2 DENY --for 1m --domain --port") == .answer(.init(number: 2, action: .deny, lifetime: .oneMinute, scope: .domain,
                                                                                         onlyPort: true)))
        #expect(try P.parse("answer 3 allow --for 24h --any") == .answer(.init(number: 3, action: .allow, lifetime: .oneDay, scope: .any)))
        #expect(try P.parse("answer 3 allow --for 5m") == .answer(.init(number: 3, action: .allow, lifetime: .fiveMinutes)))
        #expect(try P.parse("answer 1 allow --until-quit --host") == .answer(.init(number: 1, action: .allow, lifetime: .untilQuit, scope: .host)))
        for (flag, lifetime) in [("--once", AlertLifetime.once), ("--forever", .forever), ("--until-logout", .untilLogout), ("--until-restart", .untilRestart)] {
            #expect(try P.parse("answer 1 deny \(flag)") == .answer(.init(number: 1, action: .deny, lifetime: lifetime)), "\(flag)")
        }
        #expect(P.error("answer 1 allow --for 2h")?.message == "An answer lasts --for 1m|5m|1h|24h, not “2h”.")
        #expect(P.error("answer 1 allow --for")?.kind == .misuse)
        #expect(P.error("answer 1 allow --once --forever")?.message == "Say how long the answer lasts once (--forever and another).")
        #expect(P.error("answer 1 allow --any --host")?.message == "Say what the answer covers once: --any, --domain or --host.")
        #expect(P.error("answer one allow")?.kind == .misuse)
        #expect(P.error("answer 0 allow")?.kind == .misuse)
        #expect(P.error("answer 1 maybe")?.message == "An alert is answered allow or deny, not “maybe”.")
        #expect(P.error("answer 1")?.kind == .misuse)
        #expect(P.error("answer 1 allow --bogus")?.message == "“answer” doesn’t take “--bogus”.")
    }

    @Test("durations: 30s, 10m, 1h, 1d, and the ones an answer can last: catches a 1-minute answer left out")
    func durations() {
        #expect(CommandLineTool.answerDurations == "1m|5m|1h|24h")
        #expect(CommandLineTool.parseDuration("30s") == 30)
        #expect(CommandLineTool.parseDuration("10M") == 600)
        #expect(CommandLineTool.parseDuration("1h") == 3_600)
        #expect(CommandLineTool.parseDuration("1d") == 86_400)
        #expect(CommandLineTool.parseDuration("45") == 45)
        for bad in ["", "0m", "-5m", "1.5h", "m", "soon", "٣m"] {
            #expect(CommandLineTool.parseDuration(bad) == nil, "\(bad)")
        }
    }

    // MARK: Groups and blocklists

    static let t1 = Date(timeIntervalSince1970: 1_765_274_400) // 2025-12-09 10:00 UTC
    static let factory = RuleGroup(name: "macOS Services", kind: .factory)
    static let work = RuleGroup(name: "Work", notes: "For the office.\nAnd home.")
    static let shared = RuleGroup(name: "Team Rules", kind: .remote, isEnabled: false,
                                  subscription: Subscription(url: URL(string: "https://rules.example.com/team.lsrules")!, lastUpdated: t1, lastChecked: t1),
                                  entryCount: 2)
    static let ads = Blocklist(name: "Ads", subscription: Subscription(url: URL(string: "https://lists.example.com/ads.txt")!, interval: .weekly,
                                                                       lastUpdated: t1, lastChecked: t1), entryCount: 1_204)
    static let broken = Blocklist(name: "Trackers", isEnabled: false,
                                  subscription: Subscription(url: URL(string: "https://lists.example.com/trackers.txt")!, lastChecked: t1,
                                                             lastError: "The server answered 404 (not found)."))
    static let library = RuleLibrary(groups: [factory, work, shared], blocklists: [ads, broken])
    static let rules = [F.rule(), F.rule(.any, .hosts(["a.example"]))].enumerated().map { index, rule in
        var rule = rule
        rule.groupID = index == 0 ? work.id : shared.id
        return rule
    }

    @Test("groups and blocklists, in columns: on or off, rules or entries, where they come from: catches a list without states")
    func libraryText() {
        let groups = CommandLineTool.groupsText(Self.library, rules: Self.rules, timeZone: Self.utc).split(separator: "\n").map(String.init)
        #expect(groups.count == 3)
        #expect(groups[0].hasPrefix("on ") && groups[0].contains("macOS Services") && groups[0].contains("0 rules") && groups[0].hasSuffix("comes with GuardDog"))
        #expect(groups[1].contains("Work") && groups[1].contains("1 rule ") && groups[1].hasSuffix("For the office. And home."))
        #expect(groups[2].hasPrefix("off") && groups[2].contains("subscribed, every day: https://rules.example.com/team.lsrules; updated 2025-12-09 10:00"))
        // The columns line up.
        #expect(Set(groups.map { $0.range(of: "rule")!.lowerBound.utf16Offset(in: $0) }).count == 1)
        #expect(CommandLineTool.groupsText(RuleLibrary(), rules: []) == "There are no rule groups.")

        let lists = CommandLineTool.blocklistsText(Self.library, timeZone: Self.utc).split(separator: "\n").map(String.init)
        #expect(lists[0].hasPrefix("on ") && lists[0].contains("1,204 entries") && lists[0].contains("every week, updated 2025-12-09 10:00")
                && lists[0].hasSuffix("https://lists.example.com/ads.txt"))
        #expect(lists[1].hasPrefix("off") && lists[1].contains("0 entries") && lists[1].contains("failed 2025-12-09 10:00: The server answered 404 (not found)."))
        #expect(CommandLineTool.blocklistsText(RuleLibrary()) == "There are no blocklists.")
    }

    @Test("a group or blocklist by name: exactly, else apart from capitals and accents when that leaves one: catches the wrong list changed")
    func libraryNames() throws {
        #expect(try CommandLineTool.group(named: "work", in: Self.library).id == Self.work.id)
        #expect(try CommandLineTool.blocklist(named: "ADS", in: Self.library).id == Self.ads.id)
        let missing = try #require(Self.error { try CommandLineTool.group(named: "Home", in: Self.library) })
        #expect(missing.kind == .failure)
        #expect(missing.message == "There’s no rule group named “Home”. They’re named “macOS Services”, “Work” and “Team Rules”.")
        let twins = RuleLibrary(blocklists: [Blocklist(name: "Café", subscription: Self.ads.subscription), Blocklist(name: "cafe", subscription: Self.ads.subscription)])
        #expect(try CommandLineTool.blocklist(named: "cafe", in: twins).name == "cafe")
        #expect(Self.error { try CommandLineTool.blocklist(named: "CAFE", in: twins) }?.message == "More than one blocklist is named “CAFE”. Give its name exactly.")
        #expect(Self.error { try CommandLineTool.blocklist(named: "Ads", in: RuleLibrary()) }?.message == "There’s no blocklist named “Ads”: there are none.")
    }

    @Test("blocklists update: the lists and subscribed groups named, or every one; how each went: catches local groups downloaded")
    func updates() throws {
        let all = try CommandLineTool.subscriptions(named: [], in: Self.library, rules: Self.rules)
        #expect(all.map(\.name) == ["Ads", "Trackers", "Team Rules"])
        #expect(all[2].ruleCount == 1 && all[0].ruleCount == nil)
        #expect(try CommandLineTool.subscriptions(named: ["team", "rules"], in: Self.library, rules: Self.rules).map(\.name) == ["Team Rules"])
        #expect(try CommandLineTool.subscriptions(named: ["ads", "Ads"], in: Self.library, rules: Self.rules).map(\.name) == ["Ads"])
        #expect(Self.error { try CommandLineTool.subscriptions(named: ["Work"], in: Self.library, rules: Self.rules) }?.kind == .failure)

        let before = Self.t1.addingTimeInterval(-60)
        #expect(CommandLineTool.updateResult(all[0], since: Self.t1.addingTimeInterval(1)) == nil)
        #expect(CommandLineTool.updateResult(all[0], since: before) == "Updated Ads: 1,204 entries.")
        #expect(CommandLineTool.updateResult(all[1], since: before) == "Trackers couldn’t be updated: The server answered 404 (not found).")
        #expect(CommandLineTool.updateResult(all[2], since: before) == "Updated Team Rules: 1 rule and 2 entries.")
    }

    // MARK: Alerts

    static func alert(_ facts: FlowFacts, at seconds: TimeInterval, count: Int = 1, warnings: [AlertWarning] = []) -> PendingAlert {
        PendingAlert(facts: facts, firstSeen: F.t0.addingTimeInterval(seconds), connectionCount: count, warnings: warnings)
    }

    @Test("alerts numbered oldest first, with when, the app, where to and what to know: catches numbers that move")
    func alertList() {
        let curl = Self.alert(F.flow(app: F.terminal, via: F.curl, host: "downloads.example.org"), at: 5, count: 3)
        let safari = Self.alert(F.flow(), at: 0)
        let text = CommandLineTool.alertsText([curl, safari], timeZone: Self.utc).split(separator: "\n").map(String.init)
        #expect(text == ["1  2023-11-14 22:13:20  Safari  →  www.example.com:443  TCP",
                         "2  2023-11-14 22:13:25  Terminal  →  downloads.example.org:443  TCP  (via curl; 3 connections)"])
        #expect(CommandLineTool.alertsText([]) == "No connections are waiting for an answer.")
        #expect(CommandLineTool.numbered([curl, safari]).map(\.id) == [safari.id, curl.id])
    }

    @Test("an answer goes to the alert listed under its number, even when others came since: catches answering the wrong one")
    func alertNumbers() throws {
        let first = Self.alert(F.flow(), at: 0)
        let second = Self.alert(F.flow(app: F.mail, host: "imap.mail.example.net"), at: 10)
        let newer = Self.alert(F.flow(app: F.curl, host: "x.example"), at: -10)
        let listing = CommandLineTool.AlertListing(listed: F.t0, ids: [first.id, second.id])
        #expect(try CommandLineTool.alert(number: 2, listing: listing, current: [newer, first, second]).id == second.id)
        #expect(Self.error { try CommandLineTool.alert(number: 3, listing: listing, current: [first, second]) }?.message
            == "There’s no alert 3: “guarddog alerts” listed 2 alerts.")
        #expect(Self.error { try CommandLineTool.alert(number: 1, listing: listing, current: [second]) }?.message
            == "Alert 1 has been answered, or has gone. Run “guarddog alerts” again.")
        // No listing: as they're numbered now.
        #expect(try CommandLineTool.alert(number: 1, listing: nil, current: [first, newer]).id == newer.id)
        #expect(Self.error { try CommandLineTool.alert(number: 1, listing: nil, current: []) }?.message == "No connections are waiting for an answer.")
        #expect(Self.error { try CommandLineTool.alert(number: 4, listing: nil, current: [first]) }?.message == "There’s no alert 4: there’s 1.")
        #expect(listing.isFresh(at: F.t0.addingTimeInterval(3_599)) && !listing.isFresh(at: F.t0.addingTimeInterval(3_601)))
        #expect(!listing.isFresh(at: F.t0.addingTimeInterval(-1)))
    }

    @Test("what isn't given is chosen as Settings ▸ Alerts starts an alert; the answer in words: catches settings ignored")
    func answers() throws {
        let alert = Self.alert(F.flow(), at: 0)
        var settings = FilterSettings(defaultLifetime: .untilQuit, defaultRemote: .domain)
        settings.alertPreselectsPort = true
        let profile = Profile(name: "Travel")
        settings.activeProfileID = profile.id
        let plain = try CommandLineTool.answer(.init(number: 1, action: .allow), to: alert, settings: settings)
        #expect(plain == AlertAnswer(alertID: alert.id, action: .allow, remote: .domain("example.com"), onlyPort: true, lifetime: .untilQuit,
                                     profileID: profile.id))
        let library = RuleLibrary(profiles: [profile])
        #expect(CommandLineTool.answerText(plain, alert: alert, library: library)
            == "Allowed Safari to connect to example.com (the domain) on TCP port 443, until Safari quits, in Travel.")

        let given = try CommandLineTool.answer(.init(number: 1, action: .deny, lifetime: .oneMinute, scope: .host, onlyPort: false), to: alert,
                                               settings: FilterSettings())
        #expect(given.remote == .host("www.example.com") && !given.onlyPort && given.lifetime == .oneMinute)
        #expect(CommandLineTool.answerText(given, alert: alert, library: library) == "Denied Safari to connect to www.example.com, for 1 minute.")
        let any = try CommandLineTool.answer(.init(number: 1, action: .allow, scope: .any), to: alert, settings: FilterSettings())
        #expect(CommandLineTool.answerText(any, alert: alert, library: library) == "Allowed Safari to connect to anywhere, forever.")

        // A connection by address has no domain to choose.
        let bare = Self.alert(F.flow(host: nil), at: 0)
        #expect(Self.error { try CommandLineTool.answer(.init(number: 1, action: .allow, scope: .domain), to: bare, settings: FilterSettings()) }?
            .message == "There’s no domain to choose for 192.0.2.10: use --host or --any.")
        let incoming = Self.alert(F.flow(app: F.safari, host: nil, address: "192.0.2.77", direction: .incoming), at: 0)
        let answer = try CommandLineTool.answer(.init(number: 1, action: .deny, lifetime: .once), to: incoming, settings: FilterSettings())
        #expect(CommandLineTool.answerText(answer, alert: incoming, library: library) == "Denied connections to Safari from 192.0.2.77, this once.")

        #expect(CommandLineTool.lifetimeText(.fiveMinutes, appName: "Safari") == "for 5 minutes")
        #expect(CommandLineTool.lifetimeText(.oneDay, appName: "Safari") == "for 1 day")
        #expect(CommandLineTool.lifetimeText(.untilRestart, appName: "Safari") == "until restart")
    }

    static func error(_ body: () throws -> Any) -> CommandLineError? {
        do {
            _ = try body()
            return nil
        } catch {
            return error as? CommandLineError
        }
    }
}
