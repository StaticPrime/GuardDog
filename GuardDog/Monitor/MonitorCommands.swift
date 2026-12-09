import AppKit
import GuardDogKit

/// The Monitor's commands about a row's rules and blocklist entries: Delete Rule, Reset, Show Recently Used Rules and
/// Show in Blocklist, for the list's context menu, the Connection menu, the log and the inspector.
extension RuleActions {
    /// The rules that decided a row's connections and can be deleted from the Monitor: not GuardDog's own, nor a
    /// subscribed group's.
    func decidingRules(_ verdicts: VerdictTally) -> [Rule] {
        verdicts.ruleIDs.compactMap { state.rule($0) }.filter { $0.action.decides && $0.origin != .factory && !state.isSubscribed($0) }
    }

    /// Delete Rule: the one rule that decided, after asking.
    func deleteDecidingRule(_ rule: Rule) {
        delete([rule.id])
    }

    /// The rules Reset deletes for a row: the deciding rules about nothing but its connections (see `Rule.isWithin`), so
    /// GuardDog asks about them again. GuardDog's own rules, subscribed ones and other people's stay.
    func resetRules(for scope: MonitorSelection) -> [Rule] {
        guard let row = rule(for: scope, action: .allow, duration: nil) else { return [] }
        let hosts = app.monitor.hosts(in: scope)
        let addresses = Set(hosts.flatMap(\.addresses))
        let users = Set(hosts.flatMap(\.userIDs))
        let me = getuid()
        return state.rules.filter { rule in
            guard rule.action.decides, rule.origin != .factory, !state.isSubscribed(rule), rule.isWithin(row, addresses: addresses) else { return false }
            switch rule.owner {
            case .anyone: return true
            case .system, .user: return users.isEmpty ? rule.owner.matches(me) : users.contains { rule.owner.matches($0) }
            }
        }
    }

    /// The rules Reset deletes for several rows chosen at once: each row's, once.
    func resetRules(for scopes: [MonitorSelection]) -> [Rule] {
        var seen = Set<UUID>()
        return scopes.flatMap { resetRules(for: $0) }.filter { seen.insert($0.id).inserted }
    }

    /// Connection ▸ Reset…: after asking, deletes the rules about nothing but a row's connections, so GuardDog asks about
    /// them again.
    func reset(_ scope: MonitorSelection?) {
        reset(scope.map { [$0] } ?? [])
    }

    /// Reset… for every row chosen: the rules about nothing but any of them, after one question.
    func reset(_ scopes: [MonitorSelection]) {
        let rules = resetRules(for: scopes)
        guard !rules.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = rules.count == 1 ? "Reset the rule for these connections?" : "Reset the \(rules.count) rules for these connections?"
        let listed = rules.prefix(4).map { "• " + $0.sentence + "." }.joined(separator: "\n") + (rules.count > 4 ? "\n…" : "")
        alert.informativeText = "GuardDog deletes the rules about nothing but these connections, and decides the next ones by your other "
            + "rules, or asks.\n\n" + listed
        alert.addButton(withTitle: "Reset")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        confirm(alert) { [weak self] in
            guard let self else { return }
            let ids = rules.map(\.id)
            app.monitor.ruleSelection.subtract(ids)
            run("The rules couldn’t be deleted.") { try await self.state.delete(ids) }
        }
    }

    /// Connection ▸ Show Recently Used Rules (⌥⌘R, or ⌥ in the context menu): the rules list with the rules that decided a
    /// row's connections chosen; narrowed to the app's rules when they're all about it.
    func showRecentlyUsedRules(_ verdicts: VerdictTally, app identity: ProcessIdentity?) {
        let rules = verdicts.ruleIDs.compactMap { state.rule($0) }
        let monitor = app.monitor
        monitor.search = ""
        if let identity, !rules.isEmpty, rules.allSatisfy({ RuleText.isAbout($0, identity) }) {
            focus(on: identity)
        } else {
            monitor.ruleFocus = nil
            monitor.sidebar = .rules(.all)
        }
        if monitor.sidebar != .rules(.all) { monitor.sidebar = .rules(.all) }
        monitor.ruleSelection = Set(rules.map(\.id))
    }

    /// Show in Blocklist: the blocklist that has an entry (the first one that's on), searched for the entry.
    func showInBlocklist(_ entry: String) {
        Task {
            let page = try? await state.entries(BlocklistEntryQuery(search: entry, limit: 50))
            let sources = page?.entries.first { $0.text.caseInsensitiveCompare(entry) == .orderedSame }?.sources ?? []
            let library = state.library
            let lists = sources.compactMap { library.blocklist($0) }.sorted { $0.isEnabled && !$1.isEnabled }
            let monitor = app.monitor
            if let list = lists.first {
                monitor.sidebar = .blocklist(list.id)
            } else if let group = sources.first(where: { library.group($0) != nil }) {
                monitor.sidebar = .group(group)
            } else {
                monitor.sidebar = .blocklists
            }
            monitor.search = entry
        }
    }

    /// The menu of a blocklist badge, and of the blocklist line of the context menus: for each entry that denied the
    /// connections, Show in Blocklist, Turn Off Entry and Allow for the app only.
    func blocklistItems(_ entries: [String], identity: ProcessIdentity?) -> [NSMenuItem] {
        let one = entries.count == 1
        return entries.prefix(5).flatMap { entry -> [NSMenuItem] in
            var items = [
                closureMenuItem("Show in Blocklist") { [weak self] in self?.showInBlocklist(entry) },
                closureMenuItem("Turn Off Entry") { [weak self] in self?.turnOffListed(entry) },
            ]
            if let identity, !identity.isUnknown {
                items.append(closureMenuItem("Allow for \(identity.displayName) Only") { [weak self] in self?.allowListed(entry, for: identity) })
            }
            if one { return items }
            let item = NSMenuItem(title: entry, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: entry)
            items.forEach(menu.addItem)
            item.submenu = menu
            return [item]
        }
    }

    // MARK: The log

    /// A rule about one line of the log: its app's connections to that host (by name, or by address when its name isn't
    /// known), the way the line went. Made from the line itself, so it works for lines whose host isn't in the list.
    func rule(for entry: LoggedConnection, action: RuleAction, duration: TimeInterval?) -> Rule? {
        guard !entry.app.isUnknown else { return nil }
        let name = entry.key.name
        let remote: RemoteMatch = IPAddress(name) == nil ? .hosts([name]) : .addresses([name])
        return Rule(process: .program(ProgramMatch(identity: entry.app)), direction: DirectionMatch(entry.key.direction), remote: remote,
                    action: action, lifetime: duration.map { .until(Date().addingTimeInterval($0)) } ?? .forever, origin: .monitor)
    }

    /// Allow or Deny on a log line: forever, for a while, or (with `untilLogout`) until the person logs out.
    func decide(_ entry: LoggedConnection, _ action: RuleAction, duration: TimeInterval? = nil, untilLogout: Bool = false) {
        guard var rule = rule(for: entry, action: action, duration: duration) else { return }
        // The filter fills in this login session and this boot.
        if untilLogout { rule.lifetime = .untilLogout(LoginSession(userID: getuid(), sessionID: ""), bootSession: "") }
        run("The rule couldn’t be made.") { try await self.state.add([rule]) }
    }
}
