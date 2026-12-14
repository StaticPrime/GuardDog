import AppKit
import GuardDogKit

/// What can be done to rules from the window: the editor, approving, turning rules on and off, deleting, and allowing
/// or denying what's chosen in the Monitor. Anything the filter refuses is said in an alert.
@MainActor
final class RuleActions {
    unowned let app: AppModel

    init(app: AppModel) {
        self.app = app
    }

    var window: NSWindow? { app.mainWindow?.window }
    var state: FilterState { app.state }

    /// Runs a change, and says what went wrong if it did.
    func run(_ failure: String, _ body: @escaping () async throws -> Void) {
        Task {
            do {
                try await body()
            } catch is AdminAuthorization.Canceled {
                // The administrator dialog was closed: nothing changed, and nothing to say.
            } catch {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = failure
                alert.informativeText = error.localizedDescription
                if let window { alert.beginSheetModal(for: window) { _ in } } else { alert.runModal() }
            }
        }
    }

    // MARK: The editor

    /// The programs the Monitor has seen, and the processes seen connecting for each.
    private var known: (programs: [ProcessIdentity], vias: [String: [ProcessIdentity]]) {
        let programs = app.monitor.allApps.map(\.identity).filter { !$0.isUnknown }
        var vias: [String: [ProcessIdentity]] = [:]
        for summary in app.monitor.allApps {
            let seen = app.monitor.flows(for: .app(summary.id)).compactMap(\.facts.via)
            var unique: [ProcessIdentity] = []
            for via in seen where !unique.contains(where: { $0.key == via.key }) { unique.append(via) }
            if !unique.isEmpty { vias[summary.id] = unique }
        }
        return (programs, vias)
    }

    /// A draft for a new rule, shaped like what's chosen in the Monitor when something is.
    func newDraft() -> RuleDraft {
        let known = known
        let template = app.monitor.sidebar.isRules ? nil : app.monitor.selection.flatMap { rule(for: $0, action: .allow, duration: nil) }
        var shaped = template
        // A rule made while a group or a profile is shown goes in it.
        switch app.monitor.sidebar {
        case let .group(id) where state.library.group(id)?.kind == .local:
            shaped = shaped ?? Rule(process: .any, action: .allow, origin: .user)
            shaped?.groupID = id
        case let .profile(id):
            shaped = shaped ?? Rule(process: .any, action: .allow, origin: .user)
            shaped?.profileID = id
        default: break
        }
        return RuleDraft(rule: nil, template: shaped, programs: known.programs, vias: known.vias, library: state.library)
    }

    func draft(editing rule: Rule) -> RuleDraft {
        let known = known
        return RuleDraft(rule: rule, programs: known.programs, vias: known.vias, library: state.library)
    }

    /// The apps several rules can be given at once: those the Monitor has seen, and those any rule is about, with what
    /// the menu calls each (`ProcessIdentity.menuTitles`), in the order of those names.
    var programsForRules: (programs: [ProcessIdentity], titles: [String: String]) {
        var keys = Set<String>()
        let programs = (app.monitor.allApps.map(\.identity) + state.rules.compactMap(\.process.program?.identity)).filter { identity in
            !identity.isUnknown && keys.insert(identity.key).inserted
        }
        let titles = ProcessIdentity.menuTitles(programs)
        return (programs.sorted { (titles[$0.key] ?? $0.displayName).localizedStandardCompare(titles[$1.key] ?? $1.displayName) == .orderedAscending },
                titles)
    }

    /// File ▸ New Rule (⌘N).
    func newRule() {
        RuleEditorSheet.show(newDraft(), over: window, actions: self)
    }

    /// Edit on a rule. A rule from a subscribed group can only be turned on or off: it's said so instead.
    func edit(_ rule: Rule) {
        if let group = state.library.group(rule.groupID), group.isRemote {
            let alert = NSAlert()
            alert.messageText = "This rule comes from “\(group.name)”"
            alert.informativeText = "Rules in a subscribed group are kept as the group’s maintainer writes them, and come back when the group updates. "
                + "You can turn the rule off, or copy it to a group of your own (drag it there with ⌥) and change the copy."
            alert.addButton(withTitle: "OK")
            if let window { alert.beginSheetModal(for: window) { _ in } } else { alert.runModal() }
            return
        }
        RuleEditorSheet.show(draft(editing: rule), over: window, actions: self)
    }

    /// Saves a draft: adds the new rule, or changes the one it was made from. Throws what the filter refused.
    func save(_ draft: RuleDraft) async throws {
        let rule = try draft.makeRule()
        if draft.isNew { try await state.add([rule]) } else { try await state.update([rule]) }
    }

    // MARK: Changing rules

    func approve(_ ids: [UUID]) {
        run("The rules couldn’t be approved.") { try await self.state.approve(ids) }
    }

    func setEnabled(_ ids: [UUID], _ enabled: Bool) {
        run(enabled ? "The rules couldn’t be turned on." : "The rules couldn’t be turned off.") { try await self.state.setEnabled(ids, enabled) }
    }

    /// Deletes rules, after asking.
    func delete(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        let rules = state.rules.filter { ids.contains($0.id) }
        let alert = NSAlert()
        alert.messageText = rules.count == 1 ? "Delete this rule?" : "Delete \(rules.count) rules?"
        alert.informativeText = rules.count == 1 ? rules[0].sentence + "." : "The connections they decided will be decided by the other rules, or asked about."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        let delete = { [weak self] in
            guard let self else { return }
            app.monitor.ruleSelection.subtract(ids)
            run("The rules couldn’t be deleted.") { try await self.state.delete(ids) }
        }
        if let window {
            alert.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { delete() } }
        } else if alert.runModal() == .alertFirstButtonReturn {
            delete()
        }
    }

    // MARK: The Monitor

    /// A rule that covers exactly what a Monitor row shows: an app's connections (both ways, anywhere); its connections
    /// to a domain, to one host (by name, or by address when its name isn't known), to the local network, or from
    /// other computers; or every app's connections to a domain. A country gets none.
    func rule(for selection: MonitorSelection, action: RuleAction, duration: TimeInterval?) -> Rule? {
        let lifetime: RuleLifetime = duration.map { .until(Date().addingTimeInterval($0)) } ?? .forever
        guard selection.country == nil else { return nil }
        guard let appKey = selection.app else {
            // A domain in the list arranged by domain: every app.
            guard let domain = selection.domain, IPAddress(domain) == nil else { return nil }
            return Rule(process: .any, direction: .outgoing, remote: .domains([domain]), action: action, lifetime: lifetime, origin: .monitor)
        }
        guard let identity = app.monitor.identity(appKey) ?? app.monitor.app(appKey)?.identity, !identity.isUnknown else { return nil }
        let process = ProcessMatch.program(ProgramMatch(identity: identity))
        if let hostID = selection.host {
            guard let host = app.monitor.host(hostID) else { return nil }
            let remote: RemoteMatch = IPAddress(host.name) == nil ? .hosts([host.name]) : .addresses(host.addresses)
            return Rule(process: process, direction: DirectionMatch(host.direction), remote: remote, action: action, lifetime: lifetime,
                        origin: .monitor)
        }
        if let domain = selection.domain {
            let remote: RemoteMatch = IPAddress(domain) == nil ? .domains([domain]) : .addresses([domain])
            return Rule(process: process, direction: .outgoing, remote: remote, action: action, lifetime: lifetime, origin: .monitor)
        }
        switch selection.group {
        case .incoming?:
            return Rule(process: process, direction: .incoming, action: action, lifetime: lifetime, origin: .monitor)
        case .localNetwork?:
            return Rule(process: process, direction: .outgoing, remote: .localNetwork, action: action, lifetime: lifetime, origin: .monitor)
        case nil:
            return Rule(process: process, direction: .both, action: action, lifetime: lifetime, origin: .monitor)
        }
    }

    /// The rules for several rows chosen at once: each row's (see `rule(for:action:duration:)`), less those another of
    /// them already covers: a host's, when its app or its domain is chosen too, and a second rule the same as one made.
    func rules(for selections: [MonitorSelection], action: RuleAction, duration: TimeInterval?) -> [Rule] {
        let made = selections.compactMap { rule(for: $0, action: action, duration: duration) }
        return made.indices.filter { index in
            !made.indices.contains { other in
                other != index && RuleMaintenance.covers(made[other], made[index])
                    && (!RuleMaintenance.covers(made[index], made[other]) || other < index)
            }
        }.map { made[$0] }
    }

    /// Allow or Deny on what's chosen in the Monitor: forever, or for a while.
    func decide(_ selection: MonitorSelection?, _ action: RuleAction, duration: TimeInterval? = nil) {
        decide(selection.map { [$0] } ?? [], action, duration: duration)
    }

    /// Allow or Deny on every row chosen: a rule each, made together.
    func decide(_ selections: [MonitorSelection], _ action: RuleAction, duration: TimeInterval? = nil) {
        let rules = rules(for: selections, action: action, duration: duration)
        guard !rules.isEmpty else { return }
        run(rules.count == 1 ? "The rule couldn’t be made." : "The rules couldn’t be made.") { try await self.state.add(rules) }
    }

    /// Allow or Deny until the person logs out.
    func decideUntilLogout(_ selection: MonitorSelection?, _ action: RuleAction) {
        decideUntilLogout(selection.map { [$0] } ?? [], action)
    }

    /// Allow or Deny until the person logs out, for every row chosen.
    func decideUntilLogout(_ selections: [MonitorSelection], _ action: RuleAction) {
        // The filter fills in this login session and this boot.
        let rules = rules(for: selections, action: action, duration: nil).map { rule in
            var rule = rule
            rule.lifetime = .untilLogout(LoginSession(userID: getuid(), sessionID: ""), bootSession: "")
            return rule
        }
        guard !rules.isEmpty else { return }
        run(rules.count == 1 ? "The rule couldn’t be made." : "The rules couldn’t be made.") { try await self.state.add(rules) }
    }

    /// Connection ▸ Hide Connections…: after asking, a Hide rule for what's chosen, so its connections are left out of
    /// the Monitor and the history from now on.
    func hide(_ selection: MonitorSelection?) {
        hide(selection.map { [$0] } ?? [])
    }

    /// Hide Connections… for every row chosen: one question, a rule each.
    func hide(_ selections: [MonitorSelection]) {
        let rules = rules(for: selections, action: .hide, duration: nil)
        guard let first = rules.first else { return }
        let alert = NSAlert()
        alert.messageText = "Hide these connections?"
        let seeAgain = rules.count == 1 ? "To see them again, delete or turn off the rule: \(first.sentence)."
            : "To see them again, delete or turn off the \(rules.count) Hide rules this makes, listed in Rules."
        alert.informativeText = "From now on, connections like these aren’t listed and their history isn’t kept. They’re still decided by your rules. "
            + seeAgain
        alert.addButton(withTitle: "Hide")
        alert.addButton(withTitle: "Cancel")
        confirm(alert) { [weak self] in
            self?.run("The connections couldn’t be hidden.") { try await self?.state.add(rules) }
        }
    }

    /// Connection ▸ Remove from List…: after asking, deletes the history of what's chosen.
    func removeFromList(_ selection: MonitorSelection?) {
        removeFromList(selection.map { [$0] } ?? [])
    }

    /// Remove from List… for every row chosen: one question, and the history of all they cover deleted.
    func removeFromList(_ selections: [MonitorSelection]) {
        guard !selections.isEmpty else { return }
        let hosts = app.monitor.hosts(inAny: selections)
        guard !hosts.isEmpty else { return }
        let scope = selections.historyScope(hosts)
        let alert = NSAlert()
        alert.messageText = hosts.count == 1 ? "Remove \(DomainName.unicode(hosts[0].name)) from the list?" : "Remove \(hosts.count) hosts from the list?"
        alert.informativeText = "Their history is deleted: their traffic, their connections and where they were reached. Connections still open stay listed until they close."
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        confirm(alert) { [weak self] in
            guard let self else { return }
            run("The history couldn’t be deleted.") {
                try await self.state.perform(.forgetHistory(scope))
                self.app.monitor.forget(scope)
            }
        }
    }

    /// Settings ▸ Monitor ▸ Delete History…: every connection's history, deleted.
    func clearHistory() {
        let alert = NSAlert()
        alert.messageText = "Delete GuardDog’s history?"
        alert.informativeText = "The traffic, the connections and the hosts GuardDog has recorded are deleted. The rules stay, and connections still open stay listed until they close."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        let done: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            run("The history couldn’t be deleted.") {
                try await self.state.perform(.forgetHistory(.everything))
                self.app.monitor.forget(.everything)
            }
        }
        if let window = NSApp.keyWindow ?? window { alert.beginSheetModal(for: window, completionHandler: done) } else { done(alert.runModal()) }
    }

    func confirm(_ alert: NSAlert, _ action: @escaping () -> Void) {
        if let window {
            alert.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { action() } }
        } else if alert.runModal() == .alertFirstButtonReturn {
            action()
        }
    }
}
