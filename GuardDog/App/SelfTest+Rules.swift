#if DEBUG
import AppKit
import GuardDogKit

/// The self-test's rules, alert and mode checks, against the sample filter (which decides with the real filter core).
extension SelfTest {
    // MARK: Rules

    static func checkRules(_ app: AppModel, _ controller: MainWindowController) async {
        let state = app.state
        let monitor = app.monitor
        check("the rules come from the filter", await waitFor { state.isLoaded })
        let sample = SampleTraffic.rules(now: Date()) + SampleTraffic.organizedRules(now: Date())
        let subscribed = state.rules.count { $0.origin == .subscription }
        check("every sample rule is listed, with the subscribed group's", state.rules.count == sample.count + subscribed && subscribed == 2
              && sample.allSatisfy { rule in state.rule(rule.id) != nil },
              "\(state.rules.count) of \(sample.count) + \(subscribed): " + state.rules.filter { rule in !sample.contains { $0.id == rule.id } }.map { "\($0.sentence) [\($0.origin)]" }.joined(separator: "; "))
        check("the factory rules are there", [FactoryRules.macOSServicesID, FactoryRules.macOSLocalIncomingID, FactoryRules.updateCheckID,
                                              FactoryRules.helperUpdateCheckID].allSatisfy { state.rule($0) != nil })
        check("one rule is to review and one lasts a while", state.reviewCount == 1 && state.temporaryCount == 1,
              "\(state.reviewCount) to review, \(state.temporaryCount) temporary")

        // A deny rule denies: curl's connections to example.com are closed as they start.
        let terminal = monitor.allApps.first { $0.identity == SampleTraffic.terminal }
        let denied = await waitFor { monitor.allApps.first { $0.identity == SampleTraffic.terminal }?.hosts.first { $0.name == "example.com" }?.verdicts.denied ?? 0 > 0 }
        check("a deny rule denies the connections it covers", terminal != nil && denied)
        if let flow = monitor.flows(for: .app(terminal?.id ?? "")).first(where: { $0.facts.remoteName == "example.com" }) {
            let matches = state.matchingRules(flow.facts)
            check("the inspector's rules for a connection come in precedence order, the deciding one first",
                  matches.first?.rule.action == .deny && matches.count >= 1, matches.map(\.rule.sentence).joined(separator: " | "))
        } else {
            check("curl's connections are listed", false)
        }

        // The rules lists in the window.
        monitor.sidebar = .rules(.all)
        check("All Rules shows the rules table", await waitFor { controller.content.rulesHost != nil })
        monitor.sidebar = .rules(.toReview)
        check("To Review lists only the rules to review",
              state.rules.filter { RulesScope.toReview.includes($0) }.allSatisfy(\.needsReview) && monitor.sidebar.isRules)

        // Approving: the rule leaves To Review.
        let review = state.rules.filter(\.needsReview).map(\.id)
        app.actions.approve(review)
        check("approving a rule takes it out of To Review", await waitFor { state.reviewCount == 0 }, "\(state.reviewCount)")
        monitor.sidebar = .allConnections

        await checkEditor(app, controller)
        await checkMonitorButtons(app, controller)
    }

    /// The editor: a new rule saved, changed and deleted, and drafts that aren't finished.
    private static func checkEditor(_ app: AppModel, _ controller: MainWindowController) async {
        let state = app.state
        app.actions.newRule()
        check("New Rule opens the editor over the window",
              await waitFor { controller.window?.attachedSheet?.identifier?.rawValue == "GuardDogRuleEditor" })
        if let sheet = controller.window?.attachedSheet { controller.window?.endSheet(sheet) }

        let draft = RuleDraft(rule: nil, programs: [SampleTraffic.safari], vias: [:])
        draft.process = .program(SampleTraffic.safari.key)
        draft.remoteKind = .hosts
        draft.entries = ""
        check("a rule for hosts with no host isn't finished", draft.problem != nil)
        draft.entries = "selftest.example.net"
        draft.ports = "99999"
        check("a port out of range isn't finished", draft.problem != nil)
        draft.ports = "443"
        draft.transport = .tcp
        draft.action = .deny
        draft.notes = "Made by the self-test"
        check("a finished draft has no problem", draft.problem == nil, draft.problem ?? "")
        do {
            try await app.actions.save(draft)
        } catch {
            check("a new rule is saved", false, error.localizedDescription)
            return
        }
        let saved = await waitFor { state.rules.contains { $0.notes == "Made by the self-test" } }
        guard saved, let rule = state.rules.first(where: { $0.notes == "Made by the self-test" }) else {
            check("a new rule is saved", false)
            return
        }
        check("a new rule is saved as the editor had it",
              rule.action == .deny && rule.remote == .hosts(["selftest.example.net"]) && rule.ports == .single(443) && rule.transport == .tcp
                  && rule.process.program?.identity == SampleTraffic.safari && rule.origin == .user, rule.sentence)

        let edit = app.actions.draft(editing: rule)
        check("editing starts from the rule", edit.action == .deny && edit.entries == "selftest.example.net" && edit.ports == "443")
        edit.action = .allow
        do { try await app.actions.save(edit) } catch { check("a changed rule is saved", false, error.localizedDescription) }
        check("a changed rule keeps its place, changed", await waitFor { state.rule(rule.id)?.action == .allow }
              && state.rules.filter { $0.notes == "Made by the self-test" }.count == 1)

        app.actions.setEnabled([rule.id], false)
        check("a rule can be turned off", await waitFor { state.rule(rule.id)?.isEnabled == false })
        try? await state.delete([rule.id])
        check("a deleted rule is gone", await waitFor { state.rule(rule.id) == nil })
    }

    /// Allow and Deny on what's chosen in the Monitor make a rule for exactly that.
    private static func checkMonitorButtons(_ app: AppModel, _ controller: MainWindowController) async {
        let monitor = app.monitor
        guard let mail = monitor.allApps.first(where: { $0.identity == SampleTraffic.mail }), let host = mail.hosts.first else {
            check("Mail is listed with its hosts", false)
            return
        }
        monitor.selection = .host(app: mail.id, host: host.id)
        check("Allow is offered for a chosen host", controller.canPerform(#selector(MainWindowController.allowSelection(_:))))
        let before = Set(app.state.rules.map(\.id))
        controller.denySelectionForAWhile(nil)
        let made = await waitFor { app.state.rules.contains { !before.contains($0.id) } }
        let rule = app.state.rules.first { !before.contains($0.id) }
        check("Deny for 5 Minutes on a host makes a rule for that app and host, for five minutes",
              made && rule?.action == .deny && rule?.remote == .hosts([host.name]) && rule?.process.program?.identity == SampleTraffic.mail
                  && rule?.lifetime.endDate.map { $0.timeIntervalSinceNow > 250 && $0.timeIntervalSinceNow <= 300 } == true,
              rule?.sentence ?? "no rule")
        if let rule { try? await app.state.delete([rule.id]) }
        monitor.selection = nil
    }

    // MARK: The alert

    /// The sample's ad-hoc program has no rule, so it's asked about: the alert shows, and answering it makes the rule.
    static func checkAlert(_ app: AppModel, _ controller: MainWindowController) async {
        let state = app.state
        let model = app.alerts.model
        check("a connection no rule covers is asked about, in the app while the helper isn't running",
              await waitFor { state.alerts(for: .app).contains { $0.facts.app == SampleTraffic.syncTool } })
        let panel = { NSApp.windows.first { $0.identifier?.rawValue == "GuardDogAlert" } }
        check("the alert panel shows", await waitFor { panel()?.isVisible == true && model.alert != nil })
        check("the alert waits a moment before it takes keys", await waitFor(3) { model.isArmed })
        check("the alert offers the address, the connection having no name",
              model.alert?.remoteChoices.contains { if case .address = $0 { true } else { false } } == true)
        let waiting = app.monitor.allApps.first { $0.identity == SampleTraffic.syncTool }?.verdicts.waiting ?? 0
        check("the waiting connection shows in the Monitor", waiting > 0, "\(waiting)")
        let before = Set(state.rules.map(\.id))
        model.lifetime = .forever
        model.answer(.allow)
        check("answering the alert makes a rule", await waitFor {
            state.rules.contains { !before.contains($0.id) && $0.origin == .alert && $0.process.program?.identity == SampleTraffic.syncTool }
        })
        check("the answered alert goes away", await waitFor { state.alerts(for: .app).isEmpty && panel()?.isVisible != true })
        check("the connection that waited is allowed", await waitFor {
            let tally = app.monitor.allApps.first { $0.identity == SampleTraffic.syncTool }?.verdicts
            return tally?.waiting == 0 && (tally?.allowed ?? 0) > 0
        })
    }

    // MARK: Modes and the switch

    static func checkModes(_ delegate: AppDelegate, _ app: AppModel, _ controller: MainWindowController) async {
        let state = app.state
        // Safari's rule off, so its new connections are ones no rule covers.
        guard let safariRule = state.rules.first(where: { $0.process.program?.identity == SampleTraffic.safari && $0.remote == .any }) else {
            check("Safari has a rule", false)
            return
        }
        app.actions.setEnabled([safariRule.id], false)
        controller.setModeAllowSilently(nil)
        check("Filter ▸ Allow Silently sets the mode", await waitFor { state.settings.mode == .allowSilently })
        check("the subtitle says connections are allowed silently",
              await waitFor { controller.window?.subtitle.hasPrefix("Allowing new connections silently") == true }, controller.window?.subtitle ?? "")
        check("allowing silently lists a rule for review", await waitFor(15) {
            state.rules.contains { $0.needsReview && $0.origin == .silentMode && $0.action == .allow && $0.process.program?.identity == SampleTraffic.safari }
        })
        let made = state.rules.filter { $0.origin == .silentMode }.map(\.id)
        try? await state.delete(made)
        app.actions.setEnabled([safariRule.id], true)

        controller.toggleFilter(nil)
        check("Turn Filter Off turns the rules off", await waitFor { !state.settings.filterSwitch.isOn(at: Date()) })
        check("the subtitle says the filter is off", await waitFor { controller.window?.subtitle.hasPrefix("Filter off") == true })
        controller.toggleFilter(nil)
        check("Turn Filter On turns them on again", await waitFor { state.settings.filterSwitch == .on })
        controller.filterOffForAWhile(nil)
        check("Turn Filter Off for 5 Minutes turns it off until then", await waitFor {
            if case let .offUntil(end) = state.settings.filterSwitch { end.timeIntervalSinceNow > 250 } else { false }
        })
        controller.toggleFilter(nil)
        controller.setModeAsk(nil)
        check("Filter ▸ Ask sets the mode, with the filter on", await waitFor { state.settings.mode == .ask && state.settings.filterSwitch == .on })

        delegate.application(NSApp, open: [URL(string: "guarddog://review")!])
        check("guarddog://review opens To Review", app.monitor.sidebar == .rules(.toReview))
        app.monitor.sidebar = .allConnections

        controller.chooseStartingMode()
        check("the first run asks how GuardDog should start",
              await waitFor { controller.window?.attachedSheet?.identifier?.rawValue == "GuardDogModeChoice" })
        if let sheet = controller.window?.attachedSheet { controller.window?.endSheet(sheet) }

        // Starting with rules for the apps on the Mac (the sample's), and with iCloud Services off.
        let thirdParty = InstalledApps.Kind.thirdParty.groupID
        let choices = SetupChoices(mode: .ask, macOSServices: true, iCloudServices: false, appleApps: false, thirdPartyApps: true)
        do { try await ModeChoiceSheet.apply(choices, state: state, actions: app.actions, apps: ModeChoiceSheet.sampleApps) } catch {
            check("setup’s choices are put in place", false, error.localizedDescription)
        }
        let arrived = await waitFor {
            state.rules.contains { $0.groupID == thirdParty } && state.library.group(FactoryGroups.iCloudServicesID)?.isEnabled == false
        }
        let appRules: [Rule] = state.rules.filter { $0.groupID == thirdParty }
        let expected: Set<ProcessIdentity> = Set(ModeChoiceSheet.sampleApps.filter { InstalledApps.Kind.thirdParty.contains($0) })
        let madeFor: Set<ProcessIdentity> = Set(appRules.compactMap { $0.process.program?.identity })
        let allAllow = appRules.allSatisfy { $0.action == .allow && $0.origin == .installedApps }
        let named = state.library.group(thirdParty)?.name == "Third Party Apps"
        check("setup makes the Third Party Apps group, a rule for each signed app that isn’t Apple’s",
              arrived && !expected.isEmpty && !expected.contains(SampleTraffic.safari) && named && madeFor == expected && allAllow)
        check("setup can start with iCloud Services off", state.library.group(FactoryGroups.iCloudServicesID)?.isEnabled == false)
        try? await ModeChoiceSheet.apply(choices, state: state, actions: app.actions, apps: ModeChoiceSheet.sampleApps)
        check("setup again adds no rule twice", state.rules.filter { $0.groupID == thirdParty }.count == appRules.count)
        try? await state.deleteGroup(thirdParty)
        if var iCloud = state.library.group(FactoryGroups.iCloudServicesID) {
            iCloud.isEnabled = true
            try? await state.save(iCloud)
        }
        check("and back as it was", await waitFor {
            state.library.group(thirdParty) == nil && state.library.group(FactoryGroups.iCloudServicesID)?.isEnabled == true
        })
    }
}
#endif
