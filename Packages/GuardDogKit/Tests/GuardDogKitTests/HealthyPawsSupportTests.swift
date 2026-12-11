import Foundation
import Testing
@testable import GuardDogKit

private let browser = ProcessIdentity(signingID: "com.example.browser", teamID: "ABCDE12345", signer: .developerID,
                                      path: "/Applications/Browser.app/Contents/MacOS/Browser", cdhash: "01")
private let terminal = ProcessIdentity(signingID: "com.apple.Terminal", teamID: nil, signer: .apple,
                                       path: "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal", cdhash: "02")
private let dropper = ProcessIdentity(signingID: nil, teamID: nil, signer: .unsigned, path: "/private/tmp/dropper", cdhash: "03")
private let ownTeam = "PNQZ3UU9R9"

struct HealthyPawsSupportTests {
    @Test("a name is found on every list that has it or a domain it sits in, and an address on those with its network")
    func listsNaming() {
        let (one, two) = (UUID(), UUID())
        let index = BlocklistIndex([
            BlocklistIndex.Source(id: one, content: BlocklistContent(hosts: ["bad.example.com"], addresses: ["203.0.113.0/24"])),
            BlocklistIndex.Source(id: two, content: BlocklistContent(domains: ["example.com"], addresses: ["203.0.113.7"])),
        ])
        #expect(index.sources(naming: "bad.example.com") == [one, two])
        #expect(index.sources(naming: "www.example.com") == [two])
        #expect(index.sources(naming: "example.com") == [two])
        #expect(index.sources(naming: "203.0.113.7") == [one, two])
        #expect(index.sources(naming: "203.0.113.8") == [one])
        #expect(index.sources(naming: "203.0.113.0/24") == [one])
        #expect(index.sources(naming: "example.org").isEmpty)
        #expect(index.sources(naming: "bad.example.com", disabled: ["bad.example.com"]) == [two])
        #expect(index.sources(naming: "bad.example.com", disabled: ["bad.example.com", "example.com"]).isEmpty)
    }

    @Test("only lists from the catalog's threat categories count, and only while they're on: catches ads sending programs")
    func threatLists() throws {
        let catalog = try BlocklistCatalog.load(from: TestFiles.repository.appendingPathComponent("GuardDog/Resources/blocklist-catalog.json"))
        // A renamed category would silently stop counting.
        #expect(Set(catalog.map(\.category)) == CatalogEntry.threatCategories.union(["Ads & Tracking"]))
        let found = (threat: catalog.first { $0.isThreat }, ads: catalog.first { !$0.isThreat })
        let threat = try #require(found.threat)
        let ads = try #require(found.ads)
        let lists = [Blocklist(name: "threats", catalogID: threat.id, subscription: nil),
                     Blocklist(name: "ads", catalogID: ads.id, subscription: nil),
                     Blocklist(name: "mine", subscription: nil),
                     Blocklist(name: "off", catalogID: threat.id, isEnabled: false, subscription: nil)]
        #expect(ThreatLists.ids(of: lists, catalog: catalog) == [lists[0].id])
    }

    @Test("the program checked is the one that did the connecting, never macOS's or PuggleSoft's own")
    func suspect() {
        #expect(SuspectProgram.of(app: terminal, via: dropper, ownTeam: ownTeam) == dropper)
        #expect(SuspectProgram.of(app: browser, via: nil, ownTeam: ownTeam) == browser)
        #expect(SuspectProgram.of(app: browser, via: terminal, ownTeam: ownTeam) == browser)
        #expect(SuspectProgram.of(app: terminal, via: nil, ownTeam: ownTeam) == nil)
        #expect(SuspectProgram.of(app: .unknown, via: nil, ownTeam: ownTeam) == nil)
        var ours = browser
        ours.teamID = ownTeam
        #expect(SuspectProgram.of(app: ours, via: nil, ownTeam: ownTeam) == nil)
    }

    @Test("a program is sent once a day, and while watched once an hour for each place")
    func pacing() {
        var pacing = CheckPacing()
        let start = Date(timeIntervalSince1970: 1_000_000)
        func take(_ program: String, _ host: String, watched: Bool, after: TimeInterval) -> Bool {
            pacing.take(program: program, host: host, isWatched: watched, now: start + after)
        }
        let unwatched = [take("/a", "x", watched: false, after: 0), take("/a", "y", watched: false, after: CheckPacing.hour),
                         take("/a", "x", watched: false, after: CheckPacing.day)]
        #expect(unwatched == [true, false, true])
        let watched = [take("/b", "x", watched: true, after: 0), take("/b", "y", watched: true, after: 0),
                       take("/b", "x", watched: true, after: 60), take("/b", "x", watched: true, after: CheckPacing.hour)]
        #expect(watched == [true, true, false, true])
    }

    @Test("a watch covers the app's programs until it ends, for a week at most")
    func watching() {
        var memory = HealthyPawsMemory()
        let now = Date(timeIntervalSince1970: 1_000_000)
        memory.watch("/Applications/Browser.app", until: now + 3_600, now: now)
        #expect(memory.isWatching(browser, now: now))
        #expect(!memory.isWatching(browser, now: now + 7_200))
        #expect(!memory.isWatching(dropper, now: now))
        memory.watch("/private/tmp/dropper", until: now + 400 * CheckPacing.day, now: now)
        #expect(!memory.isWatching(dropper, now: now + 8 * CheckPacing.day))
    }

    @Test("what a program has done is every name it connected to, latest first, from it and the programs inside it")
    func activity() {
        func host(_ app: ProcessIdentity, _ name: String, _ direction: FlowDirection = .outgoing, seen: TimeInterval,
                  connections: Int) -> HistoryHost {
            HistoryHost(key: HostKey(app: app.key, direction: direction, name: name), app: app, addresses: [], ports: [],
                        transports: [], viaNames: [], counts: HistoryCounts(connections: connections), ruleIDs: [],
                        firstSeen: Date(timeIntervalSince1970: seen), lastActivity: Date(timeIntervalSince1970: seen + 10))
        }
        let hosts = [host(browser, "old.example.com", seen: 100, connections: 1), host(browser, "new.example.com", seen: 500, connections: 3),
                     host(browser, "caller.example.com", .incoming, seen: 50, connections: 1),
                     host(dropper, "other.example.com", seen: 900, connections: 1)]
        let activity = ProgramActivity(path: "/Applications/Browser.app", hosts: hosts)
        #expect(activity.firstSeen == Date(timeIntervalSince1970: 50))
        #expect(activity.destinations.map(\.host) == ["new.example.com", "old.example.com"])
        #expect(activity.destinations.first?.connections == 3)
        #expect(ProgramActivity(path: "/nowhere", hosts: hosts).firstSeen == nil)
    }

    @Test("cutting a program off denies it both ways by where it is, so changed code stays cut off, through its app too")
    func cutOff() throws {
        var memory = HealthyPawsMemory()
        memory.remember(dropper, for: terminal)
        let rules = CutOffRules.rules(for: dropper.path, executable: dropper.path, identities: [dropper, browser],
                                      routes: memory.routes, notes: "why")
        #expect(rules.count == 2)
        #expect(rules.allSatisfy { $0.action == .deny && $0.direction == .both && $0.priority == .high && $0.notes == "why" })
        var changed = dropper
        changed.cdhash = "99"
        #expect(rules.contains { $0.process.matches(app: changed, via: nil) })
        #expect(rules.contains { $0.process.matches(app: terminal, via: changed) })
        #expect(!rules.contains { $0.process.matches(app: terminal, via: nil) })
        #expect(!rules.contains { $0.process.matches(app: browser, via: nil) })
        // One GuardDog has never seen is denied by its own file.
        let unseen = CutOffRules.rules(for: "/Applications/New.app", executable: "/Applications/New.app/Contents/MacOS/New",
                                       identities: [], routes: [], notes: "why")
        let program = ProcessIdentity(signingID: "com.example.new", teamID: "ABCDE12345", signer: .developerID,
                                      path: "/Applications/New.app/Contents/MacOS/New", cdhash: "05")
        #expect(unseen.count == 1 && unseen[0].process.matches(app: program, via: nil))
    }
}
