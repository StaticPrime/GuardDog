import AppKit
import GuardDogKit
import SwiftUI

/// Sheets over the main window, made from SwiftUI views.
@MainActor
enum SheetPresenter {
    /// The sheet on show, for the self-test.
    private(set) static weak var current: NSWindow?

    @discardableResult
    static func show<Content: View>(_ title: String, id: String, over window: NSWindow?, _ content: (SheetCloser) -> Content) -> NSWindow {
        let closer = SheetCloser()
        let host = NSHostingController(rootView: content(closer))
        host.sizingOptions = .preferredContentSize
        let sheet = NSWindow(contentViewController: host)
        sheet.title = title
        sheet.styleMask = [.titled, .closable]
        sheet.identifier = NSUserInterfaceItemIdentifier(id)
        closer.window = sheet
        current = sheet
        if let window { window.beginSheet(sheet) } else { sheet.center(); sheet.makeKeyAndOrderFront(nil) }
        return sheet
    }
}

/// Where rules can be dropped in the sidebar.
enum RuleDropTarget: Equatable {
    /// A group of the person's own, or no group.
    case group(UUID?)
    /// A profile, or every profile.
    case profile(UUID?)
}

/// Rules dragged from the rules list: their identifiers, as text the sidebar reads back.
enum RuleDrag {
    static let prefix = "guarddog-rules:"

    static func text(_ ids: [UUID]) -> String { prefix + ids.map(\.uuidString).joined(separator: ",") }

    static func ids(_ text: String) -> [UUID]? {
        guard text.hasPrefix(prefix) else { return nil }
        let ids = text.dropFirst(prefix.count).split(separator: ",").compactMap { UUID(uuidString: String($0)) }
        return ids.isEmpty ? nil : ids
    }
}

/// Changing several rules at once, and what the rules are organized by: groups, blocklists, profiles and networks.
extension RuleActions {
    // MARK: Several rules

    /// The rules that can be changed: not those from a subscribed group, which can only be turned on and off.
    func changeable(_ ids: [UUID]) -> [Rule] {
        let wanted = Set(ids)
        return state.rules.filter { wanted.contains($0.id) && !state.isSubscribed($0) }
    }

    /// Allow or Deny for every rule chosen: decided, so they leave To Review too.
    func setAction(_ ids: [UUID], _ action: RuleAction) {
        let rules = changeable(ids).filter { $0.action != action || $0.needsReview }.map { rule -> Rule in
            var rule = rule
            rule.action = action
            rule.needsReview = false
            return rule
        }
        run("The rules couldn’t be changed.") { try await self.state.update(rules) }
    }

    /// Raise Priority (high) and Lower Priority (normal).
    func setPriority(_ ids: [UUID], _ priority: RulePriority) {
        let rules = changeable(ids).filter { $0.priority != priority && $0.priority != .override }.map { rule -> Rule in
            var rule = rule
            rule.priority = priority
            return rule
        }
        run("The rules’ priority couldn’t be changed.") { try await self.state.update(rules) }
    }

    /// A rule like another, new: for copying it somewhere else.
    static func copy(of rule: Rule, now: Date = Date()) -> Rule {
        var copy = rule
        copy.id = UUID()
        copy.created = now
        copy.modified = now
        copy.useCount = 0
        copy.lastUsed = nil
        if copy.origin == .factory || copy.origin == .subscription { copy.origin = .user }
        return copy
    }

    /// Whether rules can be filed somewhere: any that's the person's own (not from a subscription, nor one that
    /// comes with GuardDog when they'd move).
    func canFile(_ ids: [UUID], copy: Bool) -> Bool {
        !movable(ids, copy: copy).isEmpty
    }

    private func movable(_ ids: [UUID], copy: Bool) -> [Rule] {
        let wanted = Set(ids)
        return state.rules.filter { rule in
            guard wanted.contains(rule.id) else { return false }
            if copy { return true }
            return !state.isSubscribed(rule) && state.library.group(rule.groupID)?.kind != .factory && rule.origin != .factory
        }
    }

    /// Rules dropped on a group or a profile in the sidebar (or chosen from Move To): moved there, or copied (⌥).
    func file(_ ids: [UUID], in target: RuleDropTarget, copy: Bool) {
        let rules = movable(ids, copy: copy)
        guard !rules.isEmpty else { return }
        let now = Date()
        let changed = rules.compactMap { rule -> Rule? in
            var rule = copy ? Self.copy(of: rule, now: now) : rule
            // A copy of a rule from a group that isn't the person's own goes in no group.
            if copy, state.library.group(rule.groupID)?.kind != .local { rule.groupID = nil }
            switch target {
            case let .group(id):
                guard copy || rule.groupID != id else { return nil }
                rule.groupID = id
            case let .profile(id):
                guard copy || rule.profileID != id else { return nil }
                rule.profileID = id
            }
            return rule
        }
        guard !changed.isEmpty else { return }
        if copy {
            run("The rules couldn’t be copied.") { try await self.state.add(changed) }
        } else {
            run("The rules couldn’t be moved.") { try await self.state.update(changed) }
        }
    }

    /// Edit for several rules: what they all should have.
    func editSeveral(_ ids: [UUID]) {
        let rules = changeable(ids)
        guard rules.count > 1 else {
            if let rule = rules.first { edit(rule) }
            return
        }
        let programs = programsForRules
        SheetPresenter.show("Edit \(rules.count) Rules", id: "GuardDogMultiEdit", over: window) { closer in
            MultiEditView(actions: self, ids: rules.map(\.id), programs: programs.programs, programTitles: programs.titles, closer: closer)
        }
    }

    /// The Rules list, narrowed to one app's rules.
    func focus(on identity: ProcessIdentity) {
        app.monitor.ruleFocus = identity
        if !app.monitor.sidebar.listsRules || app.monitor.sidebar == .cleanUp { app.monitor.sidebar = .rules(.all) }
    }

    // MARK: Groups

    func newGroup() {
        SheetPresenter.show("New Group", id: "GuardDogGroupEditor", over: window) { closer in
            GroupEditorView(actions: self, group: RuleGroup(name: ""), isNew: true, closer: closer)
        }
    }

    /// A group subscribed to by its address.
    func subscribeToGroup() {
        let group = RuleGroup(name: "", kind: .remote, subscription: Subscription(url: URL(string: "https://")!))
        SheetPresenter.show("Subscribe to a Rule Group", id: "GuardDogGroupEditor", over: window) { closer in
            GroupEditorView(actions: self, group: group, isNew: true, closer: closer)
        }
    }

    func edit(_ group: RuleGroup) {
        SheetPresenter.show("Edit Group", id: "GuardDogGroupEditor", over: window) { closer in
            GroupEditorView(actions: self, group: group, isNew: false, closer: closer)
        }
    }

    func setEnabled(_ group: RuleGroup, _ on: Bool) {
        var group = group
        group.isEnabled = on
        run(on ? "The group couldn’t be turned on." : "The group couldn’t be turned off.") { try await self.state.save(group) }
    }

    /// Deletes a group and its rules, after asking.
    func delete(_ group: RuleGroup) {
        guard group.kind != .factory else { return }
        let count = state.rules.count { $0.groupID == group.id }
        let alert = NSAlert()
        alert.messageText = "Delete “\(group.name)”?"
        alert.informativeText = group.isRemote
            ? "GuardDog stops updating the group, and its \(count) \(count == 1 ? "rule goes" : "rules go")."
            : (count == 0 ? "The group has no rules." : "Its \(count) \(count == 1 ? "rule is" : "rules are") deleted too. To keep them, move them out of the group first.")
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        confirm(alert) { [weak self] in
            guard let self else { return }
            if app.monitor.sidebar == .group(group.id) { app.monitor.sidebar = .groups }
            run("The group couldn’t be deleted.") { try await self.state.deleteGroup(group.id) }
        }
    }

    /// Update Now: these subscriptions (none: every one) are downloaded again.
    func updateNow(_ ids: [UUID] = []) {
        run("The update couldn’t be started.") { try await self.state.updateSubscriptions(ids) }
    }

    // MARK: Blocklists

    /// The built-in list of blocklists that come with GuardDog.
    static let catalog: [CatalogEntry] = {
        guard let url = Bundle.main.url(forResource: "blocklist-catalog", withExtension: "json") else { return [] }
        return (try? BlocklistCatalog.load(from: url)) ?? []
    }()

    func addBlocklists() {
        SheetPresenter.show("Add Blocklists", id: "GuardDogCatalog", over: window) { closer in
            CatalogView(actions: self, closer: closer)
        }
    }

    func edit(_ list: Blocklist) {
        SheetPresenter.show("Edit Blocklist", id: "GuardDogBlocklistEditor", over: window) { closer in
            BlocklistEditorView(actions: self, list: list, isNew: false, closer: closer)
        }
    }

    /// A blocklist from an address of the person's choosing.
    func addCustomBlocklist() {
        let list = Blocklist(name: "", subscription: Subscription(url: URL(string: "https://")!))
        SheetPresenter.show("Add a Blocklist", id: "GuardDogBlocklistEditor", over: window) { closer in
            BlocklistEditorView(actions: self, list: list, isNew: true, closer: closer)
        }
    }

    /// Lists from the catalog, subscribed to.
    func add(_ entries: [CatalogEntry]) async throws {
        for entry in entries where !state.library.blocklists.contains(where: { $0.catalogID == entry.id }) {
            let list = Blocklist(name: entry.name, catalogID: entry.id, format: entry.format, subscription: Subscription(url: entry.url))
            try await state.save(list)
        }
    }

    func setEnabled(_ list: Blocklist, _ on: Bool) {
        var list = list
        list.isEnabled = on
        run(on ? "The blocklist couldn’t be turned on." : "The blocklist couldn’t be turned off.") { try await self.state.save(list) }
    }

    func delete(_ list: Blocklist) {
        let alert = NSAlert()
        alert.messageText = "Remove “\(list.name)”?"
        alert.informativeText = "GuardDog stops using the list and stops updating it. You can add it again later."
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        confirm(alert) { [weak self] in
            guard let self else { return }
            if app.monitor.sidebar == .blocklist(list.id) { app.monitor.sidebar = .blocklists }
            run("The blocklist couldn’t be removed.") { try await self.state.deleteBlocklist(list.id) }
        }
    }

    /// Turns blocklist entries on or off, in every list they're in.
    func setEntries(_ ids: [String], enabled: Bool) {
        run(enabled ? "The entries couldn’t be turned on." : "The entries couldn’t be turned off.") {
            try await self.state.setEntries(ids, enabled: enabled)
        }
    }

    /// "Allow for ‹app› only": a high-priority rule that lets one app reach what a blocklist entry denies.
    func allowEntry(_ entry: String, kind: BlocklistEntry.Kind, for identity: ProcessIdentity) {
        let remote: RemoteMatch = switch kind {
        case .host: .hosts([entry])
        case .domain: .domains([entry])
        case .address: .addresses([entry])
        }
        let rule = Rule(process: .program(ProgramMatch(identity: identity)), direction: .outgoing, remote: remote, action: .allow,
                        priority: .high, notes: "An exception to the blocklists", origin: .user)
        run("The exception couldn’t be made.") { try await self.state.add([rule]) }
    }

    /// What a blocklist entry covers (a host, a domain, or addresses), as the filter's lists have it.
    private func kind(ofListed text: String) async -> BlocklistEntry.Kind {
        if AddressPattern(text) != nil { return .address }
        let page = try? await state.entries(BlocklistEntryQuery(search: text, limit: 50))
        return page?.entries.first { $0.text == text }?.kind ?? .domain
    }

    /// "Allow for ‹app› only", for an entry known by its text (as a connection's verdict names it).
    func allowListed(_ text: String, for identity: ProcessIdentity) {
        Task {
            let kind = await kind(ofListed: text)
            allowEntry(text, kind: kind, for: identity)
        }
    }

    /// Turns off an entry known by its text, in every list.
    func turnOffListed(_ text: String) {
        setEntries([text], enabled: false)
    }

    /// The apps an exception can be made for: those the Monitor has seen, ones a list denied first.
    func exceptionApps(for entry: String) -> [ProcessIdentity] {
        let apps = app.monitor.allApps.filter { !$0.identity.isUnknown }
        let denied = apps.filter { $0.verdicts.entries.contains(entry) }
        let others = apps.filter { !$0.verdicts.entries.contains(entry) }
        return (denied + others).map(\.identity)
    }

    // MARK: Profiles

    func newProfile() {
        SheetPresenter.show("New Profile", id: "GuardDogProfileEditor", over: window) { closer in
            ProfileEditorView(actions: self, profile: Profile(name: ""), isNew: true, closer: closer)
        }
    }

    func edit(_ profile: Profile) {
        SheetPresenter.show("Edit Profile", id: "GuardDogProfileEditor", over: window) { closer in
            ProfileEditorView(actions: self, profile: profile, isNew: false, closer: closer)
        }
    }

    /// Turns a profile on (nil: none).
    func activate(_ id: UUID?) {
        run("The profile couldn’t be switched.") { try await self.state.activateProfile(id) }
    }

    func delete(_ profile: Profile) {
        let count = state.rules.count { $0.profileID == profile.id }
        let alert = NSAlert()
        alert.messageText = "Delete the profile “\(profile.name)”?"
        alert.informativeText = count == 0
            ? "Networks that turn it on will do nothing instead."
            : "Its \(count) \(count == 1 ? "rule is" : "rules are") deleted too. To keep them, move them to every profile first. Networks that turn it on will do nothing instead."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        confirm(alert) { [weak self] in
            guard let self else { return }
            if app.monitor.sidebar == .profile(profile.id) { app.monitor.sidebar = .profiles }
            run("The profile couldn’t be deleted.") { try await self.state.deleteProfile(profile.id) }
        }
    }

    // MARK: Networks

    func save(_ network: KnownNetwork) {
        run("The network couldn’t be saved.") { try await self.state.save(network) }
    }

    func forget(_ networks: [KnownNetwork]) {
        guard !networks.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = networks.count == 1 ? "Forget “\(networks[0].name)”?" : "Forget \(networks.count) networks?"
        alert.informativeText = "When the Mac joins it again, GuardDog treats it as a network it hasn’t seen."
        alert.addButton(withTitle: "Forget")
        alert.addButton(withTitle: "Cancel")
        confirm(alert) { [weak self] in
            self?.run("The networks couldn’t be forgotten.") { try await self?.state.forgetNetworks(networks.map(\.id)) }
        }
    }
}
