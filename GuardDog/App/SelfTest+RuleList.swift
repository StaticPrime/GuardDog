#if DEBUG
import AppKit
import GuardDogKit

/// The self-test's checks of the rules list's search, filters and order of precedence, and of Clean Up's findings
/// about rules that never decide and priorities that change nothing.
extension SelfTest {
    static func checkRuleList(_ app: AppModel, _ controller: MainWindowController) async {
        let state = app.state
        app.monitor.sidebar = .rules(.all)
        await state.refreshRules()
        check("the rules list shows", await waitFor { controller.content.rulesHost != nil })
        checkRuleKinds()
        checkRuleFilters(state)
        checkRuleSearch(state)

        let order = RuleMaintenance.precedence(state.rules)
        check("in order of precedence, no rule comes before one that ranks above it",
              order.count == state.rules.count && zip(order, order.dropFirst()).allSatisfy { !(RuleRank(standing: $0) < RuleRank(standing: $1)) })
        check("in order of precedence, the high-priority rules come first",
              order.prefix { $0.priority != .normal }.count == state.rules.count { $0.priority != .normal })

        let denied = state.rules.filter { RulesScope.denied.includes($0) }
        check("Denied lists the deny rules, and only them", !denied.isEmpty && denied.count == state.rules.count { $0.action == .deny })
        let factory = state.rules.filter { $0.origin == .factory }
        check("Recent Changes leaves out rules unchanged for more than a week",
              !factory.isEmpty && factory.allSatisfy { !RulesScope.recentChanges.includes($0) })
        let outline = controller.sidebar.outlineView
        func chosen(_ scope: RulesScope) -> Bool {
            (outline.item(atRow: outline.selectedRow) as? SidebarController.Node)?.kind == .rules(scope)
        }
        app.monitor.sidebar = .rules(.recentChanges)
        let recentShown = await waitFor { chosen(.recentChanges) }
        app.monitor.sidebar = .rules(.denied)
        let deniedShown = await waitFor { chosen(.denied) }
        check("Recent Changes and Denied have their rows in the sidebar", recentShown && deniedShown)
        app.monitor.sidebar = .rules(.all)

        await checkNeverDeciding(app)
        app.ruleList.filter = RuleListFilter()
        app.monitor.sidebar = .allConnections
    }

    private static func checkRuleKinds() {
        typealias Kind = RuleListFilter.ProcessKind
        check("Safari's rules count as an app's", Kind(.program(ProgramMatch(identity: SampleTraffic.safari))) == .apps)
        check("curl counts as one of macOS's processes", Kind(.program(ProgramMatch(identity: SampleTraffic.curl))) == .macOS)
        check("a tool outside any app counts as another program", Kind(.program(ProgramMatch(identity: SampleTraffic.syncTool))) == .otherPrograms)
        let simulated = ProcessIdentity(signingID: "com.example.app", teamID: nil, signer: .adHoc,
                                        path: "/Users/someone/Library/Developer/CoreSimulator/Devices/D/data/Containers/Bundle/Application/A/Example.app/Example",
                                        cdhash: "5e1f")
        check("an app in the Simulator counts as the Simulator's", Kind(.program(ProgramMatch(identity: simulated))) == .simulator
              && Kind(.simulator) == .simulator)
        check("the broad matches count as any process", Kind(.any) == .anyProcess && Kind(.anySigned) == .anyProcess)
        check("multicast, broadcast and Bonjour count as the local network",
              [RemoteMatch.localNetwork, .multicast, .broadcast, .bonjour].allSatisfy { RuleListFilter.ServerKind($0) == .localNetwork })
    }

    private static func checkRuleFilters(_ state: FilterState) {
        let library = state.library, settings = state.settings, now = Date()
        func kept(_ edit: (inout RuleListFilter) -> Void) -> [Rule] {
            var filter = RuleListFilter()
            edit(&filter)
            return state.rules.filter { filter.includes($0, library: library, settings: settings, now: now) }
        }
        let denied = kept { $0.action = .deny }
        check("the Deny filter keeps the deny rules alone", !denied.isEmpty && denied.allSatisfy { $0.action == .deny }
              && denied.count == state.rules.count { $0.action == .deny })
        let incoming = kept { $0.direction = .incoming }
        check("the Incoming filter keeps the rules for incoming connections, and for both",
              incoming.allSatisfy { $0.direction != .outgoing } && incoming.count == state.rules.count { $0.direction != .outgoing })
        let off = kept { $0.state = .off }
        check("Turned Off keeps the rules turned off", off.count == state.rules.count { !$0.isEnabled })
        let factory = kept { $0.state = .factory }
        check("Comes with GuardDog keeps GuardDog's own rules", !factory.isEmpty && factory.allSatisfy { $0.origin == .factory })
        let inEffect = kept { $0.state = .inEffect }, notInEffect = kept { $0.state = .notInEffect }
        check("every rule turned on is either in effect or not", inEffect.count + notInEffect.count == state.rules.count(where: \.isEnabled),
              "\(inEffect.count) + \(notInEffect.count)")
        check("a rule in a profile that isn't on isn't in effect",
              notInEffect.allSatisfy { rule in !RuleMaintenance.whyInactive(rule, library: library, settings: settings, now: now).isEmpty }
              && state.rules.filter { $0.isEnabled && $0.profileID != nil && $0.profileID != settings.activeProfileID }
                  .allSatisfy { rule in notInEffect.contains { $0.id == rule.id } })
        let domains = kept { $0.server = .domains }
        check("the Domains filter keeps the rules about domains", domains.allSatisfy { if case .domains = $0.remote { true } else { false } })
        let both = kept { $0.action = .allow; $0.process = .apps }
        check("filters add up", both.allSatisfy { $0.action == .allow && RuleListFilter.ProcessKind($0.process) == .apps })
        var cleared = RuleListFilter()
        cleared.field = .notes
        cleared.action = .deny
        cleared.clear()
        check("Clear Filters keeps where the search looks", !cleared.isNarrowed && cleared.field == .notes)
    }

    private static func checkRuleSearch(_ state: FilterState) {
        func found(_ field: RuleListFilter.Field, _ term: String) -> [Rule] {
            var filter = RuleListFilter()
            filter.field = field
            return state.rules.filter { filter.matches($0, term: term) }
        }
        let byBundle = found(.bundleID, "com.apple.safari")
        check("searching bundle identifiers finds Safari's rules", !byBundle.isEmpty
              && byBundle.allSatisfy { [$0.process.program?.identity.signingID, $0.process.program?.via?.signingID].contains("com.apple.Safari") })
        let inUsrBin = found(.folders, "/usr/bin")
        check("searching enclosing folders finds the programs in /usr/bin, never by their own names",
              !inUsrBin.isEmpty && found(.folders, "curl").isEmpty
              && inUsrBin.allSatisfy { [$0.process.program?.identity.path, $0.process.program?.via?.path].contains { $0?.hasPrefix("/usr/bin/") == true } })
        let byProcess = found(.process, "safari")
        check("searching processes doesn't look at servers", found(.process, "example.com").isEmpty && !byProcess.isEmpty)
        let noted = state.rules.first { !$0.notes.isEmpty }
        if let noted, let word = noted.notes.components(separatedBy: " ").first(where: { $0.count > 3 }) {
            check("searching notes finds a rule by its notes", found(.notes, word.lowercased()).contains { $0.id == noted.id })
        }
        check("searching servers finds a rule by its domain",
              state.rules.filter { !$0.remote.entries.isEmpty }.prefix(3).allSatisfy { rule in
                  found(.server, rule.remote.entries[0].lowercased()).contains { $0.id == rule.id }
              })
    }

    /// A rule that a high-priority deny rule for the same app always beats never decides: Clean Up lists it, and says
    /// so of it, and that priority isn't one that changes nothing.
    private static func checkNeverDeciding(_ app: AppModel) async {
        let state = app.state
        let curl = ProgramMatch(identity: SampleTraffic.curl)
        let shadowed = Rule(process: .program(curl), remote: .domains(["example.org"]), action: .allow, notes: "self-test")
        let above = Rule(process: .program(curl), action: .deny, priority: .high, notes: "self-test")
        try? await state.add([shadowed, above])
        let added = await waitFor { state.rule(shadowed.id) != nil && state.rule(above.id) != nil }
        guard added else {
            check("the self-test's rules are added", false)
            return
        }
        check("rules just added are in Recent Changes", RulesScope.recentChanges.includes(shadowed) && RulesScope.recentChanges.includes(above))
        check("a deny rule just added is in Denied, an allow rule isn't", RulesScope.denied.includes(above) && !RulesScope.denied.includes(shadowed))
        let findings = CleanUpView.findings(state, seen: app.monitor.allApps.map(\.identity))
        check("Clean Up finds a rule that never decides, with the rule that always comes first",
              findings.neverDecides.contains { $0.rule.id == shadowed.id && $0.beatenBy.id == above.id })
        check("a high priority that makes a rule come first isn't listed as unnecessary", !findings.priority.contains { $0.id == above.id })
        var settings = state.settings
        settings.filterSwitch = .on
        let why = RuleMaintenance.whyNotInEffect(shadowed, rules: state.rules, library: state.library, settings: settings)
        check("why it's not in effect names the rule that comes first", why == ["A rule that always comes first decides every connection it would: \(above.sentence)."],
              why.joined(separator: " "))
        let older = CleanUpView.findings(state, seen: [], unusedAge: .oneMonth).unused.count
        check("unused for a month finds at least those unused for three", older >= findings.unused.count, "\(older) < \(findings.unused.count)")
        check("no rule that comes with GuardDog or a subscription is listed as gone",
              findings.gone.allSatisfy { $0.origin != .factory && $0.origin != .subscription })
        try? await state.delete([shadowed.id, above.id])
        check("the self-test's rules are gone again", await waitFor { state.rule(shadowed.id) == nil && state.rule(above.id) == nil })
    }
}
#endif
