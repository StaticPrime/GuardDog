import Foundation
import Testing
@testable import GuardDogKit

/// Moving from another firewall: its backup read into GuardDog's rules, groups, lists and settings, and merged with
/// what GuardDog has. The backup is made up (Fixtures/backup.lsbackup), in the shape those backups have.
struct MigrationTests {
    typealias F = RuleFixtures

    static let catalog = [CatalogEntry(id: "example-light", name: "Example Light", maintainer: "Example", category: "Ads", description: "",
                                       format: .domains, approxEntries: 1_000,
                                       url: URL(string: "https://raw.githubusercontent.com/example-lists/dns-lists/main/wildcard/light-onlydomains.txt")!,
                                       license: "GPL-3.0")]

    /// Someone whose account isn't the backup's: user 502, "tester", at home in /Users/tester.
    static func context(accounts: [String: UInt32] = [:]) -> MigrationContext {
        MigrationContext(userID: 502, userName: "tester", home: "/Users/tester", catalog: catalog, now: F.t0, accountID: { accounts[$0] })
    }

    static func migration(accounts: [String: UInt32] = [:]) throws -> Migration {
        try Migration.read(TestFiles.data("backup.lsbackup"), context: context(accounts: accounts))
    }

    static func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    func rule(_ migration: Migration, _ test: (Rule) -> Bool) throws -> Rule {
        let found = migration.rules.first(where: test)
        return try #require(found)
    }

    // MARK: Reading

    @Test("rules: programs by signature or path, the process they connect through, every remote, port and protocol, who, review and dates")
    func rules() throws {
        let migration = try Self.migration()
        #expect(migration.rules.count == 9)
        #expect(migration.rules.allSatisfy { $0.origin == .imported && $0.lifetime == .forever })

        let editor = try rule(migration) { $0.remote == .domains(["example.com"]) }
        let program = try #require(editor.process.program)
        #expect(program.identity.key == "ABCDE12345:com.example.Editor" && program.identity.signer == .developerID && program.checksIdentity)
        #expect(editor.action == .allow && editor.needsReview && editor.owner == .user(502))
        #expect(editor.created == Self.date("2025-02-01T10:00:00Z") && editor.modified == Self.date("2025-02-02T10:00:00Z"))

        // Known by its signature, connecting through a program a package manager keeps, known by its path.
        let throughPython = try #require(migration.rules.first { $0.process.program?.via != nil }?.process.program)
        #expect(throughPython.checksIdentity && throughPython.viaChecksIdentity == false && !throughPython.checksViaIdentity)
        #expect(throughPython.via?.location == "/opt/homebrew/opt/python@3.13/bin/python3.13")

        let both = try rule(migration) { $0.direction == .both }
        #expect(both.remote == .hosts(["api.example.net"]) && both.ports == .single(443) && both.transport == .tcp)
        #expect(both.priority == .high && both.action == .deny && both.notes == "No phoning home." && !both.needsReview)
        #expect(both.process.program?.identity.path == "/Applications/Example.app/Contents/MacOS/Example")
        #expect(both.process.program?.checksIdentity == false)

        let signed = try rule(migration) { $0.process == .anySigned }
        #expect(signed.remote == .localNetwork && signed.owner == .system)
        let addresses = try rule(migration) { if case .addresses = $0.remote { true } else { false } }
        #expect(addresses.remote == .addresses(["192.0.2.0/24", "198.51.100.0/24", "203.0.113.5"]) && addresses.owner == .anyone)

        let workTools = try #require(migration.localGroups.first)
        let curl = try rule(migration) { $0.remote == .hosts(["downloads.example.org"]) }
        #expect(workTools.name == "Work Tools" && curl.groupID == workTools.id)
        let travel = try #require(migration.profiles.first)
        #expect(migration.profiles.count == 1 && travel.name == "Travel")
        #expect(try rule(migration) { $0.profileID != nil }.profileID == travel.id)

        let simulator = try rule(migration) { $0.process.program?.identity.isSimulator == true }
        #expect(simulator.process.program?.identity.path
                == "/Users/tester/Library/Developer/CoreSimulator/Devices/*/data/Containers/Bundle/Application/*/Example.app/Example")
        // The backup is one person's, whose account isn't here: their home folder is the importer's.
        let tool = try rule(migration) { $0.remote == .domains(["tool.example.com"]) }
        #expect(tool.process.program?.identity.path == "/Users/tester/Applications/Tool.app/Contents/MacOS/Tool" && !tool.isEnabled)
    }

    @Test("a person with an account here keeps it: their rules are that account's, and paths in their home stay")
    func accountHere() throws {
        let migration = try Self.migration(accounts: ["jappleseed": 503])
        #expect(migration.rules.filter { if case .user = $0.owner { true } else { false } }.allSatisfy { $0.owner == .user(503) })
        #expect(migration.rules.contains { $0.process.program?.identity.path == "/Users/jappleseed/Applications/Tool.app/Contents/MacOS/Tool" })
    }

    @Test("groups: GuardDog's own on or off as they were; lists to subscribe to, the catalog's known by any mirror; rule groups; local groups")
    func groupsAndLists() throws {
        let migration = try Self.migration()
        #expect(migration.factoryGroups == [FactoryGroups.macOSServicesID: false, FactoryGroups.iCloudServicesID: true])
        #expect(migration.blocklists.map(\.name) == ["Example Ads", "Example Light", "Moved List"])
        let ads = migration.blocklists[0]
        #expect(ads.subscription?.url.absoluteString == "https://lists.example.com/ads.txt" && ads.catalogID == nil && ads.format == .automatic)
        #expect(ads.isEnabled && ads.subscription?.interval == .daily)
        let light = migration.blocklists[1]
        #expect(light.catalogID == "example-light" && light.format == .domains && !light.isEnabled && light.subscription?.interval == .weekly)
        #expect(light.subscription?.url == Self.catalog[0].url)
        #expect(migration.blocklists[2].subscription?.url.absoluteString == "https://lists.example.com/old.txt")
        #expect(migration.blocklists[2].subscription?.interval == .hourly)
        let team = try #require(migration.remoteGroups.first)
        #expect(migration.remoteGroups.count == 1 && team.name == "Team Rules" && team.ignoresAllowRules && team.subscription?.interval == .hourly)
        #expect(migration.disabledEntries == ["ads.example.com", "tracker.example.net", "203.0.113.0/24", "10.1.0.0/16"])
    }

    @Test("settings: the mode, what needs an administrator, alerts, the menu bar and the Monitor; each kept where GuardDog keeps it")
    func settings() throws {
        let migration = try Self.migration()
        #expect(migration.settings == [
            .mode(.denySilently), .marksNewRulesForReview(true), .locksRules(false), .locksGlobalRules(true), .locksSwitching(false),
            .locksSettings(true), .allowsGUIScripting(true), .autoAnswerOff, .alertPreselectsActiveProfile(false),
            .confirmsWithReturnAndEscape(false), .showsMenuBarIcon(true), .showsLocalNetwork(true),
        ])
        #expect(migration.personalSettings.map(\.key) == ["alerts.confirmsWithReturnAndEscape", "menuBar.showsIcon", "monitor.showsLocalNetwork"])
        // Every key is a setting `guarddog settings` knows, kept where the setting says.
        for setting in migration.settings {
            let item = try #require(SettingsTable.item(setting.key), "\(setting.key)")
            #expect(item.storage == setting.storage)
        }
        var helper = HelperPreferences()
        var app = AppPreferences()
        app.showsLocalNetwork = false
        for setting in migration.personalSettings {
            setting.apply(to: &helper)
            setting.apply(to: &app)
        }
        #expect(!helper.confirmsWithReturnAndEscape && helper.showsIcon && app.showsLocalNetwork)
    }

    @Test("what's left out says why: rules that came with it, ended ones, kinds GuardDog lacks, unknown profiles, plain addresses, settings")
    func leftOut() throws {
        let migration = try Self.migration()
        let sentences = migration.leftOut.map(\.sentence)
        #expect(migration.leftOut.count == 11)
        #expect(sentences.contains { $0.hasPrefix("1 rule that came with the other firewall:") })
        #expect(sentences.contains { $0.hasPrefix("1 temporary rule that had ended:") })
        #expect(sentences.contains { $0.hasPrefix("Allow tcpdump to connect to raw network packets:") })
        #expect(sentences.contains { $0.hasPrefix("Deny nc to connect to any server:") && $0.contains("(254)") })
        #expect(sentences.contains { $0.hasPrefix("Deny Example to connect to any server:") && $0.contains("“Office”") })
        #expect(sentences.contains { $0.hasPrefix("Plain Text List:") && $0.contains("https") })
        #expect(sentences.contains { $0.hasPrefix("Deny any process to connect to a blocklist’s servers:") })
        #expect(sentences.contains { $0.hasPrefix("The network filter, which was off:") })
        #expect(sentences.contains { $0.hasPrefix("Encrypted DNS:") })
        #expect(sentences.contains { $0.hasPrefix("New blocklist entries to review:") })
        #expect(sentences.contains { $0.hasPrefix("1 network that switched profiles:") })
        #expect(Set(migration.leftOut.map(\.part)) == Set(Migration.Part.allCases))
    }

    @Test("a file that isn't another firewall's backup says what it is; a rule file with one in it is refused the same way")
    func notABackup() throws {
        let context = Self.context()
        #expect(throws: MigrationError.notJSON) { try Migration.read(Data("hello".utf8), context: context) }
        #expect(throws: MigrationError.notABackup) { try Migration.read(Data(#"{"hello": 1}"#.utf8), context: context) }
        #expect(throws: MigrationError.ruleFile) { try Migration.read(TestFiles.data("team.lsrules"), context: context) }
        let own = try FilterBackup(created: F.t0, appVersion: "1.0", rules: [], library: RuleLibrary(), settings: FilterSettings()).encoded()
        #expect(throws: MigrationError.guardDogBackup) { try Migration.read(own, context: context) }
        #expect(throws: RuleFileError.otherFirewallBackup) { try RuleFile.read(TestFiles.data("backup.lsbackup")) }
    }

    // MARK: Merging

    /// GuardDog as it might be when the backup comes: its own groups on, a group of the person's own named like the
    /// backup's, the catalog's list subscribed, and a rule about the same connections as one of the backup's.
    struct Current {
        let workTools = RuleGroup(name: "work tools", kind: .local, created: RuleFixtures.t0)
        let light = Blocklist(name: "Example Light", catalogID: "example-light", subscription: Subscription(url: MigrationTests.catalog[0].url),
                              created: RuleFixtures.t0)
        let alike = Rule(process: .any, remote: .addresses(["203.0.113.5", "198.51.100.0/24", "192.0.2.0/24"]), action: .allow, created: RuleFixtures.t0)
        let mine = Rule(process: .program(ProgramMatch(identity: RuleFixtures.safari)), action: .allow, created: RuleFixtures.t0)

        var backup: FilterBackup {
            var library = RuleLibrary(groups: [workTools], blocklists: [light])
            library.addFactoryGroups(now: RuleFixtures.t0)
            return FilterBackup(created: RuleFixtures.t0, appVersion: "1.0", rules: FactoryRules.all(teamID: nil, now: RuleFixtures.t0) + [alike, mine],
                                library: library, settings: FilterSettings(hasChosenMode: true))
        }
    }

    @Test("keeping what's there: new rules, groups and lists added; alike rules and lists left as they are; settings that differ set")
    func planKeep() throws {
        let migration = try Self.migration()
        let current = Current()
        let plan = migration.plan(into: current.backup, parts: Set(Migration.Part.allCases), policy: .preferExisting, now: F.t0 + 60)
        #expect(plan.rulesAdded == 8 && plan.rulesAlreadyThere == 1 && plan.rulesChanged == 0 && plan.rulesRemoved == 0 && plan.rulesToReview == 1)
        #expect(plan.backup.rules.first { $0.id == current.alike.id }?.action == .allow)
        // The person's own group of the same name takes the backup's rules.
        #expect(plan.groupsAdded.isEmpty && plan.backup.rules.contains { $0.remote == .hosts(["downloads.example.org"]) && $0.groupID == current.workTools.id })
        #expect(plan.profilesAdded == ["Travel"] && plan.groupsSwitched == ["macOS Services: off"])
        #expect(plan.backup.library.group(FactoryGroups.macOSServicesID)?.isEnabled == false)
        #expect(plan.blocklistsAdded == ["Example Ads", "Moved List"] && plan.listsAlreadyThere == ["Example Light"] && plan.listsSwitched.isEmpty)
        #expect(plan.subscriptionsAdded == ["Team Rules"] && plan.disabledEntriesAdded == 4)
        #expect(plan.settingsChanged == [.mode(.denySilently), .marksNewRulesForReview(true), .locksGlobalRules(true), .locksSettings(true),
                                         .allowsGUIScripting(true), .alertPreselectsActiveProfile(false)])
        #expect(plan.personalSettings.count == 3 && plan.backup.settings.mode == .denySilently && plan.backup.settings.security.locksSettings)
        #expect(plan.backup.created == F.t0 + 60 && !plan.changesNothing)
        #expect(plan.lines.contains("Adds 8 rules (1 to review)") && plan.lines.contains("Turns macOS Services: off"))
        #expect(plan.lines.contains("Subscribes to the blocklists Example Ads and Moved List"))
        // What's put in place reads back as GuardDog's own backup.
        #expect(try FilterBackup.read(plan.backup.encoded()) == plan.backup)
    }

    @Test("preferring the imported: alike rules do what the backup's did, and lists there are turned on or off as they were")
    func planPreferImported() throws {
        let current = Current()
        let plan = try Self.migration().plan(into: current.backup, parts: Set(Migration.Part.allCases), policy: .preferImported)
        #expect(plan.rulesChanged == 1 && plan.rulesAdded == 8 && plan.backup.rules.first { $0.id == current.alike.id }?.action == .deny)
        #expect(plan.listsSwitched == ["Example Light: off"] && plan.backup.library.blocklist(current.light.id)?.isEnabled == false)
    }

    @Test("replacing: GuardDog's own rules and groups go, the ones that come with it stay; only the parts chosen change")
    func planReplaceAndParts() throws {
        let migration = try Self.migration()
        let current = Current()
        let plan = migration.plan(into: current.backup, parts: [.rules], policy: .replace)
        #expect(plan.rulesRemoved == 2 && plan.rulesAdded == 9 && plan.groupsRemoved == ["work tools"] && plan.groupsAdded == ["Work Tools"])
        #expect(!plan.backup.rules.contains { $0.id == current.mine.id || $0.id == current.alike.id })
        #expect(plan.backup.rules.filter { $0.origin == .factory }.count == FactoryRules.all(teamID: nil).count)
        #expect(plan.blocklistsAdded.isEmpty && plan.backup.library.blocklists == current.backup.library.blocklists)
        #expect(plan.settingsChanged.isEmpty && plan.personalSettings.isEmpty && plan.backup.settings == current.backup.settings)

        let lists = migration.plan(into: current.backup, parts: [.lists], policy: .preferExisting)
        #expect(lists.rulesAdded == 0 && lists.backup.rules == current.backup.rules && lists.backup.library.profiles.isEmpty)
        #expect(lists.blocklistsAdded.count == 2 && lists.subscriptionsAdded == ["Team Rules"])
        let again = migration.plan(into: lists.backup, parts: [.lists], policy: .preferExisting)
        #expect(again.changesNothing && again.listsAlreadyThere.count == 4)
    }

    @Test("restored, the merged backup decides as the other firewall did")
    func restored() throws {
        let plan = try Self.migration().plan(into: Current().backup, parts: Set(Migration.Part.allCases), policy: .preferExisting)
        let clock = TestClock()
        let core = FilterCore(rules: [], settings: FilterSettings(hasChosenMode: true), library: RuleLibrary(),
                              environment: FixedEnvironment(bootSession: "boot-1", sessions: [:]), clock: { clock.now })
        core.restore(plan.backup)
        let example = RuleFile.pathIdentity("/Applications/Example.app/Contents/MacOS/Example")
        let denied = try #require(plan.backup.rules.first { $0.direction == .both })
        #expect(core.decide(F.flow(app: example, host: "api.example.net", user: 502), presenter: .helper)
                == .deny(FlowVerdict(.denied, .rule, rule: denied.id)))
        #expect(core.currentSettings.mode == .denySilently && core.currentLibrary.blocklists.count == 3)
    }

    // MARK: Names and addresses

    @Test("programs as the files name them: signatures, paths a package manager keeps, the Simulator, macOS services and any")
    func processNames() {
        func program(_ text: String, home: String? = "/Users/tester") -> (ProcessIdentity, Bool)? {
            if case let .success(.program(identity, checks)) = SharedProcessName.parse(text, home: home) { return (identity, checks) }
            return nil
        }
        #expect(program("identifier.APPLE/com.apple.configd").map { ($0.0.key, $0.0.signer, $0.1) } ?? ("", .unsigned, false)
                == ("apple:com.apple.configd", .apple, true))
        #expect(program("identifier.ABCDE12345/com.example.Editor")?.0.key == "ABCDE12345:com.example.Editor")
        #expect(program("path.opt/homebrew/Cellar/wget/*/bin/wget").map { ($0.0.location, $0.1) } ?? ("", true) == ("/opt/homebrew/opt/wget/bin/wget", false))
        #expect(program("~/bin/tool")?.0.path == "/Users/tester/bin/tool" && program("~/bin/tool", home: nil) == nil)
        #expect(program("/usr/bin/curl")?.0.signer == .apple && program("/Applications/X.app/Contents/MacOS/X")?.0.signer == .unsigned)
        #expect(SharedProcessName.parse("any", home: nil) == .success(.any) && SharedProcessName.parse(" ", home: nil) == .success(.any))
        #expect(SharedProcessName.parse("appGroup.macOS", home: nil) == .success(.macOSServices))
        for junk in ["identifier.ABCDE12345", "identifier./x", "appGroup.Games", "/usr/local/*/tool", "relative/tool", "iOSSimulator.Nope"] {
            #expect(throws: SharedNameError.self, "\(junk)") { try SharedProcessName.parse(junk, home: "/Users/tester").get() }
        }
        #expect(SharedProcessName.shortName("identifier.ABCDE12345/com.example.Editor") == "Editor")
        #expect(SharedProcessName.shortName("/Applications/Example.app/Contents/MacOS/Helper") == "Example")
        #expect(SharedProcessName.shortName("path.usr/bin/nc") == "nc" && SharedProcessName.shortName("appGroup.macOS") == "macOS services")
    }

    @Test("a program known by its signature can connect through one known by its path; any process can't connect through one")
    func throughAnother() throws {
        let editor = ProcessIdentity(signingID: "com.example.Editor", teamID: "ABCDE12345", signer: .developerID, path: "", cdhash: nil)
        let python = RuleFile.pathIdentity("/opt/homebrew/Cellar/python@3.13/*/bin/python3.13")
        let match = try SharedProcessName.match(process: .program(editor, checksIdentity: true), via: .program(python, checksIdentity: false)).get()
        let program = try #require(match.program)
        #expect(program.checksIdentity && program.viaChecksIdentity == false)
        let installed = ProcessIdentity(signingID: "com.example.Editor", teamID: "ABCDE12345", signer: .developerID,
                                        path: "/Applications/Editor.app/Contents/MacOS/Editor", cdhash: "aa")
        let newer = ProcessIdentity(signingID: "python3", teamID: nil, signer: .adHoc, path: "/opt/homebrew/Cellar/python@3.13/3.13.4/bin/python3.13",
                                    cdhash: "bb")
        let elsewhere = ProcessIdentity(signingID: "python3", teamID: nil, signer: .adHoc, path: "/usr/local/bin/python3.13", cdhash: "bb")
        #expect(match.matches(app: installed, via: newer) && !match.matches(app: installed, via: elsewhere) && !match.matches(app: installed, via: nil))
        // Both known the same way: nothing kept apart, so the rule stays as it always was.
        let same = try SharedProcessName.match(process: .program(python, checksIdentity: false), via: .program(python, checksIdentity: false)).get()
        #expect(same.program?.viaChecksIdentity == nil)
        // Which way the process it connects through is known tells rules apart.
        let helper = ProcessIdentity(signingID: "com.example.Helper", teamID: "ABCDE12345", signer: .developerID,
                                     path: "/Applications/Editor.app/Contents/Helpers/Helper", cdhash: nil)
        #expect(RuleMerge.key(Rule(process: .program(ProgramMatch(identity: editor, via: helper, viaChecksIdentity: false)), action: .allow))
                != RuleMerge.key(Rule(process: .program(ProgramMatch(identity: editor, via: helper)), action: .allow)))
        #expect(throws: SharedNameError.self) { try SharedProcessName.match(process: .any, via: .program(python, checksIdentity: false)).get() }
        #expect(try SharedProcessName.match(process: .any, via: .any, anySigned: true).get() == .anySigned)
    }

    @Test("addresses: the * shorthand and whole-network ranges as networks, other ranges and single addresses as they are")
    func addresses() {
        #expect(SharedAddresses.entry("192.0.2.*") == "192.0.2.0/24" && SharedAddresses.entry("10.*.*.*") == "10.0.0.0/8")
        #expect(SharedAddresses.entry("1.10.16.0-1.10.31.255") == "1.10.16.0/20")
        #expect(SharedAddresses.entry("1.10.16.0-1.10.31.254") == "1.10.16.0-1.10.31.254")
        #expect(SharedAddresses.entry(" 203.0.113.5 ") == "203.0.113.5" && SharedAddresses.entry("2001:db8::/32") == "2001:db8::/32")
        #expect(SharedAddresses.entry("2001:db8::-2001:db8::ffff") == "2001:db8::/112")
        for junk in ["*.*.*.*", "1.*.2.*", "1.2.3", "nonsense", "300.1.1.*"] { #expect(SharedAddresses.entry(junk) == nil, "\(junk)") }
    }

    @Test("a list's address: GitHub's mirrors of a file are the file, whatever the branch; elsewhere the host, path and query")
    func subscriptionAddresses() {
        let addresses = ["https://raw.githubusercontent.com/Example/Lists/main/hosts/ads.txt", "https://github.com/example/lists/raw/master/hosts/ads.txt",
                         "https://github.com/example/lists/blob/main/hosts/ads.txt", "https://cdn.jsdelivr.net/gh/example/lists@latest/hosts/ads.txt"]
        #expect(Set(addresses.map { SubscriptionAddress.canonical(URL(string: $0)!) }) == ["github:example/lists/hosts/ads.txt"])
        #expect(SubscriptionAddress.canonical(URL(string: "https://Lists.Example.com/serve.php?format=plain")!) == "lists.example.com/serve.php?format=plain")
    }

    @Test("rule files name programs by signature too, and rules for both directions")
    func ruleFileSignatures() throws {
        let json = #"""
        {"rules": [{"process": "identifier.ABCDE12345/com.example.Editor", "via": "/usr/bin/ssh", "remote": "any", "action": "allow",
                    "direction": "both"}]}
        """#
        let rule = try #require(RuleFile.read(Data(json.utf8)).rules.first)
        let program = try #require(rule.process.program)
        #expect(program.identity.key == "ABCDE12345:com.example.Editor" && program.checksIdentity && !program.checksViaIdentity)
        #expect(program.via?.path == "/usr/bin/ssh" && rule.direction == .both)
    }
}
