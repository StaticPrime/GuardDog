#if DEBUG
import AppKit
import GuardDogKit

/// The self-test's checks of profiles, networks, rule groups, blocklists, Clean Up, rule files and backups, against the
/// sample filter (which keeps them with the real filter core).
extension SelfTest {
    private static let workRuleID = UUID(uuidString: "5A3B1E00-0006-4000-8000-000000000006")!
    private static let videoRuleID = UUID(uuidString: "5A3B1E00-0007-4000-8000-000000000007")!
    private static let oldMailRuleID = UUID(uuidString: "5A3B1E00-0008-4000-8000-000000000008")!
    private static let uncheckedRuleID = UUID(uuidString: "5A3B1E00-0009-4000-8000-000000000009")!
    private static let syncToolRuleID = UUID(uuidString: "5A3B1E00-000A-4000-8000-00000000000A")!

    static func checkOrganizing(_ app: AppModel, _ controller: MainWindowController) async {
        await checkLibraryPages(app, controller)
        await checkProfiles(app, controller)
        await checkNetworks(app, controller)
        await checkGroups(app)
        await checkBlocklists(app)
        await checkCleanUp(app, controller)
        await checkFiling(app, controller)
        await checkRuleFiles(app, controller)
        await checkBackups(app, controller)
        await checkMigration(app, controller)
        app.monitor.sidebar = .allConnections
    }

    /// Polls something asked of the filter until it holds.
    private static func waitForAnswer(_ seconds: Double = 5, _ condition: () async -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return await condition()
    }

    private static func applies(_ state: FilterState, _ id: UUID) -> Bool {
        state.rule(id).map { state.library.applies($0, activeProfile: state.settings.activeProfileID) } ?? false
    }

    // MARK: Pages

    private static func checkLibraryPages(_ app: AppModel, _ controller: MainWindowController) async {
        let state = app.state
        let outline = controller.sidebar.outlineView
        let chosen = { (outline.item(atRow: outline.selectedRow) as? SidebarController.Node)?.kind }
        let pages: [(String, SidebarItem, SidebarController.Node.Kind)] = [
            ("Clean Up", .cleanUp, .cleanUp),
            ("Rule Groups", .groups, .ruleGroups),
            ("Blocklists", .blocklists, .blocklists),
            ("Profiles", .profiles, .profiles),
            ("Networks", .networks, .networks),
            ("a group", .group(SampleTraffic.workGroupID), .ruleGroup(SampleTraffic.workGroupID)),
            ("a blocklist", .blocklist(SampleTraffic.adListID), .blocklist(SampleTraffic.adListID)),
            ("a profile", .profile(SampleTraffic.presentingID), .profile(SampleTraffic.presentingID)),
        ]
        for (name, page, kind) in pages {
            app.monitor.sidebar = page
            check("\(name) shows its page, and is chosen in the sidebar",
                  await waitFor { controller.content.rulesHost != nil && chosen() == kind }, "\(String(describing: chosen()))")
        }
        let parent = outline.parent(forItem: outline.item(atRow: outline.selectedRow))
        check("each profile is listed under Profiles", outline.numberOfChildren(ofItem: parent) == state.library.profiles.count)
        check("the Rules pages are the ones that list rules",
              SidebarItem.group(SampleTraffic.workGroupID).listsRules && SidebarItem.profile(SampleTraffic.presentingID).listsRules
                && !SidebarItem.blocklists.listsRules && !SidebarItem.networks.listsRules)
        check("View ▸ Blocklists, Networks and Clean Up are offered",
              [#selector(MainWindowController.showBlocklists(_:)), #selector(MainWindowController.showNetworks(_:)),
               #selector(MainWindowController.showCleanUp(_:)), #selector(MainWindowController.showProfiles(_:))].allSatisfy(controller.canPerform))
    }

    // MARK: Profiles

    private static func checkProfiles(_ app: AppModel, _ controller: MainWindowController) async {
        let state = app.state
        let presenting = SampleTraffic.presentingID
        check("with no profile on, a rule filed in a profile doesn't apply", state.activeProfile == nil && !applies(state, videoRuleID))
        check("a rule in no profile applies", applies(state, oldMailRuleID))
        let ownMode = state.settings.mode
        let menu = MenuBuilder.profilesMenu()
        let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        check("the Profiles menu lists No Profile, each profile, and Edit Profiles",
              titles == ["No Profile", "Presenting", "Public Wi-Fi", "Edit Profiles…"], titles.joined(separator: ", "))
        let filterMenu = NSApp.mainMenu?.items.first { $0.submenu?.title == "Filter" }?.submenu
        check("Filter has a Profiles submenu", filterMenu?.items.contains { $0.title == "Profiles" && $0.submenu != nil } == true)
        check("the sidebar's foot says no profile is on", controller.profileItem?.title == "No Profile", controller.profileItem?.title ?? "no item")

        if let item = menu.items.first(where: { $0.title == "Presenting" }) {
            controller.activateProfileItem(item)
        }
        check("choosing a profile turns it on", await waitFor { state.activeProfile?.id == presenting })
        check("a profile that sets a mode sets it, and the mode of its own is kept", state.mode == .denySilently && state.settings.mode == ownMode,
              "\(state.mode) / \(state.settings.mode)")
        check("the rules in the profile apply, and those for every profile still do", applies(state, videoRuleID) && applies(state, oldMailRuleID))
        let facts = FlowFacts(id: UUID(), started: Date(), direction: .outgoing, transport: .tcp, remote: NetworkEndpoint(address: "198.51.100.90", port: 443),
                              local: nil, remoteHostname: "video.example.org", app: SampleTraffic.safari, via: nil, pid: 4242)
        check("the profile's rule decides its connections", state.matchingRules(facts).first?.rule.id == videoRuleID,
              state.matchingRules(facts).map(\.rule.sentence).joined(separator: " | "))
        check("while a profile sets the mode, the mode is the profile's to change",
              !controller.canPerform(#selector(MainWindowController.setModeAsk(_:))))
        check("the sidebar's foot names the profile and its mode", await waitFor {
            controller.profileItem?.title == "Presenting" && controller.modeItem?.title == FilterMode.denySilently.title
        }, "\(controller.profileItem?.title ?? "") / \(controller.modeItem?.title ?? "")")
        check("the subtitle names the profile", await waitFor { controller.window?.subtitle.contains("Presenting") == true },
              controller.window?.subtitle ?? "")
        let checked = MenuBuilder.profilesMenu().items.first { $0.title == "Presenting" }
        if let checked { _ = controller.validateMenuItem(checked) }
        check("the profile that's on is checked in the menu", checked?.state == .on)

        app.actions.activate(nil)
        check("No Profile turns every profile off, and the mode is GuardDog's own again",
              await waitFor { state.activeProfile == nil && state.mode == ownMode && !applies(state, videoRuleID) })
        check("the mode can be changed again", controller.canPerform(#selector(MainWindowController.setModeAsk(_:))))
    }

    // MARK: Networks

    private static func checkNetworks(_ app: AppModel, _ controller: MainWindowController) async {
        let state = app.state
        guard let link = app.setup.link as? SampleFilterLink else {
            check("the sample filter can join networks", false)
            return
        }
        check("the sample knows two networks, and is on one", state.library.networks.count == 2 && state.library.currentNetworkID == SampleTraffic.homeNetwork)
        link.joinNetwork(SampleTraffic.cafeNetwork)
        check("joining a known network does what it's set to: the café turns Public Wi-Fi on", await waitFor {
            state.library.currentNetworkID == SampleTraffic.cafeNetwork && state.activeProfile?.id == SampleTraffic.publicWiFiID
        })
        link.joinNetwork(SampleTraffic.homeNetwork)
        check("joining home turns every profile off", await waitFor {
            state.library.currentNetworkID == SampleTraffic.homeNetwork && state.activeProfile == nil
        })

        let stranger = "02:42:ac:11:00:02"
        let panel = { NSApp.windows.first { $0.identifier?.rawValue == "GuardDogNewNetwork" } }
        // GuardDog Helper asks about a network while it runs; the app asks only while it doesn't.
        let passerBy = "02:42:ac:11:00:03"
        app.helper.pretend(.running)
        link.joinNetwork(passerBy)
        let remembered = await waitFor { state.library.networks.contains { $0.id == passerBy } }
        let asked = await waitFor(1) { panel()?.isVisible == true }
        check("while GuardDog Helper runs, it asks about a network not seen before, not the app", remembered && !asked)
        try? await state.forgetNetworks([passerBy])
        app.helper.pretend(.notRunning)
        link.joinNetwork(stranger)
        check("a network not seen before is remembered", await waitFor { state.library.networks.contains { $0.id == stranger } })
        check("…and the app asks about it, while GuardDog Helper isn’t running", await waitFor { panel()?.isVisible == true })
        app.helper.pretend(.running)
        panel()?.close()
        if var network = state.library.networks.first(where: { $0.id == stranger }) {
            network.name = "Self-Test Network"
            network.action = .activate(SampleTraffic.presentingID)
            app.actions.save(network)
            check("a network is renamed, and set to turn a profile on", await waitFor {
                state.library.networks.first { $0.id == stranger }.map { $0.name == "Self-Test Network" && $0.action == .activate(SampleTraffic.presentingID) } == true
            })
            app.actions.forget([network])
            check("Forget asks first", await waitFor { controller.window?.attachedSheet != nil })
            if let sheet = controller.window?.attachedSheet { controller.window?.endSheet(sheet, returnCode: .alertFirstButtonReturn) }
            check("forgetting a network takes it off the list", await waitFor { !state.library.networks.contains { $0.id == stranger } })
        }
        link.joinNetwork(SampleTraffic.homeNetwork)
        check("back home", await waitFor { state.library.currentNetworkID == SampleTraffic.homeNetwork && state.activeProfile == nil })
    }

    // MARK: Groups

    private static func checkGroups(_ app: AppModel) async {
        let state = app.state
        guard let work = state.library.group(SampleTraffic.workGroupID) else {
            check("the sample has a group", false)
            return
        }
        let facts = FlowFacts(id: UUID(), started: Date(), direction: .outgoing, transport: .tcp, remote: NetworkEndpoint(address: "198.51.100.91", port: 443),
                              local: nil, remoteHostname: "www.pugglesoft.com", app: SampleTraffic.terminal, via: SampleTraffic.curl, pid: 4243)
        check("a rule in a group that's on decides", state.matchingRules(facts).contains { $0.rule.id == workRuleID })
        app.actions.setEnabled(work, false)
        check("turning a group off stops its rules applying", await waitFor {
            state.library.group(work.id)?.isEnabled == false && !applies(state, workRuleID)
        })
        check("and leaves them out of matching", !state.matchingRules(facts).contains { $0.rule.id == workRuleID })
        if let off = state.library.group(work.id) { app.actions.setEnabled(off, true) }
        check("turning it on again brings them back", await waitFor { applies(state, workRuleID) })

        let team = state.rules.filter { $0.groupID == SampleTraffic.teamGroupID }
        check("a subscribed group's rules come from its file", team.count == 2 && team.allSatisfy { $0.origin == .subscription && state.isSubscribed($0) })
        check("a subscribed group's rules can't be edited, only turned off",
              !app.actions.canFile(team.map(\.id), copy: false) && app.actions.canFile(team.map(\.id), copy: true))
        if let first = team.first {
            app.actions.setEnabled([first.id], false)
            check("a subscribed rule is turned off on its own", await waitFor { state.rule(first.id)?.isEnabled == false })
            app.actions.setEnabled([first.id], true)
            check("and on again", await waitFor { state.rule(first.id)?.isEnabled == true })
        }
        check("GuardDog's own group can't be moved out of", !app.actions.canFile([FactoryRules.macOSServicesID], copy: false))
    }

    // MARK: Blocklists

    private static func checkBlocklists(_ app: AppModel) async {
        let state = app.state
        let catalog = RuleActions.catalog
        check("the blocklist catalog comes with GuardDog", catalog.count >= 5, "\(catalog.count)")
        check("every catalog entry names its maintainer and license", catalog.allSatisfy { !$0.maintainer.isEmpty && !$0.license.isEmpty })

        let all = try? await state.entries(BlocklistEntryQuery())
        let texts = Set(all?.entries.map(\.text) ?? [])
        check("the entries of every list that's on are listed, with the remote group's",
              ["ads.example.net", "tracker.example.net", "192.0.2.240/28", "2001:db8:bad::/48", "crash-reports.example.com"].allSatisfy(texts.contains),
              texts.sorted().joined(separator: ", "))
        check("a private network in a list is left out", !texts.contains("10.0.0.0/8"))
        check("an entry turned off says so", all?.entries.first { $0.text == "metrics.example.org" }?.isEnabled == false)
        let ads = try? await state.entries(BlocklistEntryQuery(source: SampleTraffic.adListID))
        check("one list's entries are listed alone", ads?.total == 5, "\(ads?.total ?? -1)")
        let off = try? await state.entries(BlocklistEntryQuery(onlyDisabled: true))
        check("Only Turned Off lists the entries turned off", off?.entries.map(\.text) == ["metrics.example.org"])

        let safariAds = { app.monitor.allApps.first { $0.identity == SampleTraffic.safari }?.hosts.first { $0.name == "ads.example.net" }?.verdicts }
        check("a connection a list denies is denied, naming the entry", await waitFor(8) {
            (safariAds()?.denied ?? 0) > 0 && safariAds()?.entries.contains("ads.example.net") == true
        })

        app.actions.setEntries(["tracker.example.net"], enabled: false)
        check("an entry is turned off in every list", await waitForAnswer {
            (try? await state.entries(BlocklistEntryQuery(search: "tracker")))?.entries.first?.isEnabled == false
        })
        app.actions.setEntries(["tracker.example.net"], enabled: true)
        check("and on again", await waitFor { state.library.disabledEntries == ["metrics.example.org"] })

        app.actions.allowEntry("ads.example.net", kind: .domain, for: SampleTraffic.safari)
        let exception = { state.rules.first { $0.notes == "An exception to the blocklists" && $0.process.program?.identity == SampleTraffic.safari } }
        check("Allow for One App Only makes a high-priority allow rule for that app", await waitFor {
            exception().map { $0.action == .allow && $0.priority == .high && $0.remote == .domains(["ads.example.net"]) } == true
        })
        check("the app is shown as an exception to the entry", app.actions.exceptionApps(for: "ads.example.net").contains(SampleTraffic.safari))
        if let rule = exception() { try? await state.delete([rule.id]) }

        if let list = state.library.blocklists.first(where: { $0.id == SampleTraffic.adListID }) {
            app.actions.setEnabled(list, false)
            check("a list turned off has its entries left out", await waitForAnswer {
                (try? await state.entries(BlocklistEntryQuery(search: "ads.example.net")))?.total == 0
            })
            if let off = state.library.blocklists.first(where: { $0.id == list.id }) { app.actions.setEnabled(off, true) }
            check("and back when it's on", await waitForAnswer {
                (try? await state.entries(BlocklistEntryQuery(search: "ads.example.net")))?.total == 1
            })
        }

        if let entry = catalog.first {
            let before = state.library.blocklists.count
            try? await app.actions.add([entry])
            let added = { state.library.blocklists.first { $0.catalogID == entry.id } }
            check("a catalog list is added with its address and form", await waitFor {
                state.library.blocklists.count == before + 1 && added()?.subscription?.url == entry.url && added()?.format == entry.format
            })
            if let added = added() { try? await state.deleteBlocklist(added.id) }
            check("and deleted", await waitFor { state.library.blocklists.count == before })
        }
    }

    // MARK: Clean Up

    private static func checkCleanUp(_ app: AppModel, _ controller: MainWindowController) async {
        let state = app.state
        app.monitor.sidebar = .cleanUp
        check("Clean Up shows its page", await waitFor { controller.content.rulesHost != nil })
        let findings = CleanUpView.findings(state, seen: app.monitor.allApps.map(\.identity))
        check("Clean Up finds the older copy of Mail's rule redundant", findings.redundant.contains { $0.rule.id == oldMailRuleID },
              findings.redundant.map { "\($0.rule.sentence) ⊂ \($0.coveredBy.sentence)" }.joined(separator: " | "))
        check("only that rule is redundant", findings.redundant.count == 1)
        check("the rules unused for months are found", Set(findings.unused.map(\.id)) == [oldMailRuleID, uncheckedRuleID],
              findings.unused.map(\.sentence).joined(separator: " | "))
        check("the rule for an app whose code changed is found",
              findings.codeChanged.contains { $0.rule.id == syncToolRuleID && $0.current == SampleTraffic.syncTool })
        check("the rule that doesn't check the app's signature is found", findings.noIdentityCheck.map(\.id) == [uncheckedRuleID])

        await state.refreshEnded()
        let ended = state.ended.map(\.id)
        check("the temporary rules that ended lately are listed", ended.count == 2, "\(ended.count)")
        if ended.count == 2 {
            try? await state.restoreEnded([ended[0]])
            check("keeping an ended rule brings it back, forever", await waitFor { state.rule(ended[0])?.lifetime == .forever } && state.ended.count == 1)
            try? await state.forgetEnded([ended[1]])
            check("forgetting one takes it off the list", state.ended.isEmpty)
            try? await state.delete([ended[0]])
        }
    }

    // MARK: Moving, copying and changing rules

    private static func checkFiling(_ app: AppModel, _ controller: MainWindowController) async {
        let state = app.state
        let ids = [oldMailRuleID, uncheckedRuleID]
        check("rules dragged carry their ids", RuleDrag.ids(RuleDrag.text(ids)) == ids && RuleDrag.ids("not rules") == nil)

        let before = Set(state.rules.map(\.id))
        app.actions.file([oldMailRuleID], in: .profile(SampleTraffic.publicWiFiID), copy: true)
        let copy = { state.rules.first { !before.contains($0.id) && $0.profileID == SampleTraffic.publicWiFiID } }
        check("⌥-dragging a rule to a profile copies it there", await waitFor { copy() != nil })
        check("the rule copied from stays where it was", state.rule(oldMailRuleID)?.profileID == nil)
        guard let copied = copy() else { return }
        check("the copy covers the same connections", copied.remote == state.rule(oldMailRuleID)?.remote && copied.process == state.rule(oldMailRuleID)?.process)

        app.actions.file([copied.id], in: .group(SampleTraffic.workGroupID), copy: false)
        check("dragging a rule to a group moves it there", await waitFor { state.rule(copied.id)?.groupID == SampleTraffic.workGroupID })
        app.actions.setPriority([copied.id], .high)
        check("Raise Priority makes a rule high priority", await waitFor { state.rule(copied.id)?.priority == .high })
        app.actions.setAction([copied.id], .deny)
        check("Deny turns an allow rule into a deny rule", await waitFor { state.rule(copied.id)?.action == .deny })

        app.actions.editSeveral([oldMailRuleID, copied.id])
        check("Edit for several rules opens one sheet for them all",
              await waitFor { controller.window?.attachedSheet?.identifier?.rawValue == "GuardDogMultiEdit" })
        if let sheet = controller.window?.attachedSheet { controller.window?.endSheet(sheet) }

        app.actions.focus(on: SampleTraffic.mail)
        check("Focus narrows the rules to one app's", app.monitor.ruleFocus == SampleTraffic.mail && app.monitor.sidebar.listsRules)
        check("an app's rules are the ones about it", state.rules.filter { RuleText.isAbout($0, SampleTraffic.mail) }.map(\.id).contains(oldMailRuleID))
        app.monitor.ruleFocus = nil

        try? await state.delete([copied.id])
        check("the copy is deleted", await waitFor { state.rule(copied.id) == nil })
    }

    // MARK: Rule files

    private static func checkRuleFiles(_ app: AppModel, _ controller: MainWindowController) async {
        let state = app.state
        let mine = state.rules.filter { $0.origin != .factory && !state.isSubscribed($0) }
        do {
            let file = try RuleFile.read(try RuleFile.export(mine, name: "Self-Test"))
            check("exported rules read back, every one", file.name == "Self-Test" && Set(file.rules.map(RuleMerge.key)) == Set(mine.map(RuleMerge.key)))
        } catch {
            check("exported rules read back", false, error.localizedDescription)
        }
        check("File ▸ Export and Import are offered",
              controller.canPerform(#selector(MainWindowController.exportRules(_:))) && controller.canPerform(#selector(MainWindowController.importRules(_:))))

        guard let data = SampleTraffic.download(SampleTraffic.teamRulesURL) else { return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Self-Test Team.lsrules")
        try? data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        app.actions.importRules(from: url)
        check("importing a JSON rule-group file shows what it holds", await waitFor {
            controller.window?.attachedSheet?.identifier?.rawValue == "GuardDogImport"
        })
        if let sheet = controller.window?.attachedSheet { controller.window?.endSheet(sheet) }

        guard let file = try? RuleFile.read(data) else {
            check("the rule-group file is read", false)
            return
        }
        let made = ImportView.changes(file: file, destination: .newGroup, groupName: "Imported by the Self-Test", profile: nil,
                                      policy: .preferExisting, deniesListed: true, state: state)
        do {
            try await state.change(made.changes)
        } catch {
            check("an import is saved", false, error.localizedDescription)
            return
        }
        guard let groupID = made.groupID else { return }
        check("importing into a new group makes the group, with the file's rules and a deny rule for what it lists", await waitFor {
            state.library.group(groupID)?.name == "Imported by the Self-Test" && state.rules.count { $0.groupID == groupID } == file.rules.count + 1
        }, "\(state.rules.count { $0.groupID == groupID })")

        // Again into the same group, preferring what's there: nothing changes.
        let again = ImportView.changes(file: file, destination: .group(groupID), groupName: "", profile: nil, policy: .preferExisting,
                                       deniesListed: true, state: state)
        check("importing the same rules again adds none", again.changes.add.isEmpty && again.changes.delete.isEmpty)
        let replace = ImportView.changes(file: file, destination: .group(groupID), groupName: "", profile: nil, policy: .replace,
                                         deniesListed: false, state: state)
        check("replacing a group's rules deletes those there and adds the file's",
              replace.changes.delete.count == file.rules.count + 1 && replace.changes.add.count == file.rules.count,
              "\(replace.changes.delete.count) deleted, \(replace.changes.add.count) added")

        try? await state.deleteGroup(groupID)
        check("deleting a group deletes its rules", await waitFor { state.library.group(groupID) == nil && !state.rules.contains { $0.groupID == groupID } })
    }

    // MARK: Backups

    private static func checkBackups(_ app: AppModel, _ controller: MainWindowController) async {
        let state = app.state
        guard case let .backup(backup)? = try? await state.ask(.backup) else {
            check("a backup is made", false)
            return
        }
        let kept = state.rules.filter { !state.isSubscribed($0) }
        check("a backup holds every rule but those subscribed to, and every group, profile and blocklist",
              Set(backup.rules.map(\.id)) == Set(kept.map(\.id)) && backup.library.profiles == state.library.profiles
                && backup.library.groups.count == state.library.groups.count && backup.library.blocklists.count == state.library.blocklists.count,
              "\(backup.rules.count) of \(kept.count)")
        let written = try? backup.encoded()
        check("a backup reads back as it was written", written.flatMap { try? FilterBackup.read($0).encoded() } == written)
        let count = state.rules.count

        try? await state.delete([oldMailRuleID])
        check("a rule is deleted before restoring", await waitFor { state.rule(oldMailRuleID) == nil })
        do {
            try await app.actions.restore(.file(backup, name: "Self-Test"))
        } catch {
            check("a backup is restored", false, error.localizedDescription)
        }
        check("restoring a backup brings the rules back, and the subscribed ones come again", await waitFor(8) {
            state.rule(oldMailRuleID) != nil && state.rules.count == count
        }, "\(state.rules.count) of \(count)")

        if case let .backups(backups)? = try? await state.ask(.backups) {
            check("GuardDog's own daily backups are listed", !backups.isEmpty, "\(backups.count)")
        }
        app.actions.restore()
        check("File ▸ Restore shows the backups to choose from", await waitFor {
            controller.window?.attachedSheet?.identifier?.rawValue == "GuardDogRestore"
        })
        if let sheet = controller.window?.attachedSheet { controller.window?.endSheet(sheet) }
    }

    // MARK: Another firewall's backup

    private static func checkMigration(_ app: AppModel, _ controller: MainWindowController) async {
        let state = app.state
        check("File ▸ Import from Another Firewall is offered", controller.canPerform(#selector(MainWindowController.importFromAnotherFirewall(_:))))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Self-Test.\(Migration.fileExtension)")
        try? SampleTraffic.otherFirewallBackup.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        app.actions.importFromAnotherFirewall(url)
        check("importing another firewall's backup shows what it would change", await waitFor {
            controller.window?.attachedSheet?.identifier?.rawValue == "GuardDogMigration"
        })
        if let sheet = controller.window?.attachedSheet { controller.window?.endSheet(sheet) }

        let wrong = FileManager.default.temporaryDirectory.appendingPathComponent("Self-Test Rules.\(Migration.fileExtension)")
        try? (SampleTraffic.download(SampleTraffic.teamRulesURL) ?? Data()).write(to: wrong)
        defer { try? FileManager.default.removeItem(at: wrong) }
        var told: Bool?
        app.actions.importFromAnotherFirewall(wrong) { told = $0 }
        check("a rule file chosen in its place is turned down", await waitFor { controller.window?.attachedSheet is NSPanel })
        if let sheet = controller.window?.attachedSheet { controller.window?.endSheet(sheet) }
        check("…and setup is told nothing was imported", await waitFor { told == false })

        guard case let .backup(before)? = try? await state.ask(.backup) else {
            check("a backup is made before importing", false)
            return
        }
        let helper = app.settings.helper
        let preferences = app.settings.preferences
        let migration: Migration
        do {
            migration = try Migration.read(SampleTraffic.otherFirewallBackup,
                                           context: .person(getuid(), apps: ModeChoiceSheet.sampleApps, catalog: RuleActions.catalog))
        } catch {
            check("another firewall's backup is read", false, error.localizedDescription)
            return
        }
        let everything = Set(Migration.Part.allCases)
        do {
            let plan = try await app.actions.importMigration(migration, parts: everything, policy: .preferExisting)
            check("its rules, profile, group, new blocklist and settings come in, and the list GuardDog has stays",
                  plan.rulesAdded == 4 && plan.rulesToReview == 1 && plan.profilesAdded == ["Travel"] && plan.groupsAdded == ["Studio Apps"]
                    && plan.blocklistsAdded == ["Example Trackers"] && plan.listsAlreadyThere == ["Example Ad Servers"]
                    && plan.disabledEntriesAdded == 1,
                  plan.lines.joined(separator: "; "))
            check("what it can't take is said, with why", migration.leftOut.count == 3, migration.leftOut.map(\.sentence).joined(separator: "; "))
        } catch {
            check("another firewall's backup is imported", false, error.localizedDescription)
            return
        }
        check("…and GuardDog has them", await waitFor(8) {
            state.library.profiles.contains { $0.name == "Travel" } && state.library.groups.contains { $0.name == "Studio Apps" }
                && state.library.blocklists.contains { $0.name == "Example Trackers" } && state.settings.mode == .allowSilently
                && state.rules.contains { $0.remote == .hosts(["telemetry.example.org"]) && $0.action == .deny }
        })
        check("…with the person's own settings", app.settings.showsLocalNetwork && app.settings.helper.showsIcon)
        if case let .backup(after)? = try? await state.ask(.backup) {
            let again = migration.plan(into: after, parts: everything, policy: .preferExisting)
            check("importing the same backup again changes nothing", again.changesNothing, again.lines.joined(separator: "; "))
        }

        // As it was, for the checks that follow.
        do {
            try await app.actions.restore(.file(before, name: "Self-Test"))
        } catch {
            check("what was there before the import is restored", false, error.localizedDescription)
        }
        app.settings.helper = helper
        app.settings.preferences = preferences
        check("restoring what was there undoes the import", await waitFor(8) {
            !state.library.profiles.contains { $0.name == "Travel" } && state.settings.mode == before.settings.mode
        })
    }
}
#endif
