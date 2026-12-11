import Foundation
import Testing
@testable import GuardDogKit

/// Profiles, groups, blocklists, networks, ended rules, several changes at once and backups, as the filter decides by
/// them.
struct OrganizingTests {
    typealias F = RuleFixtures
    let clock = TestClock()
    let environment = FixedEnvironment(bootSession: "boot-1", sessions: [501: LoginSession(userID: 501, sessionID: "257")])

    func core(_ rules: [Rule] = [], library: RuleLibrary = RuleLibrary(), mode: FilterMode = .ask,
              unknownNetwork: UnknownNetworkAction = .nothing) -> FilterCore {
        let clock = clock
        return FilterCore(rules: rules, settings: FilterSettings(mode: mode, hasChosenMode: true, unknownNetwork: unknownNetwork), library: library,
                          environment: environment, clock: { clock.now })
    }

    let presenting = Profile(name: "Presenting", mode: .denySilently, created: RuleFixtures.t0)
    let travel = Profile(name: "Travel", created: RuleFixtures.t0)

    // MARK: Profiles

    @Test("a profile's rules apply only while it's on; rules in no profile apply in every one")
    func profileRules() throws {
        var inTravel = F.rule(.program(ProgramMatch(identity: F.safari)), .hosts(["www.example.com"]), action: .deny)
        inTravel.profileID = travel.id
        let everywhere = F.rule(.program(ProgramMatch(identity: F.safari)), .any, action: .allow)
        let core = core([inTravel, everywhere], library: RuleLibrary(profiles: [presenting, travel]))
        #expect(core.decide(F.flow(), presenter: .helper) == .allow(FlowVerdict(.allowed, .rule, rule: everywhere.id)))
        try core.activateProfile(travel.id)
        #expect(core.currentSettings.activeProfileID == travel.id)
        #expect(core.decide(F.flow(), presenter: .helper) == .deny(FlowVerdict(.denied, .rule, rule: inTravel.id)))
        try core.activateProfile(presenting.id)
        #expect(core.decide(F.flow(), presenter: .helper) == .allow(FlowVerdict(.allowed, .rule, rule: everywhere.id)))
        try core.activateProfile(nil)
        #expect(core.currentSettings.activeProfileID == nil)
        #expect(throws: FilterCoreError.self) { try core.activateProfile(UUID()) }
    }

    @Test("a profile's mode applies while it's on, and what it decides silently stays in it: catches denials leaking into every profile")
    func profileMode() throws {
        let core = core(library: RuleLibrary(profiles: [presenting]))
        guard case .pause = core.decide(F.flow(), presenter: .helper) else { Issue.record("not asked"); return }
        try core.activateProfile(presenting.id)
        #expect(core.mode == .denySilently)
        #expect(core.currentAlerts.isEmpty, "the waiting alert was decided as the profile's mode decides")
        guard case let .deny(verdict) = core.decide(F.flow(host: "other.example.net"), presenter: .helper) else { Issue.record("not denied"); return }
        #expect(verdict.reason == .silentMode)
        let made = try #require(core.currentRules.first { $0.id == verdict.ruleID })
        #expect(made.profileID == presenting.id && made.needsReview)
        try core.activateProfile(nil)
        #expect(core.mode == .ask)
        guard case .pause = core.decide(F.flow(host: "other.example.net"), presenter: .helper) else { Issue.record("the profile's denial leaked"); return }
    }

    @Test("the mode set in Settings stays when the profile that's on has none, and changing settings never changes the profile")
    func settingsKeepProfile() throws {
        let core = core(library: RuleLibrary(profiles: [travel]), mode: .allowSilently)
        try core.activateProfile(travel.id)
        #expect(core.mode == .allowSilently)
        var settings = core.currentSettings
        settings.activeProfileID = nil
        settings.mode = .ask
        core.setSettings(settings)
        #expect(core.currentSettings.activeProfileID == travel.id && core.mode == .ask)
    }

    @Test("an answer goes in the profile it names, or in every profile")
    func answerInProfile() throws {
        let core = core(library: RuleLibrary(profiles: [travel]))
        try core.activateProfile(travel.id)
        guard case let .pause(id, _) = core.decide(F.flow(), presenter: .helper) else { Issue.record("not held"); return }
        try core.answer(AlertAnswer(alertID: id, action: .allow, remote: .domain("example.com"), profileID: travel.id))
        #expect(core.currentRules.first?.profileID == travel.id)
        guard case let .pause(other, _) = core.decide(F.flow(host: "x.example.net"), presenter: .helper) else { Issue.record("not held"); return }
        try core.answer(AlertAnswer(alertID: other, action: .allow, remote: .host("x.example.net"), profileID: nil))
        #expect(core.currentRules.last?.profileID == nil)
    }

    @Test("deleting a profile deletes its rules, turns it off, and networks that turned it on do nothing")
    func deleteProfile() throws {
        var rule = F.rule()
        rule.profileID = travel.id
        let network = KnownNetwork(id: "a4:2b:b0:12:34:56", name: "Home", action: .activate(travel.id))
        let core = core([rule, F.rule(.any)], library: RuleLibrary(profiles: [travel], networks: [network]))
        try core.activateProfile(travel.id)
        core.deleteProfile(travel.id)
        #expect(core.currentRules.count == 1 && core.currentSettings.activeProfileID == nil)
        #expect(core.currentLibrary.networks.first?.action == .nothing && core.currentLibrary.profiles.isEmpty)
        #expect(throws: FilterCoreError.self) { try core.addRules([rule]) }
    }

    // MARK: Blocklists

    func listed(_ core: FilterCore, _ entries: BlocklistContent, id: UUID = UUID()) throws {
        try core.saveBlocklist(Blocklist(id: id, name: "List", subscription: Subscription(url: URL(string: "https://lists.example.net/a.txt")!)))
        core.subscriptionUpdated(id, content: .blocklist(entries), at: clock.now)
        #expect(core.needsBlocklistIndex)
        core.rebuildBlocklistIndex()
        #expect(!core.needsBlocklistIndex)
    }

    @Test("a blocklist entry denies like a normal deny rule for any process: it beats an app allowed everywhere")
    func blocklistBeatsAppWide() throws {
        let appWide = F.rule(.program(ProgramMatch(identity: F.safari)), .any, action: .allow, direction: .both)
        let core = core([appWide])
        try listed(core, BlocklistContent(domains: ["example.com"]))
        #expect(core.decide(F.flow(), presenter: .helper) == .deny(FlowVerdict(.denied, .blocklist, entry: "example.com")))
        #expect(core.decide(F.flow(host: "www.example.org"), presenter: .helper) == .allow(FlowVerdict(.allowed, .rule, rule: appWide.id)))
        #expect(core.blocklistEntries(BlocklistEntryQuery()).entries.first?.useCount == 1)
    }

    @Test("each list counts the connections it names that a blocklist denied, and those no other list named; all count once")
    func blocklistTotals() throws {
        let core = core()
        let domains = UUID(), hosts = UUID()
        try listed(core, BlocklistContent(domains: ["example.com"]), id: domains)
        try listed(core, BlocklistContent(hosts: ["www.example.com"]), id: hosts)
        #expect(core.blocklistTotals() == BlocklistTotals())
        // The exact name decides, but the domain's list names it too.
        #expect(core.decide(F.flow(), presenter: .helper) == .deny(FlowVerdict(.denied, .blocklist, entry: "www.example.com")))
        #expect(core.decide(F.flow(host: "mail.example.com"), presenter: .helper) == .deny(FlowVerdict(.denied, .blocklist, entry: "example.com")))
        clock.advance(60)
        #expect(core.decide(F.flow(host: "mail.example.com"), presenter: .helper) == .deny(FlowVerdict(.denied, .blocklist, entry: "example.com")))
        let totals = core.blocklistTotals()
        #expect(totals.denied == 3 && totals.lastDenied == clock.now)
        #expect(totals.lists == [BlocklistUse(list: domains, count: 3, alone: 2, last: clock.now),
                                 BlocklistUse(list: hosts, count: 1, alone: 0, last: RuleFixtures.t0)])
        #expect(core.takeChanges().listUse == totals.lists)
        #expect(core.takeChanges().listUse == nil)
        core.deleteBlocklist(hosts)
        #expect(core.blocklistTotals().lists.map(\.list) == [domains])
        #expect(core.takeChanges().listUse?.map(\.list) == [domains])
    }

    @Test("a list counts a connection it names by its address, and a lookup Settings ▸ DNS blocked")
    func blocklistTotalsByAddress() throws {
        let clock = clock
        let core = FilterCore(rules: [], settings: FilterSettings(mode: .ask, hasChosenMode: true, dns: DNSSettings(isOn: true, blocksListedNames: true)),
                              environment: environment, clock: { clock.now })
        let names = UUID(), addresses = UUID()
        try listed(core, BlocklistContent(domains: ["example.com"]), id: names)
        try listed(core, BlocklistContent(addresses: ["203.0.113.0/24"]), id: addresses)
        // The network ranks above the domain, and decides; the names' list names it too.
        let network = CoreDecision.deny(FlowVerdict(.denied, .blocklist, entry: "203.0.113.0/24"))
        #expect(core.decide(F.flow(address: "203.0.113.7"), presenter: .helper) == network)
        #expect(core.decide(F.flow(host: "www.example.org", address: "203.0.113.8"), presenter: .helper) == network)
        #expect(core.dnsBlock("ads.example.com", app: nil) == "example.com")
        let totals = core.blocklistTotals()
        #expect(totals.denied == 3)
        #expect(totals.use(of: names).map { [$0.count, $0.alone] } == [2, 1])
        #expect(totals.use(of: addresses).map { [$0.count, $0.alone] } == [2, 1])
    }

    @Test("lists' totals from before GuardDog kept them are worked out once from the entries' use, against the lists as they are")
    func blocklistTotalsSeeded() throws {
        let clock = clock
        let use = ["www.example.com": BlocklistEntryUse(count: 4, last: F.t0), "ads.example.net": BlocklistEntryUse(count: 2, last: F.t0 + 60)]
        let id = UUID()
        // As when the filter starts: the lists are there, and their entries are filed a moment later.
        let library = RuleLibrary(blocklists: [Blocklist(id: id, name: "List", subscription: Subscription(url: URL(string: "https://lists.example.net/a.txt")!))])
        let seeded = FilterCore(rules: [], settings: FilterSettings(), library: library, entryUse: use, environment: environment, clock: { clock.now })
        seeded.subscriptionUpdated(id, content: .blocklist(BlocklistContent(domains: ["example.com"])), at: clock.now)
        seeded.rebuildBlocklistIndex()
        #expect(seeded.blocklistTotals() == BlocklistTotals(lists: [BlocklistUse(list: id, count: 4, alone: 4, last: F.t0)], denied: 6,
                                                             lastDenied: F.t0 + 60))
        #expect(seeded.takeChanges().listUse?.count == 1)
        // Kept already, even with nothing in it: nothing is worked out again.
        let kept = FilterCore(rules: [], settings: FilterSettings(), entryUse: use, listUse: [], environment: environment, clock: { clock.now })
        try listed(kept, BlocklistContent(domains: ["example.com"]), id: id)
        #expect(kept.blocklistTotals().lists.isEmpty)
        // No list when GuardDog starts: a list added later doesn't take the old entries' denials.
        let none = FilterCore(rules: [], settings: FilterSettings(), entryUse: use, environment: environment, clock: { clock.now })
        #expect(none.takeChanges().listUse == [])
        try listed(none, BlocklistContent(domains: ["example.com"]), id: id)
        #expect(none.blocklistTotals().lists.isEmpty && none.blocklistTotals().denied == 6)
    }

    @Test("an exception: a rule for the exact host, a high-priority rule, or the app's own rule for the same domain beats the list")
    func blocklistExceptions() throws {
        let host = F.rule(.program(ProgramMatch(identity: F.safari)), .hosts(["www.example.com"]), action: .allow)
        let high = F.rule(.program(ProgramMatch(identity: F.mail)), .any, action: .allow, priority: .high)
        let sameDomain = F.rule(.program(ProgramMatch(identity: F.terminal)), .domains(["example.com"]), action: .allow)
        let core = core([host, high, sameDomain])
        try listed(core, BlocklistContent(domains: ["example.com"]))
        #expect(core.decide(F.flow(), presenter: .helper) == .allow(FlowVerdict(.allowed, .rule, rule: host.id)))
        #expect(core.decide(F.flow(app: F.mail), presenter: .helper) == .allow(FlowVerdict(.allowed, .rule, rule: high.id)))
        #expect(core.decide(F.flow(app: F.terminal), presenter: .helper) == .allow(FlowVerdict(.allowed, .rule, rule: sameDomain.id)))
        #expect(core.decide(F.flow(app: F.syncTool), presenter: .helper) == .deny(FlowVerdict(.denied, .blocklist, entry: "example.com")))
    }

    @Test("a blocklist decides waiting alerts, applies both ways to addresses, and not while the filter is off or the list is")
    func blocklistReach() throws {
        let core = core()
        guard case .pause = core.decide(F.flow(host: "ads.example.net"), presenter: .helper) else { Issue.record("not held"); return }
        let id = UUID()
        try listed(core, BlocklistContent(domains: ["ads.example.net"], addresses: ["192.0.2.0/24"]), id: id)
        #expect(core.currentAlerts.isEmpty, "the alert was decided by the list")
        let incoming = F.flow(host: nil, address: "192.0.2.77", port: 22, direction: .incoming)
        #expect(core.decide(incoming, presenter: .helper) == .deny(FlowVerdict(.denied, .blocklist, entry: "192.0.2.0/24")))
        var list = try #require(core.currentLibrary.blocklist(id))
        list.isEnabled = false
        try core.saveBlocklist(list)
        core.rebuildBlocklistIndex()
        guard case .pause = core.decide(F.flow(host: "ads.example.net"), presenter: .helper) else { Issue.record("a list that's off still decides"); return }
    }

    @Test("turning an entry off lets connections to it through, in every list, and its use is counted per entry")
    func entryOff() throws {
        let allow = F.rule(.any, .any, action: .allow)
        let core = core([allow])
        try listed(core, BlocklistContent(domains: ["ads.example.net", "tracker.example.net"]))
        _ = core.decide(F.flow(host: "ads.example.net"), presenter: .helper)
        core.setEntries(["ads.example.net"], enabled: false)
        #expect(core.decide(F.flow(host: "ads.example.net"), presenter: .helper) == .allow(FlowVerdict(.allowed, .rule, rule: allow.id)))
        let page = core.blocklistEntries(BlocklistEntryQuery(search: "ads"))
        #expect(page.total == 1 && page.entries.first?.isEnabled == false && page.entries.first?.useCount == 1)
        #expect(core.blocklistEntries(BlocklistEntryQuery(onlyDisabled: true)).total == 1)
        core.setEntries(["ads.example.net"], enabled: true)
        #expect(core.currentLibrary.disabledEntries.isEmpty)
    }

    @Test("a subscription is due when never downloaded, when its interval passed, or an hour after a failure; Update Now forces it")
    func subscriptionsDue() throws {
        let core = core()
        let id = UUID()
        try core.saveBlocklist(Blocklist(id: id, name: "List", subscription: Subscription(url: URL(string: "https://lists.example.net/a.txt")!)))
        #expect(core.dueSubscriptions().map(\.id) == [id])
        core.subscriptionUpdated(id, content: .blocklist(BlocklistContent(domains: ["a.example.net"])), at: clock.now)
        #expect(core.dueSubscriptions().isEmpty)
        core.requestUpdate([])
        #expect(core.dueSubscriptions().map(\.id) == [id])
        #expect(core.dueSubscriptions().isEmpty, "asked for once")
        clock.advance(86_400)
        #expect(core.dueSubscriptions().count == 1)
        core.subscriptionFailed(id, reason: "The server didn’t answer.", at: clock.now)
        #expect(core.currentLibrary.blocklist(id)?.subscription?.lastError == "The server didn’t answer.")
        #expect(core.dueSubscriptions().isEmpty)
        clock.advance(3_600)
        #expect(core.dueSubscriptions().count == 1)
        let notices = core.drain().events.compactMap { if case let .notice(notice) = $0 { notice } else { nil } }
        #expect(notices.contains(.subscriptionFailed(name: "List", reason: "The server didn’t answer.")))
        #expect(notices.contains(.subscriptionUpdated(name: "List", entries: 1, rules: 0)))
    }

    @Test("only https addresses can be subscribed to")
    func httpsOnly() {
        let core = core()
        #expect(throws: FilterCoreError.self) {
            try core.saveBlocklist(Blocklist(name: "List", subscription: Subscription(url: URL(string: "http://lists.example.net/a.txt")!)))
        }
        #expect(throws: FilterCoreError.self) {
            try core.saveGroup(RuleGroup(name: "Team", kind: .remote, subscription: Subscription(url: URL(string: "ftp://example.net/x")!)))
        }
    }

    // MARK: Groups

    @Test("a group turned off takes its rules with it; GuardDog's own group can be turned off but not deleted")
    func groupsOff() throws {
        var grouped = F.rule(action: .deny)
        let group = RuleGroup(name: "Work")
        grouped.groupID = group.id
        let core = core([grouped], library: RuleLibrary(groups: [group]))
        #expect(core.currentLibrary.groups.contains { $0.id == FactoryGroups.macOSServicesID }, "the factory group is added")
        guard case .deny = core.decide(F.flow(), presenter: .helper) else { Issue.record("not denied"); return }
        var off = group
        off.isEnabled = false
        try core.saveGroup(off)
        guard case .pause = core.decide(F.flow(), presenter: .helper) else { Issue.record("a group that's off still decides"); return }
        #expect(throws: FilterCoreError.self) { try core.deleteGroup(FactoryGroups.macOSServicesID) }
        try core.deleteGroup(group.id)
        #expect(core.currentRules.isEmpty)
    }

    @Test("factory rules kept before groups existed are filed in theirs")
    func factoryMigration() {
        let old = FactoryRules.all(teamID: "TEAM").map { rule -> Rule in
            var rule = rule
            rule.groupID = nil
            return rule
        }
        let core = core(old)
        #expect(core.currentRules.filter { $0.groupID == FactoryGroups.macOSServicesID }.count == 2)
    }

    @Test("a remote group's rules: read-only, turned off one by one across updates, its allow rules ignored when asked: catches an update turning a rule back on")
    func remoteGroup() throws {
        let group = RuleGroup(name: "Team", kind: .remote, subscription: Subscription(url: URL(string: "https://rules.example.com/team.lsrules")!))
        let core = core(mode: .denySilently)
        try core.saveGroup(group)
        let file = try RuleFile.read(TestFiles.data("team.lsrules"))
        core.subscriptionUpdated(group.id, content: .group(file), at: clock.now)
        core.rebuildBlocklistIndex()
        let rules = core.currentRules.filter { $0.groupID == group.id }
        #expect(rules.count == file.rules.count && rules.allSatisfy { $0.origin == .subscription })
        #expect(core.currentLibrary.group(group.id)?.entryCount == 5)
        let safariPath = ProcessIdentity(signingID: "x", teamID: nil, signer: .apple, path: "/Applications/Safari.app/Contents/MacOS/Safari", cdhash: "1")
        let allowed = try #require(rules.first { $0.process.program?.identity.path == safariPath.path })
        #expect(core.decide(F.flow(app: safariPath, host: "www.example.org"), presenter: .helper)
                == .allow(FlowVerdict(.allowed, .rule, rule: allowed.id)))
        // Turned off, it stays off through the next download.
        var off = allowed
        off.isEnabled = false
        off.action = .deny
        try core.updateRules([off])
        let stored = try #require(core.currentRules.first { $0.id == allowed.id })
        #expect(!stored.isEnabled && stored.action == .allow, "only turned off, not changed")
        core.subscriptionUpdated(group.id, content: .group(file), at: clock.now)
        #expect(core.currentRules.first { $0.id == allowed.id }?.isEnabled == false)
        #expect(throws: FilterCoreError.subscribedRule) { try core.deleteRules([allowed.id]) }
        #expect(core.takeChanges().rules?.contains { $0.groupID == group.id } == false, "a remote group's rules aren't kept with this Mac's")
        // Its denied lists deny.
        #expect(core.decide(F.flow(host: "x.blocked.example.com"), presenter: .helper)
                == .deny(FlowVerdict(.denied, .blocklist, entry: "blocked.example.com")))
        // Ignoring its allow rules.
        var turnedOn = try #require(core.currentLibrary.group(group.id))
        turnedOn.disabledRules = []
        try core.saveGroup(turnedOn)
        var ignoring = turnedOn
        ignoring.ignoresAllowRules = true
        try core.saveGroup(ignoring)
        guard case .deny(let verdict) = core.decide(F.flow(app: safariPath, host: "www.example.org"), presenter: .helper),
              verdict.reason == .silentMode else { Issue.record("an ignored allow rule still decides"); return }
    }

    // MARK: Networks

    @Test("joining a known network turns on its profile, with a notice; an unknown one does what Settings says")
    func networks() throws {
        let home = KnownNetwork(id: "a4:2b:b0:12:34:56", name: "Home", action: .activate(nil))
        let cafe = KnownNetwork(id: "f0:9f:c2:aa:bb:cc", name: "Café", action: .activate(travel.id))
        let core = core(library: RuleLibrary(profiles: [travel], networks: [home, cafe]), unknownNetwork: .ask)
        core.noteNetwork(NetworkSighting(routerMAC: "F0:9F:C2:AA:BB:CC"))
        #expect(core.currentSettings.activeProfileID == travel.id && core.currentLibrary.currentNetworkID == cafe.id)
        core.noteNetwork(NetworkSighting(routerMAC: "a4:2b:b0:12:34:56"))
        #expect(core.currentSettings.activeProfileID == nil)
        _ = core.drain()
        core.noteNetwork(NetworkSighting(routerMAC: "0:1:2:3:4:5"))
        let notices = core.drain().events.compactMap { if case let .notice(notice) = $0 { notice } else { nil } }
        guard case let .newNetwork(network)? = notices.first else { Issue.record("no New Network notice"); return }
        #expect(network.id == "00:01:02:03:04:05" && network.name == "Network 04:05")
        core.noteWiFiName("Library Guest")
        #expect(core.currentLibrary.network(network.id)?.name == "Library Guest")
        var named = try #require(core.currentLibrary.network(network.id))
        named.action = .activate(travel.id)
        try core.saveNetwork(named)
        #expect(core.currentSettings.activeProfileID == travel.id, "set for the network the Mac is on: it applies now")
        core.forgetNetworks([network.id])
        #expect(core.currentLibrary.currentNetworkID == nil && core.currentLibrary.networks.count == 2)
    }

    @Test("an unknown network can turn a profile on by itself, and does again when it's joined later")
    func unknownActivates() {
        let core = core(library: RuleLibrary(profiles: [travel]), unknownNetwork: .activate(travel.id))
        core.noteNetwork(NetworkSighting(routerMAC: "02:00:00:00:00:01"))
        #expect(core.currentSettings.activeProfileID == travel.id)
        #expect(core.currentLibrary.networks.first?.action == .activate(travel.id))
        core.noteNetwork(nil)
        #expect(core.currentLibrary.currentNetworkID == nil)
    }

    @Test("router addresses are written one way: catches the same network seen twice")
    func macAddresses() {
        #expect(KnownNetwork.normalizedMAC("A4:2B:B0:1:2:3") == "a4:2b:b0:01:02:03")
        #expect(KnownNetwork.normalizedMAC("00:00:00:00:00:00") == nil)
        #expect(KnownNetwork.normalizedMAC("ff:ff:ff:ff:ff:ff") == nil)
        #expect(KnownNetwork.normalizedMAC("a4:2b:b0:12:34") == nil)
        #expect(KnownNetwork.normalizedMAC("a4:2b:b0:12:34:zz") == nil)
    }

    // MARK: Ended rules and several changes

    @Test("a temporary rule that ends is kept for a while, and can be brought back for good")
    func endedRules() throws {
        let timed = F.rule(lifetime: .until(F.t0 + 60))
        let core = core([timed])
        clock.advance(61)
        core.tick()
        #expect(core.currentRules.isEmpty && core.currentEnded.map(\.id) == [timed.id])
        #expect(core.takeChanges().ended?.count == 1)
        try core.restoreEnded([timed.id])
        #expect(core.currentRules.first?.lifetime == .forever && core.currentEnded.isEmpty)
    }

    @Test("several changes happen together, or not at all")
    func changes() throws {
        let keep = F.rule(.any, .hosts(["a.example.net"]))
        let core = core([keep])
        let group = RuleGroup(name: "Imported")
        var added = F.rule(.any, .hosts(["b.example.net"]))
        added.groupID = group.id
        try core.change(RuleChanges(groups: [group], add: [added], delete: [keep.id]))
        #expect(core.currentRules.map(\.groupID) == [group.id] && core.currentLibrary.group(group.id) != nil)
        let bad = F.rule(.any, .addresses(["not an address"]))
        let before = core.currentLibrary
        #expect(throws: FilterCoreError.self) {
            try core.change(RuleChanges(groups: [RuleGroup(name: "Second")], add: [bad], delete: core.currentRules.map(\.id)))
        }
        #expect(core.currentRules.count == 1 && core.currentLibrary == before)
    }

    // MARK: Backups

    @Test("a backup restores the rules, the library and the settings; subscriptions download again")
    func backupRestore() throws {
        var rule = F.rule(action: .deny)
        rule.profileID = travel.id
        let list = Blocklist(name: "List", subscription: Subscription(url: URL(string: "https://lists.example.net/a.txt")!, lastUpdated: F.t0,
                                                                         lastChecked: F.t0), created: F.t0)
        let core = core([rule], library: RuleLibrary(profiles: [travel], blocklists: [list]))
        try core.activateProfile(travel.id)
        let backup = core.backup(appVersion: "1.0.0 (1)")
        let read = try FilterBackup.read(backup.encoded())
        #expect(read == backup)

        let other = self.core()
        other.restore(read)
        #expect(other.currentRules.contains { $0.id == rule.id })
        #expect(other.currentSettings.activeProfileID == travel.id && other.currentLibrary.profiles == [travel])
        #expect(other.dueSubscriptions().map(\.id) == [list.id], "its blocklist downloads again")
        #expect(throws: BackupError.notABackup) { try FilterBackup.read(Data(#"{"format":"x","version":1}"#.utf8)) }
    }

    @Test("the filter's own backups: one a day, the newest seven kept, read back by name only")
    func backupStore() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = BackupStore(directory: folder)
        let backup = core().backup(appVersion: "1")
        for day in 0..<9 { try store.write(backup, now: F.t0 + Double(day) * 86_400) }
        #expect(store.hasBackup(on: F.t0 + 8 * 86_400))
        let list = store.list()
        #expect(list.count == 7 && list.first?.name.hasPrefix("GuardDog 2023-11-22") == true)
        #expect(try store.read(list[0].name) == backup)
        #expect(throws: BackupError.noSuchBackup) { try store.read("../rules.json") }
    }

    @Test("before a restore: what was in place is kept apart, listed first, and never pushes out a daily backup")
    func beforeRestore() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = BackupStore(directory: folder)
        let daily = core().backup(appVersion: "1")
        for day in 0..<7 { try store.write(daily, now: F.t0 + Double(day) * 86_400) }
        let before = core([F.rule(.any, .hosts(["kept.example"]), action: .deny)]).backup(appVersion: "1")
        try store.writeBeforeRestore(before)
        try store.write(daily, now: F.t0 + 7 * 86_400)
        let list = store.list()
        #expect(list.count == 8 && list.filter { !$0.isBeforeRestore }.count == BackupStore.kept)
        #expect(list.first?.isBeforeRestore == true && list.first?.name == BackupStore.beforeRestoreName)
        #expect(try store.read(BackupStore.beforeRestoreName) == before)
        try store.writeBeforeRestore(daily)
        #expect(store.list().filter(\.isBeforeRestore).count == 1, "the next restore replaces it")
        #expect(try store.read(BackupStore.beforeRestoreName) == daily)
    }
}

/// Rule files and the rules' upkeep.
struct RuleFileTests {
    typealias F = RuleFixtures

    @Test("rules written in the shared format read back as they were, by path; what the format can't hold is left out with why")
    func sharedExport() throws {
        let profile = UUID()
        let terminal = Rule(process: .program(ProgramMatch(identity: F.terminal, via: F.curl)), direction: .both, remote: .domains(["example.com"]),
                            ports: PortSet(parsing: "80, 443, 8000-8100")!, transport: .tcp, action: .deny, priority: .high, isEnabled: false,
                            notes: "No fetching.", created: F.t0)
        let rules = [
            F.rule(.any, .hosts(["ads.example.net"]), action: .deny),
            terminal,
            F.rule(.program(ProgramMatch(identity: F.mail)), .localNetwork, action: .ask, direction: .incoming),
            F.rule(.program(ProgramMatch(identity: F.safari)), .addresses(["192.0.2.0/24"]), action: .allow, transport: .udp),
            F.rule(.macOSServices, action: .allow),
            F.rule(.any, action: .allow, lifetime: .until(F.t0 + 300)),
            F.rule(.any, .bonjour, action: .playSound),
            Rule(process: .any, action: .deny, created: F.t0, profileID: profile),
        ]
        let (data, skipped) = try RuleFile.exportShared(rules, name: "Exported", description: "From GuardDog.")
        #expect(skipped.count == 4, "\(skipped)")
        #expect(skipped.contains { $0.contains("isn’t a process the format has") } && skipped.contains { $0.contains("temporary") })
        let file = try RuleFile.read(data, now: F.t0)
        #expect(file.name == "Exported" && file.description == "From GuardDog." && file.skipped.isEmpty)
        #expect(file.rules.count == 5, "the rule for both directions is written twice")
        let read = file.rules.filter { $0.process.program?.identity.path == F.terminal.path }
        #expect(Set(read.map(\.direction)) == [.outgoing, .incoming])
        for rule in read {
            #expect(rule.process.program?.via?.path == F.curl.path && rule.process.program?.checksIdentity == false)
            #expect(rule.remote == .domains(["example.com"]) && rule.ports == terminal.ports && rule.transport == .tcp)
            #expect(rule.action == .deny && rule.priority == .high && !rule.isEnabled && rule.notes == "No fetching.")
        }
        #expect(file.rules.contains { $0.process == .any && $0.remote == .hosts(["ads.example.net"]) && $0.action == .deny })
        #expect(file.rules.contains { $0.remote == .localNetwork && $0.direction == .incoming && $0.action == .ask })
        #expect(file.rules.contains { $0.remote == .addresses(["192.0.2.0/24"]) && $0.transport == .udp })
    }

    @Test("the shared JSON rule-group format: every key read, one rule per kind of remote, what can't be read skipped with why")
    func sharedFormat() throws {
        let file = try RuleFile.read(TestFiles.data("team.lsrules"), now: F.t0)
        #expect(file.name == "Example Team Rules" && file.description == "Rules the example team shares.")
        #expect(file.rules.count == 7)
        #expect(file.skipped.count == 3)
        let safari = file.rules[0]
        #expect(safari.process.program?.identity.path == "/Applications/Safari.app/Contents/MacOS/Safari")
        #expect(safari.process.program?.checksIdentity == false && safari.remote == .domains(["example.com", "example.org"]))
        #expect(safari.action == .allow && safari.direction == .outgoing && safari.origin == .imported)
        let curl = file.rules[1]
        #expect(curl.process.program?.via?.path == "/usr/bin/ssh" && curl.process.program?.identity.signer == .apple)
        #expect(curl.remote == .hosts(["a.example.net", "b.example.net"]) && curl.ports == .single(443) && curl.transport == .tcp)
        #expect(curl.action == .deny && curl.priority == .high && curl.notes == "No fetching.")
        let mail = file.rules[2]
        #expect(mail.direction == .incoming && mail.remote == .localNetwork && mail.action == .ask && !mail.isEnabled)
        let any = file.rules[3]
        #expect(any.process == .any && any.remote == .addresses(["203.0.113.0/24", "198.51.100.1-198.51.100.9"]) && any.ports == .single(8000))
        #expect(file.rules[4].remote == .hosts(["x.example.com"]) && file.rules[5].remote == .domains(["y.example.com"]))
        #expect(file.deniedDomains == ["blocked.example.com", "also-blocked.example.com"] && file.deniedAddresses == ["192.0.2.50", "10.1.2.3"])
        #expect(throws: RuleFileError.notJSON) { try RuleFile.read(Data("hello".utf8)) }
        #expect(throws: RuleFileError.noRules) { try RuleFile.read(Data(#"{"rules": [{"process": "any", "action": "nope"}]}"#.utf8)) }
    }

    @Test("GuardDog's own rule file keeps every field, with new identifiers on import, and skips rules tied to this Mac's session")
    func ownFormat() throws {
        var rules = SampleTraffic.rules(now: F.t0)
        rules[1].notes = "Mail’s servers"
        rules.append(F.rule(lifetime: .untilRestart(bootSession: "b")))
        let data = try RuleFile.export(rules, name: "Mine", description: "All of them", now: F.t0)
        let read = try RuleFile.read(data, now: F.t0 + 10)
        #expect(read.name == "Mine" && read.description == "All of them")
        #expect(read.rules.count == rules.count - 1 && read.skipped.count == 1)
        #expect(Set(read.rules.map(\.id)).isDisjoint(with: rules.map(\.id)))
        #expect(read.rules.map(RuleMerge.key) == rules.dropLast().map(RuleMerge.key))
        #expect(read.rules[1].notes == "Mail’s servers" && read.rules.allSatisfy { $0.useCount == 0 && $0.origin != .factory })
    }

    @Test("merging: replace takes the place of what's there; prefer imported changes the rules alike; prefer existing only adds")
    func merge() {
        let there = F.rule(.any, .hosts(["a.example.net"]), action: .allow)
        let other = F.rule(.any, .hosts(["b.example.net"]), action: .allow)
        let factory = Rule(process: .macOSServices, action: .allow, origin: .factory)
        var alike = F.rule(.any, .hosts(["A.example.net"]), action: .deny)
        alike.notes = "imported"
        let new = F.rule(.any, .hosts(["c.example.net"]), action: .deny)
        let replace = RuleMerge.merge(existing: [there, other, factory], imported: [alike, new], policy: .replace)
        #expect(Set(replace.delete) == [there.id, other.id] && replace.add.count == 2 && replace.update.isEmpty)
        let preferImported = RuleMerge.merge(existing: [there, other], imported: [alike, new, new], policy: .preferImported)
        #expect(preferImported.update.map(\.id) == [there.id] && preferImported.update.first?.action == .deny)
        #expect(preferImported.update.first?.notes == "imported" && preferImported.add.map(\.id) == [new.id] && preferImported.delete.isEmpty)
        let preferExisting = RuleMerge.merge(existing: [there, other], imported: [alike, new], policy: .preferExisting)
        #expect(preferExisting.update.isEmpty && preferExisting.add.map(\.id) == [new.id])
    }

    @Test("a subscribed group's rules keep their identifiers while they don't change")
    func stableIDs() throws {
        let group = RuleGroup(name: "Team", kind: .remote)
        let file = try RuleFile.read(TestFiles.data("team.lsrules"))
        let first = RuleFile.subscribedRules(file, group: group)
        let again = RuleFile.subscribedRules(try RuleFile.read(TestFiles.data("team.lsrules")), group: group)
        #expect(first.map(\.id) == again.map(\.id))
        #expect(RuleFile.subscribedRules(file, group: RuleGroup(name: "Other", kind: .remote)).map(\.id) != first.map(\.id))
    }

    // MARK: Upkeep

    @Test("redundant rules: covered by a broader rule that does the same, with nothing between; the older of two alike")
    func redundant() {
        let app = ProcessMatch.program(ProgramMatch(identity: F.safari))
        let broad = F.rule(app, .any, action: .allow)
        let narrow = F.rule(app, .domains(["example.com"]), action: .allow)
        let host = F.rule(app, .hosts(["www.example.com"]), action: .allow)
        #expect(RuleMaintenance.redundant([broad, narrow, host]) == [narrow.id: broad.id, host.id: broad.id])
        // A rule denying something between them keeps the narrow ones.
        let deny = F.rule(.any, .domains(["example.com"]), action: .deny)
        #expect(RuleMaintenance.redundant([broad, narrow, deny])[narrow.id] == nil)
        // So does a blocklist listing it.
        #expect(RuleMaintenance.redundant([broad, narrow], isBlocklisted: { $0 == .domains(["example.com"]) }).isEmpty)
        // A high-priority rule always outranks it.
        let high = F.rule(app, .any, action: .allow, priority: .high)
        #expect(RuleMaintenance.redundant([high, narrow, deny])[narrow.id] == high.id)
        // Two alike: only the older goes.
        let twin = F.rule(app, .domains(["example.com"]), action: .allow, created: F.t0 + 5)
        #expect(RuleMaintenance.redundant([narrow, twin]) == [narrow.id: twin.id])
        // Not covered: other ports, another direction, a temporary broad rule, another profile.
        #expect(RuleMaintenance.redundant([F.rule(app, .any, ports: .single(443)), narrow]).isEmpty)
        #expect(RuleMaintenance.redundant([F.rule(app, .any, direction: .incoming), narrow]).isEmpty)
        #expect(RuleMaintenance.redundant([F.rule(app, .any, lifetime: .until(F.t0 + 60)), narrow]).isEmpty)
        var inProfile = broad
        inProfile.profileID = UUID()
        #expect(RuleMaintenance.redundant([inProfile, narrow]).isEmpty)
    }

    @Test("unused for three months; rules for programs whose code changed; rules without an identity check")
    func upkeep() {
        let now = F.t0 + 100 * 86_400
        let old = F.rule(created: F.t0)
        var used = F.rule(created: F.t0)
        used.lastUsed = now - 86_400
        #expect(RuleMaintenance.unused([old, used], now: now).map(\.id) == [old.id])
        var changed = F.syncTool
        changed.cdhash = "beef"
        let rule = F.rule(.program(ProgramMatch(identity: F.syncTool)))
        let mismatches = RuleMaintenance.identityMismatches([rule, F.rule()], seen: [changed, F.safari])
        #expect(mismatches.map(\.rule.id) == [rule.id] && mismatches.first?.current == changed)
        let unchecked = F.rule(.program(ProgramMatch(identity: F.syncTool, checksIdentity: false)))
        #expect(RuleMaintenance.withoutIdentityCheck([rule, unchecked]).map(\.id) == [unchecked.id])
    }
}
