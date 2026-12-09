import Foundation
import Testing
@testable import GuardDogKit

/// Programs a package manager or the Simulator keeps, the iCloud Services group, and the groups setup makes for the
/// apps already on the Mac.
struct SetupGroupsTests {
    typealias F = RuleFixtures
    let clock = TestClock()
    let environment = FixedEnvironment(bootSession: "boot-1", sessions: [501: LoginSession(userID: 501, sessionID: "257")])

    func core(_ rules: [Rule] = [], library: RuleLibrary = RuleLibrary(), mode: FilterMode = .ask) -> FilterCore {
        let clock = clock
        return FilterCore(rules: rules, settings: FilterSettings(mode: mode, hasChosenMode: true), library: library,
                          environment: environment, clock: { clock.now })
    }

    static func tool(_ path: String, signer: SignerKind = .adHoc, cdhash: String = "aa") -> ProcessIdentity {
        ProcessIdentity(signingID: (path as NSString).lastPathComponent, teamID: nil, signer: signer, path: path, cdhash: cdhash)
    }

    static let hash = String(repeating: "a", count: 32)
    static let otherHash = String(repeating: "b", count: 32)

    @Test("the path that survives updates: Homebrew's opt link, a cask's version, the Nix package's name, the Simulator's folders")
    func stablePaths() {
        #expect(ProcessIdentity.stablePath(for: "/opt/homebrew/Cellar/wget/1.24.5/bin/wget") == "/opt/homebrew/opt/wget/bin/wget")
        #expect(ProcessIdentity.stablePath(for: "/usr/local/Cellar/python@3.12/3.12.4/Frameworks/Python.framework/Versions/3.12/bin/python3.12")
            == "/usr/local/opt/python@3.12/Frameworks/Python.framework/Versions/3.12/bin/python3.12")
        #expect(ProcessIdentity.stablePath(for: "/opt/homebrew/Caskroom/ngrok/3.14.0/ngrok") == "/opt/homebrew/Caskroom/ngrok/*/ngrok")
        #expect(ProcessIdentity.stablePath(for: "/nix/store/\(Self.hash)-curl-8.9.1-bin/bin/curl") == "/nix/store/*-curl/bin/curl")
        #expect(ProcessIdentity.stablePath(for: "/nix/store/\(Self.hash)-python3-3.12.4/bin/python3") == "/nix/store/*-python3/bin/python3")
        #expect(ProcessIdentity.stablePath(for: "/nix/store/\(Self.hash)-font-awesome-6.4.0/bin/x") == "/nix/store/*-font-awesome/bin/x")
        let simulated = "/Users/me/Library/Developer/CoreSimulator/Devices/0A1B/data/Containers/Bundle/Application/9F8E/Example.app/Example"
        #expect(ProcessIdentity.stablePath(for: simulated)
            == "/Users/me/Library/Developer/CoreSimulator/Devices/*/data/Containers/Bundle/Application/*/Example.app/Example")
        for path in ["/usr/bin/curl", "/opt/homebrew/bin/wget", "/opt/homebrew/Cellar/wget", "/nix/store/short-curl/bin/curl",
                     "/Applications/Safari.app/Contents/MacOS/Safari", "/nix/store/\(Self.hash)-curl"] {
            #expect(ProcessIdentity.stablePath(for: path) == nil, "\(path)")
        }
    }

    @Test("a Homebrew or Nix program keeps its rules across versions: catches an upgrade bringing an alert for every tool")
    func packageUpdates() {
        let old = Self.tool("/opt/homebrew/Cellar/wget/1.24.5/bin/wget", cdhash: "aa")
        let new = Self.tool("/opt/homebrew/Cellar/wget/1.25.0/bin/wget", cdhash: "bb")
        #expect(old.key == new.key && old.key == "path:/opt/homebrew/opt/wget/bin/wget")
        let nixOld = Self.tool("/nix/store/\(Self.hash)-curl-8.9.1-bin/bin/curl", signer: .unsigned)
        let nixNew = Self.tool("/nix/store/\(Self.otherHash)-curl-8.10.0-bin/bin/curl", signer: .unsigned, cdhash: "cc")
        #expect(nixOld.key == nixNew.key)
        // Anywhere else, ad-hoc code is its exact code; a broken signature always is.
        #expect(Self.tool("/usr/local/bin/tool", cdhash: "aa").key != Self.tool("/usr/local/bin/tool", cdhash: "bb").key)
        let broken = Self.tool("/opt/homebrew/Cellar/wget/1.25.0/bin/wget", signer: .invalid, cdhash: "dd")
        #expect(broken.key != old.key)

        let core = core([Rule(process: .program(ProgramMatch(identity: old)), remote: .any, action: .allow)])
        guard case .allow = core.decide(F.flow(app: new, host: "ftp.gnu.org"), presenter: .helper) else {
            Issue.record("the new version asks"); return
        }
        let pathOnly = FilterCore(rules: [Rule(process: .program(ProgramMatch(identity: old, checksIdentity: false)), action: .deny)],
                                  settings: FilterSettings(mode: .allowSilently, hasChosenMode: true), environment: environment)
        guard case .deny = pathOnly.decide(F.flow(app: new, host: "ftp.gnu.org"), presenter: .helper) else {
            Issue.record("a rule by path misses the new version"); return
        }
        guard case .pause = core.decide(F.flow(app: broken, host: "ftp.gnu.org"), presenter: .helper) else {
            Issue.record("a broken signature is let through"); return
        }
    }

    @Test("Simulator programs: their own keys, Any Simulator process covers them and nothing else, Any macOS process leaves them out")
    func simulator() throws {
        let runtime = "/Library/Developer/CoreSimulator/Volumes/iOS_22A3351/Library/Developer/CoreSimulator/Profiles/Runtimes/iOS 18.0.simruntime/Contents/Resources/RuntimeRoot"
        let daemon = ProcessIdentity(signingID: "com.apple.nsurlsessiond", teamID: nil, signer: .apple, path: runtime + "/usr/libexec/nsurlsessiond", cdhash: "1")
        let macDaemon = ProcessIdentity(signingID: "com.apple.nsurlsessiond", teamID: nil, signer: .apple, path: "/usr/libexec/nsurlsessiond", cdhash: "2")
        #expect(daemon.isSimulator && !macDaemon.isSimulator)
        #expect(daemon.key == "apple:com.apple.nsurlsessiond/simulator" && macDaemon.key == "apple:com.apple.nsurlsessiond")
        let app = Self.tool("/Users/me/Library/Developer/CoreSimulator/Devices/0A1B/data/Containers/Bundle/Application/9F8E/Example.app/Example")
        let reinstalled = Self.tool("/Users/me/Library/Developer/CoreSimulator/Devices/0A1B/data/Containers/Bundle/Application/7C6D/Example.app/Example", cdhash: "ff")
        #expect(app.key == reinstalled.key && app.key.hasSuffix("/simulator"))

        #expect(ProcessMatch.simulator.matches(app: daemon, via: nil) && ProcessMatch.simulator.matches(app: app, via: daemon))
        #expect(!ProcessMatch.simulator.matches(app: macDaemon, via: nil) && !ProcessMatch.simulator.matches(app: app, via: macDaemon))
        #expect(!ProcessMatch.macOS.matches(app: daemon, via: nil) && !ProcessMatch.macOSServices.matches(app: daemon, via: nil))
        #expect(ProcessMatch.simulator.specificity == ProcessMatch.macOS.specificity)
        #expect(ProcessMatch.simulator.title == "Any Simulator process")

        let core = core([Rule(process: .simulator, action: .allow)])
        guard case .allow = core.decide(F.flow(app: reinstalled, host: "api.example.com"), presenter: .helper) else {
            Issue.record("a Simulator app asks"); return
        }
        guard case .pause = core.decide(F.flow(app: F.curl, host: "api.example.com"), presenter: .helper) else {
            Issue.record("a Mac program counts as a Simulator one"); return
        }
        let file = try RuleFile.read(RuleFile.export([Rule(process: .simulator, action: .allow)], name: "Simulator"))
        #expect(file.rules.first?.process == .simulator)
    }

    @Test("iCloud Services: a factory group of its own after macOS Services, its rule letting background services reach iCloud only")
    func iCloudServices() {
        let rules = FactoryRules.all(teamID: "TEAM", now: F.t0)
        let iCloud = rules.first { $0.id == FactoryRules.iCloudID }
        #expect(iCloud?.groupID == FactoryGroups.iCloudServicesID && iCloud?.process == .macOSServices && iCloud?.action == .allow)
        let core = core(rules)
        #expect(core.currentLibrary.groups.map(\.id) == [FactoryGroups.macOSServicesID, FactoryGroups.iCloudServicesID])
        #expect(core.currentLibrary.groups.allSatisfy { $0.kind == .factory })
        let cloud = ProcessIdentity(signingID: "com.apple.cloudd", teamID: nil, signer: .apple, path: "/System/Library/PrivateFrameworks/CloudKitDaemon.framework/Support/cloudd", cdhash: "1")
        try? core.saveGroup(changed(core.currentLibrary.group(FactoryGroups.macOSServicesID)) { $0.isEnabled = false })
        guard case .allow = core.decide(F.flow(app: cloud, host: "gateway.icloud.com"), presenter: .helper) else {
            Issue.record("iCloud stops with macOS Services off"); return
        }
        guard case .pause = core.decide(F.flow(app: cloud, host: "www.example.com"), presenter: .helper) else {
            Issue.record("the iCloud group lets services go anywhere"); return
        }
        guard case .pause = core.decide(F.flow(app: F.curl, host: "p01-contacts.icloud.com"), presenter: .helper) else {
            Issue.record("a general-purpose tool reaches iCloud"); return
        }
    }

    func changed(_ group: RuleGroup?, _ change: (inout RuleGroup) -> Void) -> RuleGroup {
        var group = group!
        change(&group)
        return group
    }

    @Test("a library from before iCloud Services gains the group and its rule, kept on disk; a new library and a restore alike")
    func iCloudMigration() throws {
        let older = FactoryRules.all(teamID: "TEAM", now: F.t0).filter { $0.id != FactoryRules.iCloudID }
        var library = RuleLibrary()
        library.groups = [FactoryGroups.all(now: F.t0)[0]]
        let core = core(older, library: library)
        #expect(core.currentRules.contains { $0.id == FactoryRules.iCloudID && $0.groupID == FactoryGroups.iCloudServicesID })
        #expect(core.currentLibrary.groups.map(\.id) == [FactoryGroups.macOSServicesID, FactoryGroups.iCloudServicesID])
        let changes = core.takeChanges()
        #expect(changes.rules?.contains { $0.id == FactoryRules.iCloudID } == true && changes.library != nil, "kept on disk")

        // A new library has no factory groups yet: GuardDog's first run gives it every factory rule itself.
        let fresh = self.core()
        #expect(fresh.currentRules.isEmpty && fresh.currentLibrary.groups.count == 2)
        #expect(fresh.takeChanges().library == nil)

        // A library that has the group, and whose rule was deleted, doesn't get it back.
        let deleted = self.core(older, library: core.currentLibrary)
        #expect(!deleted.currentRules.contains { $0.id == FactoryRules.iCloudID })

        // A backup from before the group.
        var backup = deleted.backup(appVersion: "1")
        backup.library.groups = [FactoryGroups.all(now: F.t0)[0]]
        deleted.restore(backup)
        #expect(deleted.currentRules.contains { $0.id == FactoryRules.iCloudID })
    }

    @Test("the apps on the Mac: Apple's own and the others told apart, apps whose signature proves nothing left out")
    func kinds() {
        let pages = ProcessIdentity(signingID: "com.apple.iWork.Pages", teamID: "74J34U3R6X", signer: .appStore,
                                    path: "/Applications/Pages.app/Contents/MacOS/Pages", cdhash: "1", bundleID: "com.apple.iWork.Pages")
        let notes = ProcessIdentity(signingID: "com.apple.Notes", teamID: nil, signer: .apple,
                                    path: "/System/Applications/Notes.app/Contents/MacOS/Notes", cdhash: "1", bundleID: "com.apple.Notes")
        let editor = ProcessIdentity(signingID: "com.example.editor", teamID: "TEAM1", signer: .developerID,
                                     path: "/Applications/Editor.app/Contents/MacOS/Editor", cdhash: "1", bundleID: "com.example.editor")
        let store = ProcessIdentity(signingID: "com.example.store", teamID: "TEAM2", signer: .appStore,
                                    path: "/Applications/Store.app/Contents/MacOS/Store", cdhash: "1", bundleID: "com.example.store")
        let homemade = ProcessIdentity(signingID: "homemade", teamID: nil, signer: .adHoc,
                                       path: "/Applications/Homemade.app/Contents/MacOS/Homemade", cdhash: "1")
        let fake = ProcessIdentity(signingID: "com.apple.fake", teamID: nil, signer: .adHoc,
                                   path: "/Applications/Fake.app/Contents/MacOS/Fake", cdhash: "1", bundleID: "com.apple.fake")
        #expect([pages, notes, editor, store, homemade, fake].filter(InstalledApps.Kind.apple.contains) == [pages, notes])
        #expect([pages, notes, editor, store, homemade, fake].filter(InstalledApps.Kind.thirdParty.contains) == [editor, store])
    }

    @Test("a group of rules for the apps on the Mac, made once, then brought up to date with only the apps installed since")
    func installedAppsGroup() throws {
        let editor = ProcessIdentity(signingID: "com.example.editor", teamID: "TEAM1", signer: .developerID,
                                     path: "/Applications/Editor.app/Contents/MacOS/Editor", cdhash: "1", bundleID: "com.example.editor")
        let viewer = ProcessIdentity(signingID: "com.example.viewer", teamID: "TEAM1", signer: .developerID,
                                     path: "/Applications/Viewer.app/Contents/MacOS/Viewer", cdhash: "1", bundleID: "com.example.viewer")
        let core = core()
        let first = InstalledApps.changes(.thirdParty, apps: [editor, F.safari, editor], existing: core.currentRules, library: core.currentLibrary, now: F.t0)
        #expect(first.groups.map(\.name) == ["Third Party Apps"] && first.groups.first?.kind == .local)
        #expect(first.add.count == 1 && first.add[0].process.program?.identity == editor && first.add[0].action == .allow)
        #expect(first.add[0].origin == .installedApps && first.add[0].direction == .outgoing && first.add[0].remote == .any)
        try core.change(first)
        let again = InstalledApps.changes(.thirdParty, apps: [editor, viewer], existing: core.currentRules, library: core.currentLibrary, now: F.t0)
        #expect(again.groups.isEmpty && again.add.map(\.name) == ["Viewer"])
        try core.change(again)
        #expect(InstalledApps.changes(.thirdParty, apps: [editor, viewer], existing: core.currentRules, library: core.currentLibrary).isEmpty)
        guard case .allow = core.decide(F.flow(app: viewer, host: "updates.example.com"), presenter: .helper) else {
            Issue.record("an app in the group asks"); return
        }
    }

    @Test("apps are looked for in the folders and one level below, never inside other apps")
    func bundles() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let manager = FileManager.default
        for path in ["One.app/Contents", "Utilities/Two.app", "Utilities/Deeper/Three.app", "One.app/Contents/Helpers/Inner.app", ".Hidden.app"] {
            try manager.createDirectory(at: folder.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        let found = InstalledApps.bundles(in: folder.path, depth: 1).map { $0.replacingOccurrences(of: folder.path + "/", with: "") }
        #expect(found == ["One.app", "Utilities/Two.app"])
    }
}

/// Clean Up's other findings, and why a rule isn't in effect.
struct CleanUpTests {
    typealias F = RuleFixtures

    @Test("a rule that never decides: one of higher priority, or of the same scope and a stronger action, covers it; a narrower rule still decides")
    func neverDeciding() {
        let deny = F.rule(.program(ProgramMatch(identity: F.safari)), action: .deny, priority: .high)
        let shadowed = F.rule(.program(ProgramMatch(identity: F.safari)), .domains(["example.com"]), action: .allow)
        let narrowerWins = F.rule(.program(ProgramMatch(identity: F.mail)), .domains(["example.com"]), action: .allow)
        let mailDeny = F.rule(.program(ProgramMatch(identity: F.mail)), action: .deny)
        let same = F.rule(.any, .hosts(["a.example.net"]), action: .allow)
        let sameDeny = F.rule(.any, .hosts(["a.example.net"]), action: .deny)
        let found = RuleMaintenance.neverDeciding([deny, shadowed, narrowerWins, mailDeny, same, sameDeny])
        #expect(found == [shadowed.id: deny.id, same.id: sameDeny.id])
    }

    @Test("a high priority that changes nothing, but not one that beats a lower rule or a blocklist")
    func unnecessaryPriority() {
        let lonely = F.rule(.program(ProgramMatch(identity: F.safari)), .domains(["example.com"]), action: .allow, priority: .high)
        let needed = F.rule(.program(ProgramMatch(identity: F.mail)), .domains(["example.com"]), action: .allow, priority: .high)
        let below = F.rule(.any, .domains(["example.com"]), action: .deny)
        let mailOnly = F.rule(.program(ProgramMatch(identity: F.mail)), action: .deny)
        #expect(RuleMaintenance.unnecessaryPriority([lonely, needed, mailOnly]).map(\.id) == [lonely.id])
        #expect(RuleMaintenance.unnecessaryPriority([lonely, below]).isEmpty, "it outranks the broader deny rule")
        #expect(RuleMaintenance.unnecessaryPriority([lonely], isBlocklisted: { _ in true }).isEmpty, "it may beat a blocklist entry")
    }

    @Test("unused for as long as asked, and programs that are gone: by path, never a path that can't be looked at")
    func unusedAndGone() {
        var recent = F.rule(.any, action: .allow, created: F.t0 - 40 * 86_400)
        recent.lastUsed = F.t0 - 40 * 86_400
        let old = F.rule(.any, action: .deny, created: F.t0 - 200 * 86_400)
        #expect(RuleMaintenance.unused([recent, old], now: F.t0).map(\.id) == [old.id])
        #expect(RuleMaintenance.unused([recent, old], now: F.t0, olderThan: 30 * 86_400).map(\.id) == [recent.id, old.id])

        let gone = F.rule(.program(ProgramMatch(identity: F.safari)), action: .allow)
        let here = F.rule(.program(ProgramMatch(identity: F.mail)), action: .allow)
        let brew = Rule(process: .program(ProgramMatch(identity: SetupGroupsTests.tool("/opt/homebrew/Cellar/wget/1.0/bin/wget"))), action: .allow)
        let home = Rule(process: .program(ProgramMatch(identity: SetupGroupsTests.tool("/Users/other/bin/tool"))), action: .allow)
        let found = RuleMaintenance.programsGone([gone, here, brew, home, F.rule(.any, action: .allow)],
                                                 exists: { $0 == F.mail.path }, canLook: { !$0.hasPrefix("/Users/") })
        #expect(found.map(\.id) == [gone.id])
    }

    @Test("why a rule isn't in effect: off, ended, its group or profile, the filter, a rule that always comes first")
    func whyNotInEffect() {
        var library = RuleLibrary()
        let group = RuleGroup(name: "Work", isEnabled: false)
        let profile = Profile(name: "Travel", created: F.t0)
        library.groups = [group]
        library.profiles = [profile]
        var settings = FilterSettings(mode: .ask, hasChosenMode: true)
        var rule = F.rule(.program(ProgramMatch(identity: F.safari)), .domains(["example.com"]), action: .allow)
        #expect(RuleMaintenance.whyNotInEffect(rule, rules: [rule], library: library, settings: settings, now: F.t0).isEmpty)
        rule.isEnabled = false
        rule.groupID = group.id
        rule.profileID = profile.id
        rule.lifetime = .until(F.t0 - 60)
        settings.filterSwitch = .off
        let reasons = RuleMaintenance.whyNotInEffect(rule, rules: [rule], library: library, settings: settings, now: F.t0)
        #expect(reasons.count == 5 && reasons[0] == "It’s turned off." && reasons[2] == "Its group, “Work”, is off.")
        #expect(reasons[3] == "It’s in the profile “Travel”, which isn’t on." && reasons[4] == "GuardDog’s network filter is off.")
        let shadowed = F.rule(.program(ProgramMatch(identity: F.safari)), .domains(["example.com"]), action: .allow)
        let deny = F.rule(.program(ProgramMatch(identity: F.safari)), action: .deny, priority: .high)
        let why = RuleMaintenance.whyNotInEffect(shadowed, rules: [shadowed, deny], library: RuleLibrary(),
                                                 settings: FilterSettings(mode: .ask, hasChosenMode: true), now: F.t0)
        #expect(why == ["A rule that always comes first decides every connection it would: \(deny.sentence)."])
        #expect(RuleMaintenance.whyInactive(shadowed, library: RuleLibrary(), settings: FilterSettings(mode: .ask, hasChosenMode: true),
                                            now: F.t0).isEmpty, "the quick check leaves out the rules that come first")
    }

    @Test("the rules in order of precedence, each by its most specific entry, as one connection's rules rank")
    func precedence() {
        let high = F.rule(.any, action: .allow, priority: .high)
        // A host and a single address rank the same; the newer rule then comes first.
        let host = F.rule(.any, .hosts(["a.example.com"]), action: .allow, created: F.t0 + 60)
        let address = F.rule(.any, .addresses(["192.0.2.0/24", "192.0.2.7"]), action: .allow)
        let range = F.rule(.any, .addresses(["198.51.100.0/24"]), action: .allow)
        let deepDomain = F.rule(.any, .domains(["example.com", "mail.example.org"]), action: .allow)
        let domain = F.rule(.any, .domains(["example.net"]), action: .allow)
        let local = F.rule(.any, .localNetwork, action: .allow)
        let appDeny = F.rule(.program(ProgramMatch(identity: F.safari)), action: .deny)
        let appAllow = F.rule(.program(ProgramMatch(identity: F.safari)), action: .allow)
        let anyAllow = F.rule(.any, action: .allow)
        let order = RuleMaintenance.precedence([anyAllow, appAllow, local, domain, deepDomain, range, address, host, appDeny, high])
        #expect(order.map(\.id) == [high, host, address, range, deepDomain, domain, local, appDeny, appAllow, anyAllow].map(\.id))
        #expect(RemoteMatch.addresses(["192.0.2.0/24", "192.0.2.7"]).standingScore == RemoteScore.exact, "a single address in the list")
        #expect(RemoteMatch.domains(["example.com", "mail.example.org"]).standingScore == RemoteScore.domain(labels: 3))
    }
}
