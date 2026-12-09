import Foundation
import Testing
@testable import GuardDogKit

/// What `guarddog`'s commands for blocklists and alerts share: finding what to update, numbering alerts, and an answer in
/// words.
struct CommandLineOrganizingTests {
    typealias F = RuleFixtures

    @Test("durations in a word, as they're typed: catches 90 seconds written as 1m")
    func durations() {
        #expect(CommandLineTool.durationWord(30) == "30s")
        #expect(CommandLineTool.durationWord(90) == "90s")
        #expect(CommandLineTool.durationWord(600) == "10m")
        #expect(CommandLineTool.durationWord(3_600) == "1h")
        #expect(CommandLineTool.durationWord(86_400) == "24h")
    }

    // MARK: Blocklists and subscribed groups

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

    @Test("alerts numbered oldest first: catches numbers that move")
    func alertList() {
        let curl = Self.alert(F.flow(app: F.terminal, via: F.curl, host: "downloads.example.org"), at: 5, count: 3)
        let safari = Self.alert(F.flow(), at: 0)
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

    @Test("an answer in words: what it covers, the port, how long and the profile: catches an incoming answer said backwards")
    func answers() {
        let alert = Self.alert(F.flow(), at: 0)
        let profile = Profile(name: "Travel")
        let library = RuleLibrary(profiles: [profile])
        let plain = AlertAnswer(alertID: alert.id, action: .allow, remote: .domain("example.com"), onlyPort: true, lifetime: .untilQuit,
                                profileID: profile.id)
        #expect(CommandLineTool.answerText(plain, alert: alert, library: library)
            == "Allowed Safari to connect to example.com (the domain) on TCP port 443, until Safari quits, in Travel.")
        let host = AlertAnswer(alertID: alert.id, action: .deny, remote: .host("www.example.com"), onlyPort: false, lifetime: .oneMinute, profileID: nil)
        #expect(CommandLineTool.answerText(host, alert: alert, library: library) == "Denied Safari to connect to www.example.com, for 1 minute.")
        let any = AlertAnswer(alertID: alert.id, action: .allow, remote: .any, onlyPort: false, lifetime: .forever, profileID: nil)
        #expect(CommandLineTool.answerText(any, alert: alert, library: library) == "Allowed Safari to connect to anywhere, forever.")
        let incoming = Self.alert(F.flow(app: F.safari, host: nil, address: "192.0.2.77", direction: .incoming), at: 0)
        let once = AlertAnswer(alertID: incoming.id, action: .deny, remote: .address("192.0.2.77"), onlyPort: false, lifetime: .once, profileID: nil)
        #expect(CommandLineTool.answerText(once, alert: incoming, library: library) == "Denied connections to Safari from 192.0.2.77, this once.")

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
